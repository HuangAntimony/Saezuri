import AppKit
import AVFoundation
import Combine
import MediaPlayer
import SaezuriCore
import Testing
@testable import SaezuriApp

@Suite(.enabled(if: ProcessInfo.processInfo.environment["SAEZURI_BOOK_TESTS"] == "1"))
@MainActor
struct LibraryPlaybackTests {
    @Test func statusItemImportsLibraryResumeAndOverlay() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("testdata")
        let files = try fm.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil)
        let audio = try #require(files.first { $0.pathExtension == "m4b" })
        let srt = tmp.appendingPathComponent("original.srt")
        let epub = tmp.appendingPathComponent("original.epub")
        try fm.copyItem(at: #require(files.first { $0.pathExtension == "srt" }), to: srt)
        try fm.copyItem(at: #require(files.first { $0.pathExtension == "epub" }), to: epub)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let store = CompanionStore(folder: tmp.appendingPathComponent("data"))
        let overlay = CaptionOverlay(defaults: prefs)
        let session = PlayerSession(overlay: overlay, defaults: prefs, store: store)
        var closed = false
        defer { if !closed { session.stop() } }
        session.player.isMuted = true
        let status = PlayerStatusItem(session: session, showPlayer: {})
        defer { NSStatusBar.system.removeStatusItem(status.item) }
        let button = try #require(status.item.button)
        let drop = try #require(button.subviews.compactMap { $0 as? StatusFileDrop }.first)
        #expect(drop.registeredDraggedTypes.contains(.fileURL))
        let center = NSPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(button.hitTest(center) === drop)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func send(_ urls: [URL]) -> Bool {
            board.clearContents()
            board.writeObjects(urls.map { $0 as NSURL })
            return drop.receive(board)
        }
        #expect(!send([tmp.appendingPathComponent("unrelated.pdf")]))
        #expect(send([srt]))
        try await wait("独立导入 SRT") { session.status.hasPrefix("已导入") }
        try fm.removeItem(at: srt)
        #expect(send([audio]))
        try await wait("SRT、封面和播放时长") {
            session.cueCount == 9473 && session.currentBook?.coverFile != nil && session.duration > 30000
        }
        session.setPlaying(false)
        session.seek(15)
        try await wait("定位") { abs(session.player.currentTime().seconds - 15) < 0.05 && session.caption != nil }
        let originalCue = session.caption
        let cover = try #require(session.currentBook?.coverFile)
        #expect(NSImage(contentsOf: cover) != nil)
        let now = MPNowPlayingInfoCenter.default().nowPlayingInfo
        let artwork = try #require(now?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        #expect(artwork.bounds.width > 50)

        let panel = try #require(NSApp.windows.first { $0.title == "Saezuri 字幕" })
        #expect(panel.isVisible && panel.ignoresMouseEvents)
        let menu = try #require(status.item.menu)
        status.menuNeedsUpdate(menu)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "锁定字幕窗口"))
        #expect(!overlay.locked && !panel.ignoresMouseEvents)
        let view = try #require(panel.contentView as? CaptionCanvas)
        let original = panel.frame
        try drag(view, from: CGPoint(x: original.width/2, y: original.height/2), dx: 29, dy: 26)
        #expect(abs(panel.frame.minX - original.minX - 29) < 2)
        #expect(abs(panel.frame.minY - original.minY - 26) < 2)
        let moved = panel.frame
        try drag(view, from: CGPoint(x: moved.width - 2, y: moved.height/2), dx: -58, dy: 0)
        #expect(abs(panel.frame.width - moved.width + 58) < 2)
        #expect(abs(panel.frame.minX - moved.minX) < 2)
        let resized = panel.frame
        overlay.locked = true
        #expect(panel.ignoresMouseEvents && panel.frame == resized)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "暂停时隐藏字幕"))
        #expect(!panel.isVisible)
        #expect(session.setRate(1.75))
        #expect(session.player.rate == 0)
        session.setPlaying(true)
        try await wait("倍速播放恢复字幕") { session.player.rate == 1.75 && panel.isVisible }
        overlay.toggle()
        session.setPlaying(false)
        session.setPlaying(true)
        #expect(!panel.isVisible)
        overlay.toggle()
        session.setPlaying(false)
        // Remove the test input synchronously as soon as the import is committed,
        // before the matcher gets a chance to open any file.
        let deletion = session.$library.sink { books in
            if books.first?.epub != nil, fm.fileExists(atPath: epub.path) { try? fm.removeItem(at: epub) }
        }
        #expect(send([epub]))
        try await wait("EPUB 导入") { session.currentBook?.epub != nil }
        deletion.cancel()
        #expect(!fm.fileExists(atPath: epub.path))
        try await wait("EPUB 匹配", seconds: 1600) { !session.generating }
        try #require(session.errorMessage == nil && session.cueCount > 1000)
        let aligned = session.cueCount
        session.seek(123.4)
        try await wait("记忆位置") { abs(session.player.currentTime().seconds - 123.4) < 0.08 }

        let alternate = try makeShortBook(in: tmp)
        #expect(send([alternate]))
        session.setPlaying(false)
        session.seek(2.5)
        // Switching while the new AVPlayerItem is still loading must retain the user's seek.
        let first = try #require(session.library.last)
        session.resume(first)
        session.setPlaying(false)
        try await wait("书库恢复匹配和进度") {
            session.cueCount == aligned && abs(session.player.currentTime().seconds - 123.4) < 0.08
        }
        #expect(session.library.count == 2)
        #expect(abs(session.library.last!.seconds - 2.5) < 0.08)
        session.stop()
        closed = true

        let again = PlayerSession(overlay: CaptionOverlay(defaults: prefs), defaults: prefs, store: store)
        again.player.isMuted = true
        defer { again.stop() }
        #expect(again.library.count == 2 && again.playbackRate == 1.75)
        #expect(again.overlay.locked && again.overlay.hideWhenPaused)
        #expect(again.overlay.style == overlay.style)
        again.resume(try #require(again.library.first))
        again.setPlaying(false)
        try await wait("重启恢复") { again.cueCount == aligned && abs(again.player.currentTime().seconds - 123.4) < 0.08 }
        again.useImported(try #require(again.currentBook?.srt))
        again.seek(15)
        try await wait("删除原 SRT 后仍可切回") { again.cueCount == 9473 && again.caption == originalCue }
        let stored = try fm.contentsOfDirectory(at: store.folder, includingPropertiesForKeys: nil)
        #expect(stored.count == 2 && stored.allSatisfy { $0.pathExtension == "json" })
    }

    private func wait(_ name: String, seconds: Int = 15, _ condition: () -> Bool) async throws {
        let limit = Date().addingTimeInterval(Double(seconds))
        while !condition() {
            if Date() >= limit { throw NSError(domain: "验收 " + name, code: 1) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func drag(_ view: CaptionCanvas, from p: CGPoint, dx: CGFloat, dy: CGFloat) throws {
        let number = try #require(view.window?.windowNumber)
        func event(_ type: NSEvent.EventType, _ location: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: number, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, p))
        view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: p.x+dx, y: p.y+dy)))
        view.mouseUp(with: try event(.leftMouseUp, p))
    }

    private func makeShortBook(in directory: URL) throws -> URL {
        let encoded = directory.appendingPathComponent("second.m4a")
        let file = try AVAudioFile(forWriting: encoded, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 24000.0, AVNumberOfChannelsKey: 1])
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 120000))
        pcm.frameLength = pcm.frameCapacity
        try file.write(from: pcm)
        file.close()
        let audio = directory.appendingPathComponent("second.m4b")
        try FileManager.default.moveItem(at: encoded, to: audio)
        return audio
    }
}
