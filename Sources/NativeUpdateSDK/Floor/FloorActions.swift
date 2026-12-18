import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

/// How one step ended, before it is logged. `code` and `detail` are cleaned when the log entry is written.
struct StepOutcome {
    var result: FloorStepResult
    var code: String?
    var detail: String?
}

/// What the floor asks of the device: the running version, the model and the network, the OTA step of layer 1 and
/// Update Now. The plugin's Capacitor adapter (src/core/update-floor-capacitor.ts) over this SDK's own calls.
final class FloorActions: @unchecked Sendable {
    /// The floor platform this SDK reports.
    static let platform = "ios"

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var path: NWPath?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.lock.lock()
            self?.path = path
            self?.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "com.aoneahsan.nativeupdate.floor.network"))
    }

    deinit { monitor.cancel() }

    /// The binary, and the active OTA bundle when there is one; the newer of the two decides.
    func installed(_ host: FloorHost?) -> FloorInstalled {
        let binary = FloorVersions.floorVersion(AppInfo.versionName())
        let bundle = FloorVersions.floorVersion(host?.activeBundleVersion)
        let newest: String?
        if let binary, let bundle {
            newest = Versions.compare(binary, bundle) >= 0 ? binary : bundle
        } else {
            newest = binary ?? bundle
        }
        return FloorInstalled(versionName: newest, versionCode: nil, binaryVersion: binary, bundleVersion: bundle)
    }

    /// The floor's identity headers. The SDK's name and version travel in the report body instead.
    func headers(_ installed: FloorInstalled) -> [String: String] {
        var headers = ["X-Platform": Self.platform]
        if let version = FloorVersions.floorVersion(installed.versionName) { headers["X-Current-Version"] = version }
        if let version = FloorVersions.floorVersion(installed.binaryVersion) { headers["X-App-Version"] = version }
        AppInfo.iosHeaders().forEach { headers[$0.key] = $0.value }
        return headers
    }

    /// The model identifier (`iPhone10,3`) and the OS only, never the device's own name.
    func device() -> FloorReport.Device {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { raw in
            String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8) ?? "unknown"
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return FloorReport.Device(os: "ios", osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                                  model: model)
    }

    /// Online and the transport; `online` is nil until the system reported a path.
    func network() -> (online: Bool?, type: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let path else { return (nil, "unknown") }
        guard path.status == .satisfied else { return (false, "none") }
        if path.usesInterfaceType(.wifi) { return (true, "wifi") }
        if path.usesInterfaceType(.cellular) { return (true, "cellular") }
        if path.usesInterfaceType(.wiredEthernet) { return (true, "ethernet") }
        return (true, "other")
    }

    /// The signed OTA path the SDK already verifies: check, then download, check the checksum and signature, and stage
    /// the bundle for the next cold start. Files never change under a running screen, so nothing is applied now.
    func otaUpdate() async throws -> StepOutcome {
        switch try await NativeUpdate.checkForUpdate() {
        case .held:
            return StepOutcome(result: .held, code: "BILLING_HOLD")
        case .available(let info):
            try await NativeUpdate.download(info, activation: .nextStart)
            return StepOutcome(result: .staged)
        case .upToDate, .nativeUpdateRequired:
            return StepOutcome(result: .none, code: "UPDATE_NOT_AVAILABLE")
        }
    }

    /// Update Now: the link the floor holds, else this app's own App Store page (found by its bundle id).
    func openStore(_ storeUrl: String?) async -> StepOutcome {
        var target = storeUrl.flatMap(URL.init(string:))
        if target == nil { target = await Self.appStorePage() }
        guard let target else { return StepOutcome(result: .failed, code: "NO_STORE_LINK") }
        #if canImport(UIKit)
        let done = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.main.async { UIApplication.shared.open(target) { continuation.resume(returning: $0) } }
        }
        let appStore = ["apps.apple.com", "itunes.apple.com"].contains(target.host?.lowercased() ?? "")
        return done ? StepOutcome(result: .opened, code: appStore ? nil : "EXTERNAL_URL")
            : StepOutcome(result: .failed, code: "NOTHING_TO_OPEN")
        #else
        return StepOutcome(result: .unsupported, code: "NO_UI")
        #endif
    }

    /// This app's App Store page, from the iTunes lookup for its bundle id in the device's storefront.
    private static func appStorePage() async -> URL? {
        guard let bundleId = AppInfo.bundleId() else { return nil }
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleId),
            URLQueryItem(name: "country", value: (Locale.current.region?.identifier ?? "US").lowercased())
        ]
        guard let url = components?.url,
              let (data, _) = try? await URLSession.shared.data(
                  for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
              ),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let first = (json["results"] as? [[String: Any]])?.first,
              let page = first["trackViewUrl"] as? String else {
            return nil
        }
        return URL(string: page)
    }
}
