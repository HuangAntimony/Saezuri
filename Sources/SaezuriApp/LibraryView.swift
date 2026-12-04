import SwiftUI

struct LibraryView: View {
    let books: [LibraryBook]
    let resume: (LibraryBook) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(books) { book in
                    Button { resume(book) } label: {
                        HStack(spacing: 14) {
                            LibraryCover(file: book.coverFile)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(book.title).font(.headline).lineLimit(2)
                                Text(book.sourceLabel + (book.cueCount > 0
                                     ? " · " + String(book.cueCount) + (book.captionsComplete ? " 条字幕" : " 条已就绪") : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                if book.duration > 0 {
                                    ProgressView(value: min(book.seconds, book.duration), total: book.duration)
                                        .controlSize(.mini)
                                    Text(PlayerView.clock(book.seconds) + " / " + PlayerView.clock(book.duration))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "play.circle").font(.title2).foregroundStyle(.tint)
                        }
                        .padding(8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("继续播放 " + book.title)
                }
            }
        }
    }
}

private typealias CoverState<Value> = SwiftUI.State<Value>

private struct LibraryCover: View {
    let file: URL?
    @CoverState private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(.quaternary)
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "book.closed").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 66, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: file) { image = file.flatMap { NSImage(contentsOf: $0) } }
    }
}
