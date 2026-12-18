import Foundation

/// Rebuilds a bundle ZIP from the current one and a `NUDELTA/1` patch (docs/protocol/CLIENT-PROTOCOL.md, Delta):
/// `copy` takes bytes from the current ZIP, `literal` adds new bytes. Every bound is checked, and anything unexpected
/// returns false so the caller falls back to the full download. The rebuilt ZIP still goes through the full checksum
/// and signature checks afterwards.
enum DeltaPatcher {
    private static let maxOperations = 100_000
    private static let bufferSize = 64 * 1024

    /// Writes the rebuilt ZIP to `output` and returns true only when `patch` is a NUDELTA/1 document for
    /// `fromVersion` whose base is `base` (by checksum), whose result is at most `maxBytes`, and whose SHA-256 equals
    /// `targetChecksum`.
    static func apply(
        base: URL, patch: URL, output: URL, fromVersion: String, targetChecksum: String, maxBytes: Int64
    ) throws -> Bool {
        guard FileManager.default.fileExists(atPath: base.path),
              let document = try JSONSerialization.jsonObject(with: Data(contentsOf: patch)) as? [String: Any],
              FloorValues.string(document["format"]) == "NUDELTA/1",
              FloorValues.string(document["fromVersion"]) == fromVersion,
              FloorValues.string(document["targetChecksum"])?.lowercased() == targetChecksum.lowercased(),
              let baseChecksum = FloorValues.string(document["baseChecksum"]), !baseChecksum.isEmpty,
              BundleVerifier.checksumMatches(base, baseChecksum),
              let targetSize = FloorValues.int64(document["targetSize"]), targetSize > 0,
              targetSize <= maxBytes,
              let operations = document["operations"] as? [Any],
              !operations.isEmpty, operations.count <= maxOperations else {
            return false
        }
        let source = try FileHandle(forReadingFrom: base)
        defer { try? source.close() }
        let sourceLength = Int64(try source.seekToEnd())
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let destination = try FileHandle(forWritingTo: output)
        defer { try? destination.close() }
        var written: Int64 = 0
        for raw in operations {
            guard let operation = raw as? [String: Any] else { return false }
            switch FloorValues.string(operation["op"]) {
            case "copy":
                guard let offset = FloorValues.int64(operation["offset"]),
                      let length = FloorValues.int64(operation["length"]),
                      offset >= 0, length > 0, length <= sourceLength, offset <= sourceLength - length,
                      written + length <= targetSize else {
                    return false
                }
                try source.seek(toOffset: UInt64(offset))
                var remaining = length
                while remaining > 0 {
                    guard let chunk = try source.read(upToCount: Int(min(Int64(bufferSize), remaining))),
                          !chunk.isEmpty else {
                        return false
                    }
                    try destination.write(contentsOf: chunk)
                    remaining -= Int64(chunk.count)
                }
                written += length
            case "literal":
                guard let text = FloorValues.string(operation["data"]),
                      let bytes = Data(base64Encoded: text), written + Int64(bytes.count) <= targetSize else {
                    return false
                }
                try destination.write(contentsOf: bytes)
                written += Int64(bytes.count)
            default:
                return false
            }
        }
        try destination.synchronize()
        return written == targetSize && BundleVerifier.checksumMatches(output, targetChecksum)
    }
}
