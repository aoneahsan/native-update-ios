import Foundation

/// What the SDK reads about the running app.
enum AppInfo {
    /// `CFBundleShortVersionString`, the version people see.
    static func versionName(_ bundle: Bundle = .main) -> String? {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// `CFBundleVersion`, the build number.
    static func buildNumber(_ bundle: Bundle = .main) -> String? {
        bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    static func bundleId(_ bundle: Bundle = .main) -> String? { bundle.bundleIdentifier }

    /// Changes with every new binary from the App Store or Xcode, so bundles from an older binary are retired.
    static func binaryIdentity(_ bundle: Bundle = .main) -> String {
        "\(buildNumber(bundle) ?? "0"):\(versionName(bundle) ?? "0")"
    }

    /// True on the Simulator and in a development-signed build (its profile allows a debugger to attach). App Store,
    /// TestFlight and ad hoc builds are never debuggable.
    static func isDebuggable(_ bundle: Bundle = .main) -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let key = text.range(of: "<key>get-task-allow</key>") else {
            return false
        }
        let rest = text[key.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.hasPrefix("<true/>")
        #endif
    }

    /// The identity headers the server uses for the app's client restrictions.
    static func iosHeaders(_ bundle: Bundle = .main) -> [String: String] {
        guard let id = bundleId(bundle), !id.isEmpty else { return [:] }
        return ["X-Ios-Bundle-Id": id]
    }
}
