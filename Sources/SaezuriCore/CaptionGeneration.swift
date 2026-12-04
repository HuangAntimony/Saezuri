import CryptoKit
import Foundation

private struct Transcript: Codable {
    var cues: [SubtitleCue] = []
    var processed: Double = 0
    var complete = false
}

private struct TranscriptCache {
    let file: URL

    init(audio: URL) throws {
        let info = try audio.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let identity = "ja-2|\(audio.standardizedFileURL.path)|\(info.fileSize ?? 0)|\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let base = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("com.saezuri.player/Transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent(key + ".json")
    }

    func read() -> Transcript {
        guard let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(Transcript.self, from: data)
        else { return Transcript() }
        return value
    }

    func save(_ transcript: Transcript) {
        try? JSONEncoder().encode(transcript).write(to: file, options: .atomic)
    }
}

/// One job owns the transcript cursor and its optional EPUB matcher. Only committed
/// sentences are published, so rendering and navigation can share one append-only timeline.
public actor CaptionGeneration {
    public typealias Update = @Sendable ([SubtitleCue], Double) async -> Void
    public typealias Status = @Sendable (String) async -> Void
    private var matcher: BookMatcher?
    private var transcript = Transcript()
    private var cache: TranscriptCache?
    private var lastSave = Date()

    public init() {}

    public func run(audio: URL, book: URL?, onUpdate: @escaping Update, onStatus: @escaping Status) async throws {
        if let book {
            await onStatus("正在读取 EPUB 正文…")
            matcher = try BookMatcher(sentences: EPUBReader.sentences(from: book))
        }
        cache = try? TranscriptCache(audio: audio)
        transcript = cache?.read() ?? Transcript()
        try Task.checkCancellation()
        if !transcript.cues.isEmpty {
            await onStatus(book == nil ? "正在读取已转录的字幕…" : "正在匹配 EPUB 原文…")
            for start in stride(from: 0, to: transcript.cues.count, by: 32) {
                try Task.checkCancellation()
                let batch = Array(transcript.cues[start..<min(start + 32, transcript.cues.count)])
                await onUpdate(mapped(batch), batch.last?.end ?? 0)
            }
        }
        if !transcript.complete {
            defer { cache?.save(transcript) }
            try await JapaneseTranscription.run(audioURL: audio, from: transcript.processed, onBatch: { cues, through in
                await self.receive(cues, through: through, update: onUpdate)
            }, onStatus: onStatus)
            try Task.checkCancellation()
            transcript.complete = true
        }
        await onUpdate(mapped([], final: true), transcript.processed)
    }

    private func mapped(_ cues: [SubtitleCue], final: Bool = false) -> [SubtitleCue] {
        guard matcher != nil else { return cues }
        return matcher!.append(cues, final: final)
    }

    private func receive(_ batch: [SubtitleCue], through: Double, update: Update) async {
        let last = transcript.cues.last
        let fresh = batch.filter { cue in
            cue.end > cue.start && (last.map { cue.start >= $0.start && cue != $0 } ?? true)
        }
        transcript.cues.append(contentsOf: fresh)
        transcript.processed = max(transcript.processed, through)
        if Date().timeIntervalSince(lastSave) > 8 {
            cache?.save(transcript)
            lastSave = Date()
        }
        await update(mapped(fresh), through)
    }
}
