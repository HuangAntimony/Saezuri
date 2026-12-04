import Foundation

/// Follows narration through a book. Only complete, supported EPUB sentences
/// replace the recognition text. Emitted cues are never revised.
public struct BookMatcher {
    private struct Sentence {
        let text: String
        let letters: [UInt32]
    }

    private struct Gram: Hashable {
        let a, b, c: UInt32
        init(_ letters: [UInt32], _ i: Int) {
            a = letters[i]
            b = letters[i + 1]
            c = letters[i + 2]
        }
    }

    private struct Location {
        let sentence, offset: Int
    }

    private struct Candidate: Hashable {
        let sentence, start: Int
    }

    private struct Match {
        let candidate: Candidate
        let length: Int
        let score: Double
    }

    private struct Speech {
        let cue: SubtitleCue
        let raw: [Character]
        let letters: [UInt32]
        // Index of each normalized character in the unmodified recognition string.
        let positions: [Int]

        init(_ cue: SubtitleCue) {
            self.cue = cue
            raw = Array(cue.text)
            var letters: [UInt32] = []
            var positions: [Int] = []
            for (i, c) in raw.enumerated() {
                let units = BookMatcher.normalize(String(c))
                letters.append(contentsOf: units)
                positions.append(contentsOf: repeatElement(i, count: units.count))
            }
            self.letters = letters
            self.positions = positions
        }

        func split(after count: Int) -> (SubtitleCue, Speech?) {
            guard count < letters.count else { return (cue, nil) }
            var boundary = positions[count]
            while boundary > 0 && "「『（【〈《“‘".contains(raw[boundary - 1]) {
                boundary -= 1
            }
            let time = cue.start + (cue.end - cue.start) * Double(boundary) / Double(raw.count)
            let head = SubtitleCue(start: cue.start, end: time, text: String(raw[..<boundary]))
            let tail = SubtitleCue(start: time, end: cue.end, text: String(raw[boundary...]))
            return (head, Speech(tail))
        }
    }

    private let book: [Sentence]
    private let index: [Gram: [Location]]
    private var nextSentence = 0
    private var hasMatch = false
    private var pending: [Speech] = []

    struct Checkpoint: Codable {
        let nextSentence: Int
        let hasMatch: Bool
        let pending: [SubtitleCue]
    }

    var checkpoint: Checkpoint {
        Checkpoint(nextSentence: nextSentence, hasMatch: hasMatch, pending: pending.map(\.cue))
    }

    mutating func restore(_ state: Checkpoint) -> Bool {
        guard (0...book.count).contains(state.nextSentence) else { return false }
        nextSentence = state.nextSentence
        hasMatch = state.hasMatch
        pending = state.pending.map(Speech.init)
        return true
    }

    public init(sentences: [String]) {
        book = sentences.compactMap {
            let letters = Self.normalize($0)
            return letters.isEmpty ? nil : Sentence(text: $0, letters: letters)
        }
        var index: [Gram: [Location]] = [:]
        for (n, sentence) in book.enumerated() where sentence.letters.count >= 3 {
            for offset in 0...(sentence.letters.count - 3) {
                index[Gram(sentence.letters, offset), default: []].append(Location(sentence: n, offset: offset))
            }
        }
        self.index = index
    }

    public mutating func append(_ batch: [SubtitleCue], final: Bool = false) -> [SubtitleCue] {
        guard !book.isEmpty else { return batch }
        var emitted: [SubtitleCue] = []
        // Feed a cue at a time so a replay of saved recognition and live callbacks
        // produce the same matches regardless of how the caller groups the cues.
        for cue in batch {
            pending.append(Speech(cue))
            drain(final: false, into: &emitted)
        }
        if final { drain(final: true, into: &emitted) }
        return emitted
    }

    private mutating func drain(final: Bool, into output: inout [SubtitleCue]) {
        while let first = pending.first {
            if first.letters.isEmpty || nextSentence == book.count {
                output.append(pending.removeFirst().cue)
                continue
            }
            // Avoid combining words across a long stretch of silence.
            var contiguous = 1
            while contiguous < pending.count && pending[contiguous].cue.start - pending[contiguous-1].cue.end <= 2.5 {
                contiguous += 1
            }
            let fragments = pending.prefix(contiguous)
            let speech = fragments.flatMap(\.letters)
            // Compatibility normalization can expand one glyph into several
            // letters. Split only between original graphemes when timing cues.
            var insideGlyph = Set<Int>()
            var offset = 0
            for fragment in fragments {
                for i in fragment.positions.indices.dropFirst() where fragment.positions[i] == fragment.positions[i - 1] {
                    insideGlyph.insert(offset + i)
                }
                offset += fragment.letters.count
            }
            if let match = bestMatch(speech, firstLength: first.letters.count, insideGlyph: insideGlyph) {
                if match.candidate.start > 0 {
                    output.append(contentsOf: consume(match.candidate.start))
                }
                let parts = consume(match.length)
                output.append(SubtitleCue(start: parts[0].start, end: parts[parts.count - 1].end,
                                          text: book[match.candidate.sentence].text))
                nextSentence = match.candidate.sentence + 1
                hasMatch = true
            } else if final || contiguous < pending.count || pending.count >= 5 || speech.count >= 180 ||
                        ((pending.last?.cue.end ?? first.cue.end) - first.cue.start > 28) {
                output.append(pending.removeFirst().cue)
            } else {
                break
            }
        }
    }

    /// Return unmodified recognition fragments and advance the pending timeline.
    private mutating func consume(_ length: Int) -> [SubtitleCue] {
        var remaining = length
        var result: [SubtitleCue] = []
        while remaining > 0 {
            let part = pending.removeFirst()
            let taken = min(remaining, part.letters.count)
            let (head, tail) = part.split(after: taken)
            result.append(head)
            if let tail { pending.insert(tail, at: 0) }
            remaining -= taken
        }
        return result
    }

