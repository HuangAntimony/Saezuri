import Accelerate
import AVFoundation
import Speech

public enum LiveTranscription {
    /// All display lines from one Speech result, delivered together so a revision can replace them.
    public typealias ResultHandler = @Sendable ([SubtitleCue], Bool) async -> Void
    public typealias StatusHandler = @Sendable (String) async -> Void
    public typealias Runner = (@escaping ResultHandler, @escaping StatusHandler) async throws -> Void

    public static func run(onResult: @escaping ResultHandler, onStatus: @escaping StatusHandler) async throws {
        try await run(capture: SystemAudioCapture(), onResult: onResult, onStatus: onStatus)
    }

    static func phrases(_ runs: [SpeechTiming], start: Double, end: Double) -> [SubtitleCue] {
        let timed = runs.contains { $0.end > $0.start } ? runs : [
            SpeechTiming(start: start, end: end, text: runs.map(\.text).joined(), isEstimated: true)
        ]
        var segmenter = JapaneseSentenceBuffer(style: .liveCaption)
        let completed = segmenter.consume(timed, through: end).cues
        return completed + segmenter.finish()
    }

    private static func isQuiet(_ source: AVAudioPCMBuffer?) -> Bool {
        guard let source else { return true }
        guard let channels = source.floatChannelData, source.frameLength > 0 else { return false }
        for channel in 0..<Int(source.format.channelCount) {
            var rms: Float = 0
            vDSP_rmsqv(channels[channel], source.stride, &rms, vDSP_Length(source.frameLength))
            if rms >= 0.008 { return false }
        }
        return true
    }

    static func run(capture: any LiveAudioSource, onResult: @escaping ResultHandler, onStatus: @escaping StatusHandler) async throws {
        let module = try await JapaneseTranscription.makeRecognizer(live: true, onStatus: onStatus)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw LiveAudioError.format }
        let analyzer = SpeechAnalyzer(modules: [module])
        defer { capture.stop() }
        let feed = LiveAudioFeed(format: format)
        let (inputs, sender) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
        let (finalizationChecks, check) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                tasks.addTask {
                    do {
                        for try await result in module.results {
                            try Task.checkCancellation()
                            let start = result.range.start.seconds, end = result.range.end.seconds
                            let lines = phrases(JapaneseTranscription.timings(for: result), start: start, end: end)
                            await onResult(lines.isEmpty ? [SubtitleCue(start: start, end: end, text: "")] : lines,
                                           result.isFinal)
                        }
                        capture.finish(throwing: nil)
                    } catch {
                        capture.finish(throwing: error)
                        throw error
                    }
                }
                tasks.addTask {
                    do {
                        for await paused in finalizationChecks {
                            try Task.checkCancellation()
                            guard let range = await analyzer.volatileRange,
                                  range.duration.seconds >= (paused ? 6 : 10) else { continue }
                            // Prefer a quiet boundary. During continuous speech, request an older
                            // checkpoint so the analyzer still has audio beyond the requested cut.
                            let checkpoint = paused ? range.end : range.end - CMTime(value: 1, timescale: 1)
                            try await analyzer.finalize(through: checkpoint)
                        }
                        try Task.checkCancellation()
                        try await analyzer.finalizeAndFinishThroughEndOfInput()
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
                    var quietSeconds = 0.0
                    var lastCheck = -Double.infinity
                    for try await packet in capture.packets {
                        try Task.checkCancellation()
                        if let buffer = try feed.buffer(packet.buffer, at: packet.time) {
                            if case .dropped = sender.yield(AnalyzerInput(buffer: buffer)) { throw LiveAudioError.overrun }
                            let seconds = Double(buffer.frameLength) / format.sampleRate
                            quietSeconds = isQuiet(packet.buffer) ? quietSeconds + seconds : 0
                            let paused = quietSeconds >= 0.35
                            if packet.time - lastCheck >= (paused ? 0.25 : 1) {
                                check.yield(paused)
                                lastCheck = packet.time
                            }
                        }
                    }
                    try Task.checkCancellation()
                    sender.finish()
                    check.finish()
                    try await tasks.waitForAll()
                } catch {
                    tasks.cancelAll()
                    sender.finish()
                    check.finish()
                    await analyzer.cancelAndFinishNow()
                    throw error
                }
            }
        } onCancel: {
            capture.finish(throwing: nil)
            sender.finish()
            check.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
