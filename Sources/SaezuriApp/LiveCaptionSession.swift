import SaezuriCore
import SwiftUI

/// One listening session. Speech can revise a range several times before finalizing it.
@MainActor
final class LiveCaptionSession: ObservableObject {
    @Published private(set) var lines: [SubtitleCue] = []
    @Published private(set) var draftLines: [SubtitleCue] = []
    @Published var status = String(localized: "Preparing live captions…", bundle: .saezuriApp)
    private var finalizedThrough = -Double.infinity
    private let presentation: LiveCaptionPresentation

    init(present: @escaping (String, Bool) -> Void = { _, _ in }) {
        presentation = LiveCaptionPresentation(present: present)
    }

    func receive(_ cues: [SubtitleCue], isFinal: Bool) {
        let current = cues.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.end > finalizedThrough }
        guard let end = current.last?.end else { return }
        let visible = current.compactMap { cue -> SubtitleCue? in
            let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : SubtitleCue(start: cue.start, end: cue.end, text: text)
        }
        if isFinal {
            finalizedThrough = end
            lines.append(contentsOf: visible)
            draftLines.removeAll { $0.start < end }
        } else {
            if let first = draftLines.first, end <= first.start { return }
            draftLines = visible
        }
        presentation.update(finals: isFinal ? visible.map(\.text) : [], drafts: draftLines.map(\.text))
    }

    func stopPresenting() { presentation.stop() }
}

/// The overlay advances through the recognized text independently of Speech's result batches.
@MainActor
private final class LiveCaptionPresentation {
    private let present: (String, Bool) -> Void
    private var finals: [String] = []
    private var drafts: [String] = []
    // Character boundaries of the current caption, relative to finals + drafts.
    private var passed = 0
    private var visibleThrough = 0
    private var lastText = ""
    private var lastWasFinal = false
    private var advanceAfter: ContinuousClock.Instant?
    private var advanceTask: Task<Void, Never>?

    init(present: @escaping (String, Bool) -> Void) { self.present = present }

    func update(finals: [String], drafts: [String]) {
        let stable = self.finals.reduce(0) { $0 + $1.count }
        if visibleThrough > stable {
            let old = Array(self.drafts.joined())
            let new = Array((finals + drafts).joined())
            // Recognition can revise the text and segmentation independently. Anchor to
            // characters so changing a comma or a timestamp cannot rewind an entire clause.
            if !new.starts(with: old.prefix(visibleThrough - stable)) {
                let edits = new.difference(from: old)
                passed = revised(passed, after: stable, edits: edits)
                visibleThrough = revised(visibleThrough, after: stable, edits: edits)
            }
        }
        self.finals.append(contentsOf: finals)
        self.drafts = drafts
        discardPresentedFinals()
        refresh()
    }

    func stop() { advanceTask?.cancel() }

    private func revised(_ boundary: Int, after stable: Int, edits: CollectionDifference<Character>) -> Int {
        guard boundary > stable else { return boundary }
        let original = boundary - stable
        var updated = original
        for case .remove(let index, _, _) in edits.removals where index < original { updated -= 1 }
        for case .insert(let index, _, _) in edits.insertions where index < updated { updated += 1 }
        return stable + updated
    }

    private func discardPresentedFinals() {
        var count = 0
        var remaining = passed
        for line in finals {
            let length = line.count
            guard length <= remaining else { break }
            remaining -= length
            count += 1
        }
        finals.removeFirst(count)
        visibleThrough -= passed - remaining
        passed = remaining
    }

    private func refresh() {
        advanceTask?.cancel()
        advanceTask = nil
        let lines = finals + drafts
        let text = Array(lines.joined())
        guard passed < text.count else {
            advanceAfter = nil
            show("", isFinal: false)
            return
        }
        var end = 0
        for line in lines {
            end += line.count
            if end > passed && end >= visibleThrough { break }
        }
        let current = String(text[passed..<end])
        let now = ContinuousClock.now
        // Give newly displayed words time to be read, including lines received in a single batch.
        let deadline = current != lastText ? now.advanced(by: .milliseconds(650))
            : advanceAfter ?? now.advanced(by: .milliseconds(650))
        if end < text.count, now >= deadline {
            passed = end
            visibleThrough = end
            advanceAfter = nil
            discardPresentedFinals()
            refresh()
            return
        }
        advanceAfter = deadline
        visibleThrough = end
        show(current, isFinal: end == text.count && drafts.isEmpty)
        if end < text.count {
            advanceTask = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.refresh()
            }
        }
    }

    private func show(_ text: String, isFinal: Bool) {
        guard text != lastText || isFinal != lastWasFinal else { return }
        lastText = text
        lastWasFinal = isFinal
        present(text, isFinal)
    }
}
