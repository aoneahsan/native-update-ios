import Foundation

/// A recovered ping still waiting for the network, under the episode it closes.
struct PendingRecovered {
    var firstSeenAt: Int64
    var ping: [String: Any]

    func toJson() -> [String: Any] { ["firstSeenAt": firstSeenAt, "ping": ping] }
}

/// Everything the floor keeps on the device: `{v: 1, installId, episode, pendingRecovered}`, the plugin's record
/// (src/update-floor/storage.ts). `installId` is random, made once per install and never tied to an account.
struct FloorRecord {
    var installId: String
    var episode: FloorEpisode?
    var pendingRecovered: PendingRecovered?

    func toJson() -> [String: Any] {
        [
            "v": 1, "installId": installId, "episode": episode?.toJson() ?? NSNull(),
            "pendingRecovered": pendingRecovered?.toJson() ?? NSNull()
        ]
    }

    /// A record with a new install id and nothing stored.
    static func fresh() -> FloorRecord {
        FloorRecord(installId: UUID().uuidString.lowercased(), episode: nil, pendingRecovered: nil)
    }

    /// Read stored text. Anything unreadable is a fresh record; a corrupt episode is dropped, never trusted.
    static func parse(_ text: String?) -> FloorRecord {
        guard let text, let data = text.data(using: .utf8),
              let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return fresh()
        }
        let installId = FloorValues.string(FloorValues.value(value, "installId"))
            .flatMap { Pattern.matches("^[A-Za-z0-9-]{8,64}$", $0) ? $0 : nil }
        return FloorRecord(
            installId: installId ?? UUID().uuidString.lowercased(),
            episode: FloorDecision.normalizeEpisode(FloorValues.value(value, "episode")),
            pendingRecovered: pending(FloorValues.value(value, "pendingRecovered"))
        )
    }

    private static func pending(_ raw: Any?) -> PendingRecovered? {
        guard let value = raw as? [String: Any],
              let firstSeenAt = FloorValues.timestamp(FloorValues.value(value, "firstSeenAt")),
              let ping = FloorValues.value(value, "ping") as? [String: Any] else {
            return nil
        }
        let usable = ["platform", "installId", "installedVersion"].allSatisfy {
            FloorValues.string(FloorValues.value(ping, $0)) != nil
        }
        return usable ? PendingRecovered(firstSeenAt: firstSeenAt, ping: ping) : nil
    }
}

/// The floor's record in the SDK's own UserDefaults suite, under its own key. One change at a time.
final class FloorStore: @unchecked Sendable {
    private static let key = "update_floor"
    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: BundleStore.suiteName) ?? .standard
    }

    /// Load the record, let `block` edit it, save it, and return what `block` returned.
    func change<T>(_ block: (inout FloorRecord) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        var record = FloorRecord.parse(defaults.string(forKey: Self.key))
        let result = block(&record)
        if let data = try? JSONSerialization.data(withJSONObject: record.toJson()),
           let text = String(data: data, encoding: .utf8) {
            defaults.set(text, forKey: Self.key)
        }
        return result
    }
}
