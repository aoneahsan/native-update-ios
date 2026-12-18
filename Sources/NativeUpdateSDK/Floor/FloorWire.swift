import Foundation

/// The floor's three requests (docs/protocol/CLIENT-PROTOCOL.md §6), the same as the plugin's
/// (src/update-floor/protocol.ts): the read, the stuck report and the recovered ping. HTTPS only, except a loopback
/// test server in a debuggable build.
enum FloorWire {
    /// Device-plane paths below the backend base that ends in `/api`.
    static let readPath = "/v1/update-floor"
    static let reportPath = "/v1/update-floor/reports"
    static let recoveredPath = "/v1/update-floor/recovered"

    /// The only headers the floor sends besides `Accept` and `Content-Type` (`FLOOR_REQUEST_HEADERS` in the plugin).
    static let requestHeaders = [
        "X-API-Key", "X-Device-ID", "X-Platform", "X-Current-Version", "X-App-Version", "X-Android-Package",
        "X-Android-Cert-Sha256", "X-Android-Cert-Sha1", "X-Ios-Bundle-Id", "X-Ios-Team-Id"
    ]

    private static let timeout: TimeInterval = 10
    /// A floor answer is a few hundred bytes; anything past this is not one.
    private static let maxAnswerBytes = 64 * 1024

    /// What every floor request needs. `installId` is the floor's own random id, sent as `X-Device-ID`.
    struct Wire {
        var serverUrl: String
        var apiKey: String
        var installId: String
        var headers: [String: String]
        var allowLoopbackHttp: Bool
    }

    /// A read and the server's clock when it answered (epoch ms), from `serverTime` or the `Date` header.
    struct ReadOutcome {
        var read: FloorRead
        var serverTime: Int64?
    }

    /// `delivered`: the server took it. `refused`: it never will, stop sending. `retry`: try at the next check.
    enum SendResult { case delivered, refused, retry }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    /// The backend base without trailing slashes, or nil unless it is HTTPS with no query or fragment.
    static func base(_ serverUrl: String, allowLoopbackHttp: Bool) -> String? {
        let trimmed = FloorValues.jsTrim(serverUrl)
        guard let components = URLComponents(string: trimmed) else { return nil }
        let https = components.scheme?.lowercased() == "https" && !(components.host ?? "").isEmpty
        let loopback = allowLoopbackHttp && NativeUpdateConfig.isLoopbackHttp(trimmed)
        guard https || loopback, components.query == nil, components.fragment == nil else { return nil }
        var base = trimmed
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    /// The headers sent: only ``requestHeaders`` by their canonical names, then the key and the install id.
    static func headers(_ wire: Wire, json: Bool) -> [String: String] {
        var sent = ["Accept": "application/json"]
        if json { sent["Content-Type"] = "application/json" }
        for (name, value) in wire.headers where !value.isEmpty {
            if let canonical = requestHeaders.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                sent[canonical] = value
            }
        }
        sent["X-API-Key"] = wire.apiKey
        sent["X-Device-ID"] = wire.installId
        return sent
    }

    /// Read the server's answer. `204` or `{"floor": null}` is no floor; the object under `data` is read too. Any other
    /// answer is a failed read, so the stored state stands in and nothing is cleared by a broken server.
    static func parseAnswer(status: Int, body: Data?, dateHeader: String?) -> ReadOutcome {
        if status == 204 { return ReadOutcome(read: .ok(nil), serverTime: time(dateHeader)) }
        guard (200...299).contains(status) else { return ReadOutcome(read: .failed(.http, status: status), serverTime: nil) }
        guard let body, let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
            return ReadOutcome(read: .failed(.invalid), serverTime: nil)
        }
        let payload = ((parsed as? [String: Any])?["data"] as? [String: Any]) ?? parsed
        guard let object = payload as? [String: Any], object.keys.contains("floor") else {
            return ReadOutcome(read: .failed(.invalid), serverTime: nil)
        }
        let serverTime = time(FloorValues.value(object, "serverTime")) ?? time(dateHeader)
        return ReadOutcome(read: .ok(FloorValues.value(object, "floor")), serverTime: serverTime)
    }

    /// `GET {serverUrl}/v1/update-floor?platform=…`.
    static func read(_ wire: Wire, platform: String) async -> ReadOutcome {
        guard let base = base(wire.serverUrl, allowLoopbackHttp: wire.allowLoopbackHttp),
              !FloorValues.jsTrim(wire.apiKey).isEmpty else {
            return ReadOutcome(read: .failed(.notConfigured), serverTime: nil)
        }
        var components = URLComponents(string: base + readPath)
        components?.queryItems = [URLQueryItem(name: "platform", value: platform)]
        guard let url = components?.url, let request = request(url, headers(wire, json: false), wire) else {
            return ReadOutcome(read: .failed(.notConfigured), serverTime: nil)
        }
        do {
            let (data, response) = try await session.data(for: request, delegate: RedirectGuard(wire.allowLoopbackHttp))
            guard let http = response as? HTTPURLResponse else {
                return ReadOutcome(read: .failed(.network), serverTime: nil)
            }
            let body = data.count <= maxAnswerBytes ? data : nil
            return parseAnswer(status: http.statusCode, body: body, dateHeader: http.value(forHTTPHeaderField: "Date"))
        } catch {
            return ReadOutcome(read: .failed(.network), serverTime: nil)
        }
    }

    /// `POST` a stuck report to ``reportPath`` or a recovered ping to ``recoveredPath``.
    static func send(_ wire: Wire, path: String, body: [String: Any]) async -> SendResult {
        guard let base = base(wire.serverUrl, allowLoopbackHttp: wire.allowLoopbackHttp),
              !FloorValues.jsTrim(wire.apiKey).isEmpty, let url = URL(string: base + path),
              var request = request(url, headers(wire, json: true), wire),
              let data = try? JSONSerialization.data(withJSONObject: body) else {
            return .retry
        }
        request.httpMethod = "POST"
        request.httpBody = data
        do {
            let (_, response) = try await session.data(for: request, delegate: RedirectGuard(wire.allowLoopbackHttp))
            return sendResult((response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            return .retry
        }
    }

    /// Retry after `408`, a `5xx` or no answer; stop after any other answer, so one report and one ping per episode.
    static func sendResult(_ status: Int) -> SendResult {
        if (200...299).contains(status) { return .delivered }
        if status < 100 || status == 408 || status >= 500 { return .retry }
        return .refused
    }

    private static func request(_ url: URL, _ headers: [String: String], _ wire: Wire) -> URLRequest? {
        guard UpdateClient.allowed(url, allowLoopbackHttp: wire.allowLoopbackHttp) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return request
    }

    /// A time the server sent: an ISO 8601 or HTTP date string, or epoch ms.
    static func time(_ value: Any?) -> Int64? {
        let millis: Int64?
        if let text = FloorValues.string(value) {
            millis = parseTime(FloorValues.jsTrim(text))
        } else {
            millis = FloorValues.int64(value)
        }
        return millis.flatMap { $0 > 0 ? $0 : nil }
    }

    /// `serverTime` is ISO 8601 (`2026-12-11T10:00:00.000Z`, or with an offset); the `Date` header is RFC 1123.
    private static func parseTime(_ text: String) -> Int64? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        let http = DateFormatter()
        http.locale = Locale(identifier: "en_US_POSIX")
        http.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = fractional.date(from: text) ?? whole.date(from: text) ?? http.date(from: text) else { return nil }
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
