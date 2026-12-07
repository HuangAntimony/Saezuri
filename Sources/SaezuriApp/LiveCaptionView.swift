import SaezuriCore
import SwiftUI

private typealias LiveViewState<Value> = SwiftUI.State<Value>

struct LiveCaptionView: View {
    @ObservedObject var live: LiveCaptionSession
    let library: () -> Void
    let settings: () -> Void
    let stop: () -> Void
    @LiveViewState private var following = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: library) { Image(systemName: "chevron.left") }
                    .accessibilityLabel(String(localized: "Library", bundle: .saezuriApp))
                Text(String(localized: "Live Captions", bundle: .saezuriApp)).font(.title.bold())
                Spacer()
                Button(String(localized: "Stop", bundle: .saezuriApp), systemImage: "stop.fill", action: stop)
                    .accessibilityIdentifier("stop-live-captions")
                Button(action: settings) { Image(systemName: "gearshape") }
                    .accessibilityLabel(String(localized: "Settings", bundle: .saezuriApp))
            }.buttonStyle(.glass)
            if live.lines.isEmpty && live.draftLines.isEmpty {
                ContentUnavailableView {
                    Label(live.status, systemImage: "waveform")
                } description: {
                    Text(String(localized: "Play audio in another app. Allow Saezuri to record system audio when prompted.", bundle: .saezuriApp))
                }
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(live.lines.indices, id: \.self) { index in
                                let line = live.lines[index]
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(PlayerView.clock(line.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(line.text).textSelection(.enabled)
                                }
                            }
                            ForEach(live.draftLines.indices, id: \.self) { index in
                                Text(live.draftLines[index].text).foregroundStyle(.secondary)
                            }
                            Color.clear.frame(height: 1).id("latest")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onScrollPhaseChange { _, phase in if phase == .interacting { following = false } }
                    .onChange(of: live.lines.count, initial: true) { if following { reader.scrollTo("latest", anchor: .bottom) } }
                    .onChange(of: live.draftLines) { if following { reader.scrollTo("latest", anchor: .bottom) } }
                    .overlay(alignment: .bottomTrailing) {
                        if !following {
                            Button(String(localized: "Back to Latest", bundle: .saezuriApp)) {
                                following = true
                                reader.scrollTo("latest", anchor: .bottom)
                            }.buttonStyle(.glass)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
