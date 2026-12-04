import CryptoKit
import Foundation
import SaezuriCore

struct ImportedCompanion: Codable, Equatable {
    enum Kind: String, Codable { case srt, epub }
    let kind: Kind
    let name: String
    let filename: String

    func source(in store: CompanionStore) -> CaptionSource {
        let url = store.folder.appendingPathComponent(filename)
        return kind == .srt ? .srt(url) : .epub(url)
    }
}

struct CompanionStore {
    let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("moe.antimony.saezuri/CaptionSources", isDirectory: true)
    }

    func importFile(_ source: URL) throws -> ImportedCompanion {
        guard let kind = ImportedCompanion.Kind(rawValue: source.pathExtension.lowercased()) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        switch kind {
        case .srt: data = try encoder.encode(SRT.load(source))
        case .epub: data = try encoder.encode(EPUBReader.sentences(from: source))
        }
        try Task.checkCancellation()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let filename = kind.rawValue + "-" + digest + ".json"
        let destination = folder.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try data.write(to: destination, options: .atomic)
        }
        return ImportedCompanion(kind: kind, name: source.lastPathComponent, filename: filename)
    }
}
