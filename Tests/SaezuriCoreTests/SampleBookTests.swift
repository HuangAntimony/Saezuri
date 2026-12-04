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

        var speechNearQuote: [SpeechTiming] = []
        for source: URL? in [nil, epub] {
            let output = GenerationOutput()
            try await CaptionGeneration().run(audio: audio, book: source, onRestore: { cues, through in
                await output.restore(cues, through: through)
            }, onUpdate: { cues, through in
                await output.received(cues, through: through)
            }, onStatus: { _ in })
            let (cues, first, restoredThrough) = await output.summary()
            #expect(cues.count > 1_000)
            if let first {
                #expect(first < duration)
            } else {
                let through = try #require(restoredThrough)
                // The recognition clock uses decoded audio frames. AVPlayer reports the container's duration.
                let file = try AVAudioFile(forReading: audio)
                #expect(abs(through * file.processingFormat.sampleRate - Double(file.length)) <= 1)
            }
            #expect((cues.first?.start ?? .infinity) < 20)
            #expect((cues.last?.start ?? 0) > 30_900)
            #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.start < $1.start })
            #expect(cues.allSatisfy { $0.end > $0.start && !$0.text.isEmpty })
            if source != nil {
                let book = try EPUBReader.sentences(from: epub)
                let original = book.joined(separator: "\n")
                var cursor = original.startIndex
                for cue in cues {
                    let match = try #require(original.range(of: cue.text, options: .literal,
                                                           range: cursor..<original.endIndex))
                    cursor = match.upperBound
                }
                #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.end <= $1.start })
                let timedTextIsComplete = cues.allSatisfy { cue in
                    guard let runs = cue.timings, runs.map(\.text).joined() == cue.text else { return false }
                    return runs.allSatisfy { cue.start <= $0.start && $0.start <= $0.end && $0.end <= cue.end }
                }
                #expect(timedTextIsComplete)
                try checkReportedBoundary(cues, book: book,
                                          reference: timed, speechNearQuote: speechNearQuote)
                checkFullBookCoverage(cues, reference: timed.cues)
            } else {
                let spoken = try #require(timed.active(at: 7_840.623))
                speechNearQuote = cues.filter { $0.start < spoken.end && spoken.start - 5 < $0.end }
                    .flatMap { $0.timings ?? [] }
                    .filter { !$0.isEstimated && $0.start > spoken.start - 5 && $0.end <= spoken.end }
            }
        }
    }

    private func checkReportedBoundary(_ cues: [SubtitleCue], book: [String], reference: CueTimeline,
                                       speechNearQuote: [SpeechTiming]) throws {
        let reportedTime = 7_840.623
        let spoken = try #require(reference.active(at: reportedTime))
        let following = try #require(reference.next(at: reportedTime))
        #expect(spoken.text.hasSuffix("鳴きました。"))
        #expect(following.start == 7_843.043)
        let bookIndex = try #require(book.firstIndex { $0.hasPrefix(following.text) })
        try #require(bookIndex > 0)
        let timeline = CueTimeline(cues)
        let current = try #require(timeline.active(at: reportedTime))
        #expect(current.text == "と鳴きました。")
        // An OS model that actually recognizes the cat may legitimately time its quote.
        if let (left, right) = zip(speechNearQuote, speechNearQuote.dropFirst()).first(where: {
            $0.0.text.hasSuffix("て") && $0.1.text.hasPrefix("と") && $0.1.start - $0.0.end > 2.5
        }) {
            let beforeGap = try #require(timeline.active(at: (left.start + left.end) / 2))
            #expect(beforeGap.text.hasSuffix("手を舐めて"))
            #expect(timeline.next(at: beforeGap.start) == current)
            #expect(timeline.active(at: (left.end + right.start) / 2) == nil)
        }
        #expect(book[bookIndex - 1].contains(current.text))
        let kana = try #require(current.timings?.last { $0.text == "た" })
        let endingToken = try #require(speechNearQuote.last { $0.text.contains("た") && $0.start >= spoken.start })
        #expect(!kana.isEstimated && kana.start == endingToken.start && kana.end == endingToken.end)
        let next = try #require(timeline.next(at: reportedTime))
        #expect(next.text.hasPrefix("上目づかい"))
        #expect(book[bookIndex].hasPrefix(next.text))
        #expect(abs(next.start - following.start) <= 0.20)
        #expect(current.end <= next.start)
        #expect(timeline.active(at: (current.end + next.start) / 2) == nil)
        #expect(timeline.active(at: spoken.end - 0.20) == current)
        #expect(timeline.active(at: next.start) == next)
    }

    // The reference and EPUB split dialogue differently. Compare continuous text near
    // each independent SRT timestamp, allowing two seconds for differences in cue boundaries.
    private func checkFullBookCoverage(_ cues: [SubtitleCue], reference: [SubtitleCue]) {
        func letters(_ text: String) -> String {
            String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping
                .lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
        }
        let text = cues.map { letters($0.text) }
        var first = 0, eligible = 0, found = 0
        for anchor in reference {
            let phrase = letters(anchor.text)
            guard phrase.count >= 8 else { continue }
            eligible += 1
            while first < cues.count && cues[first].end < anchor.start - 2 { first += 1 }
            var last = first
            while last < cues.count && cues[last].start <= anchor.end + 2 { last += 1 }
            if text[first..<last].joined().contains(phrase) { found += 1 }
        }
        #expect(eligible > 7_000)
        #expect(found * 100 >= eligible * 97)
    }
}

private actor GenerationOutput {
    var cues: [SubtitleCue] = []
    var firstPublication: Double?
    var restoredThrough: Double?

    func restore(_ saved: [SubtitleCue], through: Double) {
        cues = saved
        restoredThrough = through
    }

    func received(_ batch: [SubtitleCue], through: Double) {
        if firstPublication == nil, !batch.isEmpty { firstPublication = through }
        cues.append(contentsOf: batch)
    }

    func summary() -> ([SubtitleCue], Double?, Double?) { (cues, firstPublication, restoredThrough) }
}
