import AppKit

@MainActor
enum BluebirdIcon {
    static let template: NSImage = {
        var url = Bundle.main.url(forResource: "StatusBirdTemplate", withExtension: "svg")
        #if SWIFT_PACKAGE
        if url == nil { url = Bundle.module.url(forResource: "StatusBirdTemplate", withExtension: "svg") }
        #endif
        let image = url.flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "Saezuri")!
        image.isTemplate = true
        image.size = NSSize(width: 20, height: 14)
        image.accessibilityDescription = "Saezuri"
        return image
    }()
}

@MainActor
final class PlayerStatusItem: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let session: PlayerSession
    private let showPlayer: () -> Void

    init(session: PlayerSession, showPlayer: @escaping () -> Void) {
        self.session = session
        self.showPlayer = showPlayer
        super.init()
        guard let button = item.button else { return }
        button.image = BluebirdIcon.template
        button.toolTip = "Saezuri · 可拖入 M4B、SRT 或 EPUB"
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
        action("打开书库", #selector(showLibrary), in: menu)
        action("打开文件…", #selector(openFiles), in: menu)
        menu.addItem(.separator())
        if session.audioURL != nil {
            action(session.title, #selector(show), in: menu)
            action(session.playing ? "暂停" : "播放", #selector(togglePlayback), in: menu)
        }
        let speeds = NSMenu(title: "播放倍速")
        for rate in PlayerSession.rates {
            let option = action(PlayerSession.rateLabel(rate), #selector(changeRate(_:)), in: speeds)
            option.representedObject = rate
            option.state = session.playbackRate == rate ? .on : .off
        }
        let rateItem = NSMenuItem(title: "播放倍速", action: nil, keyEquivalent: "")
        rateItem.submenu = speeds
        menu.addItem(rateItem)
        menu.addItem(.separator())
        action("显示字幕", #selector(showCaptions), in: menu).state = session.overlay.shown ? .on : .off
        action("锁定字幕窗口", #selector(lock), in: menu).state = session.overlay.locked ? .on : .off
        action("暂停时隐藏字幕", #selector(autoHide), in: menu).state = session.overlay.hideWhenPaused ? .on : .off
        action("设置…", #selector(settings), in: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Saezuri", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    @discardableResult private func action(_ title: String, _ selector: Selector, in menu: NSMenu) -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
        entry.target = self
        return entry
    }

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
