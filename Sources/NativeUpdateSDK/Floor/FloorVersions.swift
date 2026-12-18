import Foundation

/// The versions the update floor accepts, the same as the plugin's (src/update-floor/decide.ts). They are ordered by
/// ``Versions``, the order the update check uses too.
enum FloorVersions {
    private static let maxVersionCode = 2_100_000_000.0

    /// A version name the floor can compare (`1.16.0`, `1.16.1-nu2`), or nil. Anything else is refused rather than
    /// compared: the order reads a non-numeric part as 0, so `debug` would sort below every floor.
    static func floorVersion(_ value: Any?) -> String? {
        guard let text = FloorValues.string(value) else { return nil }
        let trimmed = FloorValues.jsTrim(text)
        return Versions.isVersion(trimmed) ? trimmed : nil
    }

    /// A whole version code from 1 to 2,100,000,000 (a number or a digit string), or nil.
    static func floorVersionCode(_ value: Any?) -> Int64? {
        let parsed: Double?
        if let text = FloorValues.string(value) {
            let trimmed = FloorValues.jsTrim(text)
            parsed = Pattern.matches("^[0-9]{1,10}$", trimmed) ? Double(trimmed) : nil
        } else {
            parsed = FloorValues.number(value)
        }
        guard let number = parsed, FloorValues.isInteger(number), number >= 1, number <= maxVersionCode else { return nil }
        return Int64(number)
    }
}
