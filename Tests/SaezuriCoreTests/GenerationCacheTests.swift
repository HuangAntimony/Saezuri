import Foundation
import Testing
@testable import SaezuriCore

private actor Capture {
    var cues: [SubtitleCue] = []
    var messages: [String] = []
    var restores: [Int] = []
    var liveUpdates = 0
    func restore(_ cached: [SubtitleCue]) { restores.append(cached.count); cues = cached }
    func append(_ batch: [SubtitleCue]) { liveUpdates += 1; cues += batch }
    func status(_ message: String) { messages.append(message) }
}

struct GenerationCacheTests {
    @Test func interruptedAlignmentResumesThenReopensWithoutRawTranscript() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let audio = dir.appendingPathComponent("test.m4b")
        let book = dir.appendingPathComponent("prepared.json")
        try Data().write(to: audio)
        let sentences = (1...70).map { "今日は第\($0)番の電車に乗ります。" }
        try JSONEncoder().encode(sentences).write(to: book)
        let speech = sentences.enumerated().map { i, sentence in
            SubtitleCue(start: Double(i), end: Double(i)+0.9, text: String(sentence.dropLast()))
        }
        struct SavedSpeech: Encodable {
            let cues: [SubtitleCue]
            let complete = true
            let processed = 70.0
        }
        let raw = try dir.appendingPathComponent("ja-tokens-1-" + MediaFileIdentity.version(audio) + ".json")
        try JSONEncoder().encode(SavedSpeech(cues: speech)).write(to: raw)
        let partial = Task {
            try await CaptionGeneration(storage: dir).run(audio: audio, book: book, preparedBook: true, onUpdate: { batch, _ in
                if !batch.isEmpty { withUnsafeCurrentTask { $0?.cancel() } }
            }, onStatus: { _ in })
        }
        await #expect(throws: CancellationError.self) { try await partial.value }
        let restored = Capture()
        try await CaptionGeneration(storage: dir).run(audio: audio, book: book, preparedBook: true,
            onRestore: { cues, _ in await restored.restore(cues) },
            onUpdate: { batch, _ in await restored.append(batch) }, onStatus: { await restored.status($0) })
        #expect(await restored.messages.contains(String(localized: "Resuming EPUB alignment…", bundle: .saezuriCore)))
        #expect(await restored.cues.map(\.text) == sentences)
        #expect(await restored.restores.count == 1)
        #expect(await restored.liveUpdates > 0)

        let renamedAudio = dir.appendingPathComponent("renamed.m4b")
        try fm.moveItem(at: audio, to: renamedAudio)
        try fm.removeItem(at: raw)
        let complete = Capture()
        try await CaptionGeneration(storage: dir).run(audio: renamedAudio, book: book, preparedBook: true,
            onRestore: { cues, _ in await complete.restore(cues) },
            onUpdate: { batch, _ in await complete.append(batch) }, onStatus: { await complete.status($0) })
        #expect(await complete.cues == restored.cues)
        #expect(await complete.restores == [sentences.count])
        #expect(await complete.liveUpdates == 0)
        #expect(await complete.messages == [String(localized: "Loading matched captions…", bundle: .saezuriCore)])

        // A revised EPUB with the same path must not use the previous alignment.
        try JSONEncoder().encode(SavedSpeech(cues: speech)).write(to: raw)
        try JSONEncoder().encode(["这是一份完全不同的原文。"]).write(to: book)
        let changed = Capture()
        try await CaptionGeneration(storage: dir).run(audio: renamedAudio, book: book, preparedBook: true,
            onUpdate: { batch, _ in await changed.append(batch) }, onStatus: { await changed.status($0) })
        #expect(await changed.cues.isEmpty)

        let speechOnly = Capture()
        try await CaptionGeneration(storage: dir).run(audio: renamedAudio, book: nil,
            onRestore: { cues, _ in await speechOnly.restore(cues) },
            onUpdate: { batch, _ in await speechOnly.append(batch) }, onStatus: { _ in })
        #expect(await speechOnly.cues == speech)
        #expect(await speechOnly.restores == [speech.count])
        #expect(await speechOnly.liveUpdates == 0)
    }
}
