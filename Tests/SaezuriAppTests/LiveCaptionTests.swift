import AppKit
import SaezuriCore
import Testing
@testable import SaezuriApp

extension LibraryPlaybackTests {
    @Test func earlierDraftLinesStayReadableUntilTheRecognizerRevisesOrFinalizesThem() {
        let live = LiveCaptionSession()
        let first = SubtitleCue(start: 1, end: 3, text: "今日は、")
        let next = SubtitleCue(start: 3, end: 5, text: "いい天気")
        let revised = SubtitleCue(start: 3, end: 6, text: "いい天気です。")
        #expect(live.receive([first, next], isFinal: false)?.text == next.text)
        #expect(live.draftLines.map(\.text) == [first.text, next.text])
        _ = live.receive([first, revised], isFinal: false)
        #expect(live.draftLines.map(\.text) == [first.text, revised.text])
        #expect(live.receive([first], isFinal: true) == nil)
        #expect(live.lines == [first] && live.draftLines == [revised])
        _ = live.receive([revised], isFinal: true)
        #expect(live.lines == [first, revised] && live.draftLines.isEmpty)
    }

    @Test func revisionsAndFinalsBelongToOneSession() {
        let live = LiveCaptionSession()
        func hear(_ start: Double, _ end: Double, _ text: String, final: Bool = false) {
            _ = live.receive([SubtitleCue(start: start, end: end, text: text)], isFinal: final)
        }
        hear(0, 1, "今")
        hear(0, 2, "今日は")
        #expect(live.draftLines.map(\.text) == ["今日は"] && live.lines.isEmpty)
        hear(0, 2, "こんにちは。", final: true)
        hear(2, 3, "次")
        hear(0, 2, "こんにちは。", final: true)
        hear(0, 1, "古い")
        #expect(live.lines.map(\.text) == ["こんにちは。"])
        #expect(live.draftLines.map(\.text) == ["次"])
        hear(2, 4, "次です。", final: true)
        #expect(live.draftLines.isEmpty)
        #expect(live.lines.map(\.text) == ["こんにちは。", "次です。"])
    }

    @Test func captureFailureOffersAFreshRetry() async throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        actor Attempts {
            var count = 0
            func start() throws {
                count += 1
                if count == 1 { throw NSError(domain: "Recording access denied", code: 1) }
            }
        }
        let attempts = Attempts()
        let session = PlayerSession(overlay: CaptionOverlay(defaults: defaults), defaults: defaults) { _, status in
            try await attempts.start()
            await status("listening")
            try await Task.sleep(for: .seconds(60))
        }
        defer { session.stop() }
        session.startLiveCaptions()
        for _ in 0..<100 where session.liveFailure == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.liveFailure != nil && session.liveCaptions == nil && !session.overlay.liveMode)
        session.startLiveCaptions()
        for _ in 0..<100 where session.liveCaptions?.status != "listening" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.liveCaptions?.status == "listening" && session.liveFailure == nil)
    }

    @Test func restartingRejectsLateResults() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let (events, started) = AsyncStream<LiveTranscription.ResultHandler>.makeStream()
        var attempts = events.makeAsyncIterator()
        let session = PlayerSession(overlay: CaptionOverlay(defaults: defaults), defaults: defaults) { result, _ in
            started.yield(result)
            try await Task.sleep(for: .seconds(60))
        }
        defer { session.stop() }
        session.startLiveCaptions()
        let first = try #require(await attempts.next())
        await first([SubtitleCue(start: 0, end: 1, text: "最初")], true)
        #expect(session.liveCaptions?.lines.count == 1)
        session.stopLiveCaptions()
        session.startLiveCaptions()
        let second = try #require(await attempts.next())
        await first([SubtitleCue(start: 2, end: 3, text: "古い")], true)
        #expect(session.liveCaptions?.lines.isEmpty == true)
        await second([SubtitleCue(start: 0, end: 1, text: "新しい")], true)
        #expect(session.overlay.caption == "新しい")
        session.stopLiveCaptions()
        #expect(session.liveCaptions == nil && session.overlay.caption.isEmpty)
    }

    @Test func pauseVisibilityAndClearTimerFollowTheCaptionSource() async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let overlay = CaptionOverlay(defaults: defaults)
        defer { overlay.stop() }
        overlay.hideWhenPaused = true
        overlay.setPlayback(loaded: true, playing: false)
        overlay.setCaption("本")
        #expect(!overlay.shouldDisplay)
        #expect(overlay.autoClearLive && overlay.liveClearSeconds == 5)
        overlay.setLiveClearSeconds(1)
        overlay.setLiveMode(true)
        overlay.showLiveCaption("一", isFinal: true)
        #expect(overlay.shouldDisplay)
        overlay.showLiveCaption("二", isFinal: false)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(overlay.shouldDisplay && overlay.caption == "二")
        overlay.showLiveCaption("二。", isFinal: true)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(!overlay.shouldDisplay && overlay.caption.isEmpty)
        overlay.autoClearLive = false
        overlay.showLiveCaption("三。", isFinal: true)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(overlay.caption == "三。")
        overlay.toggle()
        #expect(!overlay.shouldDisplay)
        overlay.toggle()
        overlay.autoClearLive = true
        overlay.setLiveMode(false)
        overlay.setCaption("本")
        try await Task.sleep(for: .milliseconds(1100))
        #expect(overlay.hideWhenPaused && !overlay.shouldDisplay && overlay.caption == "本")
    }
}
