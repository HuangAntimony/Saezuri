import Testing
@testable import SaezuriCore

struct AlignedBookTextTests {
    @Test func quoteBoundariesRetainOriginalPunctuation() throws {
        let source = AlignedBookText(sentences: ["舐めて「ナー」と鳴きました。", "上目づかいは女の武器だなんて、プレイガールのつもりかしら？"])
        #expect(source.pieces.map(\.text) == ["舐めて", "「ナー」", "と鳴きました。", "上目づかいは女の武器だなんて、", "プレイガールのつもりかしら？"])
        try #require(source.pieces.count == 5)
        #expect(source.sentenceEnds == [source.pieces[2].end, source.pieces[4].end])
    }

    @Test func longFirstNativeRunEndsNearTheTrueOnset() throws {
        let source = AlignedBookText(sentences: ["「上目づかい」"])
        let clock = [7841.70, 7843.32, 7843.50, 7843.68, 7843.86, 7843.98]
        let speech = source.letters.enumerated().map { index, value in
            SpokenLetter(value: value, cue: 0, raw: index, start: clock[index], end: clock[index + 1], observed: true)
        }
        let hits = Dictionary(uniqueKeysWithValues: speech.indices.map { ($0, CharacterHit(speech: $0, exact: true)) })
        let span = try #require(source.render(0, hits: hits, spoken: speech, previousEnd: nil))
        #expect(abs(span.cue.start - 7842.970) < 0.001)
        #expect(span.speechRange == 0..<5)
        let times = try #require(span.cue.timings)
        #expect(times.map(\.text).joined() == span.cue.text)
        let first = try #require(times.first { $0.text == "上" })
        #expect(first.start >= span.cue.start && first.end == 7843.32)
        #expect(times.first?.isEstimated == true)
    }

    @Test func missingShortQuoteUsesOnlyTheGapBetweenAnchoredWords() throws {
        let source = AlignedBookText(sentences: ["手を舐めて「ナー」と鳴きました。"])
        let missing = source.pieces[1]
        let gap = missing.start..<missing.end
        var hits: [Int: CharacterHit] = [:], spoken: [SpokenLetter] = []
        for (i, value) in source.letters.enumerated() where !gap.contains(i) {
            let start = i < gap.lowerBound ? Double(i) * 0.2 : 2.5 + Double(i - gap.upperBound) * 0.2
            hits[i] = CharacterHit(speech: spoken.count, exact: true)
            spoken.append(SpokenLetter(value: value, cue: 0, raw: i, start: start, end: start + 0.2, observed: true))
        }
        let quote = try #require(source.render(1, hits: hits, spoken: spoken, previousEnd: 1.4))
        #expect(quote.cue.start == 1.4 && quote.cue.end == 2.5)
        #expect(quote.cue.text == "「ナー」")
        #expect(quote.speechRange.isEmpty)
        #expect(quote.cue.timings?.allSatisfy(\.isEstimated) == true)
    }

    @Test func anInvalidClockCannotTimeABookPiece() {
        let source = AlignedBookText(sentences: ["猫。"])
        let invalid = SpokenLetter(value: source.letters[0], cue: 0, raw: 0, start: .nan, end: 1, observed: true)
        #expect(source.render(0, hits: [0: CharacterHit(speech: 0, exact: true)],
                              spoken: [invalid], previousEnd: nil) == nil)
    }
}
