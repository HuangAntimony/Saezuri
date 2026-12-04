import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum OpenMedia {
    static func choose(_ extensions: [String], for session: PlayerSession, allowsMultiple: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = allowsMultiple
        panel.canChooseDirectories = false
        panel.prompt = "打开"
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { session.open(panel.urls) }
        }
        if let window = NSApp.mainWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }
}

// Use the deployment-compatible State property wrapper when building with standalone CLT.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct PlayerView: View {
    @ObservedObject var session: PlayerSession
    @ObservedObject var overlay: CaptionOverlay
    @ViewState private var adjusting = false
    @ViewState private var scrub = 0.0
    @ViewState private var showAppearance = false
    private var browsing: Bool { session.showingLibrary || session.audioURL == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Image(nsImage: BluebirdIcon.template).renderingMode(.template).foregroundStyle(.tint)
                Text(browsing && !session.library.isEmpty ? "书库" : "Saezuri").font(.headline)
                Spacer()
                if session.audioURL != nil {
                    Button {
                        session.showingLibrary.toggle()
                    } label: {
                        Label(browsing ? "返回播放" : "书库", systemImage: browsing ? "play.circle" : "books.vertical")
                    }
                }
                if !browsing {
                    Picker("播放倍速", selection: Binding(get: { session.playbackRate }, set: { _ = session.setRate($0) })) {
                        ForEach(PlayerSession.rates, id: \.self) { rate in
                            Text(PlayerSession.rateLabel(rate)).tag(rate)
                        }
                    }.fixedSize()
                }
                if !session.library.isEmpty {
                    Button { OpenMedia.choose(["m4b","srt","epub"], for: session, allowsMultiple: true) } label: {
                        Label("打开文件", systemImage: "folder")
                    }
                }
            }
            if browsing && !session.library.isEmpty {
                LibraryView(books: session.library, resume: session.resume)
                if session.audioURL == nil, !session.status.isEmpty {
                    Text(session.status).font(.caption).foregroundStyle(.secondary)
                }
            } else if session.audioURL == nil {
                VStack(spacing: 14) {
                    Image(systemName: "book.pages").font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
                    Text("打开 M4B 有声书").font(.title2.weight(.medium))
                    Text(session.status.isEmpty ? "可同时选择 SRT 字幕或配套 EPUB。" : session.status).foregroundStyle(.secondary)
                    Button("选择文件…") { OpenMedia.choose(["m4b","srt","epub"], for: session, allowsMultiple: true) }
                        .buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Text(session.title).font(.system(.title, design: .serif).weight(.medium)).lineLimit(2)
                    HStack(spacing: 8) {
                        Text(session.source.label)
                        Text("·")
                        Text("\(session.cueCount) 条字幕").monospacedDigit()
                    }.font(.subheadline).foregroundStyle(.secondary)
                }
                VStack(spacing: 8) {
                    Slider(value: Binding(get: { adjusting ? scrub : min(session.position, max(1, session.duration)) },
                                          set: { scrub = $0 }),
                           in: 0...max(1, session.duration), onEditingChanged: { started in
                        if started { scrub = session.position }
                        else { session.seek(scrub) }
                        adjusting = started
                    }).accessibilityLabel("播放进度")
                    HStack {
                        Text(Self.clock(adjusting ? scrub : session.position))
                        Spacer()
                        Text(Self.clock(session.duration))
                    }.monospacedDigit().font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 22) {
                    Spacer()
                    transport("backward.end.fill", "上一句", enabled: session.canGoBack) { session.jump(forward: false) }
                    Button { session.setPlaying(!session.playing) } label: {
                        Image(systemName: session.playing ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 43)).foregroundStyle(.tint)
                    }.buttonStyle(.plain).keyboardShortcut(.space, modifiers: []).accessibilityLabel(session.playing ? "暂停" : "播放")
                    transport("forward.end.fill", "下一句", enabled: session.canGoForward) { session.jump(forward: true) }
                    Spacer()
                }
                Divider()
                HStack(spacing: 10) {
                    Menu {
                        Button("使用日语转录") { session.select(.speech) }
                        if let srt = session.currentBook?.srt {
                            Button("使用已导入的 SRT") { session.useImported(srt) }
                        }
                        if let epub = session.currentBook?.epub {
                            Button("使用已导入的 EPUB") { session.useImported(epub) }
                        }
                        Divider()
                        Button("导入 SRT…") { OpenMedia.choose(["srt"], for: session) }
                        Button("导入 EPUB…") { OpenMedia.choose(["epub"], for: session) }
                    } label: { Label("字幕来源", systemImage: "captions.bubble") }
                    .fixedSize()
                    Button { overlay.toggle() } label: {
                        Label(overlay.shown ? "隐藏字幕" : "显示字幕", systemImage: overlay.shown ? "eye.slash" : "eye")
                    }.help(overlay.shortcutAvailable ? "⌥⌘L" : "全局快捷键暂不可用，可用本按钮切换")
                    Spacer()
                    Button { showAppearance.toggle() } label: { Label("外观", systemImage: "slider.horizontal.3") }
                        .popover(isPresented: $showAppearance) { AppearanceView(overlay: overlay) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(session.status).lineLimit(1)
                        Spacer()
                        if session.generating && session.processed > 0 {
                            Text("已处理 \(Self.clock(session.processed))").monospacedDigit()
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                    if session.generating && session.duration > 0 {
                        ProgressView(value: min(session.processed,session.duration), total: session.duration).controlSize(.small)
                    }
                }
            }
            if let error = session.errorMessage {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button { session.errorMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.foregroundStyle(.red)
            }
        }
        .padding(26)
        .frame(minWidth: 490, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in session.open(urls); return true }
    }

    private func transport(_ symbol: String, _ name: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.title3) }
            .buttonStyle(.plain).accessibilityLabel(name).help(name).disabled(!enabled)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let n = Int(seconds)
        return String(n / 3600) + String(format: ":%02d:%02d", n / 60 % 60, n % 60)
    }
}

