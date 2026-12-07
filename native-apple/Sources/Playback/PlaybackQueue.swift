import Foundation

struct PlaybackQueue {
    struct NextUp: Hashable {
        let playbackID: UUID
        let itemID: String
    }

    private var items: [PlaybackRequest]
    private var position = 0
    private(set) var playbackID = UUID()
    private var isFinished = false
    private var nextUpDismissed = false

    init(request: PlaybackRequest, prerolls: [PlaybackRequest] = []) {
        items = prerolls + [request]
    }

    @discardableResult
    mutating func replaceSeason(with requests: [PlaybackRequest], startingAt index: Int) -> Bool {
        guard requests.indices.contains(index) else { return false }
        items = requests
        position = index
        playbackID = UUID()
        isFinished = false
        nextUpDismissed = false
        return true
    }

    var current: PlaybackRequest { items[position] }
    var previous: PlaybackRequest? { position > 0 ? items[position - 1] : nil }
    var upcoming: ArraySlice<PlaybackRequest> { items.dropFirst(position + 1) }

    var nextUp: NextUp? {
        guard isFinished, !nextUpDismissed, let candidate = upcoming.first else { return nil }
        return NextUp(playbackID: playbackID, itemID: candidate.itemID)
    }

    mutating func append(_ requests: [PlaybackRequest], allowRepeats: Bool = false) {
        if allowRepeats {
            items.append(contentsOf: requests)
            return
        }
        var known = Set(items.map(\.id))
        items.append(contentsOf: requests.filter { known.insert($0.id).inserted })
    }

    @discardableResult
    mutating func finish(playbackID: UUID) -> Bool {
        guard self.playbackID == playbackID, !isFinished else { return false }
        isFinished = true
        return true
    }

    @discardableResult
    mutating func advanceCinemaPreroll(playbackID: UUID) -> Bool {
        guard self.playbackID == playbackID, current.cinemaPreroll != nil else { return false }
        return playUpcoming(at: 0)
    }

    mutating func dismissNextUp() {
        nextUpDismissed = true
    }

    @discardableResult
    mutating func advance(_ prompt: NextUp) -> Bool {
        guard nextUp == prompt else { return false }
        return playUpcoming(at: 0)
    }

    @discardableResult
    mutating func playUpcoming(at offset: Int) -> Bool {
        guard offset >= 0, offset < upcoming.count else { return false }
        position += 1 + offset
        restartCurrent()
        return true
    }

    @discardableResult
    mutating func playPrevious() -> Bool {
        guard position > 0 else { return false }
        position -= 1
        restartCurrent()
        return true
    }

    mutating func restartCurrent() {
        items[position].resumeTicks = 0
        playbackID = UUID()
        isFinished = false
        nextUpDismissed = false
    }

    mutating func removeUpcoming(at offsets: IndexSet) {
        let upcomingCount = upcoming.count
        for offset in offsets.reversed() where offset < upcomingCount {
            items.remove(at: position + 1 + offset)
        }
    }

    mutating func moveUpcoming(from offsets: IndexSet, to destination: Int) {
        guard !offsets.isEmpty, let last = offsets.last,
              last < upcoming.count, (0...upcoming.count).contains(destination) else { return }
        let firstUpcomingIndex = position + 1
        let moved = offsets.map { items[firstUpcomingIndex + $0] }
        removeUpcoming(at: offsets)
        let adjustedDestination = destination - offsets.count(in: 0..<destination)
        items.insert(contentsOf: moved, at: firstUpcomingIndex + adjustedDestination)
    }
}

enum EpisodeQueuePlanner {
    static func successors(after current: MediaItem, in season: [MediaItem], now: Date = .now) -> [MediaItem]? {
        guard let seriesID = current.seriesID else { return nil }
        let episodes = ordered(season.filter { $0.type == "Episode" && $0.seriesID == seriesID })
        guard let position = episodes.firstIndex(where: { $0.id == current.id }) else { return nil }
        return episodes.dropFirst(position + 1).filter { isEligible($0, now: now) }
    }

    static func nextSeason(after number: Int, in seasons: [MediaItem]) -> MediaItem? {
        seasons
            .filter { $0.type == "Season" && ($0.indexNumber ?? 0) > number }
            .min { ($0.indexNumber ?? 0, $0.id) < ($1.indexNumber ?? 0, $1.id) }
    }

    static func ordered(_ episodes: [MediaItem]) -> [MediaItem] {
        if episodes.contains(where: { $0.parentIndexNumber == 0 }),
           episodes.contains(where: { $0.parentIndexNumber != 0 }) {
            // The server already inserted each special at its air-order position.
            return episodes
        }
        return episodes.sorted {
            ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0, $0.id) <
            ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0, $1.id)
        }
    }

    static func isEligible(_ item: MediaItem, now: Date = .now) -> Bool {
        guard item.type == "Episode", item.locationType?.lowercased() != "virtual",
              item.isVirtualItem != true, item.isMissing != true, item.isPlaceholder != true else { return false }
        if let premiere = item.premiereDate.flatMap(serverDate), premiere > now.addingTimeInterval(300) {
            return false
        }
        if item.mediaSources?.isEmpty == true { return false }
        if let runtime = item.runtimeTicks { return runtime > 0 }
        let sourceRuntimes = item.mediaSources?.compactMap(\.runtimeTicks) ?? []
        return sourceRuntimes.isEmpty || sourceRuntimes.contains { $0 > 0 }
    }

    private static func serverDate(_ value: String) -> Date? {
        let timestamp = value.count == 10 ? value + "T00:00:00Z" : value
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }
}
