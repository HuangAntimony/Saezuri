import Foundation

/// A timed text range, in seconds from the start of the recording.
public struct SpeechTiming: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    /// The complete recognition run when a cue contains only part of its text.
    public let originalText: String?
    // Omit the marker for observed times to keep the on-disk representation compact.
    private let estimated: Bool?
    /// True for untimed speech or an inferred EPUB character time.
    public var isEstimated: Bool { estimated == true }

    public init(start: Double, end: Double, text: String,
                isEstimated: Bool = false, originalText: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.estimated = isEstimated ? true : nil
        self.originalText = originalText
    }

    func fragment(_ displayedText: String) -> Self {
        guard displayedText != text else { return self }
        return Self(start: start, end: end, text: displayedText,
                    isEstimated: isEstimated, originalText: originalText ?? text)
    }
}

public struct SubtitleCue: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    /// Speech run fragments for a transcript, or printed graphemes for matched EPUB text.
    /// In both cases their text joins to the displayed cue.
    public let timings: [SpeechTiming]?

    public init(start: Double, end: Double, text: String, timings: [SpeechTiming]? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.timings = timings
    }
}
