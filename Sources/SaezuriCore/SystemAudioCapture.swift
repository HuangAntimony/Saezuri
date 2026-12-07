import AVFoundation
import CoreAudio
import Accelerate

enum LiveAudioError: LocalizedError {
    case noOutput, format, overrun, capture(OSStatus)
    var errorDescription: String? {
        switch self {
        case .noOutput: return String(localized: "No audio output device is available.", bundle: .saezuriCore)
        case .format: return String(localized: "The audio format could not be converted for speech recognition.", bundle: .saezuriCore)
        case .overrun: return String(localized: "Live captions could not keep up with the audio. Start listening again.", bundle: .saezuriCore)
        case .capture(let status):
            return String(localized: "Couldn’t capture system audio (\(status)). Check System Audio Recording access in System Settings.", bundle: .saezuriCore)
        }
    }
}

struct LiveAudioPacket: Sendable {
    let buffer: AVAudioPCMBuffer?
    let time: Double
}

protocol LiveAudioSource: Sendable {
    var packets: AsyncThrowingStream<LiveAudioPacket, Error> { get }
    func start() throws
    func stop()
    func finish(throwing error: Error?)
}

/// Each input buffer is owned by the consumer. Core Audio reuses its I/O memory when the callback returns.
final class SystemAudioCapture: LiveAudioSource, @unchecked Sendable {
    let packets: AsyncThrowingStream<LiveAudioPacket, Error>
    private let output: AsyncThrowingStream<LiveAudioPacket, Error>.Continuation
    private let control = DispatchQueue(label: "moe.antimony.saezuri.capture")
    private let io = DispatchQueue(label: "moe.antimony.saezuri.capture.io", qos: .userInitiated)
    private let system = AudioHardwareSystem.shared
    private var observations: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var reconnect: DispatchWorkItem?
    private var timer: DispatchSourceTimer?
    private struct Route: Equatable {
        let uid: String
        let streamIDs: [AudioObjectID]
        let formats: [AVAudioFormat]
    }
    private var route: Route?
    private var taps: [AudioHardwareTap] = []
    private var device: AudioHardwareAggregateDevice?
    private var proc: AudioDeviceIOProcID?

