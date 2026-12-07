import Foundation

public struct CueTimeline: Sendable {
    public private(set) var cues: [SubtitleCue] = []
    private var longestEnd: [Double] = []

    public init(_ cues: [SubtitleCue] = []) {
        append(cues.sorted { $0.start < $1.start })
    }

    public mutating func append(_ incoming: [SubtitleCue]) {
        for cue in incoming where cue.start.isFinite && cue.end.isFinite && cue.end > cue.start {
            if let last = cues.last, cue == last { continue }
            if let last = cues.last, cue.start < last.start {
                // Out-of-order imported records are sorted once by init. A stale live batch
                // must not move the current book's time axis backwards.
                continue
            }
            cues.append(cue)
            longestEnd.append(max(longestEnd.last ?? 0, cue.end))
        }
    }

    private func insertionIndex(at time: Double, afterEqual: Bool) -> Int {
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start < time || (afterEqual && cues[mid].start == time) { lo = mid + 1 }
            else { hi = mid }
        }
        return lo
    }

    public func active(at time: Double) -> SubtitleCue? {
        activeIndex(at: time).map { cues[$0] }
    }

    public func activeIndex(at time: Double) -> Int? {
        var i = insertionIndex(at: time, afterEqual: true)
        while i > 0, longestEnd[i - 1] > time {
            i -= 1
            if cues[i].end > time { return i }
        }
        return nil
    }

    public func nearestPrecedingIndex(at time: Double) -> Int? {
        guard !cues.isEmpty else { return nil }
        return max(0, insertionIndex(at: time, afterEqual: true) - 1)
    }

    public func next(at time: Double) -> SubtitleCue? {
        let i = insertionIndex(at: time, afterEqual: true)
        return i < cues.count ? cues[i] : nil
    }

    public func previous(at time: Double) -> SubtitleCue? {
        let boundary = active(at: time)?.start ?? time
        let i = insertionIndex(at: boundary, afterEqual: false)
        return i > 0 ? cues[i - 1] : nil
    }
}

public enum SubtitleError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case let .invalid(message): return message }
    }
}

public enum SRT {
    public static func load(_ url: URL) throws -> [SubtitleCue] {
        var encoding = String.Encoding.utf8
        let text: String
        do {
            text = try String(contentsOf: url, usedEncoding: &encoding)
        } catch {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let japanese = String(data: data, encoding: .shiftJIS) else {
                throw SubtitleError.invalid(String(localized: "Couldn’t read the SRT text. Use UTF-8, UTF-16, or Shift JIS.", bundle: .saezuriCore))
            }
            text = japanese
        }
        return try parse(text)
    }

    public static func parse(_ text: String) throws -> [SubtitleCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        let lines = normalized.components(separatedBy: "\n")
        var cues: [SubtitleCue] = [], block: [String] = []
        for line in lines + [""] {
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { block.append(line); continue }
            guard !block.isEmpty else { continue }
            let index = Int(block[0].trimmingCharacters(in: .whitespaces)) == nil ? 0 : 1
            var error: SubtitleError {
                .invalid(String(localized: "SRT cue \(cues.count + 1) has invalid timing or text.", bundle: .saezuriCore))
            }
            guard block.count >= index + 2 else { throw error }
            let ranges = block[index].components(separatedBy: "-->")
            guard ranges.count == 2,
                  let begin = timestamp(ranges[0]), let end = timestamp(ranges[1]), end > begin else { throw error }
            let caption = block[(index + 1)...].joined(separator: "\n")
            cues.append(SubtitleCue(start: begin, end: end, text: caption))
            block.removeAll(keepingCapacity: true)
        }
        guard !cues.isEmpty else { throw SubtitleError.invalid(String(localized: "The SRT file contains no captions.", bundle: .saezuriCore)) }
        return cues
    }

    private static func timestamp(_ value: String) -> Double? {
        guard let field = value.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        let parts = field.split(separator: ":")
        guard parts.count == 3, let hours = Int(parts[0]), hours >= 0,
              let minutes = Int(parts[1]), (0..<60).contains(minutes),
              let seconds = Double(parts[2].replacingOccurrences(of: ",", with: ".")),
              seconds >= 0, seconds < 60 else { return nil }
        return Double(hours) * 3600 + Double(minutes * 60) + seconds
    }
}
