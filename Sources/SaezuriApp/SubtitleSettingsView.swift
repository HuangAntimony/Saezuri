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
                Section(String(localized: "Caption Window", bundle: .module)) {
                    Toggle(String(localized: "Lock Caption Window", bundle: .module), isOn: $overlay.locked)
                    Toggle(String(localized: "Hide Captions When Paused", bundle: .module), isOn: $overlay.hideWhenPaused)
                        .disabled(overlay.liveMode)
                }
                Section(String(localized: "Live Captions", bundle: .module)) {
                    Toggle(String(localized: "Automatically Clear the Last Caption", bundle: .module), isOn: $overlay.autoClearLive)
                    TextField(String(localized: "Clear after (seconds)", bundle: .module),
                              value: Binding(get: { overlay.liveClearSeconds }, set: overlay.setLiveClearSeconds), format: .number)
                        .disabled(!overlay.autoClearLive)
                }
                Section(String(localized: "Text", bundle: .module)) {
                    Picker(String(localized: "Orientation", bundle: .module), selection: binding(\.vertical)) {
                        Text(String(localized: "Horizontal", bundle: .module)).tag(false)
                        Text(String(localized: "Vertical", bundle: .module)).tag(true)
                    }.pickerStyle(.segmented)
                    Picker(String(localized: "Font", bundle: .module), selection: binding(\.fontName)) {
                        if !families.contains(overlay.style.fontName) {
                            Text(overlay.style.fontName).tag(overlay.style.fontName)
                        }
                        ForEach(families, id: \.self) { Text($0).tag($0) }
                    }
                    HStack {
                        Slider(value: Binding(get: { overlay.style.size }, set: { value in
                            let size = value.rounded()
                            if size != overlay.style.size { overlay.style.size = size }
                        }), in: 14...80) { Text(String(localized: "Font Size", bundle: .module)) }
                            .accessibilityValue(String(localized: "\(Int(overlay.style.size)) points", bundle: .module))
                        Text("\(Int(overlay.style.size))").monospacedDigit()
                    }
                    ColorPicker(String(localized: "Caption Color", bundle: .module), selection: Binding(get: { Color(nsColor: overlay.style.color) }, set: { color in
                        if let rgb = NSColor(color).usingColorSpace(.sRGB) {
                            var style = overlay.style
                            style.red = rgb.redComponent; style.green = rgb.greenComponent; style.blue = rgb.blueComponent
                            overlay.style = style
                        }
                    }), supportsOpacity: false)
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            Divider()
            HStack {
                Text(overlay.shortcutAvailable ? String(localized: "Show/Hide Captions  ⌥⌘L", bundle: .module) : String(localized: "⌥⌘L Is Already in Use", bundle: .module)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Restore Default Appearance", bundle: .module)) {
                    overlay.style.restoreDefaultTextAppearance()
                }
            }.font(.caption).padding(.horizontal, 20).padding(.vertical, 10)
        }
    }
}
