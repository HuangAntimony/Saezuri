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
    var horizontalHeight: Double?
    var verticalWidth: Double?
    var displayID: UInt32?

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    mutating func restoreDefaultTextAppearance() {
        let defaults = CaptionStyle()
        fontName = defaults.fontName
        size = defaults.size
        red = defaults.red
        green = defaults.green
        blue = defaults.blue
    }
}

@MainActor
final class CaptionOverlay: ObservableObject {
    private let defaults: UserDefaults
    @Published var style: CaptionStyle {
        didSet {
            if !canvas.isDragging { saveStyle() }
            refresh()
        }
    }
    @Published var locked: Bool {
        didSet {
            defaults.set(locked, forKey: "overlayLocked")
            configureInteraction()
            refresh()
        }
    }
    @Published var hideWhenPaused: Bool {
        didSet {
            defaults.set(hideWhenPaused, forKey: "hideWhenPaused")
            refresh()
        }
    }
    @Published private(set) var shown = true
    private let window: NSPanel
    private let canvas = CaptionCanvas()
    private(set) var caption = ""
    @Published private(set) var liveMode = false
    @Published var autoClearLive: Bool {
        didSet {
            defaults.set(autoClearLive, forKey: "autoClearLive")
            scheduleLiveClear()
        }
    }
    @Published private(set) var liveClearSeconds: Int
    func setLiveClearSeconds(_ seconds: Int) {
        guard seconds > 0 else { return }
        liveClearSeconds = seconds
        defaults.set(seconds, forKey: "liveClearSeconds")
        scheduleLiveClear()
    }
    private var finalizedAt: ContinuousClock.Instant?
    private var clearTask: Task<Void, Never>?
    var shouldDisplay: Bool {
        shown && (liveMode || !hideWhenPaused || playing) && (!caption.isEmpty || ((liveMode || loaded) && !locked))
    }

    private var loaded = false
    private var playing = false
    private var screenObserver: NSObjectProtocol?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    @Published private(set) var shortcutAvailable = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let previousStyle = defaults.persistentDomain(forName: "com.saezuri.player")?["captionStyle"] as? Data
        style = (defaults.data(forKey: "captionStyle") ?? previousStyle)
            .flatMap { try? JSONDecoder().decode(CaptionStyle.self, from: $0) } ?? CaptionStyle()
        locked = defaults.object(forKey: "overlayLocked") as? Bool ?? true
        hideWhenPaused = defaults.bool(forKey: "hideWhenPaused")
        autoClearLive = defaults.object(forKey: "autoClearLive") as? Bool ?? true
        let seconds = defaults.integer(forKey: "liveClearSeconds")
        liveClearSeconds = seconds > 0 ? seconds : 5
        window = CaptionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        window.title = String(localized: "Saezuri Captions", bundle: .saezuriApp)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.acceptsMouseMovedEvents = true
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = canvas
        canvas.onDrag = { [weak self] frame in self?.place(frame) }
        canvas.onDragEnd = { [weak self] in self?.saveStyle() }
        configureInteraction()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        installHotKey()
    }

    func setCaption(_ text: String) {
        guard text != caption else { return }
        caption = text
        refresh()
    }

    func setLiveMode(_ active: Bool) {
        clearTask?.cancel()
        finalizedAt = nil
        liveMode = active
        caption = ""
        refresh()
    }

    func showLiveCaption(_ text: String, isFinal: Bool) {
        guard liveMode else { return }
        setCaption(text)
        finalizedAt = isFinal && !text.isEmpty ? .now : nil
        scheduleLiveClear()
    }

    private func scheduleLiveClear() {
        clearTask?.cancel()
        guard liveMode, autoClearLive, let finalizedAt else { return }
        let deadline = finalizedAt.advanced(by: .seconds(liveClearSeconds))
        clearTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finalizedAt = nil
            self?.setCaption("")
        }
    }

    func toggle() {
        shown.toggle()
        refresh()
    }

    func setPlayback(loaded: Bool, playing: Bool) {
        guard self.loaded != loaded || self.playing != playing else { return }
        self.loaded = loaded
        self.playing = playing
        refresh()
    }

    private func saveStyle() {
        if let data = try? JSONEncoder().encode(style) { defaults.set(data, forKey: "captionStyle") }
    }

    private func configureInteraction() {
        window.ignoresMouseEvents = locked
        canvas.editable = !locked
        window.invalidateCursorRects(for: canvas)
    }

    private func place(_ frame: NSRect) {
        guard !locked, let screen = NSScreen.screens.max(by: {
            func overlap(_ screen: NSScreen) -> CGFloat {
                let r = frame.intersection(screen.frame)
                return r.isNull ? 0 : r.width * r.height
            }
            return overlap($0) < overlap($1)
        }) else { return }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        var next = style
        next.displayID = screen.displayID
        next.horizontalPosition = min(1, max(0, (frame.minX - area.minX) / max(1, area.width - width)))
        next.verticalPosition = min(1, max(0, (frame.minY - area.minY) / max(1, area.height - height)))
        if next.vertical {
            next.lineFraction = height / area.height
            next.verticalWidth = width / area.width
        } else {
            next.lineFraction = width / area.width
            next.horizontalHeight = height / area.height
        }
        style = next
    }

    func refresh() {
        guard shouldDisplay,
              let screen = NSScreen.screens.first(where: { $0.displayID == style.displayID })
                ?? NSApp.mainWindow?.screen ?? NSScreen.main else {
            canvas.endInteraction()
            window.orderOut(nil)
            return
        }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let width = style.vertical ? (style.verticalWidth ?? 0.22) : style.lineFraction
        let height = style.vertical ? style.lineFraction : (style.horizontalHeight ?? 0.18)
        let size = CGSize(width: min(area.width, max(80, (area.width * width).rounded())),
                          height: min(area.height, max(44, (area.height * height).rounded())))
        canvas.fit(caption, style: style, in: size)
        let x = area.minX + (area.width - size.width) * style.horizontalPosition
        let y = area.minY + (area.height - size.height) * style.verticalPosition
        let viewport = NSRect(origin: .init(x: x.rounded(), y: y.rounded()), size: size)
        window.setFrame(viewport.insetBy(dx: -CaptionCanvas.margin, dy: -CaptionCanvas.margin), display: true)
        canvas.needsDisplay = true
        window.orderFrontRegardless()
    }

    func stop() {
        clearTask?.cancel()
        canvas.endInteraction()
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

private extension NSScreen {
    var displayID: UInt32? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}

final class CaptionPanel: NSPanel {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved, let canvas = contentView as? CaptionCanvas, canvas.editable,
           canvas.bounds.contains(canvas.convert(event.locationInWindow, from: nil)) {
            canvas.mouseMoved(with: event)
        } else {
            super.sendEvent(event)
        }
    }
}

