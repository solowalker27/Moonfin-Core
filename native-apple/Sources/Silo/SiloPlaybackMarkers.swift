import Foundation

struct SiloPlaybackMarker: Hashable, Sendable {
    let kind: PlaybackMarkerKind
    let start: Double
    let end: Double

    func playerTarget(offset: Double, duration: Double, position: Double) -> Double? {
        let requested = (end * 1_000).rounded(.up) / 1_000 - offset
        guard requested.isFinite, position.isFinite else { return nil }
        let target = duration.isFinite && duration > 1 ? min(requested, duration - 1) : requested
        return target > max(0, position) ? target : nil
    }
}

struct SiloMarkerResponse: Decodable, Sendable {
    private struct Timing: Decodable, Sendable {
        let kind: PlaybackMarkerKind?
        let start: Double?
        let end: Double?

        enum CodingKeys: String, CodingKey {
            case kind, start, end
            case startSeconds = "start_seconds"
            case endSeconds = "end_seconds"
        }

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            let name = try? fields?.decode(String.self, forKey: .kind)
            let parsed = name.flatMap { PlaybackMarkerKind(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
            kind = parsed.flatMap { PlaybackMarkerKind.siloKinds.contains($0) ? $0 : nil }
            start = (try? fields?.decode(Double.self, forKey: .startSeconds)) ?? (try? fields?.decode(Double.self, forKey: .start))
            end = (try? fields?.decode(Double.self, forKey: .endSeconds)) ?? (try? fields?.decode(Double.self, forKey: .end))
        }
    }

    private let timing: [(kind: PlaybackMarkerKind, time: Timing)]
    let fileID: String?

    static let empty = Self(fileID: nil, timing: [])

    private init(fileID: String?, timing: [(kind: PlaybackMarkerKind, time: Timing)]) {
        self.fileID = fileID
        self.timing = timing
    }

    enum CodingKeys: String, CodingKey {
        case intro, recap, preview, credits
        case fileID = "file_id"
        case occurrences = "marker_segments"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        fileID = try? fields.identifier(forKey: .fileID)
        let occurrences = (try? fields.decode([Timing].self, forKey: .occurrences)) ?? []
        if occurrences.isEmpty {
            timing = PlaybackMarkerKind.siloKinds.compactMap { kind in
                guard let key = CodingKeys(rawValue: kind.rawValue),
                      let time = try? fields.decode(Timing.self, forKey: key) else { return nil }
                return (kind, time)
            }
        } else {
            timing = occurrences.compactMap { time in time.kind.map { ($0, time) } }
        }
    }

    func markers(sourceDuration: Double?) -> [SiloPlaybackMarker] {
        var seen = Set<SiloPlaybackMarker>()
        return timing.compactMap { kind, time -> SiloPlaybackMarker? in
            guard let start = time.start, start.isFinite, let end = time.end ?? sourceDuration,
                  end.isFinite, end > max(0, start) else { return nil }
            let marker = SiloPlaybackMarker(kind: kind, start: max(0, start), end: end)
            return seen.insert(marker).inserted ? marker : nil
        }.sorted { $0.start < $1.start }
    }
}

struct SiloMarkerPlaybackState {
    enum Decision: Equatable {
        case none
        case prompt(SiloPlaybackMarker)
        case automatic(SiloPlaybackMarker)
    }

    private var consumed = Set<SiloPlaybackMarker>()
    private var previousPosition: Double?
    private var jumpedIntoCredits = false

    mutating func recordTimeJump() {
        jumpedIntoCredits = true
    }

    mutating func decision(at position: Double, in markers: [SiloPlaybackMarker], preferences: PlaybackMarkerPreferences) -> Decision {
        if let previousPosition, position < previousPosition {
            consumed = consumed.filter { position > $0.start }
        }
        previousPosition = position
        let active = markers.first { $0.start <= position && position < $0.end }
        if active?.kind != .credits { jumpedIntoCredits = false }
        guard let marker = active, !consumed.contains(marker) else { return .none }
        let action = preferences[marker.kind]
        guard let minimum = action.minimumDuration, marker.end - marker.start >= minimum else { return .none }
        if action == .prompt || (marker.kind == .credits && jumpedIntoCredits) { return .prompt(marker) }
        consume(marker)
        return .automatic(marker)
    }

    mutating func consume(_ marker: SiloPlaybackMarker) {
        consumed.insert(marker)
    }
}