private struct AppearanceView: View {
    @ObservedObject var overlay: CaptionOverlay
    private let families = NSFontManager.shared.availableFontFamilies.sorted()
    private func binding<T>(_ path: WritableKeyPath<CaptionStyle,T>) -> Binding<T> {
        Binding(get: { overlay.style[keyPath: path] }, set: { overlay.style[keyPath: path] = $0 })
    }

    var body: some View {
        Form {
            Toggle("锁定字幕窗口", isOn: $overlay.locked)
            Toggle("暂停时隐藏字幕", isOn: $overlay.hideWhenPaused)
            Picker("排版", selection: binding(\.vertical)) {
                Text("横排").tag(false)
                Text("竖排").tag(true)
            }.pickerStyle(.segmented)
            Picker("字体", selection: binding(\.fontName)) {
                if !families.contains(overlay.style.fontName) {
                    Text(overlay.style.fontName).tag(overlay.style.fontName)
                }
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Slider(value: binding(\.size), in: 14...80, step: 1) { Text("字号") }
                Text("\(Int(overlay.style.size))").monospacedDigit()
            }
            ColorPicker("字幕颜色", selection: Binding(get: { Color(nsColor: overlay.style.color) }, set: { color in
                if let rgb = NSColor(color).usingColorSpace(.sRGB) {
                    var style = overlay.style
                    style.red = rgb.redComponent; style.green = rgb.greenComponent; style.blue = rgb.blueComponent
                    overlay.style = style
                }
            }), supportsOpacity: false)
            Slider(value: binding(\.lineFraction), in: 0.01...1) { Text(overlay.style.vertical ? "每列高度" : "每行宽度") }
            Slider(value: binding(\.horizontalPosition), in: 0...1) { Text("左右位置") }
            Slider(value: binding(\.verticalPosition), in: 0...1) { Text("上下位置") }
            HStack {
                Text(overlay.shortcutAvailable ? "字幕显隐  ⌥⌘L" : "⌥⌘L 已被占用").foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") { overlay.style = CaptionStyle() }
            }.font(.caption)
        }.padding(20).frame(width: 330)
    }
}
