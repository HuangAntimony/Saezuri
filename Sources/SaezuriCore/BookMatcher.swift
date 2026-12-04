import Foundation

/// Incremental counterpart of Hoshi Reader's EPUB-anchored character alignment.
/// An EPUB character is assigned an audio time before any subtitle text is emitted.
public struct BookMatcher {
    private let book: AlignedBookText
    private let probes: [[UInt32]: [Int]]
    private var nextPiece = 0
    private var pending: [SpeechFragment] = []
    private var pendingCount = 0
    private var held: SubtitleCue?

    struct Checkpoint: Codable {
        let nextPiece: Int
        let pending: [SubtitleCue]
        let held: SubtitleCue?
    }

    var checkpoint: Checkpoint {
        Checkpoint(nextPiece: nextPiece, pending: pending.map(\.cue), held: held)
    }

    mutating func restore(_ state: Checkpoint) -> Bool {
        guard (0...book.pieces.count).contains(state.nextPiece) else { return false }
        nextPiece = state.nextPiece
        pending = state.pending.map(SpeechFragment.init)
        pendingCount = pending.reduce(0) { $0 + $1.letters.count }
        held = state.held
        return true
    }

    public init(sentences: [String]) {
        book = AlignedBookText(sentences: sentences)
        var index: [[UInt32]: [Int]] = [:]
        if book.letters.count >= Self.probeSize {
            for i in 0...book.letters.count - Self.probeSize {
                index[Array(book.letters[i..<i + Self.probeSize]), default: []].append(i)
            }
        }
        probes = index
    }

    private static let probeSize = 12
    private static let blockSize = 2000

    public mutating func append(_ batch: [SubtitleCue], final: Bool = false) -> [SubtitleCue] {
        var ready: [SubtitleCue] = []
        for cue in batch {
            let part = SpeechFragment(cue)
            pending.append(part)
            pendingCount += part.letters.count
            // An exact, complete EPUB sentence needs no following context. Otherwise keep
            // a look-ahead so a trailing ASR fragment can still finish the current passage.
            if exactSentence() {
                drain(all: true, into: &ready)
            } else if pending.count >= 12 || pendingCount >= 320 {
                drain(all: false, into: &ready)
            }
        }
        if final {
            drain(all: true, into: &ready)
            if let held { ready.append(held); self.held = nil }
        }
        return ready
    }

    private func exactSentence() -> Bool {
        guard nextPiece < book.pieces.count, pendingCount > 0 else { return false }
        let start = book.pieces[nextPiece].start
        let end = start + pendingCount
        guard book.sentenceEnds.contains(end) else { return false }
        return pending.lazy.flatMap(\.letters).lazy.map(\.value).elementsEqual(book.letters[start..<end])
    }

    private mutating func drain(all: Bool, into output: inout [SubtitleCue]) {
        guard !pending.isEmpty else { return }
        var speech: [SpokenLetter] = []
        var boundaries = [0]
        for (index, fragment) in pending.enumerated() {
            speech += fragment.letters.map { l in
                SpokenLetter(value: l.value, cue: index, raw: l.raw, start: l.start, end: l.end,
                             observed: l.observed, hasToken: l.hasToken)
            }
            boundaries.append(speech.count)
        }
        var count = all ? pending.count : max(1, pending.count - 3)
        let hits = alignment(speech.map(\.value))
        var spans: [(piece: Int, span: BookSpan)] = []
        if let last = hits.keys.max() {
            var index = nextPiece
            if let first = hits.keys.min() {
                // Skip chapters the recording omitted without scanning their punctuation.
                var hi = book.pieces.count
                while index < hi {
                    let mid = (index + hi) / 2
                    if book.pieces[mid].end <= first { index = mid + 1 } else { hi = mid }
                }
            }
            while index < book.pieces.count && book.pieces[index].start <= last {
                if let span = book.render(index, hits: hits, spoken: speech, previousEnd: spans.last?.span.cue.end),
                   span.speechRange.lowerBound >= (spans.last?.span.speechRange.upperBound ?? 0) {
                    spans.append((index, span))
                }
                index += 1
            }
        }
        if !all {
            for (_, span) in spans where span.speechRange.contains(boundaries[count]) && !span.speechRange.isEmpty {
                let first = speech[span.speechRange.lowerBound].cue
                if first > 0 { count = first }
                else { count = speech[span.speechRange.upperBound - 1].cue + 1 }
                break
            }
        }
        let end = boundaries[count]
        var position = 0
        var batch: [SubtitleCue] = []
        for (piece, span) in spans where span.speechRange.upperBound <= end {
            // Empty ranges represent a short book-only passage timed between its neighbours.
            guard span.speechRange.lowerBound >= position else { continue }
            batch += fallback(position..<span.speechRange.lowerBound, boundaries: boundaries, limit: count)
            batch.append(span.cue)
            position = span.speechRange.upperBound
            nextPiece = piece + 1
        }
        batch += fallback(position..<end, boundaries: boundaries, limit: count)
        // Nonlexical utterances do not participate in the character diff.
        for fragment in pending.prefix(count) where fragment.letters.isEmpty { batch.append(fragment.cue) }
        batch.sort { $0.start < $1.start }
        for cue in batch { publish(cue, into: &output) }
        pending.removeFirst(count)
        pendingCount -= end
    }

