import Foundation
import SaezuriCore

struct FileReference: Codable, Equatable {
    let path: String
    let bookmark: Data?

    init(_ url: URL) {
        path = url.path
        bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    var url: URL? {
        var stale = false
        let relocated = bookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        return [relocated, URL(fileURLWithPath: path)].compactMap { $0 }
            .first { FileManager.default.isReadableFile(atPath: $0.path) }
    }
}

struct LibraryBook: Codable, Identifiable {
    let id: String
    var file: FileReference
    var title: String
    var seconds = 0.0
    var duration = 0.0
    var srt: ImportedCompanion?
    var epub: ImportedCompanion?
    var activeSource: ImportedCompanion.Kind?
    var companion: ImportedCompanion? {
        switch activeSource {
        case .srt: return srt
        case .epub: return epub
        case nil: return nil
        }
    }
    var coverFile: URL?
    var cueCount = 0
    var captionsComplete = false

    var sourceLabel: String {
        switch activeSource {
        case .srt: return "SRT 字幕"
        case .epub: return "EPUB 匹配"
        default: return "日语转录"
        }
    }
}

struct ListeningHistory {
    let defaults: UserDefaults

    func books() -> [LibraryBook] {
        (defaults.stringArray(forKey: "libraryOrder") ?? []).compactMap { id in
            defaults.data(forKey: "book." + id).flatMap { try? JSONDecoder().decode(LibraryBook.self, from: $0) }
        }
    }

    func save(_ book: LibraryBook, opened: Bool = false) {
        guard let data = try? JSONEncoder().encode(book) else { return }
        defaults.set(data, forKey: "book." + book.id)
        if opened {
            let ids = defaults.stringArray(forKey: "libraryOrder") ?? []
            defaults.set([book.id] + ids.filter { $0 != book.id }, forKey: "libraryOrder")
        }
    }
}
