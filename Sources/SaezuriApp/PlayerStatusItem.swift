import AppKit

@MainActor
enum BluebirdIcon {
    static let template: NSImage = {
        let url = Bundle.saezuriApp.url(forResource: "StatusBirdTemplate", withExtension: "svg")
        let image = url.flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "Saezuri")!
        image.isTemplate = true
        image.size = NSSize(width: 20, height: 14)
        image.accessibilityDescription = "Saezuri"
        return image
    }()
}

@MainActor
final class PlayerStatusItem: NSObject, NSMenuDelegate, NSMenuItemValidation {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let session: PlayerSession
    private let showPlayer: () -> Void

    init(session: PlayerSession, showPlayer: @escaping () -> Void) {
        self.session = session
        self.showPlayer = showPlayer
        super.init()
        guard let button = item.button else { return }
        button.image = BluebirdIcon.template
        button.toolTip = String(localized: "Saezuri · Drop M4B, SRT, or EPUB files", bundle: .saezuriApp)
        let drop = StatusFileDrop(frame: button.bounds)
        drop.onOpen = { [weak session] in session?.open($0) }
        drop.autoresizingMask = [.width, .height]
        button.addSubview(drop)
        let menu = NSMenu(title: "Saezuri")
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        action(String(localized: "Open Library", bundle: .saezuriApp), #selector(showLibrary), in: menu)
        action(String(localized: "Open Files…", bundle: .saezuriApp), #selector(openFiles), in: menu)
        if session.audioURL != nil {
            menu.addItem(.separator())
            action(session.title, #selector(show), in: menu)
            action(session.playing ? String(localized: "Pause", bundle: .saezuriApp) : String(localized: "Play", bundle: .saezuriApp), #selector(togglePlayback), in: menu)
            addSpeedMenu(to: menu)
        }
        menu.addItem(.separator())
        if let failure = session.liveFailure {
            menu.addItem(withTitle: failure, action: nil, keyEquivalent: "")
        }
        let listening = session.liveCaptions != nil
        action(listening ? String(localized: "Stop Live Captions", bundle: .saezuriApp) : String(localized: "Start Live Captions", bundle: .saezuriApp),
               #selector(toggleLiveCaptions), in: menu)
        if listening {
            action(String(localized: "Show Live Transcript", bundle: .saezuriApp), #selector(showLive), in: menu)
        }
        menu.addItem(.separator())
        action(String(localized: "Show Captions", bundle: .saezuriApp), #selector(showCaptions), in: menu).state = session.overlay.shown ? .on : .off
        action(String(localized: "Lock Caption Window", bundle: .saezuriApp), #selector(lock), in: menu).state = session.overlay.locked ? .on : .off
        action(String(localized: "Hide Captions When Paused", bundle: .saezuriApp), #selector(autoHide), in: menu).state = session.overlay.hideWhenPaused ? .on : .off
        menu.addItem(.separator())
        action(String(localized: "Settings…", bundle: .saezuriApp), #selector(settings), in: menu)
        menu.addItem(withTitle: String(localized: "Quit Saezuri", bundle: .saezuriApp), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    private func addSpeedMenu(to menu: NSMenu) {
        let speedTitle = String(localized: "Playback Speed", bundle: .saezuriApp)
        let speeds = NSMenu(title: speedTitle)
        let step = PlayerSession.rateLabel(PlayerSession.rateStep)
        action(String(localized: "Slower by \(step)", bundle: .saezuriApp), #selector(changeRate(_:)), in: speeds)
            .representedObject = session.rate(offsetBySteps: -1)
        action(String(localized: "Faster by \(step)", bundle: .saezuriApp), #selector(changeRate(_:)), in: speeds)
            .representedObject = session.rate(offsetBySteps: 1)
        speeds.addItem(.separator())
        let selected = session.playbackRate
        let presets = PlayerSession.ratePresets
        let rates = presets.contains(selected) ? presets : (presets + [selected]).sorted()
        for rate in rates {
            let option = action(PlayerSession.rateLabel(rate), #selector(changeRate(_:)), in: speeds)
            option.representedObject = rate
            option.state = rate == selected ? .on : .off
        }
        let label = PlayerSession.rateLabel(selected)
        let title = String(localized: "Playback Speed · \(label)", bundle: .saezuriApp)
        let rateItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        rateItem.submenu = speeds
        menu.addItem(rateItem)
    }

    @discardableResult private func action(_ title: String, _ selector: Selector, in menu: NSMenu) -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
        entry.target = self
        return entry
    }

    @objc private func toggleLiveCaptions() {
        if session.liveCaptions == nil { session.startLiveCaptions() } else { session.stopLiveCaptions() }
    }
    @objc private func showLive() { session.showLiveCaptions(); showPlayer() }
    @objc private func togglePlayback() { session.setPlaying(!session.playing) }
    @objc private func show() { session.showBook(); showPlayer() }
    @objc private func showLibrary() { session.showLibrary(); showPlayer() }
    @objc private func settings() { session.showSettings(); showPlayer() }
    @objc private func openFiles() {
        showPlayer()
        OpenMedia.choose(["m4b", "srt", "epub"], for: session, allowsMultiple: true)
    }
    @objc private func showCaptions() { session.overlay.toggle() }
    @objc private func lock() { session.overlay.locked.toggle() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(autoHide): return session.liveCaptions == nil
        case #selector(changeRate(_:)): return item.representedObject != nil
        default: return true
        }
    }
    @objc private func autoHide() { session.overlay.hideWhenPaused.toggle() }
    @objc private func changeRate(_ sender: NSMenuItem) {
        if let rate = sender.representedObject as? Double { session.setRate(rate) }
    }
}

/// Keep the system button's native menu tracking while providing a file drop target.
final class StatusFileDrop: NSView {
    var onOpen: (([URL]) -> Void)?
    private var button: NSStatusBarButton? { superview as? NSStatusBarButton }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { button?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { button?.mouseDown(with: event) }

    static func files(in board: NSPasteboard) -> [URL] {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { ["m4b", "srt", "epub"].contains($0.pathExtension.lowercased()) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.files(in: sender.draggingPasteboard).isEmpty else { return [] }
        button?.highlight(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { button?.highlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        return receive(sender.draggingPasteboard)
    }

    func receive(_ board: NSPasteboard) -> Bool {
        let urls = Self.files(in: board)
        guard !urls.isEmpty, onOpen != nil else { return false }
        onOpen?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { button?.highlight(false) }
}
