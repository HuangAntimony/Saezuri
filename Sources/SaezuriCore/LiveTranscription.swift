import AVFoundation
import Speech

public enum LiveTranscription {
    public typealias ResultHandler = @Sendable (SubtitleCue, Bool) async -> Void
    public typealias StatusHandler = @Sendable (String) async -> Void
    public typealias Runner = (@escaping ResultHandler, @escaping StatusHandler) async throws -> Void

    public static func run(onResult: @escaping ResultHandler, onStatus: @escaping StatusHandler) async throws {
        try await run(capture: SystemAudioCapture(), onResult: onResult, onStatus: onStatus)
    }

    static func phrases(_ runs: [SpeechTiming], start: Double, end: Double) -> [SubtitleCue] {
        let timed = runs.contains { $0.end > $0.start } ? runs : [
            SpeechTiming(start: start, end: end, text: runs.map(\.text).joined(), isEstimated: true)
        ]
        var segmenter = JapaneseSentenceBuffer()
        let completed = segmenter.consume(timed, through: end).cues
        return completed + segmenter.finish()
    }

    static func run(capture: any LiveAudioSource, onResult: @escaping ResultHandler, onStatus: @escaping StatusHandler) async throws {
        let module = try await JapaneseTranscription.makeRecognizer(live: true, onStatus: onStatus)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw LiveAudioError.format }
        let analyzer = SpeechAnalyzer(modules: [module])
        defer { capture.stop() }
        let feed = LiveAudioFeed(format: format)
        let (inputs, sender) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                tasks.addTask {
                    do {
                        for try await result in module.results {
                            try Task.checkCancellation()
                            let start = result.range.start.seconds, end = result.range.end.seconds
                            let lines = phrases(JapaneseTranscription.timings(for: result), start: start, end: end)
                            if lines.isEmpty {
                                await onResult(SubtitleCue(start: start, end: end, text: ""), result.isFinal)
                            } else if result.isFinal {
                                for line in lines { await onResult(line, true) }
                            } else if let current = lines.last {
                                await onResult(current, false)
                            }
                        }
                        capture.finish(throwing: nil)
                    } catch {
                        capture.finish(throwing: error)
                        throw error
                    }
                }
                do {
                    try await analyzer.prepareToAnalyze(in: format)
                    try await analyzer.start(inputSequence: inputs)
                    try Task.checkCancellation()
                    try capture.start()
                    await onStatus(String(localized: "Listening for Japanese speech…", bundle: .module))
                    for try await packet in capture.packets {
                        try Task.checkCancellation()
                        if let buffer = try feed.buffer(packet.buffer, at: packet.time),
                           case .dropped = sender.yield(AnalyzerInput(buffer: buffer)) { throw LiveAudioError.overrun }
                    }
                    try Task.checkCancellation()
                    sender.finish()
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                    try await tasks.waitForAll()
                } catch {
                    tasks.cancelAll()
                    sender.finish()
                    await analyzer.cancelAndFinishNow()
                    throw error
                }
            }
        } onCancel: {
            capture.finish(throwing: nil)
            sender.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
