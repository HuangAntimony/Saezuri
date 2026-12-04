import Foundation
import Testing
@testable import SaezuriCore

struct JapaneseTranscriptionTests {
    private func run(_ start: Double, _ end: Double, _ text: String) -> SpeechTiming {
        SpeechTiming(start: start, end: end, text: text)
    }

    private func cue(_ runs: [SpeechTiming]) -> SubtitleCue {
        SubtitleCue(start: runs.first!.start, end: runs.last!.end, text: runs.map(\.text).joined(), timings: runs)
    }

    @Test func unfinishedSentenceSurvivesFinalResultAndCheckpoint() {
        var buffer = JapaneseSentenceBuffer()
        let first = buffer.consume([run(187, 191.76, "雨だった。"), run(191.76, 197.1, "それでも")],
                                   through: 197.1)
        #expect(first.cues == [cue([run(187, 191.76, "雨だった。")])])
        #expect(first.checkpoint == 191.76)
        let second = buffer.consume([run(197.58, 203.46, "歩いた。")], through: 203.46)
        #expect(second.cues == [cue([run(191.76, 197.1, "それでも"), run(197.58, 203.46, "歩いた。")])])
        #expect(second.checkpoint == 203.46)
        #expect(buffer.finish().isEmpty)
    }

    @Test func silenceAndAudioEndFlushUnpunctuatedSpeech() {
        var buffer = JapaneseSentenceBuffer()
        #expect(buffer.consume([run(900, 901, "猫")], through: 901).checkpoint == 900)
        let next = buffer.consume([run(904, 905, "青い花")], through: 905)
        #expect(next.cues == [cue([run(900, 901, "猫")])])
        #expect(next.checkpoint == 904)
        #expect(buffer.finish() == [cue([run(904, 905, "青い花")])])
        #expect(buffer.finish().isEmpty)
    }

    @Test func characterAndTimeLimitsBoundContinuousDictation() {
        var buffer = JapaneseSentenceBuffer()
        let repeated = String(repeating: "あ", count: 100)
        let limited = buffer.consume([run(10, 20, repeated)], through: 20)
        let head = String(repeated.prefix(96)), tail = String(repeated.suffix(4))
        #expect(limited.cues == [SubtitleCue(start: 10, end: 19.6, text: head, timings: [
            SpeechTiming(start: 10, end: 20, text: head, originalText: repeated)
        ])])
        #expect(buffer.finish() == [SubtitleCue(start: 19.6, end: 20, text: tail, timings: [
            SpeechTiming(start: 10, end: 20, text: tail, originalText: repeated)
        ])])

        let timed = buffer.consume([run(40, 59, "長い"), run(59, 60, "間"), run(60, 63, "話した。")],
                                   through: 63)
        #expect(timed.cues == [cue([run(40, 59, "長い"), run(59, 60, "間")]), cue([run(60, 63, "話した。")])])
    }

    @Test func untimedClosingPunctuationStaysWithItsSentence() {
        var buffer = JapaneseSentenceBuffer()
        let punctuation = SpeechTiming(start: 6, end: 6, text: "！」", isEstimated: true)
        let batch = buffer.consume([run(5, 6, "「猫"), punctuation, run(6.3, 8, "と呼ぶ。")],
                                   through: 8)
        #expect(batch.cues == [cue([run(5, 6, "「猫"), punctuation]), cue([run(6.3, 8, "と呼ぶ。")])])
    }

    @Test func nativeRunsSurviveTrimmingAndCacheRoundTrip() throws {
        var buffer = JapaneseSentenceBuffer()
        let whitespace = SpeechTiming(start: 14, end: 14, text: " ", isEstimated: true)
        let batch = buffer.consume([run(10, 12, "  山へ"), whitespace, run(14, 14, "。 "),
                                    run(14, 14, "\n")], through: 14)
        let expected = SubtitleCue(start: 11, end: 14, text: "山へ 。", timings: [
            SpeechTiming(start: 10, end: 12, text: "山へ", originalText: "  山へ"),
            whitespace,
            SpeechTiming(start: 14, end: 14, text: "。", originalText: "。 ")
        ])
        let actual = try #require(batch.cues.first)
        #expect(actual == expected)
        let data = try JSONEncoder().encode(actual)
        #expect(try JSONDecoder().decode(SubtitleCue.self, from: data) == expected)
    }

    @Test func tokensWithoutNativeTimesKeepTheirTextAndProvenance() {
        var buffer = JapaneseSentenceBuffer()
        let runs = ["山", "だ。"].map { SpeechTiming(start: 3, end: 3, text: $0, isEstimated: true) }
        let batch = buffer.consume(runs, through: 4)
        #expect(batch.cues == [SubtitleCue(start: 3, end: 4, text: "山だ。", timings: runs)])
    }

    @Test func cueEndsAtFileBoundaryAndKeepsNativeRunEnd() {
        var buffer = JapaneseSentenceBuffer()
        let word = run(3, 4.25, "また。")
        let batch = buffer.consume([word], through: 4, duration: 4)
        #expect(batch.cues == [SubtitleCue(start: 3, end: 4, text: "また。", timings: [word])])
    }
}