    private func fallback(_ range: Range<Int>, boundaries: [Int], limit: Int) -> [SubtitleCue] {
        guard !range.isEmpty else { return [] }
        var result: [SubtitleCue] = []
        for i in 0..<limit {
            let lo = max(boundaries[i], range.lowerBound), hi = min(boundaries[i + 1], range.upperBound)
            if lo < hi, let cue = pending[i].slice((lo - boundaries[i])..<(hi - boundaries[i])) {
                result.append(cue)
            }
        }
        return result
    }

    private mutating func publish(_ cue: SubtitleCue, into output: inout [SubtitleCue]) {
        // A fallback can contain part of a longer Speech token. Bound the displayed
        // fragment to its cue; the transcript cache retains the original token range.
        var current = Self.clipped(cue, start: cue.start, end: cue.end)
        if let previous = held {
            // Adjacent book segments can share a single timed recognizer token.
            if current.start <= previous.start && current.end > previous.start {
                let split = (previous.start + min(previous.end, current.end)) / 2
                current = Self.clipped(current, start: split, end: current.end)
            }
            let end = min(current.start, previous.end)
            if end > previous.start {
                output.append(Self.clipped(previous, start: previous.start, end: end))
            }
            held = nil
        }
        if current.timings == nil { output.append(current) }
        else { held = current }
    }

    private static func clipped(_ cue: SubtitleCue, start: Double, end: Double) -> SubtitleCue {
        guard start != cue.start || end != cue.end ||
                cue.timings?.contains(where: { $0.start < start || $0.end > end }) == true else { return cue }
        let times = cue.timings?.map { run in
            SpeechTiming(start: min(end, max(start, run.start)), end: min(end, max(start, run.end)),
                         text: run.text, isEstimated: run.isEstimated, originalText: run.originalText)
        }
        return SubtitleCue(start: start, end: end, text: cue.text, timings: times)
    }

    private struct Anchor { let speech: Int; let book: Int }

    private func anchors(_ speech: [UInt32], from start: Int) -> [Anchor] {
        let size = Self.probeSize
        guard speech.count >= size else { return [] }
        var result: [Anchor] = []
        var i = 0, cursor = start, speechCursor = 0
        while i <= speech.count - size {
            if let offsets = probes[Array(speech[i..<i + size])] {
                // After locating the reading, Hoshi bounds each probe by the previous
                // anchor. A transcription error can coincidentally quote a later chapter.
                let limit = cursor == 0 ? book.letters.count : cursor + Self.blockSize + speech.count
                let near = offsets.filter { $0 >= cursor && $0 < limit }
                if near.count == 1, let found = near.first,
                   found <= cursor + (i - speechCursor) + 64 || corroborated(speech, at: i, bookOffset: found) {
                    result.append(Anchor(speech: i, book: found))
                    cursor = found + size
                    i += size
                    speechCursor = i
                    continue
                }
            }
            i += 1
        }
        return result
    }

    // A lone exact quote can recur further ahead with slightly different spelling.
    // Require independent text beyond the quote before skipping a stretch of the EPUB.
    private func corroborated(_ speech: [UInt32], at index: Int, bookOffset: Int) -> Bool {
        let first = index + 3 * Self.probeSize
        let last = min(speech.count - Self.probeSize, index + 160)
        guard first <= last else { return false }
        for next in stride(from: first, through: last, by: 3) {
            let expected = bookOffset + next - index
            if let positions = probes[Array(speech[next..<next + Self.probeSize])],
               positions.contains(where: { abs($0 - expected) <= 24 }) { return true }
        }
        return false
    }

