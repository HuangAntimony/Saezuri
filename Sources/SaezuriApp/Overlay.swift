import AppKit
import Carbon.HIToolbox
import CoreText
import SwiftUI

struct CaptionStyle: Codable, Equatable {
    var vertical = false
    var fontName = "HiraginoSans-W4"
    var size: Double = 36
    var red = 1.0, green = 1.0, blue = 1.0
    var horizontalPosition = 0.5, verticalPosition = 0.1
    var lineFraction = 0.70

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

@MainActor
final class CaptionOverlay: ObservableObject {
    @Published var style: CaptionStyle {
        didSet {
            if let data = try? JSONEncoder().encode(style) { UserDefaults.standard.set(data, forKey: "captionStyle") }
            refresh()
        }
    }
    @Published private(set) var shown = true
    private let window: NSPanel
    private let canvas = CaptionCanvas()
    private var caption = ""
    private var screenObserver: NSObjectProtocol?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    @Published private(set) var shortcutAvailable = false

    init() {
        style = UserDefaults.standard.data(forKey: "captionStyle")
            .flatMap { try? JSONDecoder().decode(CaptionStyle.self, from: $0) } ?? CaptionStyle()
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        window.title = "Saezuri 字幕"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = canvas
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        installHotKey()
    }

    func setCaption(_ text: String) {
        guard text != caption else { return }
        caption = text
        refresh()
    }

    func toggle() {
        shown.toggle()
        refresh()
    }

    func refresh() {
        guard shown, !caption.isEmpty, let screen = NSApp.mainWindow?.screen ?? window.screen ?? NSScreen.main else {
            window.orderOut(nil)
            return
        }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let size = canvas.layout(caption, style: style, in: area.size)
        let x = area.minX + (area.width - size.width) * style.horizontalPosition
        let y = area.minY + (area.height - size.height) * style.verticalPosition
        window.setFrame(NSRect(origin: .init(x: x.rounded(), y: y.rounded()), size: size), display: true)
        canvas.needsDisplay = true
        window.orderFrontRegardless()
    }

    func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        window.orderOut(nil)
    }

    private func installHotKey() {
        let identifier = EventHotKeyID(signature: 0x5341455a, id: 1)
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == 0x5341455a, key.id == 1 else { return OSStatus(eventNotHandledErr) }
            let overlay = Unmanaged<CaptionOverlay>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in overlay.toggle() }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
        guard installed == noErr else { return }
        shortcutAvailable = RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(cmdKey | optionKey),
                                               identifier, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
}

final class CaptionCanvas: NSView {
    private var frameToDraw: CTFrame?
    private let padding: CGFloat = 9

    /// Wrap along the requested line length, then find the smallest cross dimension
    /// that still contains every glyph. This also works for right-to-left column flow.
    func layout(_ caption: String, style: CaptionStyle, in available: CGSize) -> CGSize {
        let vertical = style.vertical
        let maxWidth = max(1, floor(available.width - 2 * padding))
        let maxHeight = max(1, floor(available.height - 2 * padding))
        let length = max(1, floor((vertical ? maxHeight : maxWidth) * min(1, max(0.15, style.lineFraction))))
        let crossLimit = vertical ? maxWidth : maxHeight
        var fontSize = CGFloat(style.size)
        let fullLength = (caption as NSString).length
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = vertical ? .natural : .center
        paragraph.lineBreakMode = .byWordWrapping
        let direction = vertical ? CTFrameProgression.rightToLeft : .topToBottom
        let frameOptions = [kCTFrameProgressionAttributeName: direction.rawValue] as CFDictionary
        func size(_ cross: CGFloat) -> CGSize {
            vertical ? CGSize(width: cross, height: length) : CGSize(width: length, height: cross)
        }
        while true {
            let font = NSFont(name: style.fontName, size: fontSize)
                ?? NSFontManager.shared.font(withFamily: style.fontName, traits: [], weight: 5, size: fontSize)
                ?? NSFont.systemFont(ofSize: fontSize)
            let text = NSAttributedString(string: caption, attributes: [
                .font: font, .foregroundColor: style.color, .paragraphStyle: paragraph,
                NSAttributedString.Key(kCTVerticalFormsAttributeName as String): vertical,
                NSAttributedString.Key(kCTLanguageAttributeName as String): "ja"
            ])
            let setter = CTFramesetterCreateWithAttributedString(text)
            func create(_ cross: CGFloat) -> CTFrame {
                let rect = CGRect(origin: CGPoint(x: padding, y: padding), size: size(cross))
                return CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), frameOptions)
            }
            func fits(_ frame: CTFrame) -> Bool { CTFrameGetVisibleStringRange(frame).length == fullLength }
            let maxFrame = create(crossLimit)
            if !fits(maxFrame) && fontSize > 8 {
                fontSize = max(8, floor(fontSize * 0.85))
                continue
            }
            var low: CGFloat = 0, high = crossLimit
            while high - low > 1 {
                let mid = floor((low + high) / 2)
                if fits(create(mid)) { high = mid } else { low = mid }
            }
            let cross = min(crossLimit, ceil(high + fontSize * 0.25))
            frameToDraw = create(cross)
            let content = size(cross)
            setAccessibilityElement(true)
            setAccessibilityLabel(caption)
            return CGSize(width: ceil(content.width + 2 * padding), height: ceil(content.height + 2 * padding))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let frameToDraw, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.95).cgColor)
        CTFrameDraw(frameToDraw, ctx)
        ctx.restoreGState()
    }
}
