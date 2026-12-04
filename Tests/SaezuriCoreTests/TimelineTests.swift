import Foundation
import Testing
@testable import SaezuriCore

struct TimelineTests {
    @Test func testHalfOpenIntervalsAndJumpInGap() throws {
        let cues = try SRT.parse("1\r\n00:00:01,100 --> 00:00:02,300\r\na\r\nb\r\n\r\n2\r\n00:00:05,000 --> 00:00:07,000\r\nc")
        let timeline = CueTimeline(cues)
        #expect(timeline.active(at: 1.1)?.text == "a\nb")
        #expect(timeline.active(at: 2.3) == nil)
        #expect(timeline.activeIndex(at: 2.3) == nil)
        #expect(timeline.nearestPrecedingIndex(at: 2.3) == 0)
        #expect(timeline.activeIndex(at: 5) == 1)
        #expect(timeline.previous(at: 4)?.start == 1.1)
        #expect(timeline.next(at: 4)?.start == 5)
        #expect(timeline.next(at: 5) == nil)
        #expect(timeline.previous(at: 5)?.start == 1.1)
    }

    @Test func testOverlappingCueDoesNotLoseOuterCue() {
        let timeline = CueTimeline([.init(start: 1, end: 10, text: "long"), .init(start: 2, end: 3, text: "short")])
        #expect(timeline.active(at: 2.5)?.text == "short")
        #expect(timeline.active(at: 4)?.text == "long")
        #expect(timeline.activeIndex(at: 4) == 0)
    }

    @Test func readsJapaneseSRTInShiftJIS() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt")
        let text = "1\n00:00:01,000 --> 00:00:02,000\n日本語"
        let encoded = try #require(text.data(using: .shiftJIS))
        try encoded.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try SRT.load(url).first?.text == "日本語")
    }

    @Test func testMalformedTimestampReportsFailure() {
        #expect(throws: SubtitleError.self) { try SRT.parse("1\n00:00:03,000 --> 00:00:02,000\nwrong") }
    }
}
