import AppKit
import AVFoundation
import MediaPlayer
import SaezuriCore
import SwiftUI

enum CaptionSource {
    case speech, srt(URL), epub(URL)

    var usesTranscription: Bool {
        if case .srt = self { return false }
        return true
    }

    var label: String {
        switch self {
        case .speech: return "日语转录"
        case .srt: return "SRT 字幕"
        case .epub: return "EPUB 匹配"
        }
    }
}

@MainActor
final class PlayerSession: ObservableObject {
    @Published private(set) var audioURL: URL?
    @Published private(set) var title = ""
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var source: CaptionSource = .speech
    @Published private(set) var caption: SubtitleCue?
    @Published private(set) var cueCount = 0
    @Published private(set) var processed = 0.0
    @Published private(set) var status = ""
    @Published private(set) var generating = false
    @Published var errorMessage: String?

    let player = AVPlayer()
    let overlay: CaptionOverlay
    private var timeline = CueTimeline()
    private var observer: Any?
    private var playbackObservation: NSKeyValueObservation?
    private var itemObservations: [NSKeyValueObservation] = []
    private var endedObserver: NSObjectProtocol?
    private var generation: Task<Void, Never>?
    private var lastSpeechJob: Task<Void, Never>?
    private var pendingSource: CaptionSource?
    private var generationID = UUID()
    private var seekID: UUID?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    init(overlay: CaptionOverlay) {
        self.overlay = overlay
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) {
            [weak self] _ in MainActor.assumeIsolated {
                guard let self, self.seekID == nil else { return }
                self.updatePosition(self.player.currentTime().seconds)
            }
        }
        playbackObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshPlaybackState() }
        }
        registerMediaControls()
    }

    func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        errorMessage = nil
        let audio = urls.first { $0.pathExtension.lowercased() == "m4b" }
        let sub = urls.first { $0.pathExtension.lowercased() == "srt" }
        let book = urls.first { $0.pathExtension.lowercased() == "epub" }
        guard audio != nil || sub != nil || book != nil else {
            errorMessage = "请选择 M4B、SRT 或 EPUB 文件。"
            return
        }
        let suppliedSource = sub.map(CaptionSource.srt) ?? book.map(CaptionSource.epub)
        if let audio { loadAudio(audio) }
        guard audioURL != nil else {
            pendingSource = suppliedSource
            status = "已选择\(sub?.lastPathComponent ?? book?.lastPathComponent ?? "字幕")，请打开对应的 M4B。"
            return
        }
        let choice = suppliedSource ?? pendingSource ?? .speech
        pendingSource = nil
        select(choice)
    }

    private func loadAudio(_ url: URL) {
        player.pause()
        itemObservations.removeAll()
        if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }
        seekID = nil
        audioURL = url; title = url.deletingPathExtension().lastPathComponent
        duration = 0; position = 0
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        itemObservations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, observed === self.player.currentItem else { return }
                if observed.status == .failed {
                    self.errorMessage = observed.error?.localizedDescription ?? "无法播放这份有声书。"
                    self.playing = false
                }
                let seconds = observed.duration.seconds
                if seconds.isFinite { self.duration = seconds }
                self.syncNowPlaying()
            }
        })
        endedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { [weak self] _ in Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.playing = false; self.updatePosition(self.duration); self.syncNowPlaying()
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
            self.syncNowPlaying()
        }
        player.play()
        refreshPlaybackState()
    }

    func select(_ choice: CaptionSource) {
        guard let audioURL else { return }
        generation?.cancel()
        let predecessor = lastSpeechJob
        source = choice
        errorMessage = nil
        let id = UUID()
        generationID = id
        timeline = CueTimeline()
        cueCount = 0; processed = 0; generating = true
        status = "正在准备字幕…"
        updateCaption()
        syncNowPlaying()
        generation = Task { [weak self] in
            // A local SRT can be opened even while an old recognition job is winding down.
            if choice.usesTranscription { await predecessor?.value }
            guard let self, !Task.isCancelled, self.generationID == id else { return }
            do {
                switch choice {
                case .srt(let url):
                    let cues = try await Task.detached(priority: .userInitiated) { try SRT.load(url) }.value
                    try Task.checkCancellation()
                    self.timeline = CueTimeline(cues)
                    self.status = url.lastPathComponent
                case .speech, .epub:
                    let book: URL?
                    if case .epub(let url) = choice { book = url } else { book = nil }
                    try await CaptionGeneration().run(audio: audioURL, book: book, onUpdate: { [weak self] batch, through in
                        await self?.add(batch, through: through, id: id)
                    }, onStatus: { [weak self] message in
                        await self?.setStatus(message, id: id)
                    })
                    try Task.checkCancellation()
                    self.status = self.cueCount == 0 ? "未识别到日语朗读" : "全书字幕已就绪"
                }
                guard self.generationID == id else { return }
                self.cueCount = self.timeline.cues.count
                self.generating = false
                self.updateCaption()
                self.syncNowPlaying()
            } catch {
                guard self.generationID == id, !Task.isCancelled else { return }
                self.generating = false
                self.status = "字幕加载失败"
                self.errorMessage = error.localizedDescription
                self.syncNowPlaying()
            }
        }
        if choice.usesTranscription { lastSpeechJob = generation }
    }

    private func add(_ batch: [SubtitleCue], through: Double, id: UUID) {
        guard id == generationID else { return }
        let wasEmpty = timeline.cues.isEmpty
        timeline.append(batch)
        cueCount = timeline.cues.count
        processed = through
        updateCaption()
        if wasEmpty && cueCount > 0 { syncNowPlaying() }
    }

    private func setStatus(_ value: String, id: UUID) {
        if generationID == id { status = value }
    }

    func setPlaying(_ active: Bool) {
        guard audioURL != nil, player.currentItem?.status != .failed else { return }
        if active {
            if duration > 0 && position >= duration - 0.05 { seek(0) }
            player.play()
        } else { player.pause() }
        refreshPlaybackState()
    }

    private func refreshPlaybackState() {
        // A pending play request can still be paused while AVPlayer buffers.
        playing = player.timeControlStatus != .paused && player.currentItem?.status != .failed
        if seekID == nil { updatePosition(player.currentTime().seconds) }
        syncNowPlaying()
    }

    func seek(_ seconds: Double) {
        guard audioURL != nil, seconds.isFinite else { return }
        let target = max(0, duration > 0 ? min(duration, seconds) : seconds)
        let id = UUID()
        seekID = id
        updatePosition(target)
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
        let current = timeline.active(at: position)
        if current != caption {
            caption = current
            overlay.setCaption(current?.text ?? "")
        }
    }

    private func registerMediaControls() {
        let c = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerSession, MPRemoteCommandEvent) -> Bool) {
            let token = command.addTarget { [weak self] event in
                let handle = { @MainActor () -> MPRemoteCommandHandlerStatus in
                    guard let self, self.audioURL != nil else { return .noActionableNowPlayingItem }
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
        bind(c.changePlaybackPositionCommand) { session, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            session.seek(event.positionTime); return true
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
    }

    private func syncNowPlaying() {
        guard audioURL != nil else { return }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? Double(player.rate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = cueCount > 0
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = cueCount > 0
        center.playbackState = player.timeControlStatus == .playing ? .playing : .paused
    }

    func stop() {
        generation?.cancel()
        playbackObservation = nil
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        if let endedObserver { NotificationCenter.default.removeObserver(endedObserver) }
        itemObservations.removeAll()
        for (command, token) in remoteTargets { command.removeTarget(token) }
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        overlay.stop()
    }
}