    private func alignment(_ speech: [UInt32]) -> [Int: CharacterHit] {
        guard !speech.isEmpty, nextPiece < book.pieces.count else { return [:] }
        var s = 0, b = book.pieces[nextPiece].start
        var hits: [Int: CharacterHit] = [:]
        for anchor in anchors(speech, from: b) {
            // Only compare the bounded neighbourhood of a distant resynchronization.
            let lower = max(b, anchor.book - (anchor.speech - s) - 32)
            assign(speech, s..<anchor.speech, book: lower..<anchor.book, hits: &hits)
            for offset in 0..<Self.probeSize {
                hits[anchor.book + offset] = CharacterHit(speech: anchor.speech + offset, exact: true)
            }
            s = anchor.speech + Self.probeSize
            b = anchor.book + Self.probeSize
        }
        if s < speech.count && b < book.letters.count {
            let length = min(speech.count - s, Self.blockSize)
            let upper = min(book.letters.count, b + length + 32)
            // The live right edge has no future anchor. Free trailing book characters
            // must not pull the last few spoken letters into an as-yet-unread sentence.
            let written = book.letters[b..<upper]
            let spoken = speech[s..<s + length]
            let end = Self.closestPrefix(spoken, in: written)
            assign(speech, spoken.indices, book: b..<b + end, hits: &hits)
        }
        return hits
    }

    private static func closestPrefix(_ speech: ArraySlice<UInt32>, in book: ArraySlice<UInt32>) -> Int {
        var previous = Array(0...book.count)
        var current = previous
        for (i, character) in speech.enumerated() {
            current[0] = i + 1
            for (j, written) in book.enumerated() {
                current[j+1] = min(current[j] + 1, previous[j+1] + 1, previous[j] + (character == written ? 0 : 1))
            }
            swap(&current, &previous)
        }
        return previous.indices.min { l, r in
            previous[l] == previous[r] ? abs(l - speech.count) < abs(r - speech.count) : previous[l] < previous[r]
        } ?? 0
    }

    private func assign(_ speech: [UInt32], _ spoken: Range<Int>, book written: Range<Int>, hits: inout [Int: CharacterHit]) {
        guard !spoken.isEmpty && !written.isEmpty else { return }
        let difference = book.letters[written].difference(from: speech[spoken])
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var s = 0, b = 0
        while s < spoken.count && b < written.count {
            let omission = removed.contains(s), addition = inserted.contains(b)
            if omission == addition {
                hits[written.lowerBound + b] = CharacterHit(speech: spoken.lowerBound + s, exact: !omission)
                s += 1
                b += 1
            } else if omission { s += 1 }
            else { b += 1 }
        }
    }
}

private struct SpeechFragment {
    let cue: SubtitleCue
    let raw: [Character]
    let letters: [SpokenLetter]

    init(_ cue: SubtitleCue) {
        self.cue = cue
        let raw = Array(cue.text)
        self.raw = raw
        let runs = cue.timings ?? []
        let hasMeasuredTime = runs.contains { !$0.isEstimated && $0.end > $0.start }
        var letters: [SpokenLetter] = []
        var token = 0, tokenEnd = runs.first?.text.count ?? 0
        let duration = cue.end - cue.start
        let units = raw.map(AlignedBookText.units)
        let lexical = raw.indices.filter { !units[$0].isEmpty }
        for (n, i) in lexical.enumerated() {
            while token < runs.count && i >= tokenEnd {
                token += 1
                if token < runs.count { tokenEnd += runs[token].text.count }
            }
            let timing = token < runs.count ? runs[token] : nil
            let clock = hasMeasuredTime ? timing : nil
            let start = clock?.start ?? (cue.start + duration * Double(n == 0 ? 0 : i) / Double(raw.count))
            let next = n + 1 == lexical.count ? raw.count : lexical[n + 1]
            let end = clock?.end ?? (cue.start + duration * Double(next) / Double(raw.count))
            let observed = clock.map { !$0.isEstimated && $0.end > $0.start } ?? false
            for value in units[i] {
                letters.append(SpokenLetter(value: value, cue: 0, raw: i, start: start, end: end,
                                            observed: observed, hasToken: timing != nil))
            }
        }
        self.letters = letters
    }

    func slice(_ range: Range<Int>) -> SubtitleCue? {
        if range == letters.indices { return cue }
        func boundary(_ index: Int) -> Int {
            guard index < letters.count else { return raw.count }
            if index == 0 { return 0 }
            var at = letters[index].raw
            while at > 0 && "「『（【〈《“‘".contains(raw[at-1]) { at -= 1 }
            return at
        }
        let lo = boundary(range.lowerBound), hi = boundary(range.upperBound)
        guard lo < hi else { return nil } // Several normalized letters may share one printed grapheme.
        let start = lo == 0 ? cue.start : letters[range.lowerBound].start
        var end = hi == raw.count ? cue.end : letters[range.upperBound].start
        if end <= start { end = letters[range.upperBound - 1].end }
        guard end > start else { return nil }
        var offset = 0
        let runs = cue.timings?.compactMap { run -> SpeechTiming? in
            let text = Array(run.text)
            defer { offset += text.count }
            let left = max(lo - offset, 0), right = min(hi - offset, text.count)
            return left < right ? run.fragment(String(text[left..<right])) : nil
        }
        return SubtitleCue(start: start, end: end, text: String(raw[lo..<hi]), timings: runs)
    }
}
