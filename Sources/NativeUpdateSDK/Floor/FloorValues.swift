import Foundation

/// Readers for raw JSON values with the TypeScript floor's rules (src/update-floor), so whatever the plugin refuses is
/// refused here too. Values arrive as `JSONSerialization` makes them: `[String: Any]`, `[Any]`, `String`, `NSNumber`
/// or `NSNull`. Numbers are read as doubles, the way JavaScript sees them; a JSON boolean is never a number.
enum FloorValues {
    /// Not a plausible epoch-ms time past this (JavaScript's own Date limit).
    private static let maxTimestamp = 8.64e15

    /// JavaScript's `\s`: Unicode White_Space plus U+FEFF.
    static func isJsSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0xFEFF || scalar.properties.isWhitespace
    }

    /// JavaScript's `String.prototype.trim`.
    static func jsTrim(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end && isJsSpace(scalars[start]) { start += 1 }
        while end > start && isJsSpace(scalars[end - 1]) { end -= 1 }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    /// The value under `key`; a JSON null and a missing key both read as nil.
    static func value(_ source: [String: Any], _ key: String) -> Any? {
        guard let found = source[key], !(found is NSNull) else { return nil }
        return found
    }

    /// `camelCase`, then the `snake_case` the management plane uses. A null sent under the camelCase name wins.
    static func field(_ source: [String: Any], _ camel: String, _ snake: String) -> Any? {
        source.keys.contains(camel) ? value(source, camel) : value(source, snake)
    }

    /// A finite number, or nil for anything else (a digit string or a boolean included).
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A JSON string, never a number or a boolean bridged to one.
    static func string(_ value: Any?) -> String? {
        value is NSNumber ? nil : value as? String
    }

    /// A number truncated to a whole value, like Kotlin's `optLong`; nil past ±2^53 or for a non-number.
    static func int64(_ value: Any?) -> Int64? {
        guard let number = number(value), abs(number) <= 9_007_199_254_740_992 else { return nil }
        return Int64(number.rounded(.towardZero))
    }

    /// JavaScript's `Number.isInteger`.
    static func isInteger(_ value: Double) -> Bool { value.isFinite && value == value.rounded(.down) }

    /// A whole number from `min` to `max`, else `fallback`.
    static func wholeNumber(_ value: Any?, min: Int, max: Int, fallback: Int) -> Int {
        guard let number = number(value), isInteger(number), number >= Double(min), number <= Double(max) else {
            return fallback
        }
        return Int(number)
    }

    /// A plausible epoch-ms timestamp, or nil.
    static func timestamp(_ value: Any?) -> Int64? {
        guard let number = number(value), number > 0, number < maxTimestamp else { return nil }
        return Int64(number)
    }

    /// `value`, or JSON null.
    static func json(_ value: Any?) -> Any { value ?? NSNull() }
}
