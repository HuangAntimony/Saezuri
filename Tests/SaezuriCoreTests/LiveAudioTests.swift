import AVFoundation
import Synchronization
import Testing
@testable import SaezuriCore

struct LiveAudioTests {
    @Test func oneSpeechResultCanContainSeveralCaptionLines() {
        let runs = [SpeechTiming(start: 1, end: 2, text: "今日は。"),
                    SpeechTiming(start: 2, end: 3, text: "元気ですか？")]
        let lines = LiveTranscription.phrases(runs, start: 1, end: 3)
        #expect(lines.map(\.text) == ["今日は。", "元気ですか？"])
        #expect(lines.map(\.start) == [1, 2])
    }

    @Test func liveCaptionsBreakAtClausesAndShortPauses() {
        let runs = [SpeechTiming(start: 0, end: 2, text: "「その日の話を聞いてみると、"),
                    SpeechTiming(start: 2, end: 3, text: "楽しかった」"),
                    SpeechTiming(start: 3.7, end: 5, text: "ということです。")]
        let lines = LiveTranscription.phrases(runs, start: 0, end: 5)
        #expect(lines.map(\.text) == runs.map(\.text))
        #expect(lines.map(\.start) == [0, 2, 3.7])
    }

    @Test func liveCaptionKeepsTheSentenceEndingWithItsWords() {
        let sentence = "どっかのスタジオ行く途中に毎年イルミネーションあるんですよ。"
        let following = "で毎年結構変えてくるんですよ。"
        let runs = [SpeechTiming(start: 0, end: 4, text: String(sentence.dropLast(2))),
                    SpeechTiming(start: 4, end: 4.2, text: String(sentence.suffix(2))),
                    SpeechTiming(start: 4.2, end: 7, text: following)]
        let lines = LiveTranscription.phrases(runs, start: 0, end: 7)
        #expect(lines.map(\.text) == [sentence, following])
        #expect(lines.map(\.start) == [0, 4.2])
    }

    @Test func liveCaptionDoesNotBreakUnpunctuatedSpeechForLengthOrDuration() {
        let speech = "今年この色で一色なんだみたいなこととかがあるからなんかそういうのをねあ今年これなんですねみたいなものを見る"
        for end in [18.0, 34.0] {
            let lines = LiveTranscription.phrases([SpeechTiming(start: 0, end: 0, text: speech)],
                                                  start: 10, end: end)
            #expect(lines.map(\.text) == [speech])
            #expect(lines.first?.start == 10 && lines.last?.end == end)
        }
    }

    @Test func capturesSpeechFromEveryDeviceStream() throws {
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        for packed in [true, false] {
            let stereo = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: packed))
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 20))
            pcm.frameLength = 20
            for i in 0..<20 {
                pcm.floatChannelData![0][packed ? 2*i : i] = 0
                pcm.floatChannelData![packed ? 0 : 1][packed ? 2*i+1 : i] = 0.8
            }
            let mixed = try #require(SystemAudioCapture.mix(pcm.audioBufferList, as: mono))
            #expect(mixed.frameLength == 20)
            #expect(abs(mixed.floatChannelData![0][10] - 0.4) < 0.001)
        }
    }

    @Test func convertsDeviceAudioAndAdvancesThroughIdleGaps() throws {
        let target = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false))
        let feed = LiveAudioFeed(format: target)
        #expect(try feed.buffer(nil, at: 0) == nil)
        for (index, rate) in [48000.0, 44100.0].enumerated() {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)))
            source.frameLength = source.frameCapacity
            for channel in 0..<2 {
                source.floatChannelData![channel].update(repeating: 0.25, count: Int(source.frameLength))
            }
            let converted = try #require(try feed.buffer(source, at: Double(index) / 10))
            #expect(converted.format == target && converted.frameLength > 1000)
            #expect(converted.int16ChannelData![0][800] > 1000)
        }
        #expect(try feed.buffer(nil, at: 0.15) == nil)
        let silence = try #require(try feed.buffer(nil, at: 0.5))
        #expect(silence.frameLength > 0 && silence.int16ChannelData![0][0] == 0)
        #expect(try feed.buffer(nil, at: 0.5) == nil)
    }
}

