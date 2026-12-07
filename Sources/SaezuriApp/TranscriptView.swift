import SaezuriCore
import SwiftUI

private typealias TranscriptState<Value> = SwiftUI.State<Value>

/// Only the reading position and the append-only subtitle data affect the list.
struct TranscriptView: View, Equatable {
    let cues: [SubtitleCue]
    let activeIndex: Int?
    let readingIndex: Int?
    let seek: (Double) -> Void
    @TranscriptState private var following = true

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cues.count == rhs.cues.count && lhs.activeIndex == rhs.activeIndex && lhs.readingIndex == rhs.readingIndex
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(cues.indices, id: \.self) { i in
                        let cue = cues[i], active = i == activeIndex
                        Button {
                            following = true
                            seek(cue.start)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(PlayerView.clock(cue.start))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(active ? Color.accentColor : .secondary)
                                Text(cue.text)
                                    .font(.system(size: 16, weight: active ? .semibold : .regular))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 7).padding(.horizontal, 10)
                            .background(active ? Color.accentColor.opacity(0.13) : .clear, in: .rect(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("caption-\(i)")
                        .accessibilityHint(String(localized: "Jump to this sentence", bundle: .saezuriApp))
                        .id(i)
                    }
                }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { following = false }
            }
            .onChange(of: readingIndex, initial: true) {
                if following, let readingIndex { reader.scrollTo(readingIndex, anchor: .center) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !following, let readingIndex {
                    Button(String(localized: "Back to Playback Position", bundle: .saezuriApp)) {
                        reader.scrollTo(readingIndex, anchor: .center)
                        following = true
                    }.buttonStyle(.glass).padding(6)
                }
            }
        }
    }
}
