import SwiftUI

struct LibraryView: View {
    let books: [LibraryBook]
    let selection: String?
    let playbackPosition: Double
    let playbackDuration: Double
    let resume: (LibraryBook) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(books) { book in
                    let selected = book.id == selection
                    let seconds = selected ? playbackPosition : book.seconds
                    let duration = selected && playbackDuration > 0 ? playbackDuration : book.duration
                    Button { resume(book) } label: {
                        HStack(spacing: 16) {
                            BookCover(file: book.coverFile)
                                .frame(width: 66, height: 70)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(book.title).font(.title3.weight(.semibold)).lineLimit(2)
                                let source = CaptionSource.label(for: book.activeSource)
                                let captions = String(localized: "\(book.cueCount) captions", bundle: .saezuriApp)
                                Text(verbatim: "\(source) · \(captions)")
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            if selected {
                                Image(systemName: "waveform").foregroundStyle(.tint)
                                    .accessibilityLabel(String(localized: "Current Audiobook", bundle: .saezuriApp))
                            }
                            if duration > 0 {
                                VStack(alignment: .trailing, spacing: 6) {
                                    Text(PlayerView.clock(seconds) + " / " + PlayerView.clock(duration))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    ProgressView(value: min(seconds, duration), total: duration)
                                        .progressViewStyle(.linear).frame(width: 88).accessibilityHidden(true)
                                }
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("library-book-" + book.id)
                    Divider().padding(.leading, 90)
                }
            }
        }
    }
}

private typealias ArtworkState<Value> = SwiftUI.State<Value>

struct BookCover: View {
    let file: URL?
    @ArtworkState private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                Image(systemName: "book.closed").font(.title3).foregroundStyle(.secondary)
            }
        }
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: file) { image = file.flatMap { NSImage(contentsOf: $0) } }
    }
}
