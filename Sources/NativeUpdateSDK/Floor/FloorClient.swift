import Foundation

/// What the floor needs from the running SDK: the server, the key and who is calling.
struct FloorHost {
    var serverUrl: String
    var apiKey: String
    var clientSdk: String
    var sdkVersion: String
    var debuggable: Bool
    /// The active OTA bundle's version, or nil while the app's own files run.
    var activeBundleVersion: String?
}

/// The update floor for one process: the plugin's controller (src/update-floor/controller.ts) over this SDK's storage,
/// network and self-update. It reads the floor, keeps the episode and its log, sends the stuck report and the
/// recovered ping once each, and runs layer 1.
///
/// No timers and no polling: the host calls `check` after the first screen of a cold start and on each resume. The end
/// of the first run's wait is decided when `status` is read after it, from the read this process already holds.
actor FloorClient {
    private let store: FloorStore
    private let actions = FloorActions()
    private let host: @Sendable () -> FloorHost?
    private let statusBox = StatusBox()
    private var tail: Task<UpdateFloorStatus, Never>?
    private var inFlight: Set<String> = []
    private var coldStartSeen = false
    private var lastRead: FloorRead?
    private var lastEpisode: FloorEpisode?
    private var clockOffset: Int64 = 0
    private var installId: String?
    private var options = UpdateFloorOptions()

    init(store: FloorStore = FloorStore(), host: @escaping @Sendable () -> FloorHost?) {
        self.store = store
        self.host = host
    }

    /// Read the floor and decide. A second cold start in one process counts as a resume.
    func check(_ trigger: FloorTrigger, options: UpdateFloorOptions) async -> UpdateFloorStatus {
        await serial { client in
            client.options = options
            var check = FloorCheck.resume
            if trigger == .coldStart {
                if !client.coldStartSeen { check = .coldStart }
                client.coldStartSeen = true
            }
            return await client.runCheck(check)
        }
    }

    /// The latest status. Past the first run's wait it decides again from this process's read, without a request.
    func status() async -> UpdateFloorStatus {
        guard waitEnded() else { return statusBox.current }
        return await serial { client in
            client.waitEnded() ? await client.runCheck(.waitElapsed) : client.statusBox.current
        }
    }

    /// Hide the notice until the next start. The block cannot be dismissed.
    nonisolated func dismissNotice() -> UpdateFloorStatus { statusBox.dismiss() }

    /// Update Now, logged into the episode it was pressed in.
    func updateNow() async -> UpdateFloorActionResult {
        let storeUrl = statusBox.current.storeUrl
        let outcome = await runStep(.updateNow, lastEpisode) { await self.actions.openStore(storeUrl) }
        return UpdateFloorActionResult(result: outcome.result, code: FloorLog.cleanCode(outcome.code))
    }

    /// Forget the episode and any unsent ping; the install id stays. For testing a floor end to end.
    func reset() async {
        _ = await serial { client in
            client.lastRead = nil
            client.lastEpisode = nil
            client.store.change { record in
                record.episode = nil
                record.pendingRecovered = nil
            }
            client.statusBox.reset()
            return client.statusBox.current
        }
    }

    /// The app is about to relaunch itself to load a new bundle: the start that follows is not counted.
    func markSelfReload() {
        let at = now()
        store.change { record in record.episode?.selfReloadAt = at }
    }

    /// Runs `operation` after every earlier one finished, so checks never interleave across their awaits.
    private func serial(
        _ operation: @escaping @Sendable (isolated FloorClient) async -> UpdateFloorStatus
    ) async -> UpdateFloorStatus {
        let previous = tail
        let task = Task { () -> UpdateFloorStatus in
            _ = await previous?.value
            return await operation(self)
        }
        tail = task
        return await task.value
    }

    private func waitEnded() -> Bool {
        let current = statusBox.current
        guard let waitUntil = current.waitUntil else { return false }
        return current.verdict == .wait && lastRead != nil && now() >= waitUntil
    }

    private func runCheck(_ check: FloorCheck) async -> UpdateFloorStatus {
        let host = host()
        let installed = actions.installed(host)
        let read = await readFloor(check, installed, host)
        if check != .waitElapsed { lastRead = read }
        let at = now()
        let sender = { (installId: String) in self.sender(installId, installed, host) }
        let (decision, ping) = store.change { (record: inout FloorRecord) -> (FloorDecision, PendingRecovered?) in
            let input = FloorDecisionInput(platform: FloorActions.platform, trigger: check.rawValue, now: at,
                                           installed: installed, read: read, stored: record.episode?.toJson())
            let decision = FloorDecision.decide(input)
            record.episode = decision.episode
            if let recovered = decision.recovered {
                let body = FloorReport.recoveredPing(sender(record.installId), recovered)
                record.pendingRecovered = PendingRecovered(firstSeenAt: recovered.firstSeenAt, ping: body)
            }
            return (decision, record.pendingRecovered)
        }
        lastEpisode = decision.episode
        let next = statusBox.set(decision, installed: installed)
        Task { await self.followUp(decision, installed, ping) }
        return next
    }

    private func readFloor(_ check: FloorCheck, _ installed: FloorInstalled, _ host: FloorHost?) async -> FloorRead {
        if check == .waitElapsed, let previous = lastRead { return previous }
        if actions.network().online == false { return .failed(.offline) }
        let outcome = await FloorWire.read(wire(installed, host), platform: FloorActions.platform)
        if let serverTime = outcome.serverTime { clockOffset = serverTime - Self.deviceMillis() }
        return outcome.read
    }

    /// After a decision: the recovered ping, the stuck report, then self-update. None of it holds up the status.
    private func followUp(_ decision: FloorDecision, _ installed: FloorInstalled, _ ping: PendingRecovered?) async {
        if let ping, actions.network().online != false {
            await deliver("recovered:\(ping.firstSeenAt)", FloorWire.recoveredPath, ping.ping, installed) { record in
                if record.pendingRecovered?.firstSeenAt == ping.firstSeenAt { record.pendingRecovered = nil }
            }
        }
        guard let episode = decision.episode else { return }
        if decision.sendReport {
            let report = FloorReport.stuckReport(sender(ensureInstallId(), installed, host()), episode, actions.device(),
                                                 networkType: actions.network().type)
            let sentAt = now()
            await deliver("stuck:\(episode.firstSeenAt)", FloorWire.reportPath, report, installed) { record in
                if record.episode?.firstSeenAt == episode.firstSeenAt { record.episode?.reportSentAt = sentAt }
            }
        }
        if decision.runLayer1 && options.otaUpdate {
            _ = await runStep(.ota, episode) { try await self.actions.otaUpdate() }
        }
    }

    /// One send per message at a time; `done` runs once the server took it or refused it for good.
    private func deliver(_ key: String, _ path: String, _ body: [String: Any], _ installed: FloorInstalled,
                         done: @escaping (inout FloorRecord) -> Void) async {
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        if await FloorWire.send(wire(installed, host()), path: path, body: body) != .retry { store.change(done) }
    }

    /// Run one step and log it into the episode it belongs to, if that episode is still the stored one.
    private func runStep(_ step: FloorStep, _ episode: FloorEpisode?,
                         _ run: () async throws -> StepOutcome) async -> StepOutcome {
        let startedAt = now()
        let outcome: StepOutcome
        do {
            outcome = try await run()
        } catch {
            outcome = StepOutcome(result: .failed, code: FloorLog.errorCode(error), detail: error.localizedDescription)
        }
        guard let episode else { return outcome }
        let entry = FloorLogEntry(at: startedAt, start: Int64(episode.starts), step: step, result: outcome.result,
                                  code: FloorLog.cleanCode(outcome.code), durationMs: max(0, now() - startedAt),
                                  detail: FloorLog.cleanDetail(outcome.detail))
        store.change { record in
            guard var current = record.episode, current.firstSeenAt == episode.firstSeenAt else { return }
            current.log = FloorLog.append(current.log, entry)
            record.episode = current
        }
        return outcome
    }

    private func wire(_ installed: FloorInstalled, _ host: FloorHost?) -> FloorWire.Wire {
        FloorWire.Wire(serverUrl: host?.serverUrl ?? "", apiKey: host?.apiKey ?? "", installId: ensureInstallId(),
                       headers: actions.headers(installed), allowLoopbackHttp: host?.debuggable == true)
    }

    private nonisolated func sender(_ installId: String, _ installed: FloorInstalled, _ host: FloorHost?) -> FloorReport.Sender {
        FloorReport.Sender(platform: FloorActions.platform, installId: installId, installed: installed,
                           sdkName: host?.clientSdk ?? FloorActions.platform,
                           sdkVersion: host?.sdkVersion ?? NativeUpdate.sdkVersion)
    }

    private func ensureInstallId() -> String {
        if let installId { return installId }
        let made = store.change { $0.installId }
        installId = made
        return made
    }

    /// The device clock, corrected by the server's when an answer carried it.
    private func now() -> Int64 { Self.deviceMillis() + clockOffset }

    private static func deviceMillis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
}

