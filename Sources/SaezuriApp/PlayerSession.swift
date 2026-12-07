import AppKit
import AVFoundation
import MediaPlayer
import SaezuriCore
import SwiftUI

enum CaptionSource: Equatable {
    case speech, srt(URL), epub(URL)

    var kind: ImportedCompanion.Kind? {
        switch self {
        case .speech: return nil
        case .srt: return .srt
        case .epub: return .epub
        }
    }

    var usesTranscription: Bool {
        if case .srt = self { return false }
        return true
    }

    var label: String { Self.label(for: kind) }

    static func label(for kind: ImportedCompanion.Kind?) -> String {
        switch kind {
        case nil: return String(localized: "Japanese Transcription", bundle: .saezuriApp)
        case .srt: return String(localized: "SRT Captions", bundle: .saezuriApp)
        case .epub: return String(localized: "EPUB Alignment", bundle: .saezuriApp)
        }
    }
}

enum PlayerPage {
    case library, book, settings, live
}

@MainActor
final class PlayerSession: ObservableObject {
    static let rateRange = 0.5...3.0
    static let rateStep = 0.05
    static let ratePresets = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3.0]
    static func rateLabel(_ rate: Double) -> String { rate.formatted() + "×" }
    @Published private(set) var playbackRate: Double
    @Published private(set) var audioURL: URL?
    @Published private(set) var title = ""
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var source: CaptionSource = .speech
    @Published private(set) var caption: SubtitleCue?
    private(set) var activeCueIndex: Int?
    var cues: [SubtitleCue] { timeline.cues }
    var readingIndex: Int? { activeCueIndex ?? timeline.nearestPrecedingIndex(at: position) }
    @Published private(set) var cueCount = 0
    @Published private(set) var processed = 0.0
    @Published private(set) var status = ""
    @Published private(set) var generating = false
    @Published var errorMessage: String?
    @Published private(set) var library: [LibraryBook]
    @Published private(set) var page: PlayerPage = .library
    @Published private(set) var liveCaptions: LiveCaptionSession?
    @Published private(set) var liveFailure: String?
    private let runLive: LiveTranscription.Runner
    private var liveTask: Task<Void, Never>?
    private var stoppingLiveID: UUID?
    private var playAfterLiveStop = false
    private var beforeLive: PlayerPage = .library
    private var recognizingBook = false
    private var resumeBookGeneration = false
    private var returnPage: PlayerPage = .library
    var playerExpanded: Bool { page == .book || (page == .settings && returnPage == .book) }

    func dismissError() { liveFailure = nil; errorMessage = nil }
    func showLibrary() { page = .library }
    func showBook() { page = audioURL == nil ? .library : .book }
    func showLiveCaptions() { if liveCaptions != nil { page = .live } }
    func showSettings() {
        guard page != .settings else { return }
        returnPage = page
        page = .settings
    }
    func leaveSettings() { page = returnPage }

    let player = AVPlayer()
    let overlay: CaptionOverlay
    private let history: ListeningHistory
    private let store: CompanionStore
    private var artwork: MPMediaItemArtwork?
    var currentBook: LibraryBook? { audioURL == nil ? nil : library.first }
    private var lastSave = Date.distantPast
    // Non-nil until the new AVPlayerItem is ready for its initial seek.
    private var playWhenReady: Bool?
    private var timeline = CueTimeline()
    private var observer: Any?
    private var playbackObservation: NSKeyValueObservation?
    private var itemObservations: [NSKeyValueObservation] = []
    private var endedObserver: NSObjectProtocol?
    private var generation: Task<Void, Never>?
    private var lastSpeechJob: Task<Void, Never>?
    private var pendingImport: (id: UUID, choice: CaptionSource, task: Task<[ImportedCompanion], Error>)?
    private(set) var generationID = UUID()
    private var seekID: UUID?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    init(overlay: CaptionOverlay, defaults: UserDefaults = .standard, store: CompanionStore = CompanionStore(),
         runLive: @escaping LiveTranscription.Runner = LiveTranscription.run) {
        self.runLive = runLive
        self.overlay = overlay
        history = ListeningHistory(defaults: defaults)
        library = history.books()
        self.store = store
        let savedRate = defaults.double(forKey: "playbackRate")
        playbackRate = Self.supportedRate(savedRate) ?? 1
        if let data = defaults.data(forKey: "unassignedCaptionSources"),
           let records = try? JSONDecoder().decode([ImportedCompanion].self, from: data), let first = records.first {
            pendingImport = (UUID(), first.source(in: store), Task { records })
            status = Self.pendingImportStatus(records)
        }
        player.defaultRate = Float(playbackRate)
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) {
            [weak self] _ in MainActor.assumeIsolated {
                guard let self, self.seekID == nil, self.playWhenReady == nil else { return }
                self.updatePosition(self.player.currentTime().seconds)
                if self.playing, Date().timeIntervalSince(self.lastSave) >= 5 { self.savePosition() }
            }
        }
        playbackObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshPlaybackState() }
        }
        registerMediaControls()
    }

    func startLiveCaptions() {
        guard liveCaptions == nil else { showLiveCaptions(); return }
        let live = LiveCaptionSession { [weak overlay] text, final in
            overlay?.showLiveCaption(text, isFinal: final)
        }
        beforeLive = page == .settings ? returnPage : page
        setPlaying(false)
        if recognizingBook {
            generation?.cancel()
            generationID = UUID()
            recognizingBook = false
            resumeBookGeneration = true
            generating = false
        }
        liveFailure = nil
        errorMessage = nil
        liveCaptions = live
        page = .live
        overlay.setLiveMode(true)
        releaseMediaControls()
        // Wait for the file analyzer to release its model and save its checkpoint.
        let predecessor = lastSpeechJob
        let runner = runLive
        let task = Task { [weak self] in
            await predecessor?.value
            guard !Task.isCancelled else { return }
            do {
                try await runner({ [weak self] cues, final in
                    await self?.receiveLive(cues, final: final, session: live)
                }, { [weak self] status in
                    await self?.updateLiveStatus(status, session: live)
                })
                guard !Task.isCancelled, self?.liveCaptions === live else { return }
                self?.stopLiveCaptions()
            } catch {
                guard !Task.isCancelled, self?.liveCaptions === live else { return }
                self?.stopLiveCaptions()
                self?.liveFailure = error.localizedDescription
            }
        }
        liveTask = task
        lastSpeechJob = task
    }

    private func receiveLive(_ cues: [SubtitleCue], final: Bool, session: LiveCaptionSession) {
        guard liveCaptions === session else { return }
        session.receive(cues, isFinal: final)
    }

    private func updateLiveStatus(_ status: String, session: LiveCaptionSession) {
        if liveCaptions === session { session.status = status }
    }

    func stopLiveCaptions() {
        guard let live = liveCaptions, let task = liveTask else { return }
        live.stopPresenting()
        liveCaptions = nil
        let id = UUID()
        stoppingLiveID = id
        playAfterLiveStop = false
        task.cancel()
        Task { [weak self] in
            await task.value
            guard let self, stoppingLiveID == id else { return }
            stoppingLiveID = nil
            if playAfterLiveStop && liveCaptions == nil {
                playAfterLiveStop = false
                setPlaying(true)
            }
        }
        liveTask = nil
        if page == .live { page = beforeLive }
        if returnPage == .live { returnPage = beforeLive }
        overlay.setLiveMode(false)
        overlay.setCaption(caption?.text ?? "")
        registerMediaControls()
        refreshPlaybackState()
        if resumeBookGeneration {
            resumeBookGeneration = false
            select(source)
        }
    }

    func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        errorMessage = nil
        let audio = urls.first { $0.pathExtension.lowercased() == "m4b" }
        let sub = urls.first { $0.pathExtension.lowercased() == "srt" }
        let book = urls.first { $0.pathExtension.lowercased() == "epub" }
        guard audio != nil || sub != nil || book != nil else {
            errorMessage = String(localized: "Choose an M4B, SRT, or EPUB file.", bundle: .saezuriApp)
            return
        }
        liveFailure = nil
        let suppliedSource = sub.map(CaptionSource.srt) ?? book.map(CaptionSource.epub)
        let extra = sub == nil ? nil : book.map(CaptionSource.epub)
        if let audio {
            let wasLive = liveCaptions != nil
            if wasLive { stopLiveCaptions() }
            let key = MediaFileIdentity.bookID(audio)
            if key != currentBook?.id || player.currentItem?.status == .failed { loadAudio(audio, key: key) }
            else if suppliedSource == nil {
                if wasLive { setPlaying(true); showBook() }
                return
            }
        }
        guard audioURL != nil else {
            guard let suppliedSource else { return }
            pendingImport?.task.cancel()
            let id = UUID(), store = self.store
            let urls = [sub, book].compactMap { $0 }
            let task = Task.detached(priority: .userInitiated) { try urls.map(store.importFile) }
            pendingImport = (id, suppliedSource, task)
            status = String(localized: "Importing caption sources…", bundle: .saezuriApp)
            Task {
                do {
                    let records = try await task.value
                    guard pendingImport?.id == id else { return }
                    if let data = try? JSONEncoder().encode(records) {
                        history.defaults.set(data, forKey: "unassignedCaptionSources")
                    }
                    status = Self.pendingImportStatus(records)
                } catch {
                    guard pendingImport?.id == id else { return }
                    pendingImport = nil
                    status = String(localized: "Couldn’t import captions", bundle: .saezuriApp)
                    errorMessage = error.localizedDescription
                }
            }
            return
        }
        let pending = pendingImport
        pendingImport = nil
        if pending != nil { history.defaults.removeObject(forKey: "unassignedCaptionSources") }
        let choice = suppliedSource ?? pending?.choice ?? currentBook?.companion?.source(in: store) ?? .speech
        select(choice, additional: extra, preload: suppliedSource == nil ? pending?.task : nil)
    }

    func resume(_ book: LibraryBook) {
        guard let url = book.file.url, MediaFileIdentity.bookID(url) == book.id else {
            errorMessage = String(localized: "Couldn’t find the M4B for “\(book.title)”. Reopen the original file.", bundle: .saezuriApp)
            return
        }
        let sameBook = currentBook?.id == book.id
        open([url])
        if sameBook { setPlaying(true) }
        showBook()
    }

    func useImported(_ companion: ImportedCompanion) { select(companion.source(in: store)) }

    private func loadAudio(_ url: URL, key: String) {
        savePosition()
        player.pause()
        itemObservations.removeAll()
        if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }
        seekID = nil
        audioURL = url; title = url.deletingPathExtension().lastPathComponent
        var entry = library.first { $0.id == key } ?? LibraryBook(id: key, file: FileReference(url), title: title)
        entry.file = FileReference(url)
        library = [entry] + library.filter { $0.id != key }
        history.save(entry, opened: true)
        title = entry.title
        artwork = nil
        duration = 0
        position = entry.seconds
        playWhenReady = true
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        itemObservations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, observed === self.player.currentItem else { return }
                if observed.status == .failed {
                    self.errorMessage = observed.error?.localizedDescription ?? String(localized: "This audiobook couldn’t be played.", bundle: .saezuriApp)
                    self.playWhenReady = nil
                    self.refreshPlaybackState()
                }
                let seconds = observed.duration.seconds
                if seconds.isFinite { self.duration = seconds }
                if observed.status == .readyToPlay, let start = self.playWhenReady {
                    self.playWhenReady = nil
                    if self.position > 0 { self.seek(self.position) }
                    if start { self.setPlaying(true) }
                    self.refreshPlaybackState()
                }
                self.syncNowPlaying()
            }
        })
        endedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { [weak self] _ in Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.refreshPlaybackState()
                self.updatePosition(self.duration)
                self.savePosition()
            }
        }
        Task {
            let seconds = try? await asset.load(.duration).seconds
            let metadata = try? await asset.load(.commonMetadata)
            let nameItem = metadata.flatMap {
                AVMetadataItem.metadataItems(from: $0, filteredByIdentifier: .commonIdentifierTitle).first
            }
            let name = try? await nameItem?.load(.stringValue)
            guard self.player.currentItem === item else { return }
            if let seconds, seconds.isFinite { self.duration = seconds }
            if let name, !name.isEmpty { self.title = name }
            let cover = await BookArtwork.thumbnail(for: asset, metadata: metadata ?? [])
            guard self.player.currentItem === item else { return }
            self.library[0].coverFile = cover
            if let cover, let image = NSImage(contentsOf: cover) {
                self.artwork = MPMediaItemArtwork(boundsSize: image.size) { size in
                    guard size.width > 0, size.height > 0, let resized = image.copy() as? NSImage else { return image }
                    resized.size = size
                    return resized
                }
            }
            self.savePosition()
            self.syncNowPlaying()
        }
        refreshPlaybackState()
    }

    func select(_ choice: CaptionSource, additional: CaptionSource? = nil, preload: Task<[ImportedCompanion], Error>? = nil) {
        guard let audioURL else { return }
        generation?.cancel()
        recognizingBook = false
        resumeBookGeneration = false
        let predecessor = lastSpeechJob
        source = choice
        errorMessage = nil
        let id = UUID()
        generationID = id
        timeline = CueTimeline()
        cueCount = 0; processed = 0; generating = true
        status = String(localized: "Preparing captions…", bundle: .saezuriApp)
        updateCaption()
        syncNowPlaying()
        generation = Task { [weak self] in
            // A local SRT can be opened even while an old recognition job is winding down.
            if choice.usesTranscription { await predecessor?.value }
            guard let self, !Task.isCancelled, self.generationID == id else { return }
            do {
                let imported: ImportedCompanion?
                if let preload {
                    let records = try await preload.value
                    try Task.checkCancellation()
                    for record in records { self.attach(record) }
                    imported = records.first
                } else {
                    if let additional { _ = try await self.prepare(additional, id: id) }
                    imported = try await self.prepare(choice, id: id)
                }
                try Task.checkCancellation()
                let ready = imported?.source(in: self.store) ?? .speech
                self.source = ready
                self.library[0].activeSource = imported?.kind
                self.library[0].captionsComplete = false
                self.savePosition()
                switch ready {
                case .srt(let url):
                    let cues = try await Task.detached(priority: .userInitiated) {
                        try JSONDecoder().decode([SubtitleCue].self, from: Data(contentsOf: url))
                    }.value
                    try Task.checkCancellation()
                    self.timeline = CueTimeline(cues)
                    self.status = String(localized: "Imported \(imported?.name ?? "SRT")", bundle: .saezuriApp)
                case .speech, .epub:
                    // Let an in-flight import finish before suspending its speech work.
                    if liveCaptions != nil {
                        resumeBookGeneration = true
                        generating = false
                        return
                    }
                    recognizingBook = true
                    defer { if generationID == id { recognizingBook = false } }
                    let book: URL?
                    if case .epub(let url) = ready { book = url } else { book = nil }
                    try await CaptionGeneration().run(audio: audioURL, book: book, preparedBook: true, onRestore: { [weak self] cues, _ in
                        await self?.add(cues, through: nil, id: id)
                    }, onUpdate: { [weak self] batch, through in
                        await self?.add(batch, through: through, id: id)
                    }, onStatus: { [weak self] message in
                        await self?.setStatus(message, id: id)
                    })
                    try Task.checkCancellation()
                    let emptyResult = book == nil ? String(localized: "No Japanese narration was recognized", bundle: .saezuriApp) : String(localized: "No narration matched the EPUB text", bundle: .saezuriApp)
                    let result = self.cueCount == 0 ? emptyResult : String(localized: "Captions are ready for the entire audiobook", bundle: .saezuriApp)
                    self.status = book == nil ? result : String(localized: "EPUB imported · \(result)", bundle: .saezuriApp)
                }
                guard self.generationID == id else { return }
                self.cueCount = self.timeline.cues.count
                self.generating = false
                self.library[0].captionsComplete = true
                self.savePosition()
                self.updateCaption()
                self.syncNowPlaying()
            } catch {
                guard self.generationID == id, !Task.isCancelled else { return }
                self.generating = false
                self.status = String(localized: "Couldn’t load captions", bundle: .saezuriApp)
                self.errorMessage = error.localizedDescription
                self.syncNowPlaying()
            }
        }
        if choice.usesTranscription { lastSpeechJob = generation }
    }

    private func prepare(_ choice: CaptionSource, id: UUID) async throws -> ImportedCompanion? {
        let url: URL
        let stored: ImportedCompanion?
        switch choice {
        case .speech: return nil
        case .srt(let file):
            url = file
            stored = currentBook?.srt
        case .epub(let file):
            url = file
            stored = currentBook?.epub
        }
        if let stored, stored.source(in: store) == choice { return stored }
        let imported = try await Task.detached(priority: .userInitiated) { [store] in
            try store.importFile(url)
        }.value
        try Task.checkCancellation()
        guard generationID == id else { throw CancellationError() }
        attach(imported)
        return imported
    }

    private func attach(_ imported: ImportedCompanion) {
        switch imported.kind {
        case .srt: library[0].srt = imported
        case .epub: library[0].epub = imported
        }
        history.save(library[0])
    }

    private func add(_ batch: [SubtitleCue], through: Double?, id: UUID) {
        guard id == generationID else { return }
        let wasEmpty = timeline.cues.isEmpty
        timeline.append(batch)
        cueCount = timeline.cues.count
        if let through { processed = through }
        updateCaption()
        if wasEmpty && cueCount > 0 { syncNowPlaying() }
    }

    private static func pendingImportStatus(_ records: [ImportedCompanion]) -> String {
        let names = ListFormatter.localizedString(byJoining: records.map(\.name))
        return String(localized: "Imported \(names). Open the corresponding M4B file.", bundle: .saezuriApp)
    }

    private func setStatus(_ value: String, id: UUID) {
        guard generationID == id else { return }
        status = source.usesTranscription && currentBook?.activeSource == .epub
            ? String(localized: "EPUB imported · \(value)", bundle: .saezuriApp)
            : value
    }

    func setPlaying(_ active: Bool) {
        guard audioURL != nil, player.currentItem?.status != .failed else { return }
        if active && liveCaptions != nil { stopLiveCaptions() }
        // The tap must release the output device before AVPlayer can resume.
        if stoppingLiveID != nil {
            playAfterLiveStop = active
            if active { return }
        }
        if playWhenReady != nil {
            playWhenReady = active
        } else if active {
            if duration > 0 && position >= duration - 0.05 { seek(0) }
            player.play()
        } else { player.pause() }
        refreshPlaybackState()
        if !active { savePosition() }
    }

    private static func supportedRate(_ value: Double) -> Double? {
        let stepsPerUnit = 1 / rateStep
        let rate = (value * stepsPerUnit).rounded() / stepsPerUnit
        // MediaPlayer gives us a Float, which cannot represent most decimal rates exactly.
        return rateRange.contains(rate) && abs(value - rate) < 0.000001 ? rate : nil
    }

    func rate(offsetBySteps steps: Int) -> Double? {
        Self.supportedRate(playbackRate + Double(steps) * Self.rateStep)
    }

    @discardableResult func setRate(_ proposedRate: Double) -> Bool {
        guard let value = Self.supportedRate(proposedRate) else { return false }
        guard playbackRate != value else { return true }
        playbackRate = value
        history.defaults.set(value, forKey: "playbackRate")
        player.defaultRate = Float(value)
        if playWhenReady == nil, playing { player.rate = Float(value) }
        syncNowPlaying()
        return true
    }

    private func savePosition() {
        guard var entry = currentBook else { return }
        entry.seconds = position
        entry.title = title
        if duration > 0 { entry.duration = duration }
        entry.cueCount = cueCount
        library[0] = entry
        history.save(entry)
        lastSave = Date()
    }

    private func refreshPlaybackState() {
        // A pending play request can still be paused while AVPlayer buffers.
        playing = playWhenReady ?? (player.timeControlStatus != .paused && player.currentItem?.status != .failed)
        overlay.setPlayback(loaded: audioURL != nil, playing: playing)
        if playWhenReady == nil, seekID == nil, player.currentItem?.status == .readyToPlay {
            updatePosition(player.currentTime().seconds)
        }
        syncNowPlaying()
    }

    func seek(_ seconds: Double) {
        guard audioURL != nil, seconds.isFinite else { return }
        let target = max(0, duration > 0 ? min(duration, seconds) : seconds)
        updatePosition(target)
        savePosition()
        if playWhenReady != nil { return }
        let id = UUID()
        seekID = id
        syncNowPlaying()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] finished in Task { @MainActor in
                guard let self, self.seekID == id else { return }
                self.seekID = nil
                if finished { self.updatePosition(self.player.currentTime().seconds) }
                self.syncNowPlaying()
            }
        }
    }

    @discardableResult func jump(forward: Bool) -> Bool {
        let cue = forward ? timeline.next(at: position) : timeline.previous(at: position)
        guard let cue else { return false }
        seek(cue.start)
        return true
    }

    var canGoBack: Bool { timeline.previous(at: position) != nil }
    var canGoForward: Bool { timeline.next(at: position) != nil }

    private func updatePosition(_ seconds: Double) {
        guard seconds.isFinite else { return }
        position = max(0, seconds)
        updateCaption()
    }

    private func updateCaption() {
        activeCueIndex = timeline.activeIndex(at: position)
        let current = activeCueIndex.map { timeline.cues[$0] }
        if current != caption {
            caption = current
            if liveCaptions == nil { overlay.setCaption(current?.text ?? "") }
        }
    }

    private func registerMediaControls() {
        let c = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerSession, MPRemoteCommandEvent) -> Bool) {
            let token = command.addTarget { [weak self] event in
                let handle = { @MainActor () -> MPRemoteCommandHandlerStatus in
                    guard let self, self.liveCaptions == nil, self.audioURL != nil else { return .noActionableNowPlayingItem }
                    return action(self, event) ? .success : .commandFailed
                }
                if Thread.isMainThread { return MainActor.assumeIsolated { handle() } }
                return DispatchQueue.main.sync { handle() }
            }
            remoteTargets.append((command, token))
        }
        bind(c.playCommand) { session, _ in session.setPlaying(true); return true }
        bind(c.pauseCommand) { session, _ in session.setPlaying(false); return true }
        bind(c.togglePlayPauseCommand) { session, _ in session.setPlaying(!session.playing); return true }
        bind(c.previousTrackCommand) { session, _ in session.jump(forward: false) }
        bind(c.nextTrackCommand) { session, _ in session.jump(forward: true) }
        c.changePlaybackRateCommand.supportedPlaybackRates = Self.ratePresets.map { NSNumber(value: $0) }
        bind(c.changePlaybackRateCommand) { session, event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return false }
            return session.setRate(Double(event.playbackRate))
        }
        bind(c.changePlaybackPositionCommand) { session, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            session.seek(event.positionTime); return true
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
    }

    private func releaseMediaControls() {
        for (command, token) in remoteTargets { command.removeTarget(token) }
        remoteTargets.removeAll()
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func syncNowPlaying() {
        guard liveCaptions == nil, audioURL != nil else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: playbackRate,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? Double(player.rate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        info[MPMediaItemPropertyArtwork] = artwork
        center.nowPlayingInfo = info
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = cueCount > 0
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = cueCount > 0
        center.playbackState = player.timeControlStatus == .playing ? .playing : .paused
    }

    func stop() {
        stoppingLiveID = nil
        playAfterLiveStop = false
        liveCaptions?.stopPresenting()
        liveCaptions = nil
        liveTask?.cancel()
        liveTask = nil
        savePosition()
        pendingImport?.task.cancel()
        generation?.cancel()
        playbackObservation = nil
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }
        itemObservations.removeAll()
        releaseMediaControls()
        overlay.stop()
    }
}