final class CaptionCanvas: NSView {
    // The panel extends past the visible border so WindowServer also routes outside presses to it.
    static let margin: CGFloat = 6
    private let innerEdge: CGFloat = 12
    private let corner: CGFloat = 20
    private var viewport: NSRect { bounds.insetBy(dx: Self.margin, dy: Self.margin) }
    private var frameToDraw: CTFrame?
    private let padding: CGFloat = 9
    private var drawOffset = CGPoint.zero
    var editable = false {
        didSet {
            if !editable { endInteraction() }
            updateTrackingAreas()
            needsDisplay = true
        }
    }
    private var tracking: NSTrackingArea?
    private var pointerInside = false
    private(set) var hoveredEdge: NSCursor.FrameResizePosition? {
        didSet { if oldValue != hoveredEdge { needsDisplay = true } }
    }
    var onDrag: ((NSRect) -> Void)?
    var onDragEnd: (() -> Void)?
    private var drag: (frame: NSRect, origin: NSPoint, edge: NSCursor.FrameResizePosition?)?
    var isDragging: Bool { drag != nil }

    // The eight resize targets share their geometry with the cursor hit areas.
    private var handles: [(NSCursor.FrameResizePosition, NSRect)] {
        let g = corner, band = innerEdge + Self.margin
        let w = bounds.width, h = bounds.height
        return [
            (.bottomLeft, NSRect(x: 0, y: 0, width: g, height: g)),
            (.bottomRight, NSRect(x: w-g, y: 0, width: g, height: g)),
            (.topLeft, NSRect(x: 0, y: h-g, width: g, height: g)),
            (.topRight, NSRect(x: w-g, y: h-g, width: g, height: g)),
            (.left, NSRect(x: 0, y: g, width: band, height: h-2*g)),
            (.right, NSRect(x: w-band, y: g, width: band, height: h-2*g)),
            (.bottom, NSRect(x: g, y: 0, width: w-2*g, height: band)),
            (.top, NSRect(x: g, y: h-band, width: w-2*g, height: band))
        ]
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard editable else { return }
        addCursorRect(viewport.insetBy(dx: innerEdge, dy: innerEdge), cursor: .openHand)
        for (edge, rect) in handles { addCursorRect(rect, cursor: .frameResize(position: edge, directions: .all)) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking); self.tracking = nil }
        guard editable else { return }
        // .activeAlways supports mouse movement even when another app has keyboard focus.
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private func updateHover(_ event: NSEvent) {
        guard editable, !isDragging else { return }
        pointerInside = true
        let point = convert(event.locationInWindow, from: nil)
        hoveredEdge = handles.first { $0.1.contains(point) }?.0
        if let hoveredEdge { NSCursor.frameResize(position: hoveredEdge, directions: .all).set() }
        else { NSCursor.openHand.set() }
    }

    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) {
        if !isDragging { endInteraction() }
    }

    func endInteraction() {
        if isDragging { drag = nil; onDragEnd?() }
        if pointerInside { NSCursor.arrow.set(); pointerInside = false }
        hoveredEdge = nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { editable }

    override func mouseDown(with event: NSEvent) {
        guard editable, let window else { return }
        updateHover(event)
        let frame = window.frame.insetBy(dx: Self.margin, dy: Self.margin)
        drag = (frame, window.convertPoint(toScreen: event.locationInWindow), hoveredEdge)
        if hoveredEdge == nil { NSCursor.closedHand.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard editable, let drag, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - drag.origin.x, dy = point.y - drag.origin.y
        let f = drag.frame
        guard let edge = drag.edge else { onDrag?(f.offsetBy(dx: dx, dy: dy)); return }
        var x0 = f.minX, x1 = f.maxX, y0 = f.minY, y1 = f.maxY
        let limit = window.screen?.visibleFrame.insetBy(dx: 8, dy: 8) ?? .infinite
        if [.left, .topLeft, .bottomLeft].contains(edge) { x0 = max(limit.minX, min(x0 + dx, x1 - 80)) }
        if [.right, .topRight, .bottomRight].contains(edge) { x1 = min(limit.maxX, max(x1 + dx, x0 + 80)) }
        if [.bottom, .bottomLeft, .bottomRight].contains(edge) { y0 = max(limit.minY, min(y0 + dy, y1 - 44)) }
        if [.top, .topLeft, .topRight].contains(edge) { y1 = min(limit.maxY, max(y1 + dy, y0 + 44)) }
        onDrag?(NSRect(x: x0, y: y0, width: x1-x0, height: y1-y0))
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        drag = nil
        onDragEnd?()
        if bounds.contains(convert(event.locationInWindow, from: nil)) { updateHover(event) }
        else { endInteraction() }
    }

    func fit(_ caption: String, style: CaptionStyle, in viewport: CGSize) {
        if caption.isEmpty {
            frameToDraw = nil
            setAccessibilityLabel(nil)
            return
        }
        var fitted = style
        fitted.lineFraction = 1
        let used = layout(caption, style: fitted, in: viewport)
        drawOffset = CGPoint(x: Self.margin + floor((viewport.width-used.width)/2), y: Self.margin + floor((viewport.height-used.height)/2))
    }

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
            if !fits(maxFrame) && fontSize > 1 {
                fontSize = max(1, floor(fontSize * 0.85))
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
        if editable {
            // Fully clear pixels can let clicks through a nonopaque NSPanel.
            NSColor.black.withAlphaComponent(0.025).setFill()
            bounds.fill()
            let outline = NSBezierPath(roundedRect: viewport.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSColor.black.withAlphaComponent(0.23).setFill()
            outline.fill()
            NSColor.white.withAlphaComponent(0.65).setStroke()
            outline.stroke()
            drawHandles()
        }
        guard let frameToDraw, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: drawOffset.x, y: drawOffset.y)
        ctx.textMatrix = .identity
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.95).cgColor)
        CTFrameDraw(frameToDraw, ctx)
        ctx.restoreGState()
    }

    private func drawHandles() {
        let r = viewport.insetBy(dx: 1.5, dy: 1.5)
        func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat) {
            let path = NSBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.move(to: a)
            path.line(to: b)
            path.stroke()
        }
        NSColor.white.withAlphaComponent(0.88).setStroke()
        for x in [r.minX, r.maxX] {
            line(CGPoint(x: x, y: r.midY - 7), CGPoint(x: x, y: r.midY + 7), width: 3)
        }
        guard let edge = hoveredEdge else { return }
        NSColor.controlAccentColor.setStroke()
        let left = [.left, .topLeft, .bottomLeft].contains(edge)
        let top = [.top, .topLeft, .topRight].contains(edge)
        let x = left ? r.minX : r.maxX, y = top ? r.maxY : r.minY
        switch edge {
        case .left, .right:
            line(CGPoint(x: x, y: r.minY + 7), CGPoint(x: x, y: r.maxY - 7), width: 3)
        case .top, .bottom:
            line(CGPoint(x: r.minX + 7, y: y), CGPoint(x: r.maxX - 7, y: y), width: 3)
        default:
            let p = CGPoint(x: x, y: y)
            line(p, CGPoint(x: x + (left ? 13 : -13), y: y), width: 3)
            line(p, CGPoint(x: x, y: y + (top ? -13 : 13)), width: 3)
        }
    }
}
