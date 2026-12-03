import Foundation

struct CinemaModeOptions: Codable, Equatable {
    var enabled = true
    var episodes = false
    var skipButton = false
}

struct CinemaModePreferences {
    static let storageKey = "playback.cinemaModeByAccount"
    private var profiles: [String: CinemaModeOptions]

    init(data: Data = Data()) {
        profiles = (try? JSONDecoder().decode([String: CinemaModeOptions].self, from: data)) ?? [:]
    }

    func options(for accountID: String) -> CinemaModeOptions {
        profiles[accountID] ?? CinemaModeOptions()
    }

    mutating func set(_ options: CinemaModeOptions, for accountID: String) {
        profiles[accountID] = options == CinemaModeOptions() ? nil : options
    }

    var data: Data { (try? JSONEncoder().encode(profiles)) ?? Data() }
}

enum CinemaPreroll: Equatable {
    case standard, skippable
}

enum CinemaModePlan {
    static func supports(_ kind: ServerKind?) -> Bool {
        kind == .jellyfin || kind == .emby || kind == .plex
    }

    static func applies(to item: MediaItem, request: PlaybackRequest, openingTicks: Int64, options: CinemaModeOptions,
                        kidsMode: KidsModePolicy = KidsModePolicy(enabled: false)) -> Bool {
        supports(request.serverKind) && request.serverURL != nil && request.localURL == nil && !request.accessToken.isEmpty
            && !kidsMode.enabled && options.enabled && openingTicks <= 0 && !request.isLive && !request.isAudio
            && isVideo(item, on: request.serverKind) && item.type != "TvChannel" && !item.isTrailer
            && item.status != "InProgress"
            && (item.type != "Episode" || options.episodes)
    }

    static func requests(from items: [MediaItem], before feature: PlaybackRequest, skipButton: Bool) -> [PlaybackRequest] {
        items.filter {
            !$0.id.isEmpty && $0.id != feature.itemID && !$0.hasChildren && $0.type != "TvChannel"
                && ($0.isTrailer || isVideo($0, on: feature.serverKind))
        }.map { item in
            PlaybackRequest(
                title: item.name, itemID: item.id, serverURL: feature.serverURL, userID: feature.userID,
                authorization: feature.authorization, accessToken: feature.accessToken, usesJellyfinEDL: false,
                runtimeTicks: item.runtimeTicks, deviceID: feature.deviceID, maxStreamingBitrate: feature.maxStreamingBitrate,
                serverKind: feature.serverKind, accountID: feature.accountID, cinemaPreroll: skipButton ? .skippable : .standard
            )
        }
    }

    private static func isVideo(_ item: MediaItem, on kind: ServerKind?) -> Bool {
        item.mediaType == "Video"
            || (kind == .plex && ["Movie", "Episode", "Video", "MusicVideo", "Trailer"].contains(item.type))
    }
}

extension MediaServer {
    func cinemaPrerolls(
        for itemID: String, transport: (URLRequest) async throws -> Data = MediaServer.sendRequest
    ) async throws -> [MediaItem] {
        if session.kind != .plex { return try await page(.cinemaPrerolls(itemID)).items }

        let identity = try await transport(request(path: ["identity"]))
        let uri = try PlexCatalog.libraryItemURI(itemID, machineID: PlexCatalog.decodeMachineIdentifier(identity))
        let queue = try request(path: ["playQueues"], query: [
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "uri", value: uri),
            URLQueryItem(name: "extrasPrefixCount", value: "2"),
        ], method: "POST")
        let response = try await transport(queue)
        return try PlexCatalog.decodeCinemaPrerolls(response, before: itemID)
    }
}

enum CinemaSkipWindow {
    static let duration: Duration = .seconds(10)
    static let cooldown: Duration = .milliseconds(400)

    static func offersButton(preroll: CinemaPreroll?, duration: Double?) -> Bool {
        guard preroll == .skippable, let duration, duration.isFinite else { return false }
        return Duration.seconds(duration) > Self.duration
    }

    static func canSkip(after previous: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        previous.map { now - $0 >= cooldown } ?? true
    }
}
