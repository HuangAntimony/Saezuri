import Foundation

private struct Transcript: Codable {
    var cues: [SubtitleCue] = []
    var processed: Double = 0
    var complete = false
}

private struct Alignment: Codable {
    var output = Transcript()
    var inputCount = 0
    var lastInput: SubtitleCue?
    var checkpoint: BookMatcher.Checkpoint?
}

private struct CaptionFiles {
    let transcript: URL
    let alignment: URL?
    let legacy: [URL]

    init(audio: URL, book: URL?, root: URL?) throws {
        let fm = FileManager.default
        let folder = try root ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("moe.antimony.saezuri/Generated")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let audioVersion = try MediaFileIdentity.version(audio)
        transcript = folder.appendingPathComponent("ja-2-" + audioVersion + ".json")
        alignment = try book.map {
            let key = try MediaFileIdentity.digest("ja-2|align-1|" + audioVersion + "|" + MediaFileIdentity.contentDigest($0))
            return folder.appendingPathComponent("alignment-" + key + ".json")
        }
        let info = try audio.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let oldKey = MediaFileIdentity.digest("ja-2|\(audio.standardizedFileURL.path)|\(info.fileSize ?? 0)|\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)")
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        legacy = root == nil ? ["moe.antimony.saezuri", "com.saezuri.player"].map {
            base.appendingPathComponent($0 + "/Transcripts/" + oldKey + ".json")
        } : []
    }

    func loadTranscript() -> Transcript {
        if let current: Transcript = Self.read(transcript) { return current }
        for old in legacy {
            if let previous: Transcript = Self.read(old) {
                Self.save(previous, to: transcript)
                return previous
            }
        }
        return Transcript()
    }

    static func read<T: Decodable>(_ url: URL?) -> T? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to url: URL?) {
        guard let url else { return }
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

/// A job owns the raw transcript and (when present) one EPUB alignment cursor.
public actor CaptionGeneration {
    public typealias Update = @Sendable ([SubtitleCue], Double) async -> Void
    public typealias Status = @Sendable (String) async -> Void
    private var matcher: BookMatcher?
    private var transcript = Transcript()
    private var transcriptDirty = false
    private var alignment = Alignment()
    private var files: CaptionFiles?
    private var lastSave = Date()
    private let storage: URL?

    public init(storage: URL? = nil) { self.storage = storage }

    public func run(audio: URL, book: URL?, preparedBook: Bool = false, onUpdate: @escaping Update, onStatus: @escaping Status) async throws {
        files = try CaptionFiles(audio: audio, book: book, root: storage)
        let saved: Alignment? = CaptionFiles.read(files?.alignment)
        if let result = saved?.output, result.complete {
            await onStatus("正在读取已匹配的字幕…")
            try await publish(result, update: onUpdate)
            return
        }
        transcript = files?.loadTranscript() ?? Transcript()
        if let book {
            await onStatus("正在准备 EPUB 匹配…")
            let text = preparedBook
                ? try JSONDecoder().decode([String].self, from: Data(contentsOf: book))
                : try EPUBReader.sentences(from: book)
            matcher = BookMatcher(sentences: text)
            if let saved, let checkpoint = saved.checkpoint, saved.inputCount > 0,
               saved.inputCount <= transcript.cues.count, saved.lastInput == transcript.cues[saved.inputCount-1],
               matcher?.restore(checkpoint) == true {
                alignment = saved
                await onStatus("正在恢复已匹配的字幕…")
                try await publish(saved.output, update: onUpdate)
            }
        }
        defer { save() }
        if alignment.inputCount < transcript.cues.count {
            await onStatus(book == nil ? "正在读取已转录的字幕…" : "正在匹配 EPUB 原文…")
            for start in stride(from: alignment.inputCount, to: transcript.cues.count, by: 32) {
                try Task.checkCancellation()
                let batch = Array(transcript.cues[start..<min(start + 32, transcript.cues.count)])
                let through = batch.last?.end ?? 0
                await onUpdate(map(batch, through: through), through)
            }
        }
        if !transcript.complete {
            try await JapaneseTranscription.run(audioURL: audio, from: transcript.processed, onBatch: { cues, through in
                await self.receive(cues, through: through, update: onUpdate)
            }, onStatus: onStatus)
            try Task.checkCancellation()
            transcript.complete = true
            transcriptDirty = true
        }
        try Task.checkCancellation()
        await onUpdate(map([], through: transcript.processed, final: true), transcript.processed)
        alignment.output.complete = true
    }

    private func publish(_ result: Transcript, update: Update) async throws {
        for start in stride(from: 0, to: result.cues.count, by: 128) {
            try Task.checkCancellation()
            let batch = Array(result.cues[start..<min(start + 128, result.cues.count)])
            await update(batch, batch.last?.end ?? 0)
        }
        await update([], result.processed)
    }

    private func map(_ cues: [SubtitleCue], through: Double, final: Bool = false) -> [SubtitleCue] {
        guard let batch = matcher?.append(cues, final: final) else { return cues }
        alignment.inputCount += cues.count
        if let last = cues.last { alignment.lastInput = last }
        alignment.output.cues.append(contentsOf: batch)
        alignment.output.processed = through
        return batch
    }

    private func save() {
        if transcriptDirty {
            CaptionFiles.save(transcript, to: files?.transcript)
            transcriptDirty = false
        }
        if let matcher {
            alignment.checkpoint = matcher.checkpoint
            CaptionFiles.save(alignment, to: files?.alignment)
        }
        lastSave = Date()
    }

    private func receive(_ batch: [SubtitleCue], through: Double, update: Update) async {
        let last = transcript.cues.last
        let fresh = batch.filter { cue in
            cue.end > cue.start && (last.map { cue.start >= $0.start && cue != $0 } ?? true)
        }
        transcript.cues.append(contentsOf: fresh)
        transcriptDirty = true
        transcript.processed = max(transcript.processed, through)
        let mapped = map(fresh, through: through)
        if Date().timeIntervalSince(lastSave) > 8 { save() }
        await update(mapped, through)
    }
}
