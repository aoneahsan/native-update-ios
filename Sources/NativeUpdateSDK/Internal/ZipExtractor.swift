import Foundation
import ZIPFoundation

/// Unpacks a verified bundle ZIP, refusing any entry that escapes the target (Zip-Slip), any link, and any oversize
/// content.
enum ZipExtractor {
    private static let maxEntries = 20_000

    static func extract(_ zip: URL, to destination: URL, maxUncompressedBytes: Int64) throws {
        let files = FileManager.default
        try? files.removeItem(at: destination)
        do {
            try files.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            throw fail("cannot create the bundle directory")
        }
        let root = destination.standardizedFileURL.path
        let archive: Archive
        do {
            archive = try Archive(url: zip, accessMode: .read)
        } catch {
            throw fail("the file is not a ZIP")
        }
        var total: UInt64 = 0
        var entries = 0
        for entry in archive {
            entries += 1
            if entries > maxEntries { throw fail("too many entries") }
            if entry.type == .symlink { throw fail("the bundle holds a link") }
            if entry.path.hasPrefix("/") || entry.path.contains("\\") { throw fail("an entry has an unsafe path") }
            let target = destination.appendingPathComponent(entry.path).standardizedFileURL
            if target.path != root && !target.path.hasPrefix(root + "/") {
                throw fail("an entry escapes the bundle directory")
            }
            let (sum, overflow) = total.addingReportingOverflow(entry.uncompressedSize)
            if overflow || sum > UInt64(maxUncompressedBytes) { throw fail("unpacked size exceeds the limit") }
            total = sum
            if entry.type == .directory {
                try files.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                _ = try archive.extract(entry, to: target, skipCRC32: false)
            } catch {
                throw fail("an entry could not be read")
            }
        }
        if entries == 0 { throw fail("the bundle is empty") }
    }

    private static func fail(_ reason: String) -> NativeUpdateError {
        NativeUpdateError(ErrorCodes.extractionError, "Bundle could not be unpacked: \(reason)")
    }
}