    init() {
        (packets, output) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingOldest(256))
    }

    func start() throws {
        try control.sync {
            try observe(system.id, kAudioHardwarePropertyDefaultOutputDevice)
            try connectOutput()
            let timer = DispatchSource.makeTimerSource(queue: io)
            timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.send(nil) }
            self.timer = timer
            timer.resume()
        }
    }

    func finish(throwing error: Error? = nil) { output.finish(throwing: error) }

    func stop() {
        control.sync {
            reconnect?.cancel()
            reconnect = nil
            removeObservations(keeping: 0)
            timer?.cancel()
            timer = nil
            disconnect()
            finish()
        }
    }

    private func observe(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleReconnect() }
        try check(AudioObjectAddPropertyListenerBlock(object, &address, control, changed))
        observations.append((object, address, changed))
    }

    private func removeObservations(keeping count: Int) {
        while observations.count > count {
            var (object, address, block) = observations.removeLast()
            AudioObjectRemovePropertyListenerBlock(object, &address, control, block)
        }
    }

    // Hardware notifications come in bursts while headphones and Bluetooth profiles switch.
    private func scheduleReconnect() {
        guard !observations.isEmpty else { return }
        reconnect?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !observations.isEmpty else { return }
            do { try connectOutput() } catch { finish(throwing: error) }
        }
        reconnect = work
        control.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func connectOutput() throws {
        guard let hardware = try system.defaultOutputDevice else { throw LiveAudioError.noOutput }
        let streams = try hardware.streams.filter { try $0.direction == .output }
        let formats = try streams.map { stream in
            var asbd = try stream.virtualFormat
            guard let format = AVAudioFormat(streamDescription: &asbd) else { throw LiveAudioError.format }
            return format
        }
        let next = Route(uid: try hardware.uid, streamIDs: streams.map(\.id), formats: formats)
        guard !streams.isEmpty else { throw LiveAudioError.noOutput }
        guard route != next else { return }
        removeObservations(keeping: 1) // The default-output listener survives a device change.
        disconnect()
        try observe(hardware.id, kAudioDevicePropertyStreams)
        try observe(hardware.id, kAudioDevicePropertyNominalSampleRate)
        let own = try? system.process(for: getpid())
        var subtaps: [[String: Any]] = []
        for (index, stream) in streams.enumerated() {
            try observe(stream.id, kAudioStreamPropertyVirtualFormat)
            let description = CATapDescription(excludingProcesses: own.map { [$0.id] } ?? [], deviceUID: next.uid, stream: UInt(index))
            if let id = Bundle.main.bundleIdentifier { description.bundleIDs = [id] }
            description.isPrivate = true
            description.muteBehavior = .unmuted
            description.name = "Saezuri Live Captions"
            guard let tap = try system.makeProcessTap(description: description) else { throw LiveAudioError.noOutput }
            taps.append(tap)
            subtaps.append([kAudioSubTapUIDKey: try tap.uid, kAudioSubTapDriftCompensationKey: true])
        }
        let properties: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Saezuri Live Captions",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: subtaps
        ]
        guard let device = try system.makeAggregateDevice(description: properties) else { throw LiveAudioError.noOutput }
        self.device = device
        let inputs = try device.streams.filter { try $0.direction == .input }
        guard !inputs.isEmpty, try inputs.allSatisfy({ stream in
            var format = try stream.virtualFormat
            return AVAudioFormat(streamDescription: &format)?.commonFormat == .pcmFormatFloat32
        }), let mono = AVAudioFormat(standardFormatWithSampleRate: try device.nominalSampleRate, channels: 1) else {
            throw LiveAudioError.format
        }
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, io) { [weak self] _, input, _, _, _ in
            if let pcm = Self.mix(input, as: mono) { self?.send(pcm) }
        })
        try check(AudioDeviceStart(device.id, proc))
        // Starting can succeed with silent buffers when permission is denied. Setting the
        // same description checks access without interpreting a silent podcast as a denial.
        for tap in taps {
            do { try tap.setDescription(tap.description) }
            catch { throw LiveAudioError.capture(OSStatus(truncatingIfNeeded: (error as NSError).code)) }
        }
        route = next
    }

    /// HAL delivers one or more Float32 buffers. Each may itself contain interleaved channels.
    static func mix(_ input: UnsafePointer<AudioBufferList>, as mono: AVAudioFormat) -> AVAudioPCMBuffer? {
        let blocks = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = blocks.first(where: { $0.mData != nil && $0.mNumberChannels > 0 }) else { return nil }
        let frames = first.mDataByteSize / UInt32(MemoryLayout<Float>.size) / first.mNumberChannels
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: frames),
              let samples = pcm.floatChannelData?[0] else { return nil }
        pcm.frameLength = frames
        let length = vDSP_Length(frames)
        vDSP_vclr(samples, 1, length)
        var channels: Float = 0
        for block in blocks {
            let count = Int(block.mNumberChannels)
            guard count > 0, let data = block.mData?.assumingMemoryBound(to: Float.self),
                  Int(block.mDataByteSize) >= Int(frames) * count * MemoryLayout<Float>.size else { continue }
            for index in 0..<count { vDSP_vadd(data + index, count, samples, 1, samples, 1, length) }
            channels += Float(count)
        }
        if channels > 1 { vDSP_vsdiv(samples, 1, &channels, samples, 1, length) }
        return pcm
    }

    // Stop on the control queue. Core Audio may be waiting for the I/O callback.
    private func disconnect() {
        if let device {
            if let proc {
                AudioDeviceStop(device.id, proc)
                AudioDeviceDestroyIOProcID(device.id, proc)
            }
            try? system.destroyAggregateDevice(device)
        }
        for tap in taps { try? system.destroyProcessTap(tap) }
        taps.removeAll()
        proc = nil
        device = nil
        route = nil
    }

    private func send(_ buffer: AVAudioPCMBuffer?) {
        if case .dropped = output.yield(LiveAudioPacket(buffer: buffer, time: ProcessInfo.processInfo.systemUptime)) {
            finish(throwing: LiveAudioError.overrun)
        }
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw LiveAudioError.capture(status) }
    }
}

/// A persistent converter for each input format. Idle ticks keep the recognizer's audio clock moving
/// when a player pauses and the tap stops delivering buffers.
final class LiveAudioFeed {
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var audioThrough: Double?
    init(format: AVAudioFormat) { self.format = format }

    func buffer(_ source: AVAudioPCMBuffer?, at time: Double) throws -> AVAudioPCMBuffer? {
        guard let source else {
            guard let audioThrough, time - audioThrough >= 0.15 else { return nil }
            // Skip long gaps across system sleep.
            let frames = AVAudioFrameCount(min(time - audioThrough, 0.5) * format.sampleRate)
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw LiveAudioError.format }
            silence.frameLength = frames
            for block in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                if let data = block.mData { memset(data, 0, Int(block.mDataByteSize)) }
            }
            self.audioThrough = time
            return silence
        }
        audioThrough = time
        if source.format == format { return source }
        if converter?.inputFormat != source.format {
            converter = AVAudioConverter(from: source.format, to: format)
            converter?.downmix = true
        }
        let frames = ceil(Double(source.frameLength) * format.sampleRate / source.format.sampleRate)
        guard let converter, let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames) + 16) else {
            throw LiveAudioError.format
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            if supplied { inputStatus.pointee = .noDataNow; return nil }
            supplied = true
            inputStatus.pointee = .haveData
            return source
        }
        if let error { throw error }
        guard status != .error else { throw LiveAudioError.format }
        return converted.frameLength > 0 ? converted : nil
    }
}
