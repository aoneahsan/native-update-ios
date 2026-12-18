import Foundation

/// The episode's ring buffer of self-update attempts and the cleaning a message gets before it is stored, the same as
/// the plugin's (src/update-floor/log.ts). Nothing that identifies a person or a file leaves the device in a report.
enum FloorLog {
    /// The ring buffer keeps the newest entries only.
    static let limit = 50
    private static let maxDetail = 160
    private static let maxCode = 64
    /// Whole numbers below this print without an exponent in both languages.
    private static let wholeNumberLimit = 1e15

    /// Shorten a message and strip what must never leave the device: query strings and user info on URLs, file paths,
    /// and long tokens or keys.
    static func cleanDetail(_ message: Any?) -> String? {
        guard let text = FloorValues.string(message) else { return nil }
        let joined = words(text).map(cleanToken).joined(separator: " ")
        let cleaned = replace(#"[A-Za-z0-9_+/=-]{32,}"#, in: joined, with: "<redacted>")
        return cleaned.isEmpty ? nil : String(decoding: Array(cleaned.utf16.prefix(maxDetail)), as: UTF16.self)
    }

    /// A result code: upper-case letters, digits and underscores, at most 64 characters.
    static func cleanCode(_ code: Any?) -> String? {
        let text: String
        if let string = FloorValues.string(code) {
            text = string
        } else if let number = FloorValues.number(code) {
            text = FloorValues.isInteger(number) && abs(number) < wholeNumberLimit ? String(Int64(number)) : String(number)
        } else {
            return nil
        }
        var cleaned = ""
        for scalar in text.uppercased().unicodeScalars {
            let allowed = ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_"
            cleaned.unicodeScalars.append(allowed ? scalar : "_")
        }
        let short = String(cleaned.prefix(maxCode))
        return short.isEmpty ? nil : short
    }

    /// The code a Native Update failure carries, else `ERROR`.
    static func errorCode(_ failure: Error) -> String {
        (failure as? NativeUpdateError).flatMap { cleanCode($0.code) } ?? "ERROR"
    }

    /// Read a stored log: malformed entries are dropped and the newest ``limit`` kept.
    static func normalize(_ raw: Any?) -> [FloorLogEntry] {
        guard let array = raw as? [Any] else { return [] }
        return Array(array.compactMap(entry).suffix(limit))
    }

    /// Append to the ring buffer, dropping the oldest entries past the limit.
    static func append(_ log: [FloorLogEntry], _ next: FloorLogEntry) -> [FloorLogEntry] {
        Array((log + [next]).suffix(limit))
    }

    private static func cleanToken(_ token: String) -> String {
        // A signed download URL carries its token in the query; user info can carry a password.
        if token.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil {
            let cut = token.firstIndex { $0 == "?" || $0 == "#" }.map { String(token[..<$0]) } ?? token
            return replaceFirst(#"//[^/]*@"#, in: cut, with: "//")
        }
        // A file path can name the person's account or folders.
        return token.contains("/") || token.contains("\\") ? "<path>" : token
    }

    /// The message split on JavaScript's whitespace, without empty words.
    private static func words(_ text: String) -> [String] {
        var result: [String] = []
        var word = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if !FloorValues.isJsSpace(scalar) {
                word.append(scalar)
            } else if !word.isEmpty {
                result.append(String(word))
                word = String.UnicodeScalarView()
            }
        }
        if !word.isEmpty { result.append(String(word)) }
        return result
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let expression = Pattern.compiled(pattern) else { return text }
        return expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                   withTemplate: template)
    }

    private static func replaceFirst(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let expression = Pattern.compiled(pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else {
            return text
        }
        return text.replacingCharacters(in: range, with: replacement)
    }

    private static func entry(_ raw: Any) -> FloorLogEntry? {
        guard let value = raw as? [String: Any],
              let at = FloorValues.timestamp(FloorValues.value(value, "at")),
              let step = FloorValues.string(FloorValues.value(value, "step")).flatMap(FloorStep.init(rawValue:)),
              let result = FloorValues.string(FloorValues.value(value, "result")).flatMap(FloorStepResult.init(rawValue:))
        else {
            return nil
        }
        let start = FloorValues.number(FloorValues.value(value, "start"))
        let duration = FloorValues.number(FloorValues.value(value, "durationMs")) ?? 0
        return FloorLogEntry(
            at: at,
            start: start.flatMap { FloorValues.isInteger($0) && $0 >= 0 && $0 <= 9e15 ? Int64($0) : nil } ?? 0,
            step: step,
            result: result,
            code: cleanCode(FloorValues.value(value, "code")),
            durationMs: Int64(min(max(0, duration), 9e15).rounded()),
            detail: cleanDetail(FloorValues.value(value, "detail"))
        )
    }
}