/// The latest status, readable and dismissable without waiting for a check in flight.
final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var status = UpdateFloorStatus.empty(.notChecked)
    private var dismissed = false

    var current: UpdateFloorStatus {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    func dismiss() -> UpdateFloorStatus {
        lock.lock()
        defer { lock.unlock() }
        if status.verdict == .notice && !status.noticeDismissed {
            dismissed = true
            status = status.dismissed()
        }
        return status
    }

    func reset() {
        lock.lock()
        dismissed = false
        status = .empty(.notChecked)
        lock.unlock()
    }

    func set(_ decision: FloorDecision, installed: FloorInstalled) -> UpdateFloorStatus {
        lock.lock()
        defer { lock.unlock() }
        status = UpdateFloorStatus(
            verdict: decision.verdict, reason: decision.reason, required: decision.required,
            startsLeft: decision.startsLeft, daysLeft: decision.daysLeft,
            noticeDismissed: dismissed && decision.verdict == .notice, mode: decision.floor?.mode,
            minVersion: decision.floor?.minVersion, minVersionCode: decision.floor?.minVersionCode,
            installedVersion: FloorVersions.floorVersion(installed.versionName), storeUrl: decision.floor?.storeUrl,
            firstSeenAt: decision.episode?.firstSeenAt, waitUntil: decision.waitUntil
        )
        return status
    }
}
