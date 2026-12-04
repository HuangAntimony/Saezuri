import AVFoundation
import Foundation
import Speech

public enum JapaneseTranscription {
    private enum Failure: LocalizedError {
        case unavailable, invalidStart

        var errorDescription: String? {
            switch self {
            case .unavailable: return "此 Mac 暂时无法使用日语语音识别。"
            case .invalidStart: return "转录起点无效。"
            }
        }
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
        guard let locale = await SpeechTranscriber.supportedLocales.first(where: {
            $0.language.languageCode?.identifier == "ja"
        }) else { throw Failure.unavailable }
        let recognizer = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                           reportingOptions: [], attributeOptions: [.audioTimeRange])
        try Task.checkCancellation()
        _ = try await AssetInventory.reserve(locale: locale)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [recognizer]) {
            await onStatus("正在下载日语识别模型…")
            try await install.downloadAndInstall()
        }

        try Task.checkCancellation()
        await onStatus("正在转录日语朗读…")
        let analyzer = SpeechAnalyzer(modules: [recognizer])
        try await withTaskCancellationHandler {
            do {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                var segmenter = JapaneseSentenceBuffer()
                for try await result in recognizer.results {
                    try Task.checkCancellation()
                    guard result.isFinal else { continue }
                    var runs: [SubtitleCue] = []
                    var previousEnd = offset + result.range.start.seconds
                    for run in result.text.runs {
                        let range = run.audioTimeRange
                        let start = min(duration, range.map { offset + $0.start.seconds } ?? previousEnd)
                        let end = min(duration, range.map { offset + $0.end.seconds } ?? start)
                        runs.append(SubtitleCue(start: start, end: end, text: String(result.text.characters[run.range])))
                        previousEnd = end
                    }
                    let through = min(duration, offset + result.range.end.seconds)
                    let batch = segmenter.consume(runs, through: through)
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
    private var text = ""
    private var start: Double?
    private var end = 0.0
    private var terminated = false

    mutating func consume(_ runs: [SubtitleCue], through: Double) -> (cues: [SubtitleCue], checkpoint: Double) {
        var cues: [SubtitleCue] = []
        for run in runs {
            let count = Double(run.text.count)
            for (index, character) in run.text.enumerated() {
                let lower = run.start + (run.end - run.start) * Double(index) / count
                let upper = run.start + (run.end - run.start) * Double(index + 1) / count
                let terminal = "。！？!?".contains(character)
                let closing = terminal || "」』）】”’".contains(character)
                if let start, !closing, !character.isWhitespace,
                   terminated || lower - end >= 1.5 || lower - start >= 20 || text.count >= 96 {
                    flush(into: &cues)
                }
                if start == nil, character.isWhitespace { continue }
                if start == nil { start = lower }
                text.append(character)
                end = upper
                terminated = terminated || terminal
            }
        }
        // An entirely untimed run can still use the enclosing result's end.
        if let start, end <= start { end = max(start, through) }
        if terminated || through - end >= 1.5 { flush(into: &cues) }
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
                cues.append(SubtitleCue(start: start, end: max(start, end), text: trimmed))
            }
        }
        start = nil
        text = ""
        terminated = false
    }
}
