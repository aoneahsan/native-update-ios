import Foundation

/// The headers that identify one device and app on every check (docs/protocol/CLIENT-PROTOCOL.md §1).
struct ClientIdentity {
    let apiKey: String
    let deviceId: String
    let currentVersion: String
    let appVersion: String?
    /// The bundle id the server matches against the app's iOS restriction.
    let iosHeaders: [String: String]
    let clientSdk: String
    let sdkVersion: String
    /// Comma-separated payload types this client can apply (X-Accept-Payload).
    let acceptPayload: String
}

/// HTTP for the update check and the bundle download, on URLSession with no cache and no cookies. HTTPS only, except a
/// loopback test server in a debuggable build; a redirect is followed only when it stays allowed.
final class UpdateClient: @unchecked Sendable {
    private static let checkTimeout: TimeInterval = 20
    private static let downloadTimeout: TimeInterval = 60

    private let allowLoopbackHttp: Bool
    private let session: URLSession

    init(allowLoopbackHttp: Bool) {
        self.allowLoopbackHttp = allowLoopbackHttp
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForResource = 15 * 60
        session = URLSession(configuration: configuration)
    }

    func check(serverUrl: String, channel: String, identity: ClientIdentity) async throws -> UpdateCheckResult {
        var components = URLComponents(string: "\(serverUrl)/v1/updates/check")
        components?.queryItems = [URLQueryItem(name: "channel", value: channel)]
        guard let url = components?.url else {
            throw NativeUpdateError(ErrorCodes.networkError, "Update check URL is malformed")
        }
        var request = try makeRequest(url, timeout: Self.checkTimeout)
        for (name, value) in Self.checkHeaders(identity) { request.setValue(value, forHTTPHeaderField: name) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: RedirectGuard(allowLoopbackHttp))
        } catch {
            throw NativeUpdateError(ErrorCodes.networkError, "Update check failed: \(Self.describe(error))")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw NativeUpdateError(ErrorCodes.networkError, "Update check answered HTTP \(status)")
        }
        return try Self.parseCheck(data)
    }

    /// Streams `url` into `destination`, stopping past `maxBytes`. A failed download leaves no file behind.
    func download(_ url: String, to destination: URL, maxBytes: Int64) async throws {
        guard let target = URL(string: url) else {
            throw NativeUpdateError(ErrorCodes.downloadError, "Download URL is malformed")
        }
        let request = try makeRequest(target, timeout: Self.downloadTimeout)
        do {
            try await CappedDownload(session: session, destination: destination, maxBytes: maxBytes,
                                     allowLoopbackHttp: allowLoopbackHttp).run(request)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let known = error as? NativeUpdateError { throw known }
            throw NativeUpdateError(ErrorCodes.downloadError, "Download stopped: \(Self.describe(error))")
        }
    }

    private func makeRequest(_ url: URL, timeout: TimeInterval) throws -> URLRequest {
        guard Self.allowed(url, allowLoopbackHttp: allowLoopbackHttp) else {
            throw NativeUpdateError(ErrorCodes.insecureUrl, "Only https URLs are allowed")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        return request
    }

    static func allowed(_ url: URL, allowLoopbackHttp: Bool) -> Bool {
        let text = url.absoluteString
        if url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty { return true }
        return allowLoopbackHttp && NativeUpdateConfig.isLoopbackHttp(text)
    }

    /// The update check's request headers (docs/protocol/CLIENT-PROTOCOL.md §1). Pure, so it is unit-tested.
    static func checkHeaders(_ identity: ClientIdentity) -> [String: String] {
        var headers: [String: String] = [
            "Accept": "application/json",
            "X-API-Key": identity.apiKey,
            "X-Device-ID": identity.deviceId,
            "X-Current-Version": identity.currentVersion,
            "X-Platform": "ios",
            "X-Client-Sdk": identity.clientSdk,
            "X-Sdk-Version": identity.sdkVersion,
            "Accept-Language": Locale.preferredLanguages.first ?? "en",
            "X-Accept-Payload": identity.acceptPayload
        ]
        if let appVersion = identity.appVersion { headers["X-App-Version"] = appVersion }
        identity.iosHeaders.forEach { headers[$0.key] = $0.value }
        return headers
    }

    /// Maps the server's JSON to a result. Pure, so it is unit-tested against the documented shapes.
    static func parseCheck(_ body: Data) throws -> UpdateCheckResult {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw NativeUpdateError(ErrorCodes.networkError, "Update check returned malformed JSON")
        }
        func text(_ name: String) -> String? {
            guard let value = FloorValues.string(json[name]), !value.isEmpty else { return nil }
            return value
        }
        func flag(_ name: String) -> Bool { (json[name] as? NSNumber)?.boolValue ?? false }
        if !flag("available") {
            if flag("held") { return .held(version: text("version"), message: text("message")) }
            if let minimum = text("minNativeVersion") { return .nativeUpdateRequired(minNativeVersion: minimum) }
            return .upToDate(message: text("message"), code: text("code"))
        }
        func required(_ name: String) throws -> String {
            guard let value = text(name) else {
                throw NativeUpdateError(ErrorCodes.networkError, "Update check response has no \(name)")
            }
            return value
        }
        return .available(UpdateInfo(
            version: try required("version"),
            bundleId: try required("bundleId"),
            downloadUrl: try required("downloadUrl"),
            checksum: try required("checksum"),
            signature: text("signature"),
            signatureAlgorithm: text("signatureAlgorithm"),
            payloadType: text("payloadType") ?? "web_bundle",
            size: FloorValues.int64(json["size"]) ?? 0,
            mandatory: flag("mandatory"),
            releaseNotes: text("releaseNotes"),
            minNativeVersion: text("minNativeVersion"),
            delta: parseDelta(json["delta"])
        ))
    }

    /// A usable NUDELTA/1 offer, or nil: a missing or malformed one just means the full download.
    private static func parseDelta(_ raw: Any?) -> DeltaInfo? {
        guard let delta = raw as? [String: Any], FloorValues.string(delta["format"]) == "NUDELTA/1" else { return nil }
        func field(_ name: String) -> String? {
            guard let value = FloorValues.string(delta[name]), !value.isEmpty else { return nil }
            return value
        }
        guard let fromVersion = field("fromVersion"), let patchUrl = field("patchUrl"),
              let patchChecksum = field("patchChecksum"), let targetChecksum = field("targetChecksum") else {
            return nil
        }
        return DeltaInfo(fromVersion: fromVersion, patchUrl: patchUrl, patchSize: FloorValues.int64(delta["patchSize"]) ?? 0,
                         patchChecksum: patchChecksum, targetChecksum: targetChecksum)
    }

    /// The failure's kind, never its URL or a path.
    private static func describe(_ error: Error) -> String {
        if let url = error as? URLError { return "URLError \(url.code.rawValue)" }
        return String(describing: type(of: error))
    }
}

/// Refuses a redirect that would leave https (or the allowed loopback test server).
final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowLoopbackHttp: Bool

    init(_ allowLoopbackHttp: Bool) { self.allowLoopbackHttp = allowLoopbackHttp }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let next = request.url.flatMap { UpdateClient.allowed($0, allowLoopbackHttp: allowLoopbackHttp) ? request : nil }
        completionHandler(next)
    }
}
