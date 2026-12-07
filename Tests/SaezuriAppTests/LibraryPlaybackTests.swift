import AppKit
import AVFoundation
import Combine
import MediaPlayer
import SaezuriCore
import Testing
@testable import SaezuriApp

@Suite(.serialized)
@MainActor
struct LibraryPlaybackTests {
    @Test func finePlaybackRatesAcceptSystemFloatPrecisionAndPersist() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(1.75, forKey: "playbackRate")
        let session = PlayerSession(overlay: CaptionOverlay(defaults: prefs), defaults: prefs)
        defer { session.stop() }
        #expect(session.playbackRate == 1.75)
        #expect(session.setRate(Double(Float(1.15))))
        #expect(session.playbackRate == 1.15)
        #expect(prefs.double(forKey: "playbackRate") == 1.15)
        #expect(session.player.defaultRate == Float(1.15) && session.player.rate == 0)
        #expect(!session.setRate(1.17))
        #expect(!session.setRate(3.05))
        #expect(session.playbackRate == 1.15)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SAEZURI_BOOK_TESTS"] == "1"))
    func statusItemImportsLibraryResumeAndOverlay() async throws {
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
        let session = PlayerSession(overlay: overlay, defaults: prefs, store: store) { _, status in
            await status("test listening")
            do { try await Task.sleep(for: .seconds(60)) } catch {
                // Real tap teardown may still be stopping the device after cancellation.
                await Task.detached { try? await Task.sleep(for: .milliseconds(150)) }.value
                throw error
            }
        }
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
        #expect(session.page == .library)
        session.showBook()
        #expect(!session.playerExpanded && session.audioURL == nil)
        #expect(send([srt]))
        let imported = String(localized: "Imported \(srt.lastPathComponent). Open the corresponding M4B file.", bundle: .saezuriApp)
        try await wait("独立导入 SRT") { session.status == imported }
        try fm.removeItem(at: srt)
        #expect(send([audio]))
        try await wait("SRT、封面和播放时长") {
            session.cueCount == 9473 && session.currentBook?.coverFile != nil && session.duration > 30000
        }
        let firstBook = try #require(session.currentBook?.id)
        session.startLiveCaptions()
        try await wait("实时模式启动") { session.liveCaptions?.status == "test listening" }
        let pausedPosition = session.position
        #expect(!session.playing && session.page == .live)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
        session.stopLiveCaptions()
        #expect(!session.playing && session.currentBook?.id == firstBook)
        #expect(abs(session.position - pausedPosition) < 0.1 && session.cueCount == 9473)
        session.startLiveCaptions()
        try await wait("第二次监听启动") { session.liveCaptions?.status == "test listening" }
        session.setPlaying(true)
        #expect(session.player.rate == 0)
        try await wait("主动播放有声书退出实时模式") { session.liveCaptions == nil && session.playing }
        session.setPlaying(false)
        #expect(session.page == .library && !session.playerExpanded)
        session.showBook()
        #expect(session.playerExpanded && !session.playing)
        session.seek(15)
        try await wait("定位") { abs(session.player.currentTime().seconds - 15) < 0.05 && session.caption != nil }
        let originalCue = session.caption
        let cover = try #require(session.currentBook?.coverFile)
        #expect(NSImage(contentsOf: cover) != nil)
        let now = MPNowPlayingInfoCenter.default().nowPlayingInfo
        let artwork = try #require(now?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        #expect(artwork.bounds.width > 50)

        let panel = try #require(NSApp.windows.first { $0.title == String(localized: "Saezuri Captions", bundle: .saezuriApp) })
        #expect(panel.isVisible && panel.ignoresMouseEvents)
        let menu = try #require(status.item.menu)
        status.menuNeedsUpdate(menu)
        let bookIndex = menu.indexOfItem(withTitle: session.title)
        let speedIndex = menu.items.firstIndex { $0.submenu?.title == String(localized: "Playback Speed", bundle: .saezuriApp) }
        let liveIndex = menu.indexOfItem(withTitle: String(localized: "Start Live Captions", bundle: .saezuriApp))
        let speed = try #require(speedIndex)
        #expect(bookIndex >= 0 && bookIndex < speed && speed < liveIndex)
        #expect(menu.item(at: speed + 1)?.isSeparatorItem == true)
        let settingsIndex = menu.indexOfItem(withTitle: String(localized: "Settings…", bundle: .saezuriApp))
        #expect(menu.item(at: settingsIndex - 1)?.isSeparatorItem == true)
        #expect(menu.item(at: settingsIndex + 1)?.title == String(localized: "Quit Saezuri", bundle: .saezuriApp))
        let speedMenu = try #require(menu.item(at: speed)?.submenu)
        let increment = PlayerSession.rateLabel(0.05)
        let faster = speedMenu.indexOfItem(withTitle: String(localized: "Faster by \(increment)", bundle: .saezuriApp))
        try #require(faster >= 0)
        speedMenu.performActionForItem(at: faster)
        #expect(session.playbackRate == 1.05 && session.player.rate == 0)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: String(localized: "Open Library", bundle: .saezuriApp)))
        #expect(session.page == .library && !session.playing && abs(session.position - 15) < 0.1)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: String(localized: "Settings…", bundle: .saezuriApp)))
        #expect(session.page == .settings && !session.playing)
        session.showSettings()
        session.leaveSettings()
        #expect(session.page == .library)
        session.showSettings()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: session.title))
        #expect(session.page == .book && !session.playing)
        session.showSettings()
        #expect(session.playerExpanded)
        session.leaveSettings()
        #expect(session.page == .book && !session.playing)
        session.showLibrary()
        session.resume(try #require(session.currentBook))
        try await wait("点选暂停中的书目后展开并继续播放") { session.page == .book && session.playing }
        session.setPlaying(false)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: String(localized: "Lock Caption Window", bundle: .saezuriApp)))
        #expect(!overlay.locked && !panel.ignoresMouseEvents)
        let view = try #require(panel.contentView as? CaptionCanvas)
        let original = panel.frame
        try drag(view, from: CGPoint(x: original.width/2, y: original.height/2), dx: 29, dy: 26)
        #expect(abs(panel.frame.minX - original.minX - 29) < 2)
        #expect(abs(panel.frame.minY - original.minY - 26) < 2)
        let moved = panel.frame
        try await checkResizeTargets(panel, view: view)
        // Begin 4 pt outside the visible right border.
        try drag(view, from: CGPoint(x: moved.width - 2, y: moved.height/2), dx: -58, dy: 0)
        #expect(abs(panel.frame.width - moved.width + 58) < 2)
        #expect(abs(panel.frame.minX - moved.minX) < 2)
        let resized = panel.frame
        overlay.locked = true
        #expect(panel.ignoresMouseEvents && panel.frame == resized)
        #expect(view.hoveredEdge == nil)
        try await wait("锁定后外缘点击穿透") {
            NSWindow.windowNumber(at: CGPoint(x: resized.maxX - 2, y: resized.midY), belowWindowWithWindowNumber: 0) != panel.windowNumber
        }
        menu.performActionForItem(at: menu.indexOfItem(withTitle: String(localized: "Hide Captions When Paused", bundle: .saezuriApp)))
        #expect(!panel.isVisible)
        #expect(session.setRate(1.15))
        #expect(session.player.rate == 0)
        session.setPlaying(true)
        try await wait("倍速播放恢复字幕") { session.player.rate == Float(1.15) && panel.isVisible }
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
        session.startLiveCaptions()
        try await wait("导入 EPUB 后切入实时字幕") { session.liveCaptions?.status == "test listening" }
        session.stopLiveCaptions()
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
        #expect(again.library.count == 2 && again.playbackRate == 1.15)
        #expect(again.page == .library && again.audioURL == nil && !again.playerExpanded)
        #expect(again.overlay.locked && again.overlay.hideWhenPaused)
        #expect(again.overlay.style == overlay.style)
        var progressUpdates = 0
        let progressObservation = again.$processed.sink { if $0 > 0 { progressUpdates += 1 } }
        defer { progressObservation.cancel() }
        again.resume(try #require(again.library.first))
        #expect(again.page == .book)
        again.setPlaying(false)
        try await wait("重启恢复") { again.cueCount == aligned && abs(again.player.currentTime().seconds - 123.4) < 0.08 }
        again.useImported(try #require(again.currentBook?.srt))
        again.seek(15)
        try await wait("删除原 SRT 后仍可切回") { again.cueCount == 9473 && again.caption == originalCue }
        again.select(.speech)
        try await wait("切换到已完成的转录") { !again.generating && again.cueCount > 0 }
        again.useImported(try #require(again.currentBook?.epub))
        try await wait("切回已完成的 EPUB") { !again.generating && again.cueCount == aligned }
        #expect(progressUpdates == 0)
        let stored = try fm.contentsOfDirectory(at: store.folder, includingPropertiesForKeys: nil)
        #expect(stored.count == 2 && stored.allSatisfy { $0.pathExtension == "json" })
    }

    private func checkResizeTargets(_ panel: NSWindow, view: CaptionCanvas) async throws {
        let frame = panel.frame
        let border = frame.insetBy(dx: 6, dy: 6)
        func hitsPanel(_ x: CGFloat) -> Bool {
            NSWindow.windowNumber(at: CGPoint(x: x, y: border.midY), belowWindowWithWindowNumber: 0) == panel.windowNumber
        }
        try await wait("字幕外缘收到窗口系统的鼠标命中") { hitsPanel(border.minX - 5) && hitsPanel(border.maxX + 5) }
        #expect(!hitsPanel(border.maxX + 7))
        func hover(_ x: CGFloat, _ y: CGFloat, _ expected: NSCursor.FrameResizePosition?) throws {
            let point = panel.convertPoint(fromScreen: CGPoint(x: x, y: y))
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            panel.sendEvent(event)
            #expect(view.hoveredEdge == expected)
        }
        #expect(!panel.isKeyWindow)
        for depth in [-5, -2, 0, 4, 11] {
            try hover(border.minX + CGFloat(depth), border.midY, .left)
            try hover(border.maxX - CGFloat(depth), border.midY, .right)
        }
        try hover(border.maxX - 13, border.midY, nil)
        try hover(border.minX + 10, border.maxY - 10, .topLeft)
        try hover(border.maxX + 3, border.minY - 3, .bottomRight)
        try hover(border.midX, border.maxY + 3, .top)
        try hover(border.midX, border.minY - 3, .bottom)
        try hover(border.midX, border.midY, nil)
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
