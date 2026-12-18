import Foundation

/// The one version order the SDK uses, for the update check and the update floor alike: the plugin's
/// (src/core/version-order.ts), the Kotlin core's and the server's `version_compare`.
///
/// Semver precedence, with one refinement: a pre-release identifier that ends in digits compares its letters first
/// and then its digits as a number, so `nu10` sorts above `nu9`. An OTA tag `1.16.1-nu2` sorts above `1.16.1-nu1` and
/// below `1.16.1`, so a store release of a version supersedes its OTA builds. Build metadata (`+…`) is ignored.
enum Versions {
    private static let maxLength = 64
    private static let pattern =
        #"v?[0-9]+(?:\.[0-9]+){0,3}(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"#

    /// True for a version this order reads once trimmed: up to four numbers, an optional `v`, a pre-release and build
    /// metadata (`1.16.0`, `v1.2.3.4`, `1.16.1-nu2`, `1.0.0+7`).
    static func isVersion(_ text: String) -> Bool {
        let trimmed = FloorValues.jsTrim(text)
        return trimmed.utf16.count <= maxLength && Pattern.matches(pattern, trimmed)
    }

    /// -1 when `left` is older, 0 when equal, 1 when `left` is newer. It never fails: a part it cannot read counts as
    /// 0, so a caller that must refuse garbage checks ``isVersion(_:)`` first.
    static func compare(_ left: String, _ right: String) -> Int {
        let a = parse(left)
        let b = parse(right)
        for index in 0..<max(a.core.count, b.core.count, 3) {
            let difference = (index < a.core.count ? a.core[index] : 0) - (index < b.core.count ? b.core[index] : 0)
            if difference != 0 { return sign(difference) }
        }
        // A version without a pre-release ranks above the same version with one.
        if a.pre.isEmpty && b.pre.isEmpty { return 0 }
        if a.pre.isEmpty { return 1 }
        if b.pre.isEmpty { return -1 }
        for index in 0..<max(a.pre.count, b.pre.count) {
            if index >= a.pre.count { return -1 }
            if index >= b.pre.count { return 1 }
            let result = compareIdentifier(a.pre[index], b.pre[index])
            if result != 0 { return result }
        }
        return 0
    }

    /// True only when both are versions and `candidate` is strictly newer; an unreadable side never takes an update.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        isVersion(candidate) && isVersion(current) && compare(candidate, current) > 0
    }

    private static func parse(_ version: String) -> (core: [Double], pre: [String]) {
        var text = FloorValues.jsTrim(version)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        let coreText: String
        let preText: String
        if let dash = text.firstIndex(of: "-") {
            coreText = String(text[..<dash])
            preText = String(text[text.index(after: dash)...])
        } else {
            coreText = text
            preText = ""
        }
        let core = coreText.split(separator: ".", omittingEmptySubsequences: false).map { parseInteger(String($0)) ?? 0 }
        let pre = preText.isEmpty ? [] : preText.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        return (core, pre)
    }

    /// JavaScript's `parseInt(text, 10)`: leading space, a sign, then digits up to the first other character.
    private static func parseInteger(_ text: String) -> Double? {
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count && FloorValues.isJsSpace(scalars[index]) { index += 1 }
        let negative = index < scalars.count && scalars[index] == "-"
        if index < scalars.count && (scalars[index] == "-" || scalars[index] == "+") { index += 1 }
        let start = index
        while index < scalars.count && isAsciiDigit(scalars[index]) { index += 1 }
        if index == start { return nil }
        guard let value = Double(String(String.UnicodeScalarView(scalars[start..<index]))), value.isFinite else {
            return nil
        }
        return negative ? -value : value
    }

    private static func compareIdentifier(_ left: String, _ right: String) -> Int {
        let leftNumeric = isDigits(left)
        let rightNumeric = isDigits(right)
        if leftNumeric && rightNumeric { return sign((Double(left) ?? 0) - (Double(right) ?? 0)) }
        // Semver: numeric identifiers always rank below alphanumeric ones.
        if leftNumeric { return -1 }
        if rightNumeric { return 1 }
        if let leftTail = lettersThenDigits(left), let rightTail = lettersThenDigits(right), leftTail.0 == rightTail.0 {
            return sign((Double(leftTail.1) ?? 0) - (Double(rightTail.1) ?? 0))
        }
        if left == right { return 0 }
        // UTF-16 code-unit order, as JavaScript and Kotlin compare strings.
        return Array(left.utf16).lexicographicallyPrecedes(Array(right.utf16)) ? -1 : 1
    }

    private static func isAsciiDigit(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 48 && scalar.value <= 57 }

    private static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy(isAsciiDigit)
    }

    /// `/^(.*?)(\d+)$/`: the shortest prefix followed by digits to the end, so `nu10` is `nu` and `10`. The prefix may
    /// not hold a line break, which JavaScript's `.` never matches.
    private static func lettersThenDigits(_ text: String) -> (String, String)? {
        let scalars = Array(text.unicodeScalars)
        var start = scalars.count
        while start > 0 && isAsciiDigit(scalars[start - 1]) { start -= 1 }
        if start == scalars.count { return nil }
        let prefix = scalars[..<start]
        if prefix.contains(where: { [0x0A, 0x0D, 0x2028, 0x2029].contains($0.value) }) { return nil }
        return (String(String.UnicodeScalarView(prefix)), String(String.UnicodeScalarView(scalars[start...])))
    }

    private static func sign(_ value: Double) -> Int { value < 0 ? -1 : (value > 0 ? 1 : 0) }
}
