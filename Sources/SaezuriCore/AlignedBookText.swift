import Foundation

struct CharacterHit {
    let speech: Int
    let exact: Bool
}

struct SpokenLetter {
    let value: UInt32
    let cue: Int
    let start: Double
    let end: Double
    let observed: Bool
    var hasToken: Bool = true

    var hasValidTime: Bool { start.isFinite && end.isFinite && start >= 0 && end >= start }
}

struct BookSpan {
    let cue: SubtitleCue
    let speechRange: Range<Int>
}

struct AlignedBookText {
    struct Piece {
        let start: Int
        let end: Int
        let text: String
    }

    let letters: [UInt32]
    let pieces: [Piece]
    /// Exclusive offsets in the normalized book, before splitting sentences at quotes and commas.
    let sentenceEnds: Set<Int>

    private static let openers: Set<Character> = Set("「『（【“‘")
    private static let stops: Set<Character> = Set("。！？!?…」』）】”’").union(openers)
    private static let commas: Set<Character> = Set("、,，─")

    init(sentences: [String]) {
        var letters: [UInt32] = [], pieces: [Piece] = [], ends: Set<Int> = []
        for sentence in sentences {
            let raw = Array(sentence)
            var glyphs: [(raw: Int, start: Int)] = []
            for (index, character) in raw.enumerated() {
                let units = Self.units(character)
                if !units.isEmpty {
                    glyphs.append((index, letters.count))
                    letters.append(contentsOf: units)
                }
            }
            guard let first = glyphs.first else { continue }
            var rawStart = 0, letterStart = first.start
            for i in glyphs.indices {
                let next = i + 1 < glyphs.count ? glyphs[i + 1] : (raw: raw.count, start: letters.count)
                let gap = raw[(glyphs[i].raw + 1)..<next.raw]
                let last = i + 1 == glyphs.count
                // Keep a one-character tail with its comma clause.
                let clause = next.start - letterStart >= 2 && i + 2 < glyphs.count &&
                    gap.contains(where: Self.commas.contains) &&
                    !raw[(next.raw + 1)..<glyphs[i + 2].raw].contains(where: Self.stops.contains)
                if last || clause || gap.contains(where: Self.stops.contains) {
                    // Opening quotes belong to the following piece; closing quotes to this one.
                    let cut = last ? raw.count : (gap.firstIndex(where: Self.openers.contains) ?? next.raw)
                    pieces.append(Piece(start: letterStart, end: next.start, text: String(raw[rawStart..<cut])))
                    rawStart = cut
                    letterStart = next.start
                }
            }
            ends.insert(letters.count)
        }
        self.letters = letters
        self.pieces = pieces
        sentenceEnds = ends
    }

    static func units(_ character: Character) -> [UInt32] {
        let folded = String(character).precomposedStringWithCompatibilityMapping.lowercased()
        return folded.unicodeScalars.compactMap { scalar in
            let value = scalar.value
            guard CharacterSet.alphanumerics.contains(scalar) || value == 0x25CB || value == 0x25EF else { return nil }
            return (0x30A1...0x30F6).contains(value) ? value - 0x60 : value
        }
    }

