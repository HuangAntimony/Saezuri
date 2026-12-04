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
private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var session: PlayerSession!
    private var window: NSWindow!
    private var statusItem: PlayerStatusItem?
    private var queued: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let overlay = CaptionOverlay()
        session = PlayerSession(overlay: overlay)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Saezuri"
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 460, height: 340)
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
        appMenu.addItem(withTitle: String(localized: "About Saezuri", bundle: .module), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Settings…", bundle: .module), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Hide Saezuri", bundle: .module), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: String(localized: "Quit Saezuri", bundle: .module), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu(String(localized: "File", bundle: .module))
        file.addItem(withTitle: String(localized: "Open Files…", bundle: .module), action: #selector(openFiles), keyEquivalent: "o").target = self
        file.addItem(withTitle: String(localized: "Close Window", bundle: .module), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let playback = submenu(String(localized: "Playback", bundle: .module))
        let play = playback.addItem(withTitle: String(localized: "Play/Pause", bundle: .module), action: #selector(togglePlayback), keyEquivalent: " ")
        play.target = self
        play.keyEquivalentModifierMask = []
        playback.addItem(withTitle: String(localized: "Previous Sentence", bundle: .module), action: #selector(previousSentence), keyEquivalent: "[").target = self
        playback.addItem(withTitle: String(localized: "Next Sentence", bundle: .module), action: #selector(nextSentence), keyEquivalent: "]").target = self
        playback.addItem(.separator())
        playback.addItem(withTitle: String(localized: "Show/Hide Captions", bundle: .module), action: #selector(toggleOverlay), keyEquivalent: "").target = self
        let windows = submenu(String(localized: "Window", bundle: .module))
        windows.addItem(withTitle: String(localized: "Library", bundle: .module), action: #selector(showLibrary), keyEquivalent: "1").target = self
        windows.addItem(withTitle: String(localized: "Current Audiobook", bundle: .module), action: #selector(showNowPlaying), keyEquivalent: "2").target = self
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    @objc private func openFiles() {
        showPlayer()
        OpenMedia.choose(["m4b","srt","epub"], for: session, allowsMultiple: true)
    }
    @objc private func togglePlayback() { session.setPlaying(!session.playing) }
    @objc private func previousSentence() { session.jump(forward: false) }
    @objc private func nextSentence() { session.jump(forward: true) }
    @objc private func toggleOverlay() { session.overlay.toggle() }
    @objc private func showLibrary() { session.showLibrary(); showPlayer() }
    @objc private func showNowPlaying() { session.showBook(); showPlayer() }

    @objc private func showSettings() {
        session.showSettings()
        showPlayer()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(togglePlayback):
            return session.audioURL != nil && session.page != .live && session.page != .settings && window.attachedSheet == nil
        case #selector(previousSentence): return session.liveCaptions == nil && session.canGoBack
        case #selector(nextSentence): return session.liveCaptions == nil && session.canGoForward
        case #selector(showNowPlaying): return session.audioURL != nil
        default: return true
        }
    }
    @objc private func showPlayer() {
        NSApp.activate(ignoringOtherApps: true)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }
}
