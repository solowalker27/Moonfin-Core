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
        kind == .jellyfin || kind == .emby
    }

    static func applies(to item: MediaItem, request: PlaybackRequest, openingTicks: Int64, options: CinemaModeOptions,
                        kidsMode: KidsModePolicy = KidsModePolicy(enabled: false)) -> Bool {
        supports(request.serverKind) && request.serverURL != nil && request.localURL == nil && !request.accessToken.isEmpty
            && !kidsMode.enabled && options.enabled && openingTicks <= 0 && !request.isLive && !request.isAudio
            && item.mediaType == "Video" && item.type != "TvChannel" && !item.isTrailer && item.status != "InProgress"
            && (item.type != "Episode" || options.episodes)
    }

    static func requests(from items: [MediaItem], before feature: PlaybackRequest, skipButton: Bool) -> [PlaybackRequest] {
        items.filter {
            !$0.id.isEmpty && $0.id != feature.itemID && !$0.hasChildren && $0.type != "TvChannel"
                && ($0.isTrailer || $0.mediaType == "Video")
        }.map { item in
            PlaybackRequest(
                title: item.name, itemID: item.id, serverURL: feature.serverURL, userID: feature.userID,
                authorization: feature.authorization, accessToken: feature.accessToken, usesJellyfinEDL: false,
                runtimeTicks: item.runtimeTicks, deviceID: feature.deviceID, maxStreamingBitrate: feature.maxStreamingBitrate,
                serverKind: feature.serverKind, accountID: feature.accountID, cinemaPreroll: skipButton ? .skippable : .standard
            )
        }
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
