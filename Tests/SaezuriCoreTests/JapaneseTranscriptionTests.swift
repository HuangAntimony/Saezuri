import Testing
@testable import SaezuriCore

struct JapaneseTranscriptionTests {
    private func run(_ start: Double, _ end: Double, _ text: String) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    @Test func unfinishedSentenceSurvivesFinalResultAndCheckpoint() {
        var buffer = JapaneseSentenceBuffer()
        let first = buffer.consume([run(187, 191.76, "雨だった。"), run(191.76, 197.1, "それでも")],
                                   through: 197.1)
        #expect(first.cues == [run(187, 191.76, "雨だった。")])
        #expect(first.checkpoint == 191.76)
        let second = buffer.consume([run(197.58, 203.46, "歩いた。")], through: 203.46)
        #expect(second.cues == [run(191.76, 203.46, "それでも歩いた。")])
        #expect(second.checkpoint == 203.46)
        #expect(buffer.finish().isEmpty)
    }

    @Test func silenceAndAudioEndFlushUnpunctuatedSpeech() {
        var buffer = JapaneseSentenceBuffer()
        #expect(buffer.consume([run(900, 901, "猫")], through: 901).checkpoint == 900)
        let next = buffer.consume([run(904, 905, "青い花")], through: 905)
        #expect(next.cues == [run(900, 901, "猫")])
        #expect(next.checkpoint == 904)
        #expect(buffer.finish() == [run(904, 905, "青い花")])
        #expect(buffer.finish().isEmpty)
    }

    @Test func characterAndTimeLimitsBoundContinuousDictation() {
        var buffer = JapaneseSentenceBuffer()
        let repeated = String(repeating: "あ", count: 100)
        let limited = buffer.consume([run(10, 20, repeated)], through: 20)
        #expect(limited.cues.first?.text.count == 96)
        #expect(buffer.finish().first?.text.count == 4)

        let timed = buffer.consume([run(40, 59, "長い"), run(59, 60, "間"), run(60, 63, "話した。")],
                                   through: 63)
        #expect(timed.cues == [run(40, 60, "長い間"), run(60, 63, "話した。")])
    }

    @Test func untimedClosingPunctuationStaysWithItsSentence() {
        var buffer = JapaneseSentenceBuffer()
        let batch = buffer.consume([run(5, 6, "「猫"), run(6, 6, "！」"), run(6.3, 8, "と呼ぶ。")],
                                   through: 8)
        #expect(batch.cues == [run(5, 6, "「猫！」"), run(6.3, 8, "と呼ぶ。")])
    }
}
