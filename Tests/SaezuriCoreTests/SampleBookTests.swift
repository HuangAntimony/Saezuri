import AVFoundation
import Foundation
import Testing
@testable import SaezuriCore

/// Opt in with make acceptance. The private media and generated transcript stay local.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SAEZURI_BOOK_TESTS"] == "1"))
struct SampleBookTests {
    @Test func realBookThroughAllCaptionSources() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("testdata")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let audio = try #require(files.first { $0.pathExtension == "m4b" })
        let srt = try #require(files.first { $0.pathExtension == "srt" })
        let epub = try #require(files.first { $0.pathExtension == "epub" })
        let asset = AVURLAsset(url: audio)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration).seconds
        #expect(playable && (30_997..<31_000).contains(duration))

        let timed = CueTimeline(try SRT.load(srt))
        try #require(timed.cues.count == 9_473)
        #expect(timed.active(at: 15)?.start == 13.528)
        #expect(timed.next(at: 15)?.start == 18.424)
        #expect(timed.previous(at: 18.424)?.start == 13.528)
        #expect(timed.active(at: 17) == nil)
        #expect(timed.active(at: 15_489) == timed.cues[4736])
        #expect(timed.active(at: 30_971) == timed.cues.last)

        for source: URL? in [nil, epub] {
            let output = GenerationOutput()
            try await CaptionGeneration().run(audio: audio, book: source, onUpdate: { cues, through in
                await output.received(cues, through: through)
            }, onStatus: { _ in })
            let (cues, first) = await output.summary()
            #expect(cues.count > 1_000)
            #expect((first ?? .infinity) < duration)
            #expect((cues.first?.start ?? .infinity) < 20)
            #expect((cues.last?.start ?? 0) > 30_900)
            #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.start < $1.start })
            #expect(cues.allSatisfy { $0.end > $0.start && !$0.text.isEmpty })
            if source != nil {
                let bookSentences = Set(try EPUBReader.sentences(from: epub))
                let matches = cues.filter { bookSentences.contains($0.text) }
                #expect(matches.count > cues.count / 2)
            }
        }
    }
}

private actor GenerationOutput {
    var cues: [SubtitleCue] = []
    var firstPublication: Double?

    func received(_ batch: [SubtitleCue], through: Double) {
        if firstPublication == nil, !batch.isEmpty { firstPublication = through }
        cues.append(contentsOf: batch)
    }

    func summary() -> ([SubtitleCue], Double?) { (cues, firstPublication) }
}
