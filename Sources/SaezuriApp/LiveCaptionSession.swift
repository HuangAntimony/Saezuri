import SaezuriCore
import SwiftUI

/// One listening session. Speech can revise a range several times before finalizing it.
@MainActor
final class LiveCaptionSession: ObservableObject {
    @Published private(set) var lines: [SubtitleCue] = []
    @Published private(set) var draft = ""
    @Published var status = String(localized: "Preparing live captions…", bundle: .module)
    private var draftStart: Double?
    private var finalizedThrough = -Double.infinity

    /// Returns the caption to present, or nil for a superseded result.
    func receive(_ cue: SubtitleCue, isFinal: Bool) -> (text: String, isFinal: Bool)? {
        guard cue.start.isFinite, cue.end.isFinite, cue.end > cue.start,
              cue.end > finalizedThrough else { return nil }
        let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            finalizedThrough = cue.end
            if !text.isEmpty { lines.append(SubtitleCue(start: cue.start, end: cue.end, text: text)) }
            if let draftStart, draftStart >= cue.end { return nil }
            draftStart = nil
            draft = ""
        } else {
            guard draftStart.map({ cue.end > $0 }) ?? true else { return nil }
            draftStart = cue.start
            draft = text
        }
        return (text, isFinal)
    }
}
