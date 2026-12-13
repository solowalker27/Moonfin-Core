import Foundation

struct EdlPlaybackPolicy {
    private let cuts: [Range<Double>]
    let muteRanges: [Range<Double>]

    var hasActions: Bool { !cuts.isEmpty || !muteRanges.isEmpty }

    var boundaries: [Double] {
        (cuts + muteRanges).flatMap { [$0.lowerBound, $0.upperBound] }
    }

    func skipTarget(at position: Double) -> Double? {
        Self.containing(position, in: cuts)?.upperBound
    }

    func lastPlayableBoundary(through end: Double) -> Double {
        cuts.last(where: { $0.lowerBound < end && $0.upperBound >= end })?.lowerBound ?? end
    }

    func shouldMute(at position: Double) -> Bool {
        Self.containing(position, in: muteRanges) != nil
    }

    static func parse(_ source: String) throws -> Self {
        let source = source.first == "\u{feff}" ? String(source.dropFirst()) : source
        var cuts: [Range<Double>] = []
        var mutes: [Range<Double>] = []

        for (index, rawLine) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";"), !line.hasPrefix("//") else { continue }
            let fields = line.split(whereSeparator: \.isWhitespace)
            let lineNumber = index + 1
            guard fields.count >= 3 else {
                throw ParseError(line: lineNumber, detail: "needs a start, end and action")
            }
            let start = try time(fields[0], name: "start", line: lineNumber)
            let end = try time(fields[1], name: "end", line: lineNumber)
            guard end > start else {
                throw ParseError(line: lineNumber, detail: "must end after it starts")
            }

            let range = microsecondResolution(start)..<microsecondResolution(end)
            switch fields[2].lowercased() {
            case "0", "cut", "3", "commercial":
                if !range.isEmpty { cuts.append(range) }
            case "1", "mute":
                if !range.isEmpty { mutes.append(range) }
            case "2", "scene":
                break
            default:
                throw ParseError(line: lineNumber, detail: "has an unsupported action")
            }
        }

        return Self(cuts: merged(cuts), muteRanges: merged(mutes))
    }

    private static func time(_ field: Substring, name: String, line: Int) throws -> Double {
        guard let seconds = Double(field), seconds.isFinite, abs(seconds) < 9_007_199_254.740991 else {
            throw ParseError(line: line, detail: "has an invalid \(name) time")
        }
        return seconds
    }

    private static func microsecondResolution(_ seconds: Double) -> Double {
        (seconds * 1_000_000).rounded() / 1_000_000
    }

    private static func merged(_ ranges: [Range<Double>]) -> [Range<Double>] {
        var result: [Range<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let previous = result.last, previous.upperBound >= range.lowerBound {
                result[result.count - 1] = previous.lowerBound..<max(previous.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    private static func containing(_ position: Double, in ranges: [Range<Double>]) -> Range<Double>? {
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = low + (high - low) / 2
            if ranges[middle].upperBound <= position {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low < ranges.count, ranges[low].contains(position) else { return nil }
        return ranges[low]
    }

    private struct ParseError: LocalizedError {
        let line: Int
        let detail: String

        var errorDescription: String? { "EDL line \(line) \(detail)." }
    }
}

struct PlaybackTimeline {
    struct Position {
        let mediaTime: Double
        let playerTime: Double
        let isMuted: Bool
        let isFinished: Bool
    }

    let policy: EdlPlaybackPolicy?
    var offset: Double = 0
    var duration: Double? = nil

    func nextUpWindow(at sourceTime: Double) -> PlaybackNextUpWindow {
        guard let duration, duration.isFinite, duration > offset,
              sourceTime.isFinite, sourceTime >= offset else { return .outside }
        let end = policy?.lastPlayableBoundary(through: duration) ?? duration
        let remaining = end - sourceTime
        guard remaining > 0, remaining <= 1 else { return .outside }
        return remaining <= 0.5 ? .minimal : .extended
    }

    func resolve(mediaTime requestedTime: Double) -> Position {
        let start = max(offset, requestedTime)
        let editedTime = policy?.skipTarget(at: start) ?? start
        let mediaTime = min(editedTime, duration ?? editedTime)
        let isFinished = duration.map { mediaTime >= $0 } ?? false
        return Position(
            mediaTime: mediaTime,
            playerTime: max(0, mediaTime - offset),
            isMuted: !isFinished && policy?.shouldMute(at: mediaTime) == true,
            isFinished: isFinished
        )
    }

    func resolve(playerTime: Double) -> Position {
        let mediaTime = playerTime + offset
        let position = resolve(mediaTime: mediaTime)
        guard position.mediaTime == mediaTime else { return position }
        // An offset round trip can round an unchanged player sample forward.
        return Position(mediaTime: mediaTime, playerTime: max(0, playerTime), isMuted: position.isMuted,
                        isFinished: position.isFinished)
    }
}