    func render(_ index: Int, hits: [Int: CharacterHit], spoken: [SpokenLetter], previousEnd: Double?) -> BookSpan? {
        guard pieces.indices.contains(index) else { return nil }
        let piece = pieces[index]
        let range = piece.start..<piece.end
        func validHit(_ offset: Int) -> CharacterHit? {
            guard let hit = hits[offset], spoken.indices.contains(hit.speech), spoken[hit.speech].hasValidTime else { return nil }
            return hit
        }
        let timed = range.filter { validHit($0) != nil }
        let local = timed.filter { hits[$0]?.exact == true }.count
        // At a streaming frontier the rest of the book has no hits yet.
        if local * 4 < range.count * 3 {
            let window = max(0, piece.start - 20)..<min(letters.count, piece.end + 20)
            let exact = window.reduce(0) { $0 + (validHit($1)?.exact == true ? 1 : 0) }
            guard exact * 4 >= window.count else { return nil }
            // A shared opening can anchor two otherwise unrelated long passages. Without
            // matching neighbors, require two thirds of this piece to agree with the speech.
            if range.count >= 8 && local * 3 < range.count * 2 && exact - local < 6 { return nil }
        }
        func interpolate() -> BookSpan? {
            guard range.count <= 8, let left = validHit(piece.start - 1), let right = validHit(piece.end),
                  left.speech < right.speech else { return nil }
            let before = spoken[left.speech], after = spoken[right.speech]
            // Hoshi measures this gap on the two adjacent tokens, before adding display padding.
            let gap = after.start - before.end
            guard gap > 0, gap <= 2.5 else { return nil }
            let start = max(previousEnd ?? 0, before.end + (before.observed ? 0.3 : 0))
            guard after.start > start, after.start - start <= 1 + 0.7 * Double(range.count) else { return nil }
            let timings = before.hasToken || after.hasToken
                ? projectedTimings(piece, range: range, hits: [:], spoken: spoken, start: start, end: after.start) : nil
            let cue = SubtitleCue(start: start, end: after.start, text: piece.text, timings: timings)
            return BookSpan(cue: cue, speechRange: right.speech..<right.speech)
        }
        guard !timed.isEmpty else { return interpolate() }

        func at(_ i: Int) -> SpokenLetter { spoken[hits[timed[i]]!.speech] }
        var first = 0, last = timed.count - 1
        func span() -> BookSpan? {
            let head = at(first), tail = at(last)
            var start = head.start
            if head.observed {
                if first < last && at(first + 1).start - head.end > 0.5 {
                    start = at(first + 1).start
                } else {
                    // Apple frequently assigns a whole preceding pause to the first spoken character.
                    start = max(start, head.end - 0.15)
                }
                start = max(0, start - 0.2)
            }
            let lower = timed[first] - piece.start > 12 ? timed[first] : piece.start
            let upper = piece.end - timed[last] - 1 > 12 ? timed[last] + 1 : piece.end
            guard hits[timed[first]]!.speech <= hits[timed[last]]!.speech, tail.end > start,
                  !head.observed || tail.end - start <= 1 + 0.7 * Double(upper - lower) else { return nil }
            let end = tail.end + (tail.observed ? 0.3 : 0)
            let kept = lower..<upper
            let hasTokens = timed[first...last].contains { spoken[hits[$0]!.speech].hasToken }
            let timings = hasTokens || kept != range
                ? projectedTimings(piece, range: kept, hits: hits, spoken: spoken, start: start, end: end) : nil
            let text = kept == range ? piece.text : timings!.map(\.text).joined()
            let cue = SubtitleCue(start: start, end: end, text: text, timings: hasTokens ? timings : nil)
            let speech = hits[timed[first]]!.speech..<(hits[timed[last]]!.speech + 1)
            return BookSpan(cue: cue, speechRange: speech)
        }
        if let result = span() { return result }
        // A spurious word at either edge of a match can bridge several seconds of silence.
        while first < last && at(first + 1).start - at(first).end > 0.5 { first += 1 }
        while last > first && at(last).start - at(last - 1).end > 0.5 { last -= 1 }
        return span() ?? interpolate()
    }

    /// Preserve each printed grapheme. Punctuation and missing EPUB characters receive times
    /// between their neighbors; several characters from the same Speech run share its bounds.
    private func projectedTimings(_ piece: Piece, range: Range<Int>, hits: [Int: CharacterHit],
                                  spoken: [SpokenLetter], start: Double, end: Double) -> [SpeechTiming] {
        var output: [SpeechTiming] = []
        var pending: [Character] = []
        var offset = piece.start
        func fill(until next: Double) {
            let from = output.last?.end ?? start, duration = max(0, next - from)
            let count = Double(pending.count)
            for (i, character) in pending.enumerated() {
                output.append(SpeechTiming(start: from + duration * Double(i) / count,
                                           end: from + duration * Double(i + 1) / count,
                                           text: String(character), isEstimated: true))
            }
            pending.removeAll(keepingCapacity: true)
        }
        for c in piece.text {
            let count = Self.units(c).count
            let units = offset..<(offset + count)
            offset += count
            if count == 0 {
                if (units.lowerBound > range.lowerBound || range.lowerBound == piece.start) &&
                    (units.lowerBound < range.upperBound || range.upperBound == piece.end) { pending.append(c) }
                continue
            }
            guard units.overlaps(range) else { continue }
            let matched = units.compactMap { hits[$0] }.filter {
                spoken.indices.contains($0.speech) && spoken[$0.speech].hasValidTime
            }
            guard let first = matched.first, let last = matched.last else {
                pending.append(c)
                continue
            }
            let head = spoken[first.speech], tail = spoken[last.speech]
            let lower = min(end, max(start, head.start))
            let upper = min(end, max(lower, tail.end))
            fill(until: lower)
            let observed = matched.count == units.count && matched.allSatisfy { $0.exact && spoken[$0.speech].observed }
            output.append(SpeechTiming(start: lower, end: upper, text: String(c), isEstimated: !observed))
        }
        fill(until: end)
        return output
    }
}
