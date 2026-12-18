import Foundation
import NativeUpdateSDK
import os

/// Everything the screen shows, and the calls behind its buttons.
///
/// The server address, the app's `nu_app_` key and its public key come from the launch environment
/// (`NU_SERVER_URL`, `NU_API_KEY`, `NU_PUBLIC_KEY`, optional `NU_CHANNEL`): set them in the scheme's Run → Arguments,
/// or as `SIMCTL_CHILD_NU_*` for `xcrun simctl launch`. A real app keeps them in its own configuration.
/// `NU_AUTO_DOWNLOAD` (`next-start` or `now`) downloads an available update without a tap, for scripted runs.
@MainActor
final class UpdateModel: ObservableObject {
    @Published private(set) var configured = false
    @Published private(set) var version = "built-in"
    @Published private(set) var message = ""
    @Published private(set) var state = "Not checked yet"
    @Published private(set) var pending: UpdateInfo?
    @Published private(set) var floor: UpdateFloorStatus?

    private let log = Logger(subsystem: "com.aoneahsan.nativeupdate.example.native", category: "example")
    private var started = false

    /// Cold start: initialise once, confirm the bundle, read the floor, then look for an update.
    func start() async {
        guard !started else { return }
        started = true
        let env = ProcessInfo.processInfo.environment
        do {
            let config = try NativeUpdateConfig.Builder(
                serverUrl: env["NU_SERVER_URL"] ?? "https://nativeupdatebe.aoneahsan.com/api",
                apiKey: env["NU_API_KEY"] ?? "",
                publicKey: env["NU_PUBLIC_KEY"] ?? ""
            ).channel(env["NU_CHANNEL"] ?? "production").build()
            try NativeUpdate.initialize(config)
            configured = true
        } catch {
            state = "Not configured: \(error.localizedDescription)"
            log.error("[example] not configured: \(error.localizedDescription, privacy: .public)")
            return
        }
        // This screen rendered from the active bundle, so it is healthy.
        NativeUpdate.notifyAppReady()
        refreshBundle()
        floor = await UpdateFloor.check(.coldStart)
        log.notice("[example] floor \(self.floor?.verdict.rawValue ?? "-", privacy: .public)")
        await check()
        switch env["NU_AUTO_DOWNLOAD"] {
        case "now": await download(now: true)
        case "next-start": await download(now: false)
        default: break
        }
    }

    /// Back from the background: read the floor again (the notice or block can change).
    func resumed() async {
        guard configured, started else { return }
        floor = await UpdateFloor.check(.resume)
    }

    func check() async {
        guard configured else { return }
        state = "Checking…"
        do {
            switch try await NativeUpdate.checkForUpdate() {
            case .available(let info):
                pending = info
                state = "Version \(info.version) is ready to download"
            case .upToDate:
                pending = nil
                state = "Up to date"
            case .nativeUpdateRequired(let minimum):
                state = "This bundle needs app version \(minimum) or later"
            case .held(_, let note):
                state = note ?? "Updates are paused for this app"
            }
        } catch {
            state = "Check failed: \(error.localizedDescription)"
        }
        log.notice("[example] check: \(self.state, privacy: .public)")
    }

    /// Downloads, verifies and stages the bundle. `now` switches files at once; otherwise the next cold start does.
    func download(now: Bool) async {
        guard let info = pending else { return }
        state = "Downloading \(info.version)…"
        do {
            _ = try await NativeUpdate.download(info, activation: now ? .now : .nextStart)
            pending = nil
            state = now ? "Running \(info.version)" : "\(info.version) runs from the next start"
            refreshBundle()
        } catch {
            state = "Download failed: \(error.localizedDescription)"
        }
        log.notice("[example] download: \(self.state, privacy: .public)")
    }

    func dismissNotice() { floor = UpdateFloor.dismissNotice() }

    func updateNow() async { _ = await UpdateFloor.updateNow() }

    /// The version and `message.txt` from the active bundle, or the copy built into the app.
    private func refreshBundle() {
        version = (try? NativeUpdate.currentVersion()) ?? "built-in"
        let url = NativeUpdate.file("message.txt") ?? Bundle.main.url(forResource: "message", withExtension: "txt")
        message = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "No message.txt in this bundle"
        log.notice("[example] bundle \(self.version, privacy: .public): \(self.message, privacy: .public)")
    }
}
