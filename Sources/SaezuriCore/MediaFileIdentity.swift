import CryptoKit
import Foundation

public enum MediaFileIdentity {
    public static func bookID(_ url: URL) -> String {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        if let info = try? FileManager.default.attributesOfItem(atPath: file.path),
           let inode = info[.systemFileNumber] as? NSNumber, let created = info[.creationDate] as? Date,
           let volume = try? file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString {
            return digest("\(volume)|\(inode)|\(created.timeIntervalSince1970)")
        }
        return digest(file.path)
    }

    public static func version(_ file: URL) throws -> String {
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return digest("\(bookID(file))|\(info.fileSize ?? 0)|\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)")
    }

    static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func contentDigest(_ url: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
