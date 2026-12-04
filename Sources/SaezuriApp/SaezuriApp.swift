import AppKit
import SwiftUI

@main
enum SaezuriApplication {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var session: PlayerSession!
    private var window: NSWindow!
    private var statusItem: PlayerStatusItem?
    private var queued: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let overlay = CaptionOverlay()
        session = PlayerSession(overlay: overlay)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 390),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Saezuri"
        window.minSize = NSSize(width: 490, height: 385)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: PlayerView(session: session, overlay: overlay))
        window.center()
        window.setFrameAutosaveName("SaezuriPlayer")
        configureMenu()
        statusItem = PlayerStatusItem(session: session, showPlayer: { [weak self] in self?.showPlayer() })
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Finder supplies open-document events. Explicit paths also work when
        // starting the bundled executable from a terminal.
        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
        let urls = queued + paths.map { URL(fileURLWithPath: $0) }
        queued.removeAll()
        if !urls.isEmpty { session.open(urls) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if session == nil { queued += urls } else { session.open(urls) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { session?.stop() }

    private func configureMenu() {
        let bar = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let parent = NSMenuItem()
            let menu = NSMenu(title: title)
            parent.submenu = menu
            bar.addItem(parent)
            return menu
        }
        let appMenu = submenu("Saezuri")
        appMenu.addItem(withTitle: "关于 Saezuri", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Saezuri", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 Saezuri", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("文件")
        file.addItem(withTitle: "打开…", action: #selector(openFiles), keyEquivalent: "o").target = self
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let playback = submenu("播放")
        playback.addItem(withTitle: "播放／暂停", action: #selector(togglePlayback), keyEquivalent: " ").target = self
        playback.addItem(withTitle: "上一句", action: #selector(previousSentence), keyEquivalent: "[").target = self
        playback.addItem(withTitle: "下一句", action: #selector(nextSentence), keyEquivalent: "]").target = self
        playback.addItem(.separator())
        playback.addItem(withTitle: "显示／隐藏字幕", action: #selector(toggleOverlay), keyEquivalent: "").target = self
        let windows = submenu("窗口")
        windows.addItem(withTitle: "显示播放器", action: #selector(showPlayer), keyEquivalent: "").target = self
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    @objc private func openFiles() { OpenMedia.choose(["m4b","srt","epub"], for: session, allowsMultiple: true) }
    @objc private func togglePlayback() { session.setPlaying(!session.playing) }
    @objc private func previousSentence() { session.jump(forward: false) }
    @objc private func nextSentence() { session.jump(forward: true) }
    @objc private func toggleOverlay() { session.overlay.toggle() }
    @objc private func showPlayer() {
        NSApp.activate(ignoringOtherApps: true)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }
}