/// Feed the real recognizer a short section of the local acceptance book, followed by idle device ticks.
/// A final result must arrive while the external player is paused and the listening session is still open.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SAEZURI_BOOK_TESTS"] == "1"))
struct StreamingSpeechAcceptance {
    private final class PausedPlayer: LiveAudioSource, @unchecked Sendable {
        let packets: AsyncThrowingStream<LiveAudioPacket, Error>
        let sender: AsyncThrowingStream<LiveAudioPacket, Error>.Continuation
        private var producer: Task<Void, Never>?
        let progress = Mutex((seconds: 0.0, paused: false))
        private let offset: Double
        private let playbackTicks: Int

        init(offset: Double = 32, playbackTicks: Int = 70) {
            self.offset = offset
            self.playbackTicks = playbackTicks
            (packets, sender) = AsyncThrowingStream.makeStream()
        }
        func start() throws {
            let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("testdata")
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let file = try AVAudioFile(forReading: #require(files.first { $0.pathExtension == "m4b" }))
            let rate = file.processingFormat.sampleRate
            file.framePosition = AVAudioFramePosition(offset * rate)
            let sender = sender
            let playbackTicks = playbackTicks
            producer = Task {
                do {
                    for tick in 0..<240 {
                        try Task.checkCancellation()
                        var buffer: AVAudioPCMBuffer?
                        if tick < playbackTicks {
                            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)))
                            try file.read(into: pcm)
                            buffer = pcm
                        }
                        let time = Double(tick) / 10
                        self.progress.withLock { $0 = (time, tick >= playbackTicks) }
                        sender.yield(LiveAudioPacket(buffer: buffer, time: time))
                        try await Task.sleep(for: .milliseconds(75))
                    }
                    sender.finish(throwing: NSError(domain: "No live final during the pause", code: 1))
                } catch { sender.finish(throwing: error) }
            }
        }
        func stop() { producer?.cancel(); sender.finish() }
        func finish(throwing error: Error?) { sender.finish(throwing: error) }
    }

    @Test func japaneseSpeechFinalizesWhileTheExternalPlayerIsPaused() async throws {
        actor Heard {
            var draftSecondsDuringPlayback = Set<Int>()
            var text = ""
            func add(_ cues: [SubtitleCue], final: Bool, paused: Bool) -> Bool {
                if final {
                    text += cues.map(\.text).joined()
                } else if !paused, let last = cues.last, !last.text.isEmpty {
                    draftSecondsDuringPlayback.insert(Int(last.end))
                }
                return text.contains("体育") || text.contains("休ませて")
            }
        }
        let heard = Heard(), source = PausedPlayer()
        try await LiveTranscription.run(capture: source, onResult: { cues, final in
            if await heard.add(cues, final: final, paused: source.progress.withLock { $0.paused }) {
                source.finish(throwing: nil)
            }
        }, onStatus: { _ in })
        #expect(await heard.draftSecondsDuringPlayback.count >= 2)
        #expect(await !heard.text.isEmpty)
    }

    @Test func continuousSpeechFinalizesAnOlderPrefixBeforePlaybackStops() async throws {
        let source = PausedPlayer(offset: 102, playbackTicks: 220)
        let firstFinal = Mutex<Double?>(nil)
        let followingDraft = Mutex(false)
        try await LiveTranscription.run(capture: source, onResult: { cues, final in
            guard cues.contains(where: { !$0.text.isEmpty }) else { return }
            let progress = source.progress.withLock { $0 }
            if final {
                firstFinal.withLock { $0 = $0 ?? progress.seconds }
            } else if firstFinal.withLock({ $0 != nil }), !progress.paused {
                followingDraft.withLock { $0 = true }
                source.finish(throwing: nil)
            }
        }, onStatus: { _ in })
        let settledAt = try #require(firstFinal.withLock { $0 })
        #expect(settledAt < 12)
        #expect(followingDraft.withLock { $0 })
    }
}
