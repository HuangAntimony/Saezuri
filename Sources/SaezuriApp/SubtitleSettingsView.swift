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
                Section(String(localized: "Caption Window", bundle: .saezuriApp)) {
                    Toggle(String(localized: "Lock Caption Window", bundle: .saezuriApp), isOn: $overlay.locked)
                    Toggle(String(localized: "Hide Captions When Paused", bundle: .saezuriApp), isOn: $overlay.hideWhenPaused)
                        .disabled(overlay.liveMode)
                }
                Section(String(localized: "Live Captions", bundle: .saezuriApp)) {
                    Toggle(String(localized: "Automatically Clear the Last Caption", bundle: .saezuriApp), isOn: $overlay.autoClearLive)
                    TextField(String(localized: "Clear after (seconds)", bundle: .saezuriApp),
                              value: Binding(get: { overlay.liveClearSeconds }, set: overlay.setLiveClearSeconds), format: .number)
                        .disabled(!overlay.autoClearLive)
                }
                Section(String(localized: "Text", bundle: .saezuriApp)) {
                    Picker(String(localized: "Orientation", bundle: .saezuriApp), selection: binding(\.vertical)) {
                        Text(String(localized: "Horizontal", bundle: .saezuriApp)).tag(false)
                        Text(String(localized: "Vertical", bundle: .saezuriApp)).tag(true)
                    }.pickerStyle(.segmented)
                    Picker(String(localized: "Font", bundle: .saezuriApp), selection: binding(\.fontName)) {
                        if !families.contains(overlay.style.fontName) {
                            Text(overlay.style.fontName).tag(overlay.style.fontName)
                        }
                        ForEach(families, id: \.self) { Text($0).tag($0) }
                    }
                    HStack {
                        Slider(value: Binding(get: { overlay.style.size }, set: { value in
                            let size = value.rounded()
                            if size != overlay.style.size { overlay.style.size = size }
                        }), in: 14...80) { Text(String(localized: "Font Size", bundle: .saezuriApp)) }
                            .accessibilityValue(String(localized: "\(Int(overlay.style.size)) points", bundle: .saezuriApp))
                        Text("\(Int(overlay.style.size))").monospacedDigit()
                    }
                    ColorPicker(String(localized: "Caption Color", bundle: .saezuriApp), selection: Binding(get: { Color(nsColor: overlay.style.color) }, set: { color in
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
                Text(overlay.shortcutAvailable ? String(localized: "Show/Hide Captions  ⌥⌘L", bundle: .saezuriApp) : String(localized: "⌥⌘L Is Already in Use", bundle: .saezuriApp)).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Restore Default Appearance", bundle: .saezuriApp)) {
                    overlay.style.restoreDefaultTextAppearance()
                }
            }.font(.caption).padding(.horizontal, 20).padding(.vertical, 10)
        }
    }
}
