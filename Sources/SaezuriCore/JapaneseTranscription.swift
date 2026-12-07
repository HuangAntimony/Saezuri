import AVFoundation
import Foundation
import Speech

public enum JapaneseTranscription {
    private enum Failure: LocalizedError {
        case unavailable, invalidStart

        var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "Japanese speech recognition is currently unavailable on this Mac.", bundle: .module)
            case .invalidStart: return String(localized: "The transcription start time is invalid.", bundle: .module)
            }
        }
    }

    static func makeRecognizer(live: Bool, onStatus: @escaping @Sendable (String) async -> Void) async throws -> SpeechTranscriber {
        guard let locale = await SpeechTranscriber.supportedLocales.first(where: {
            $0.language.languageCode?.identifier == "ja"
        }) else { throw Failure.unavailable }
        let recognizer = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                           reportingOptions: live ? [.volatileResults, .fastResults] : [], attributeOptions: [.audioTimeRange])
        try Task.checkCancellation()
        _ = try await AssetInventory.reserve(locale: locale)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [recognizer]) {
            await onStatus(String(localized: "Downloading the Japanese speech recognition model…", bundle: .module))
            try await install.downloadAndInstall()
        }

        try Task.checkCancellation()
        return recognizer
    }

    static func timings(for result: SpeechTranscriber.Result, offset: Double = 0, duration: Double = .infinity) -> [SpeechTiming] {
        var runs: [SpeechTiming] = []
        var previousEnd = offset + result.range.start.seconds
        for run in result.text.runs {
            let range = run.audioTimeRange.flatMap {
                $0.isValid && $0.start.isNumeric && $0.end.isNumeric ? $0 : nil
            }
            let start = range.map { offset + $0.start.seconds } ?? previousEnd
            let end = range.map { offset + $0.end.seconds } ?? start
            runs.append(SpeechTiming(start: start, end: end, text: String(result.text.characters[run.range]),
                                     isEstimated: range == nil))
            previousEnd = min(duration, end)
        }
        return runs
    }

    public static func run(
        audioURL: URL, from: Double = 0,
        onBatch: @escaping @Sendable ([SubtitleCue], Double) async -> Void,
        onStatus: @escaping @Sendable (String) async -> Void
    ) async throws {
        guard from.isFinite, from >= 0 else { throw Failure.invalidStart }
        let file = try AVAudioFile(forReading: audioURL)
        let sampleRate = file.processingFormat.sampleRate
        let duration = Double(file.length) / sampleRate
        guard from < duration else { return }
        let firstFrame = AVAudioFramePosition(from * sampleRate)
        file.framePosition = firstFrame
        let offset = Double(firstFrame) / sampleRate
        let recognizer = try await makeRecognizer(live: false, onStatus: onStatus)
        await onStatus(String(localized: "Transcribing Japanese narration…", bundle: .module))
        let analyzer = SpeechAnalyzer(modules: [recognizer])
        try await withTaskCancellationHandler {
            do {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                var segmenter = JapaneseSentenceBuffer()
                for try await result in recognizer.results {
                    try Task.checkCancellation()
                    guard result.isFinal else { continue }
                    let runs = timings(for: result, offset: offset, duration: duration)
                    let through = min(duration, offset + result.range.end.seconds)
                    let batch = segmenter.consume(runs, through: through, duration: duration)
                    await onBatch(batch.cues, batch.checkpoint)
                }
                try Task.checkCancellation()
                await onBatch(segmenter.finish(), duration)
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

}

// An Apple Speech final result fixes the words and their times, but it can end
// halfway through a sentence. Keep that tail until a spoken boundary arrives.
struct JapaneseSentenceBuffer {
    enum Style {
        case narration, liveCaption

        var pause: Double { self == .liveCaption ? 0.6 : 1.5 }
        var duration: Double { self == .liveCaption ? 6 : 20 }
        var characters: Int { self == .liveCaption ? 28 : 96 }
    }

    private let style: Style
    private var text = ""
    private var timings: [SpeechTiming] = []
    private var start: Double?
    private var end = 0.0
    private var terminated = false

    init(style: Style = .narration) { self.style = style }

    mutating func consume(_ runs: [SpeechTiming], through: Double, duration: Double = .infinity)
        -> (cues: [SubtitleCue], checkpoint: Double) {
        var cues: [SubtitleCue] = []
        for run in runs {
            let characters = run.text.count
            let count = Double(characters)
            let runStart = min(duration, run.start), runEnd = min(duration, run.end)
            // Move a whole recognized word to the next live line if it would otherwise be cut in two.
            let wrapWord = style == .liveCaption && !run.isEstimated
                && characters <= style.characters && text.count + characters > style.characters
            var fragment = ""
            for (index, character) in run.text.enumerated() {
                let lower = runStart + (runEnd - runStart) * Double(index) / count
                let upper = runStart + (runEnd - runStart) * Double(index + 1) / count
                let terminal = "。！？!?".contains(character)
                let comma = style == .liveCaption && "、，,".contains(character)
                let closing = terminal || comma || "」』）】”’".contains(character)
                if let start, !closing, !character.isWhitespace,
                   terminated || lower - end >= style.pause || lower - start >= style.duration
                    || text.count >= style.characters || (index == 0 && wrapWord) {
                    if !fragment.isEmpty { timings.append(run.fragment(fragment)) }
                    fragment = ""
                    flush(into: &cues)
                }
                if start == nil, character.isWhitespace { continue }
                if start == nil { start = lower }
                text.append(character)
                fragment.append(character)
                end = upper
                terminated = terminated || terminal || (comma && text.count >= 10)
            }
            if !fragment.isEmpty { timings.append(run.fragment(fragment)) }
        }
        // An entirely untimed run can still use the enclosing result's end.
        if let start, end <= start { end = max(start, through) }
        if terminated || through - end >= style.pause { flush(into: &cues) }
        // A cancelled job re-recognizes the pending words from their first frame.
        return (cues, min(through, start ?? through))
    }

    mutating func finish() -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        flush(into: &cues)
        return cues
    }

    private mutating func flush(into cues: inout [SubtitleCue]) {
        if let start {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                cues.append(SubtitleCue(start: start, end: max(start, end), text: trimmed,
                                        timings: displayedTimings(for: trimmed)))
            }
        }
        start = nil
        text = ""
        timings.removeAll(keepingCapacity: true)
        terminated = false
    }

    private func displayedTimings(for trimmed: String) -> [SpeechTiming] {
        var displayed = timings
        if text.utf8.count != trimmed.utf8.count {
            // Intersect each original run with the text retained by the existing
            // whitespace trim. A split or trimmed run keeps its observed interval.
            let retained = (text as NSString).range(of: trimmed, options: .literal)
            var offset = 0
            displayed = timings.compactMap { timing in
                let run = timing.text as NSString
                let intersection = NSIntersectionRange(retained, NSRange(location: offset, length: run.length))
                defer { offset += run.length }
                guard intersection.length > 0 else { return nil }
                let local = NSRange(location: intersection.location - offset, length: intersection.length)
                return timing.fragment(run.substring(with: local))
            }
        }
        return displayed
    }
}
