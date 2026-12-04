import SwiftUI

struct SubtitleSettingsView: View {
    @ObservedObject var overlay: CaptionOverlay
    private let families = NSFontManager.shared.availableFontFamilies.sorted()
    private func binding<T>(_ path: WritableKeyPath<CaptionStyle,T>) -> Binding<T> {
        Binding(get: { overlay.style[keyPath: path] }, set: { overlay.style[keyPath: path] = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("字幕窗口") {
                    Toggle("锁定字幕窗口", isOn: $overlay.locked)
                    Toggle("暂停时隐藏字幕", isOn: $overlay.hideWhenPaused)
                }
                Section("文字") {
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
                        Slider(value: Binding(get: { overlay.style.size }, set: { value in
                            let size = value.rounded()
                            if size != overlay.style.size { overlay.style.size = size }
                        }), in: 14...80) { Text("字号") }
                            .accessibilityValue("\(Int(overlay.style.size)) 磅")
                        Text("\(Int(overlay.style.size))").monospacedDigit()
                    }
                    ColorPicker("字幕颜色", selection: Binding(get: { Color(nsColor: overlay.style.color) }, set: { color in
                        if let rgb = NSColor(color).usingColorSpace(.sRGB) {
                            var style = overlay.style
                            style.red = rgb.redComponent; style.green = rgb.greenComponent; style.blue = rgb.blueComponent
                            overlay.style = style
                        }
                    }), supportsOpacity: false)
                }
                Section("尺寸与位置") {
                    Slider(value: binding(\.lineFraction), in: 0.01...1) { Text(overlay.style.vertical ? "每列高度" : "每行宽度") }
                    Slider(value: binding(\.horizontalPosition), in: 0...1) { Text("左右位置") }
                    Slider(value: binding(\.verticalPosition), in: 0...1) { Text("上下位置") }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            Divider()
            HStack {
                Text(overlay.shortcutAvailable ? "字幕显隐  ⌥⌘L" : "⌥⌘L 已被占用").foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认外观") { overlay.style = CaptionStyle() }
            }.font(.caption).padding(.horizontal, 20).padding(.vertical, 10)
        }
    }
}
