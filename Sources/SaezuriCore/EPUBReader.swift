import Foundation

/// Read only the package and spine documents. No archive entries are extracted to disk.
public enum EPUBReader {
    public static func sentences(from url: URL) throws -> [String] {
        let container = try document(url, member: "META-INF/container.xml")
        let roots = try container.nodes(forXPath: "//*[local-name()='rootfile']").compactMap { $0 as? XMLElement }
        guard let root = roots.first(where: { attr($0, "media-type") == "application/oebps-package+xml" }) ?? roots.first,
              let rootPath = attr(root, "full-path") else { throw invalidBook() }
        let opfPath = try resolve(rootPath, against: "")
        let package = try document(url, member: opfPath)
        let items = try package.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']")
        var chapters: [String: String] = [:]
        for case let item as XMLElement in items {
            let type = attr(item, "media-type") ?? ""
            guard type == "application/xhtml+xml" || type == "text/html",
                  let id = attr(item, "id"), let href = attr(item, "href") else { continue }
            chapters[id] = href
        }
        let folder = (opfPath as NSString).deletingLastPathComponent
        var sentences: [String] = []
        for case let item as XMLElement in try package.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']") {
            try Task.checkCancellation()
            guard attr(item, "linear") != "no", let href = chapters[attr(item, "idref") ?? ""] else { continue }
            let xml = try document(url, member: resolve(href, against: folder))
            if let body = try xml.nodes(forXPath: "//*[local-name()='body']").first {
                var paragraph = ""
                collect(body, into: &paragraph, sentences: &sentences)
                finishParagraph(&paragraph, into: &sentences)
            }
        }
        guard !sentences.isEmpty else { throw SubtitleError.invalid(String(localized: "The EPUB contains no text to align.", bundle: .saezuriCore)) }
        return sentences
    }

    private static func attr(_ node: XMLElement, _ name: String) -> String? {
        node.attribute(forName: name)?.stringValue
    }

    private static func invalidBook() -> SubtitleError { .invalid(String(localized: "The EPUB structure or text format is invalid.", bundle: .saezuriCore)) }

    private static func resolve(_ href: String, against base: String) throws -> String {
        let path = (href.components(separatedBy: "#").first ?? "").removingPercentEncoding ?? href
        guard !path.hasPrefix("/"), !path.contains("\0"), !path.isEmpty else { throw invalidBook() }
        var parts = base.split(separator: "/").map(String.init)
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { throw invalidBook() }
                parts.removeLast()
            default: parts.append(String(part))
            }
        }
        guard !parts.isEmpty else { throw invalidBook() }
        return parts.joined(separator: "/")
    }

    private static func document(_ archive: URL, member: String) throws -> XMLDocument {
        let pipe = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // Info-ZIP interprets wildcard characters in member names even without a shell.
        let literal = member.reduce(into: "") { name, c in
            if "\\[]*?".contains(c) { name.append("\\") }
            name.append(c)
        }
        process.arguments = ["-p", archive.path, literal]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let input = pipe.fileHandleForReading
        defer {
            try? input.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var data = Data()
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= 64 * 1024 * 1024 else {
                throw SubtitleError.invalid(String(localized: "An EPUB chapter is too large.", bundle: .saezuriCore))
            }
            data.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SubtitleError.invalid(String(localized: "Couldn’t read \(member) in the EPUB.", bundle: .saezuriCore))
        }
        return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
    }

    private static let blocks: Set<String> = ["p","div","section","article","h1","h2","h3","h4","h5","h6","li","blockquote","br","tr"]
    private static let excluded: Set<String> = ["rt","rp","rtc","script","style","svg","nav","head"]

    private static func collect(_ node: XMLNode, into paragraph: inout String, sentences: inout [String]) {
        if node.kind == .text {
            guard let text = node.stringValue, !text.isEmpty else { return }
            if text.contains("\n") && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            paragraph += text.replacingOccurrences(of: "\n", with: "")
            return
        }
        let name = (node.localName ?? "").lowercased()
        guard node.kind == .element, !excluded.contains(name) else { return }
        let block = blocks.contains(name)
        if block { finishParagraph(&paragraph, into: &sentences) }
        for child in node.children ?? [] { collect(child, into: &paragraph, sentences: &sentences) }
        if block { finishParagraph(&paragraph, into: &sentences) }
    }

    private static func finishParagraph(_ paragraph: inout String, into output: inout [String]) {
        var sentence = "", terminal = false
        func emit() {
            let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { output.append(text) }
            sentence = ""
        }
        for c in paragraph {
            let terminator = "。！？!?".contains(c)
            if terminal && !terminator && !"」』）】”’".contains(c) && !c.isWhitespace { emit(); terminal = false }
            sentence.append(c)
            terminal = terminal || terminator
        }
        emit()
        paragraph = ""
    }
}