    private static func normalize(_ text: String) -> [UInt32] {
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        return folded.unicodeScalars.compactMap { scalar in
            guard CharacterSet.alphanumerics.contains(scalar) else { return nil }
            let value = scalar.value
            return (0x30A1...0x30F6).contains(value) ? value - 0x60 : value
        }
    }

    private func bestMatch(_ speech: [UInt32], firstLength: Int, insideGlyph: Set<Int>) -> Match? {
        var votes: [Candidate: Int] = [:]
        var distinctive = Set<Candidate>()
        let nearbyEnd = min(book.count, nextSentence + 9)
        for n in nextSentence..<nearbyEnd {
            votes[Candidate(sentence: n, start: 0)] = 0
        }

        // A rare trigram identifies a possible book sentence and where it starts
        // in the recognized audio. The edit check below verifies the whole sentence.
        if speech.count >= 3 {
            for i in 0...min(speech.count - 3, firstLength + 64) {
                guard let locations = index[Gram(speech, i)], locations.count <= 24 else { continue }
                for loc in locations where loc.sentence >= nextSentence {
                    let start = max(0, i - loc.offset)
                    if start < firstLength {
                        let candidate = Candidate(sentence: loc.sentence, start: start)
                        votes[candidate, default: 0] += 1
                        if locations.count == 1 { distinctive.insert(candidate) }
                    }
                }
            }
        }

        let ranked = votes.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            if $0.key.start != $1.key.start { return $0.key.start < $1.key.start }
            return $0.key.sentence < $1.key.sentence
        }
        var candidates = Set(ranked.prefix(16).map(\.key))
        for n in nextSentence..<nearbyEnd { candidates.insert(Candidate(sentence: n, start: 0)) }
        var best: Match?
        for candidate in candidates {
            let n = candidate.sentence, start = candidate.start
            if insideGlyph.contains(start) { continue }
            let target = book[n].letters
            let distance = n - nextSentence
            let votesForCandidate = votes[candidate, default: 0]
            let far = distance >= 9
            if far && (target.count < 10 || votesForCandidate < 3 || !distinctive.contains(candidate)) { continue }
            // Short lines recur throughout most novels. Only trust them in established order.
            if target.count <= 4 && !(hasMatch && distance == 0 && start == 0) { continue }
            if start > 0 && (target.count < 7 || votesForCandidate < 2) { continue }
            let threshold: Double
            if target.count <= 4 { threshold = 1 }
            else if start > 0 && hasMatch && distance <= 1 && target.count >= 10 && distinctive.contains(candidate) {
                // One recognition cue can contain an extra spoken phrase followed by
                // the expected sentence. A unique book anchor identifies that restart.
                threshold = 0.70
            } else if far || start > 0 { threshold = 0.85 }
            else if distance > 2 || !hasMatch { threshold = 0.77 }
            else { threshold = 0.70 }
            guard let span = matchingPrefix(target, speech: speech, start: start, threshold: threshold),
                  !insideGlyph.contains(start + span.length) else { continue }
            // Prefer an earlier reliable sentence. Slight spelling differences
            // should not cause a later exact sentence to swallow the preceding cue.
            let score = span.similarity - min(0.35, Double(start) * 0.026)
                        - min(0.13, Double(distance) * 0.015)
            let match = Match(candidate: candidate, length: span.length, score: score)
            if let previous = best {
                if score > previous.score || (score == previous.score &&
                    (start < previous.candidate.start || (start == previous.candidate.start && n < previous.candidate.sentence))) {
                    best = match
                }
            } else { best = match }
        }
        return best
    }

    /// Compute edit distance from one complete book sentence to a prefix of the
    /// recognition stream. Trying nearby end positions accommodates ASR insertions.
    private func matchingPrefix(_ text: [UInt32], speech: [UInt32], start: Int, threshold: Double)
        -> (length: Int, similarity: Double)? {
        let count = text.count
        let budget = Int((Double(count) * (1 - threshold) + 0.00001).rounded(.down))
        let limit = min(speech.count - start, count + budget)
        guard limit >= count - budget else { return nil }
        if count <= limit && speech[start..<(start + count)].elementsEqual(text) { return (count, 1) }
        guard budget > 0 else { return nil }
        var previous = Array(0...limit)
        var current = Array(repeating: budget + 1, count: limit + 1)
        for i in 1...count {
            let lower = max(1, i - budget), upper = min(limit, i + budget)
            current[0] = i
            if lower > 1 { current[lower - 1] = budget + 1 }
            var minimum = current[0]
            for j in lower...upper {
                current[j] = min(previous[j] + 1, current[j-1] + 1,
                                 previous[j-1] + (text[i-1] == speech[start+j-1] ? 0 : 1))
                minimum = min(minimum, current[j])
            }
            if upper < limit { current[upper+1] = budget + 1 }
            if minimum > budget { return nil }
            swap(&previous, &current)
        }
        let end = (max(1,count-budget)...limit).min {
            if previous[$0] != previous[$1] { return previous[$0] < previous[$1] }
            return abs($0-count) < abs($1-count)
        }!
        guard previous[end] <= budget else { return nil }
        // A truncated recognition batch may be an exact prefix of a longer sentence.
        // Wait for its ending before publishing an approximate completion.
        if end == speech.count - start && end < count &&
            text.prefix(end).elementsEqual(speech[start...]) { return nil }
        return (end, 1 - Double(previous[end]) / Double(count))
    }
}
