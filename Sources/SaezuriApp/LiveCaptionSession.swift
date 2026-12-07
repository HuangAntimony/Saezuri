import SaezuriCore
import SwiftUI

/// One listening session. Speech can revise a range several times before finalizing it.
@MainActor
final class LiveCaptionSession: ObservableObject {
    @Published private(set) var lines: [SubtitleCue] = []
    @Published private(set) var draftLines: [SubtitleCue] = []
    @Published var status = String(localized: "Preparing live captions…", bundle: .module)
    private var finalizedThrough = -Double.infinity

    /// Returns the caption to present, or nil for a superseded result.
    func receive(_ cues: [SubtitleCue], isFinal: Bool) -> (text: String, isFinal: Bool)? {
        let current = cues.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.end > finalizedThrough }
        guard let end = current.last?.end else { return nil }
        let visible = current.compactMap { cue -> SubtitleCue? in
            let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : SubtitleCue(start: cue.start, end: cue.end, text: text)
        }
        if isFinal {
            finalizedThrough = end
            lines.append(contentsOf: visible)
            draftLines.removeAll { $0.start < end }
            guard draftLines.isEmpty else { return nil }
        } else {
            if let first = draftLines.first, end <= first.start { return nil }
            draftLines = visible
        }
        return (visible.last?.text ?? "", isFinal)
    }
}
