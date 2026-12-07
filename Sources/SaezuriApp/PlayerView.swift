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
        panel.prompt = String(localized: "Open", bundle: .saezuriApp)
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
    @ViewState private var showingPlaybackSpeed = false
    @Namespace private var artworkLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var canvas: Color { Color(nsColor: .windowBackgroundColor) }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 670 && geometry.size.height >= 405
            ZStack {
                libraryPage
                    .disabled(session.page != .library)
                    .allowsHitTesting(session.page == .library)
                    .accessibilityHidden(session.page != .library)
                if session.playerExpanded {
                    nowPlaying(size: geometry.size, wide: wide)
                        .background(canvas)
                        .disabled(session.page != .book)
                        .allowsHitTesting(session.page == .book)
                        .accessibilityHidden(session.page != .book)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                        .zIndex(1)
                }
                if session.audioURL != nil && session.page != .live {
                    // Keep one image mounted while the two player layouts exchange the active slot.
                    BookCover(file: session.currentBook?.coverFile)
                        .id(session.currentBook?.id)
                        .shadow(color: .black.opacity(wide && session.playerExpanded ? 0.13 : 0), radius: 8, y: 3)
                        .matchedGeometryEffect(id: "playerCover", in: artworkLayout, isSource: false)
                        .allowsHitTesting(false)
                        .zIndex(1.5)
                }
                if session.page == .live, let live = session.liveCaptions {
                    LiveCaptionView(live: live, library: session.showLibrary, settings: session.showSettings,
                                    stop: session.stopLiveCaptions)
                        .background(canvas).zIndex(2)
                }
                if session.page == .settings {
                    VStack(spacing: 8) {
                        HStack {
                            Text(String(localized: "Settings", bundle: .saezuriApp)).font(.largeTitle.bold())
                            Spacer()
                            Button(String(localized: "Done", bundle: .saezuriApp), action: session.leaveSettings)
                                .buttonStyle(.glass).buttonBorderShape(.capsule).keyboardShortcut(.cancelAction)
                                .accessibilityIdentifier("close-settings")
                        }.padding(.horizontal, 24).padding(.top, 12)
                        SubtitleSettingsView(overlay: overlay)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(canvas)
                    .transition(.opacity)
                    .zIndex(2)
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: session.page)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = session.liveFailure ?? session.errorMessage {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error).font(.callout).textSelection(.enabled)
                    Spacer()
                    if session.liveFailure != nil {
                        Button(String(localized: "Retry", bundle: .saezuriApp), action: session.startLiveCaptions)
                    }
                    Button { session.dismissError() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel(String(localized: "Dismiss Error", bundle: .saezuriApp))
                }.foregroundStyle(.red).padding(10)
            }
        }
        .frame(minWidth: 460, minHeight: 340)
        .background { canvas.ignoresSafeArea() }
        .onChange(of: session.audioURL) { adjusting = false }
        .dropDestination(for: URL.self) { urls, _ in session.open(urls); return true }
    }

    private var settingsButton: some View {
        Button(action: session.showSettings) { Label(String(localized: "Settings", bundle: .saezuriApp), systemImage: "gearshape") }
            .buttonStyle(.glass).buttonBorderShape(.capsule).help(String(localized: "Settings  ⌘,", bundle: .saezuriApp))
    }

    private var libraryPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Library", bundle: .saezuriApp)).font(.largeTitle.bold())
                    if !session.library.isEmpty {
                        Text(String(localized: "\(session.library.count) audiobooks", bundle: .saezuriApp))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    OpenMedia.choose(["m4b", "srt", "epub"], for: session, allowsMultiple: true)
                } label: { Label(String(localized: "Open Files…", bundle: .saezuriApp), systemImage: "plus") }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).help(String(localized: "Open Files…  ⌘O", bundle: .saezuriApp))
                settingsButton
            }
            HStack {
                if session.liveCaptions != nil {
                    Button(String(localized: "Live Captions", bundle: .saezuriApp), systemImage: "waveform", action: session.showLiveCaptions)
                    Button(String(localized: "Stop Live Captions", bundle: .saezuriApp), action: session.stopLiveCaptions)
                } else {
                    Button(String(localized: "Start Live Captions", bundle: .saezuriApp), systemImage: "waveform", action: session.startLiveCaptions)
                        .accessibilityIdentifier("start-live-captions")
                }
            }.buttonStyle(.glass)
            if session.library.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "No Audiobooks", bundle: .saezuriApp), systemImage: "books.vertical")
                } description: {
                    Text(String(localized: "Open or drop an M4B file. You can also include an SRT or EPUB.", bundle: .saezuriApp))
                }
            } else {
                LibraryView(books: session.library, selection: session.currentBook?.id,
                            playbackPosition: session.position, playbackDuration: session.duration, resume: session.resume)
            }
            if session.audioURL == nil, !session.status.isEmpty {
                Text(session.status).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24).padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if session.audioURL != nil {
                miniPlayer.padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
    }

    private var miniPlayer: some View {
        Button(action: session.showBook) {
            HStack(spacing: 12) {
                coverSlot(width: 42, height: 44, expanded: false)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title).font(.headline).lineLimit(1)
                    Text(Self.clock(session.position) + " / " + Self.clock(session.duration))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 48)
                Image(systemName: "chevron.up").font(.headline).foregroundStyle(.secondary)
            }
            .padding(.leading, 12).padding(.trailing, 20).padding(.vertical, 7)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Expand Now Playing, \(session.title)", bundle: .saezuriApp))
        .accessibilityIdentifier("expand-player")
        .help(String(localized: "Expand Now Playing", bundle: .saezuriApp))
        .overlay(alignment: .trailing) {
            playPauseButton.padding(.trailing, 48)
        }
        .glassEffect(.regular, in: .capsule)
    }

    private func nowPlaying(size: CGSize, wide: Bool) -> some View {
        let artSize = min(214, max(132, size.height * 0.39))
        return VStack(spacing: size.height < 410 ? 6 : 14) {
            HStack {
                Button(action: session.showLibrary) { Label(String(localized: "Back to Library", bundle: .saezuriApp), systemImage: "chevron.down") }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("collapse-player")
                Spacer()
                settingsButton
            }
            .overlay { Text(String(localized: "Now Playing", bundle: .saezuriApp)).font(.headline).foregroundStyle(.secondary).allowsHitTesting(false) }
            if wide {
                HStack(spacing: 26) {
                    VStack(spacing: 16) {
                        coverSlot(width: artSize, height: artSize, expanded: true)
                        bookTitle(alignment: .center)
                    }
                    .frame(width: min(size.width * 0.32, 290))
                    Divider()
                    transcriptSection
                }
            } else {
                HStack(spacing: 12) {
                    coverSlot(width: 46, height: 48, expanded: true)
                    bookTitle(alignment: .leading)
                    Spacer()
                }
                transcriptSection
            }
            expandedControls
        }
        .padding(.horizontal, wide ? 24 : 14)
        .padding(.top, 8).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func coverSlot(width: CGFloat, height: CGFloat, expanded: Bool) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                if expanded == session.playerExpanded {
                    Color.clear.matchedGeometryEffect(id: "playerCover", in: artworkLayout)
                }
            }
            .accessibilityHidden(true)
    }

    private func bookTitle(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(session.title).font(.title2.bold()).lineLimit(2)
                .multilineTextAlignment(alignment == .center ? .center : .leading)
            Text(String(localized: "\(session.cueCount) captions", bundle: .saezuriApp))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(localized: "Transcript", bundle: .saezuriApp)).font(.headline)
                Spacer()
                Menu {
                    Picker(String(localized: "Caption Source", bundle: .saezuriApp), selection: Binding(get: { session.source.kind }, set: { kind in
                        switch kind {
                        case .srt: if let srt = session.currentBook?.srt { session.useImported(srt) }
                        case .epub: if let epub = session.currentBook?.epub { session.useImported(epub) }
                        case nil: session.select(.speech)
                        }
                    })) {
                        Text(CaptionSource.label(for: nil)).tag(nil as ImportedCompanion.Kind?)
                        if session.currentBook?.srt != nil {
                            Text(CaptionSource.label(for: .srt)).tag(Optional(ImportedCompanion.Kind.srt))
                        }
                        if session.currentBook?.epub != nil {
                            Text(CaptionSource.label(for: .epub)).tag(Optional(ImportedCompanion.Kind.epub))
                        }
                    }.pickerStyle(.inline)
                    Divider()
                    Button(String(localized: "Import SRT or EPUB…", bundle: .saezuriApp)) { OpenMedia.choose(["srt", "epub"], for: session, allowsMultiple: true) }
                } label: { Label(session.source.label, systemImage: "captions.bubble") }
                .accessibilityLabel(String(localized: "Caption Source, \(session.source.label)", bundle: .saezuriApp))
                .help(String(localized: "Caption Source · \(session.status)", bundle: .saezuriApp))
                .fixedSize()
                Toggle(String(localized: "Floating Captions", bundle: .saezuriApp), isOn: Binding(get: { overlay.shown }, set: { if $0 != overlay.shown { overlay.toggle() } }))
                    .toggleStyle(.switch).controlSize(.small)
            }
            if session.generating && session.duration > 0 && session.processed > 0 {
                ProgressView(value: min(session.processed, session.duration), total: session.duration)
                    .controlSize(.small).help(session.status)
            }
            Divider()
            if session.cueCount > 0 {
                TranscriptView(cues: session.cues, activeIndex: session.activeCueIndex,
                               readingIndex: session.readingIndex, seek: session.seek)
                    .equatable()
                    .id(session.generationID)
            } else {
                Text(session.status.isEmpty ? String(localized: "Waiting for captions…", bundle: .saezuriApp) : session.status)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var playPauseButton: some View {
        Button { session.setPlaying(!session.playing) } label: {
            Image(systemName: session.playing ? "pause.fill" : "play.fill")
                .font(.headline).frame(width: 22, height: 25)
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.circle)
        .accessibilityLabel(session.playing ? String(localized: "Pause", bundle: .saezuriApp) : String(localized: "Play", bundle: .saezuriApp))
        .accessibilityIdentifier("play-pause")
    }

    private var expandedControls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text(Self.clock(adjusting ? scrub : session.position))
                seekSlider
                Text(Self.clock(session.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                transport("backward.end.fill", String(localized: "Previous Sentence", bundle: .saezuriApp), enabled: session.canGoBack) { session.jump(forward: false) }
                playPauseButton
                transport("forward.end.fill", String(localized: "Next Sentence", bundle: .saezuriApp), enabled: session.canGoForward) { session.jump(forward: true) }
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                playbackSpeedButton
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private var playbackSpeedButton: some View {
        let name = String(localized: "Playback Speed", bundle: .saezuriApp)
        let label = PlayerSession.rateLabel(session.playbackRate)
        let rate = Binding(get: { session.playbackRate }, set: { _ = session.setRate($0) })
        let range = PlayerSession.rateRange
        let step = PlayerSession.rateStep
        return Button { showingPlaybackSpeed.toggle() } label: {
            Text(label).monospacedDigit()
        }
        .buttonStyle(.glass)
        .fixedSize()
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(label)
        .popover(isPresented: $showingPlaybackSpeed, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Stepper(value: rate, in: range, step: step) {
                    Text(PlayerSession.rateLabel(rate.wrappedValue)).monospacedDigit()
                }
                .accessibilityLabel(name)
                .accessibilityValue(PlayerSession.rateLabel(rate.wrappedValue))
                Slider(value: Binding(get: { rate.wrappedValue }, set: {
                    rate.wrappedValue = ($0 / step).rounded() * step
                }), in: range)
                .accessibilityLabel(name)
                HStack {
                    Text(PlayerSession.rateLabel(range.lowerBound))
                    Spacer()
                    Button(PlayerSession.rateLabel(1)) { session.setRate(1) }
                        .accessibilityLabel(String(localized: "Normal Speed", bundle: .saezuriApp))
                    Spacer()
                    Text(PlayerSession.rateLabel(range.upperBound))
                }
                .font(.caption.monospacedDigit())
            }
            .padding(14)
            .frame(width: 244)
        }
    }

    private var seekSlider: some View {
        let end = max(1, session.duration)
        return Slider(value: Binding(get: { adjusting ? scrub : min(session.position, end) }, set: { value in
            if adjusting { scrub = value } else { session.seek(value) }
        }), in: 0...end, onEditingChanged: { started in
            if started { scrub = session.position } else if adjusting { session.seek(scrub) }
            adjusting = started
        })
        .disabled(session.duration <= 0)
        .accessibilityLabel(String(localized: "Playback Position", bundle: .saezuriApp))
    }

    private func transport(_ symbol: String, _ name: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.headline).frame(width: 20, height: 24) }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .accessibilityLabel(name).help(name).disabled(!enabled)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let n = Int(seconds)
        return String(n / 3600) + String(format: ":%02d:%02d", n / 60 % 60, n % 60)
    }
}
