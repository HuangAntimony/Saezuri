import Testing
@testable import SaezuriCore

struct BookMatcherTests {
    private func cue(_ start: Double, _ end: Double, _ text: String) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    @Test func testSplitRecognitionWaitsForWholeOriginalSentence() {
        var matcher = BookMatcher(sentences: ["「静かな夜、雨が降っています。」"])
        #expect(matcher.append([cue(2, 3, "静かな夜")]) == [])
        #expect(matcher.append([cue(3.1, 6, "雨が降っています")]) ==
                [cue(2, 3, "「静かな夜、"), cue(3.1, 6, "雨が降っています。」")])
        #expect(matcher.append([], final: true) == [])
    }

    @Test func skipsSpeechOnlyPassageAndResumesAtOriginalText() {
        let book = ["「森の奥へ歩いていきました。」", "やがて、夜が明けました。"]
        let first = cue(0, 3, "森の奥へ歩いていきました")
        let extra = cue(3, 6, "時計はまだ動いていない。")
        let resumed = cue(6, 9, "やがて夜が明けました")
        var matcher = BookMatcher(sentences: book)
        let all = matcher.append([first, extra, resumed], final: true)
        #expect(all.first == cue(0, 3, book[0]))
        #expect(all.dropFirst().map(\.text) == ["やがて、", "夜が明けました。"])
        #expect(CueTimeline(all).active(at: 4.5) == nil)
        #expect(all.dropFirst().first?.start == 6 && all.last?.end == 9)
    }

    @Test func omitsSpeechOnlyTextInsideARecognitionCue() {
        let book = ["街に灯りがともりました。", "今日は風が強いですね。"]
        var matcher = BookMatcher(sentences: book)
        let all = matcher.append([cue(0, 20, "街に明かりがともりました。とても寒い。今日は風が強いですね。")], final: true)
        #expect(all.map(\.text) == book)
        #expect(CueTimeline(all).active(at: 11) == nil)
        #expect(all.first?.start == 0)
        #expect(all.last?.end == 20)
    }

    @Test func testJoinedRecognitionCanRecoverTheExpectedBookSentenceAfterASpeechOnlyPrefix() {
        let book = ["「森の奥へ歩いていきました。」", "「校庭の大きな樹の下で茶色い兎を見ました。」"]
        var matcher = BookMatcher(sentences: book)
        _ = matcher.append([cue(0, 3, "森の奥へ歩いていきました")])
        let joined = cue(4, 12, "えっ、そうなの？校庭の大きな木の下で茶色いウサギを見ました。")
        let output = matcher.append([joined], final: true)
        #expect(output.map(\.text) == [book[1]])
        #expect(CueTimeline(output).active(at: 4) == nil)
        #expect(output.last?.end == 12)
    }

    @Test func unrelatedPassageWithSharedWordsProducesNoSubtitle() {
        let book = ["「森の奥へ歩いていきました。」", "校庭の大きな樹の下で野鳥を観察しました。"]
        var matcher = BookMatcher(sentences: book)
        _ = matcher.append([cue(0, 3, "森の奥へ歩いていきました")])
        let unrelated = cue(4, 12, "えっ？校庭の大きな道路を渡って駅まで走ります。")
        #expect(matcher.append([unrelated], final: true).isEmpty)
    }

    @Test func testBriefRepeatedPhraseCannotJumpToAnUnrelatedChapter() {
        var book = (0..<50).map { "ここは第\($0)番目の街です。" }
        book[20] = "「本当？」"
        book[35] = "『本当？』"
        var matcher = BookMatcher(sentences: book)
        let raw = cue(4, 5, "本当")
        #expect(matcher.append([raw], final: true).isEmpty)
    }

    @Test func printedCharactersKeepEstimatedTimesWhenSpeechHasNoTokenClock() throws {
        var matcher = BookMatcher(sentences: ["「山だ。」"])
        let runs = ["山", "だ"].map { SpeechTiming(start: 2, end: 2, text: $0, isEstimated: true) }
        let raw = SubtitleCue(start: 2, end: 4, text: "山だ", timings: runs)
        let printed = try #require(matcher.append([raw], final: true).first)
        let letters = try #require(printed.timings)
        #expect(letters.map(\.text).joined() == "「山だ。」")
        #expect(letters.allSatisfy { $0.isEstimated })
        #expect(letters.first { $0.text == "だ" }?.start == 3)
    }

    @Test func testIdenticalLongPhrasesInDistantChaptersAreAmbiguous() {
        var book = (0..<50).map { "ここは第\($0)番目の街です。" }
        book[20] = "『この窓を静かに閉じてください。』"
        book[40] = "「この窓を静かに閉じてください。」"
        let raw = cue(1, 3, "この窓を静かに閉じてください")
        var matcher = BookMatcher(sentences: book)
        #expect(matcher.append([raw], final: true).isEmpty)
    }

    @Test func oneRecognitionErrorCannotPullTheCursorIntoALaterScene() {
        let opening = "物語はここから始まります。"
        let nearby = "月明かりの庭には誰もいませんでした。"
        let later = "雪明かりの庭には誰もいませんでした。"
        let following = "「それから二人は港まで船を見に行きました。」"
        let intervening = (1...20).map { "第\($0)便の到着をお知らせします。" }
        var matcher = BookMatcher(sentences: [opening, nearby, following] + intervening + [later])
        _ = matcher.append([cue(1, 2, opening)])
        let result = matcher.append([cue(3, 5, later), cue(6, 9, String(following.dropFirst().dropLast()))], final: true)
        #expect(result.map(\.text) == [nearby, following])
    }

    @Test func testSilenceSeparatesPartialSentencesAndFinalFlushesTail() {
        var matcher = BookMatcher(sentences: ["光る窓の向こうには、大きな森があります。"])
        let raw = [cue(1, 2, "光る窓の向こうには"), cue(15, 16, "大きな森があります")]
        #expect(matcher.append(raw, final: true) == [cue(1, 2, "光る窓の向こうには、"), cue(15, 16, "大きな森があります。")])
    }

    @Test func missingQuoteCanUseAShortAnchoredGap() {
        func spoken(_ text: String, from start: Double) -> SubtitleCue {
            let runs = text.enumerated().map { i, c in
                SpeechTiming(start: start + Double(i) * 0.125, end: start + Double(i + 1) * 0.125, text: String(c))
            }
            return SubtitleCue(start: start, end: runs.last!.end, text: text, timings: runs)
        }
        let left = spoken("手を舐めて", from: 10)
        for gap in [2.5, 2.64] {
            var matcher = BookMatcher(sentences: ["手を舐めて「ナー」と鳴きました。"])
            let right = spoken("と鳴きました", from: left.end + gap)
            let result = matcher.append([left, right], final: true)
            let middle = CueTimeline(result).active(at: left.end + 1)
            if gap == 2.5 {
                #expect(middle?.text == "「ナー」")
                #expect(middle?.timings?.allSatisfy { $0.isEstimated } == true)
            } else {
                #expect(middle == nil)
                #expect(result.map(\.text) == ["手を舐めて", "と鳴きました。"])
            }
        }
    }
}
