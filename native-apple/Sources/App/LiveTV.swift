import Foundation
import SwiftUI

struct LiveTVBackdropImageTags: Decodable {
    let first: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        first = (try? container.decode([String].self))?.first
    }
}

struct LiveTVProgram: Decodable, Identifiable {
    let id: String
    let name: String
    let episodeTitle: String?
    let season: Int?
    let episode: Int?
    let overview: String?
    let startDate: String?
    let endDate: String?
    let timerID: String?
    let recordingStatus: String?
    let seriesTimerID: String?
    let channelID: String?
    let isMovie: Bool?
    let isSeries: Bool?
    let isSports: Bool?
    let isNews: Bool?
    let isKids: Bool?
    let isPremiere: Bool?
    let isRepeat: Bool?
    let imageTags: [String: String]?
    let backdropImageTags: LiveTVBackdropImageTags?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", episodeTitle = "EpisodeTitle", season = "ParentIndexNumber"
        case episode = "IndexNumber", overview = "Overview", startDate = "StartDate", endDate = "EndDate"
        case timerID = "TimerId", recordingStatus = "Status", seriesTimerID = "SeriesTimerId", channelID = "ChannelId"
        case isMovie = "IsMovie", isSeries = "IsSeries", isSports = "IsSports"
        case isNews = "IsNews", isKids = "IsKids", isPremiere = "IsPremiere", imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags", isRepeat = "IsRepeat"
    }

    var episodeLine: String {
        let detail = episodeTitle?.replacingOccurrences(of: #"\""#, with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let number = if let season, let episode { "(S\(season):E\(episode))" } else { "" }
        return [detail == name ? "" : detail, number].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var title: String {
        let suffix = episodeLine
        return suffix.isEmpty ? name : "\(name) · \(suffix)"
    }

    var start: Date? { parse(startDate) }
    var end: Date? { parse(endDate) }

    func isAiring(at date: Date) -> Bool {
        guard let start, let end else { return false }
        return start <= date && date < end
    }

    private func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }
}

struct LiveTVItem: Decodable, Identifiable {
    let id: String
    let name: String
    let channelNumber: String?
    let currentProgram: LiveTVProgram?
    let runtimeTicks: Int64?
    let startDate: String?
    let imageTags: [String: String]?
    let backdropImageTags: LiveTVBackdropImageTags?
    var userData: MediaItem.UserData?
    let timerID: String?
    var activeRecording: JellyfinActiveRecording? = nil
    var recordingPlaybackReturn: LiveTVRecordingPlaybackReturn? = nil

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", channelNumber = "ChannelNumber", currentProgram = "CurrentProgram"
        case runtimeTicks = "RunTimeTicks", startDate = "StartDate", imageTags = "ImageTags", userData = "UserData"
        case backdropImageTags = "BackdropImageTags", timerID = "TimerId"
    }

    var isFavorite: Bool { userData?.isFavorite == true }

    var recordingArtwork: LiveTVRecordingArtwork? {
        let type: LiveTVClient.ArtworkImageType = imageTags?["Thumb"] == nil ? .primary : .backdrop
        let candidate = type == .backdrop ? backdropImageTags?.first : imageTags?["Primary"]
        guard let tag = candidate, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return LiveTVRecordingArtwork(recordingID: id, type: type, tag: tag)
    }

    var label: String {
        guard let channelNumber, !channelNumber.isEmpty else { return name }
        return "\(channelNumber)  \(name)"
    }
}

struct LiveTVRecordingArtwork: Hashable {
    let recordingID: String
    let type: LiveTVClient.ArtworkImageType
    let tag: String
}

struct LiveTVRecordingDetails: Decodable {
    let item: LiveTVItem
    let overview: String?
    let episodeTitle: String?
    let seriesName: String?
    let seriesID: String?
    let seasonID: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let channelName: String?
    let endDate: String?
    let status: String?
    let type: String?
    let playAccess: String?
    let mediaSourceIDs: [String]

    private struct Source: Decodable {
        let id: String
        enum CodingKeys: String, CodingKey { case id = "Id" }
    }

    private enum CodingKeys: String, CodingKey {
        case status = "Status", type = "Type", playAccess = "PlayAccess", mediaSources = "MediaSources"
        case overview = "Overview", episodeTitle = "EpisodeTitle", channelName = "ChannelName", endDate = "EndDate"
        case seriesName = "SeriesName", seriesID = "SeriesId", seasonID = "SeasonId"
        case parentIndexNumber = "ParentIndexNumber", indexNumber = "IndexNumber"
    }

    init(from decoder: Decoder) throws {
        item = try LiveTVItem(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        overview = try fields.decodeIfPresent(String.self, forKey: .overview)
        episodeTitle = try fields.decodeIfPresent(String.self, forKey: .episodeTitle)
        seriesName = try? fields.decodeIfPresent(String.self, forKey: .seriesName)
        seriesID = try? fields.decodeIfPresent(String.self, forKey: .seriesID)
        seasonID = try? fields.decodeIfPresent(String.self, forKey: .seasonID)
        parentIndexNumber = try? fields.decodeIfPresent(Int.self, forKey: .parentIndexNumber)
        indexNumber = try? fields.decodeIfPresent(Int.self, forKey: .indexNumber)
        channelName = try fields.decodeIfPresent(String.self, forKey: .channelName)
        endDate = try fields.decodeIfPresent(String.self, forKey: .endDate)
        status = try fields.decodeIfPresent(String.self, forKey: .status)
        type = try fields.decodeIfPresent(String.self, forKey: .type)
        playAccess = try fields.decodeIfPresent(String.self, forKey: .playAccess)
        mediaSourceIDs = (try? fields.decode([Source].self, forKey: .mediaSources).map(\.id)) ?? []
    }

    var start: Date? { date(item.startDate) }
    var end: Date? { date(endDate) }

    var episodeContext: String? {
        guard type == "Episode" else { return nil }
        var parts: [String] = []
        if let series = seriesName?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
            parts.append(series)
        }
        if let season = parentIndexNumber, let episode = indexNumber, season >= 0, episode >= 0 {
            parts.append("S\(season) E\(episode)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var completedSeriesID: String? {
        guard type == "Episode", status == nil || status == "Completed", item.timerID?.isEmpty != false,
              let seriesID, !seriesID.isEmpty,
              seriesID.caseInsensitiveCompare(item.id) != .orderedSame else { return nil }
        return seriesID
    }

    var completedPlaylistEpisode: MediaItem? {
        guard let seriesID = completedSeriesID, let seasonID, !seasonID.isEmpty,
              seasonID.caseInsensitiveCompare(seriesID) != .orderedSame,
              seasonID.caseInsensitiveCompare(item.id) != .orderedSame,
              playAccess == "Full", mediaSourceIDs.count == 1,
              JellyfinActiveRecording.sameID(mediaSourceIDs[0], item.id) else { return nil }
        return MediaItem(id: item.id, name: item.name, type: "Episode", seriesID: seriesID, seasonID: seasonID)
    }

    var heroArtwork: LiveTVRecordingArtwork? {
        guard let tag = item.backdropImageTags?.first, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return LiveTVRecordingArtwork(recordingID: item.id, type: .backdrop, tag: tag)
    }

    var bookmark: Int64? {
        guard let ticks = item.userData?.positionTicks, ticks > 0 else { return nil }
        if let duration = item.runtimeTicks, duration > 0, ticks >= duration { return nil }
        return ticks
    }

    var completedWatched: Bool? {
        guard playAccess == "Full", item.timerID?.isEmpty != false,
              status == nil || status == "Completed" else { return nil }
        return item.userData?.played
    }

    private func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }
}

@MainActor @Observable
final class LiveTVRecordingPlaybackReturn {
    let id = UUID()
    let scope: HomeLiveTV.Scope
    let recordingID: String
    let requiresAcceptedGrowingStop: Bool
    private(set) var finished = false
    private(set) var acceptedGrowingStop = false
    private var awaitingReport = false
    private var growingStopReport: Task<Bool, Never>?

    var isReturningFromGrowingPlayback: Bool { requiresAcceptedGrowingStop && awaitingReport }

    init(scope: HomeLiveTV.Scope, recordingID: String, requiresAcceptedGrowingStop: Bool = false) {
        self.scope = scope
        self.recordingID = recordingID
        self.requiresAcceptedGrowingStop = requiresAcceptedGrowingStop
    }

    #if os(tvOS)
    func recordGrowingStop(_ report: Task<Bool, Never>?, for request: PlaybackRequest) {
        guard requiresAcceptedGrowingStop, !awaitingReport, request.matchesServerSession(scope.session),
              request.activeRecording?.authorizes(request) == true,
              JellyfinActiveRecording.sameID(request.itemID, recordingID) else { return }
        growingStopReport = report
    }
    #endif

    func finish(after report: Task<Bool, Never>?, for request: PlaybackRequest) {
        guard !awaitingReport, request.matchesServerSession(scope.session),
              JellyfinActiveRecording.sameID(request.itemID, recordingID) else { return }
        awaitingReport = true
        let report = requiresAcceptedGrowingStop ? growingStopReport : report
        Task {
            let accepted = await report?.value == true
            acceptedGrowingStop = requiresAcceptedGrowingStop && accepted
            finished = true
        }
    }
}

struct JellyfinActiveRecording: Sendable {
    let recordingID: String
    let fileSourceID: String
    let timerID: String
    private let session: ServerSession

    init?(recording: LiveTVRecordingDetails, timer: LiveTVRecordingTimer, session: ServerSession) {
        guard session.kind == .jellyfin, !session.token.isEmpty,
              let timerID = Self.activeTimerID(in: recording),
              let confirmedTimer = timer.id, Self.sameID(confirmedTimer, timerID),
              timer.status == "InProgress" else { return nil }
        self.session = session
        self.timerID = timerID
        recordingID = recording.item.id
        fileSourceID = recording.mediaSourceIDs[0]
    }

    static func activeTimerID(in recording: LiveTVRecordingDetails) -> String? {
        guard recording.status == "InProgress", recording.type == "Recording", recording.playAccess == "Full",
              let timerID = recording.item.timerID,
              [recording.item.id, timerID].allSatisfy({ id in
                  !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }
              }),
              recording.mediaSourceIDs.count == 1,
              sameID(recording.mediaSourceIDs[0], recording.item.id) else { return nil }
        return timerID
    }

    func authorizes(_ request: PlaybackRequest) -> Bool {
        request.matchesServerSession(session) && Self.sameID(request.itemID, recordingID)
            && request.localURL == nil && !request.isLive && !request.isAudio
    }

    static func sameID(_ left: String, _ right: String) -> Bool {
        func canonical(_ value: String) -> String {
            (UUID(uuidString: value)?.uuidString.replacingOccurrences(of: "-", with: "") ?? value).lowercased()
        }
        return canonical(left) == canonical(right)
    }
}

enum LiveTVRecordingShelf: Hashable {
    case all, recent, series, movies, sports, kids

    var title: LocalizedStringResource {
        switch self {
        case .all: LocalizedStringResource("All Recordings")
        case .recent: LocalizedStringResource("Recent Recordings")
        case .series: LocalizedStringResource("TV Series")
        case .movies: LocalizedStringResource("Movies")
        case .sports: LocalizedStringResource("Sports")
        case .kids: LocalizedStringResource("Kids")
        }
    }

    var limit: Int? {
        switch self {
        case .all: nil
        case .recent: 40
        case .series, .movies, .sports, .kids: 60
        }
    }

    var categoryQueryParameter: String? {
        switch self {
        case .all, .recent: nil
        case .series: "IsSeries"
        case .movies: "IsMovie"
        case .sports: "IsSports"
        case .kids: "IsKids"
        }
    }
}

struct LiveTVClient {
    private struct Response<Item: Decodable>: Decodable {
        let items: [Item]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    let session: ServerSession
    private var server: MediaServer { MediaServer(session: session) }

    func channelArtwork(_ channel: LiveTVItem) -> URL? {
        guard session.kind != .plex, let tag = channel.imageTags?["Primary"], !tag.isEmpty else { return nil }
        let item = MediaItem(id: channel.id, name: channel.name, type: "TvChannel", imageTags: ["Primary": tag])
        return server.artwork(for: item, wide: false)
    }

    enum ArtworkImageType: String {
        case primary = "Primary"
        case thumb = "Thumb"
        case banner = "Banner"
        case backdrop = "Backdrop"
    }

    @MainActor
    func onNowArtwork(for artwork: HomeOnNow.Artwork, isCurrent: () -> Bool) async throws -> CGImage? {
        guard HomeOnNow.supports(session.kind), !session.token.isEmpty else { return nil }
        return try await artworkImage(ownerID: artwork.programID, tag: artwork.tag, type: artwork.type, isCurrent: isCurrent)
    }

    @MainActor
    func recordingArtwork(for artwork: LiveTVRecordingArtwork, maxDimension: Int? = nil,
                          isCurrent: () -> Bool) async throws -> CGImage? {
        guard (session.kind == .jellyfin || session.kind == .emby), !session.token.isEmpty,
              isArtworkOwnerID(artwork.recordingID) else { return nil }
        let dimension = maxDimension ?? (artwork.type == .backdrop ? 400 : 300)
        return try await artworkImage(ownerID: artwork.recordingID, tag: artwork.tag, type: artwork.type,
                                      maxDimension: dimension, isCurrent: isCurrent)
    }

    #if os(tvOS)
    private struct SeriesArtworkReference: Decodable {
        let id: String?
        let primaryTag: String?

        enum CodingKeys: String, CodingKey {
            case id = "SeriesId", primaryTag = "SeriesPrimaryImageTag"
        }
    }

    private struct ParentPrimaryArtworkReference: Decodable {
        let id: String?
        let primaryTag: String?

        enum CodingKeys: String, CodingKey {
            case id = "ParentPrimaryImageItemId", primaryTag = "ParentPrimaryImageTag"
        }
    }

    private struct ParentThumbArtworkReference: Decodable {
        let id: String
        let tag: String

        enum CodingKeys: String, CodingKey {
            case id = "ParentThumbItemId", tag = "ParentThumbImageTag"
        }
    }

    @MainActor
    func focusedArtwork(for airing: LiveTVGuideFocusDetails.Airing, isCurrent: () -> Bool) async throws -> CGImage? {
        guard session.kind == .jellyfin || session.kind == .emby, !session.token.isEmpty else { return nil }
        let detail = try server.request(path: ["LiveTv", "Programs", airing.programID], query: [
            URLQueryItem(name: "UserId", value: session.userID),
        ])
        let metadata = try await artworkData(for: detail, limit: 256 * 1024, isCurrent: isCurrent)
        let decoder = JSONDecoder()
        let program = try decoder.decode(LiveTVProgram.self, from: metadata)
        guard airing.matches(program) else { return nil }

        let ownerID: String
        let tag: String
        let imageType: ArtworkImageType
        if let primary = program.imageTags?["Primary"], !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ownerID = airing.programID
            tag = primary
            imageType = .primary
        } else {
            guard !session.userID.isEmpty,
                  let reference = libraryArtworkReference(in: metadata, decoder: decoder, excluding: airing.programID) else { return nil }
            let ownerRequest: URLRequest
            if session.kind == .jellyfin {
                ownerRequest = try server.request(path: ["Items", reference.id], query: [.init(name: "UserId", value: session.userID)])
            } else {
                ownerRequest = try server.request(path: ["Users", session.userID, "Items", reference.id])
            }
            let ownerData = try await artworkData(for: ownerRequest, limit: 256 * 1024, isCurrent: isCurrent)
            let owner = try decoder.decode(MediaItem.self, from: ownerData)
            guard owner.id == reference.id, reference.requiredType == nil || owner.type == reference.requiredType,
                  owner.imageTags?[reference.imageType.rawValue] == reference.tag else { return nil }
            ownerID = reference.id
            tag = reference.tag
            imageType = reference.imageType
        }

        return try await artworkImage(ownerID: ownerID, tag: tag, type: imageType, isCurrent: isCurrent)
    }

    private func libraryArtworkReference(in metadata: Data, decoder: JSONDecoder, excluding programID: String)
        -> (id: String, tag: String, imageType: ArtworkImageType, requiredType: String?)? {
        guard let series = try? decoder.decode(SeriesArtworkReference.self, from: metadata) else { return nil }
        if let id = series.id {
            guard id != programID, isArtworkOwnerID(id) else { return nil }
            if let tag = series.primaryTag {
                guard !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (id, tag, .primary, "Series")
            }
        } else if series.primaryTag != nil {
            return nil
        }
        guard let parent = try? decoder.decode(ParentPrimaryArtworkReference.self, from: metadata) else { return nil }
        if let id = parent.id {
            guard id != programID, isArtworkOwnerID(id) else { return nil }
            if let tag = parent.primaryTag {
                guard !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (id, tag, .primary, nil)
            }
        } else if parent.primaryTag != nil {
            return nil
        }
        guard let thumb = try? decoder.decode(ParentThumbArtworkReference.self, from: metadata),
              thumb.id != programID, isArtworkOwnerID(thumb.id),
              !thumb.tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (thumb.id, thumb.tag, .thumb, nil)
    }

    #endif

    private func isArtworkOwnerID(_ id: String) -> Bool {
        if session.kind == .emby, id.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int64(id), number > 0 {
            return true
        }
        let compact = id.lowercased().replacingOccurrences(of: "-", with: "")
        return compact.utf8.count == 32 && (id.utf8.count == 32 || UUID(uuidString: id) != nil)
            && compact.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && compact.utf8.contains { $0 != 48 }
    }

    @MainActor
    private func artworkImage(ownerID: String, tag: String, type: ArtworkImageType, maxDimension: Int = 640,
                              isCurrent: () -> Bool) async throws -> CGImage? {
        let imagePath = ["Items", ownerID, "Images", type.rawValue]
        var image = try server.request(path: type == .backdrop ? imagePath + ["0"] : imagePath, query: [
            URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: "maxWidth", value: String(maxDimension)),
            URLQueryItem(name: "maxHeight", value: String(maxDimension)),
        ])
        image.setValue("image/*", forHTTPHeaderField: "Accept")
        let data = try await artworkData(for: image, limit: 4 * 1_048_576, requiresImage: true, isCurrent: isCurrent)
        return PlaybackNavigationImages.image(from: data, maxDimension: maxDimension)
    }

    @MainActor
    private func artworkData(for request: URLRequest, limit: Int, requiresImage: Bool = false,
                                    isCurrent: () -> Bool) async throws -> Data {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else { throw MediaServerError.invalidURL }
        var request = request
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 15
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.statusCode == 200, response.url == url,
              !requiresImage || response.mimeType?.hasPrefix("image/") == true else { throw MediaServerError.invalidResponse }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength, limit: limit,
                                                  oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            bytes.task.cancel()
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return data
    }

    func channels() async throws -> [LiveTVItem] {
        try await channels(cachePolicy: .useProtocolCachePolicy)
    }

    func channels(cachePolicy: URLRequest.CachePolicy, includeUserData: Bool = true) async throws -> [LiveTVItem] {
        var request = try channelsRequest(includeUserData: includeUserData)
        request.cachePolicy = cachePolicy
        return try await JSONDecoder().decode(Response<LiveTVItem>.self, from: server.send(request)).items
    }

    func homeLineupProbeRequest() throws -> URLRequest {
        guard HomeOnNow.supports(session.kind), !session.token.isEmpty else { throw MediaServerError.invalidURL }
        return try server.request(path: ["LiveTv", "Channels"], query: [
            URLQueryItem(name: "UserId", value: session.userID),
            URLQueryItem(name: "Limit", value: "1"),
        ])
    }

    func hasHomeLineup() async throws -> Bool {
        let request = try homeLineupProbeRequest()
        let response = try await JSONDecoder().decode(Response<LiveTVItem>.self, from: server.send(request))
        return response.items.contains { !$0.id.isEmpty }
    }

    func hasHomeAiring() async throws -> Bool {
        let programs = try await onNowPrograms(probe: true)
        let now = Date.now
        return programs.contains {
            !$0.id.isEmpty && $0.channelID?.isEmpty == false && $0.isAiring(at: now)
        }
    }

    func onNowRequest(probe: Bool = false) throws -> URLRequest {
        guard HomeOnNow.supports(session.kind), !session.token.isEmpty else { throw MediaServerError.invalidURL }
        return try server.request(path: ["LiveTv", "Programs", "Recommended"], query: [
            URLQueryItem(name: "Limit", value: probe ? "1" : String(HomeOnNow.limit)),
            URLQueryItem(name: "IsAiring", value: "true"),
        ])
    }

    func onNowPrograms(probe: Bool = false) async throws -> [LiveTVProgram] {
        let request = try onNowRequest(probe: probe)
        return try await JSONDecoder().decode(Response<LiveTVProgram>.self, from: server.send(request)).items
    }

    func channelsRequest(includeUserData: Bool = true) throws -> URLRequest {
        try server.request(path: ["LiveTv", "Channels"], query: [
            URLQueryItem(name: "AddCurrentProgram", value: "true"),
            URLQueryItem(name: "EnableUserData", value: includeUserData ? "true" : "false"),
            URLQueryItem(name: "UserId", value: session.userID),
        ])
    }

    func channelFavoriteRequest(_ channelID: String, enabled: Bool) throws -> URLRequest {
        guard session.kind != .plex, !channelID.isEmpty else { throw MediaServerError.invalidURL }
        return try server.request(for: .favorite(channelID, enabled: enabled))
    }

    func setChannelFavorite(_ channelID: String, enabled: Bool) async throws {
        _ = try await server.send(channelFavoriteRequest(channelID, enabled: enabled))
    }

    @MainActor
    func standaloneGuideChannel(in scope: LiveTVStandaloneGuideRecordingScope) async throws -> LiveTVItem {
        try Task.checkCancellation()
        guard session.kind == .jellyfin, scope.authorized(), !scope.channelID.isEmpty else {
            throw LiveTVGuideProgramWatch.Unavailable.profile
        }
        let channel: LiveTVItem = try await exactLiveTVItemResponse(path: ["LiveTv", "Channels", scope.channelID])
        try Task.checkCancellation()
        guard scope.authorized() else { throw LiveTVGuideProgramWatch.Unavailable.profile }
        guard channel.id == scope.channelID else { throw LiveTVGuideProgramWatch.Unavailable.channel }
        return channel
    }

    @MainActor
    func standaloneGuideFavoriteChannel(in scope: LiveTVStandaloneGuideRecordingScope) async throws -> LiveTVItem {
        let channel = try await standaloneGuideChannel(in: scope)
        guard channel.userData?.isFavorite != nil else { throw LiveTVGuideProgramWatch.Unavailable.channel }
        return channel
    }

    @MainActor
    func setStandaloneGuideChannelFavorite(in scope: LiveTVStandaloneGuideRecordingScope, enabled: Bool) async throws {
        try Task.checkCancellation()
        guard session.kind == .jellyfin, scope.authorized() else { throw LiveTVGuideProgramWatch.Unavailable.profile }
        try await submitExactLiveTVUserData(channelFavoriteRequest(scope.channelID, enabled: enabled))
    }

    func programs(channelID: String) async throws -> [LiveTVProgram] {
        let now = Date.now
        let end = now.addingTimeInterval(24 * 60 * 60)
        let programs: [LiveTVProgram] = try await items("Programs", query: [
            URLQueryItem(name: "ChannelIds", value: channelID),
            URLQueryItem(name: "MinEndDate", value: now.ISO8601Format()),
            URLQueryItem(name: "MaxStartDate", value: end.ISO8601Format()),
            URLQueryItem(name: "Fields", value: "Overview")
        ])
        return programs.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    func playerGuideRequest(channelID: String, at date: Date) throws -> URLRequest {
        guard !channelID.isEmpty else { throw MediaServerError.invalidURL }
        return try server.request(path: ["LiveTv", "Programs"], query: [
            URLQueryItem(name: "ChannelIds", value: channelID),
            URLQueryItem(name: "UserId", value: session.userID),
            URLQueryItem(name: "MinEndDate", value: date.addingTimeInterval(-1800).ISO8601Format()),
            URLQueryItem(name: "MaxStartDate", value: date.addingTimeInterval(10_800).ISO8601Format()),
            URLQueryItem(name: "Fields", value: "Overview"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
        ])
    }

    func playerGuidePrograms(channelID: String, at date: Date) async throws -> [LiveTVProgram] {
        let request = try playerGuideRequest(channelID: channelID, at: date)
        return try await JSONDecoder().decode(Response<LiveTVProgram>.self, from: server.send(request)).items
    }

    func validateGuideRecording(_ program: LiveTVProgram, series: Bool) async throws {
        guard let channelID = program.channelID, !channelID.isEmpty, let start = program.start else {
            throw LiveTVPlaybackRecordingError.airingChanged
        }
        let latest = try await playerGuidePrograms(channelID: channelID, at: start)
        try LiveTVGuideRecording.validate(program, against: latest, at: .now, series: series)
        try Task.checkCancellation()
    }

    private static let guideChannelQueryLimit = 1800

    var supportsGuideCategories: Bool {
        session.kind == .jellyfin || session.kind == .emby
    }

    @MainActor
    func guide(channelIDs: [String], in window: LiveTVGuideWindow, category: LiveTVGuideServerCategory? = nil,
               authorized: () -> Bool = { true }) async throws -> [LiveTVProgram] {
        guard !channelIDs.isEmpty else { return [] }
        let usesEmbyQuery = session.kind == .emby
        let batches = usesEmbyQuery ? try Self.embyGuideBatches(channelIDs) : [channelIDs]
        var programs: [LiveTVProgram] = []
        for batch in batches {
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            let request = try guideRequest(channelIDs: batch, in: window, category: category)
            let response = try await JSONDecoder().decode(Response<LiveTVProgram>.self, from: server.send(request))
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            if usesEmbyQuery {
                let requested = Set(batch)
                programs.append(contentsOf: response.items.filter { requested.contains($0.channelID ?? "") })
            } else {
                programs.append(contentsOf: response.items)
            }
        }
        return programs
    }

    func guideRequest(channelIDs: [String], in window: LiveTVGuideWindow,
                      category: LiveTVGuideServerCategory? = nil) throws -> URLRequest {
        guard category == nil || supportsGuideCategories else { throw MediaServerError.invalidResponse }
        let path = ["LiveTv", "Programs"]
        let channels = channelIDs.joined(separator: ",")
        let minEnd = window.start.ISO8601Format()
        let maxStart = window.end.ISO8601Format()
        if channels.utf8.count > Self.guideChannelQueryLimit {
            guard session.kind != .emby else { throw MediaServerError.invalidResponse }
            var body: [String: Any] = [
                "ChannelIds": channelIDs, "MinEndDate": minEnd, "MaxStartDate": maxStart,
                "EnableImages": false, "EnableUserData": false, "UserId": session.userID,
                "Fields": ["Overview"],
            ]
            if let category {
                body[category.rawValue] = true
                body["EnableTotalRecordCount"] = false
            }
            return try server.request(path: path, method: "POST", body: JSONSerialization.data(withJSONObject: body))
        }

        var query = [
            URLQueryItem(name: "ChannelIds", value: channels),
            URLQueryItem(name: "MinEndDate", value: minEnd),
            URLQueryItem(name: "MaxStartDate", value: maxStart),
            URLQueryItem(name: "EnableImages", value: "false"),
            URLQueryItem(name: "EnableUserData", value: "false"),
            URLQueryItem(name: "Fields", value: "Overview"),
            URLQueryItem(name: "UserId", value: session.userID)
        ]
        if let category {
            query.append(URLQueryItem(name: category.rawValue, value: "true"))
            query.append(URLQueryItem(name: "EnableTotalRecordCount", value: "false"))
        }
        return try server.request(path: path, query: query)
    }

    private static func embyGuideBatches(_ channelIDs: [String]) throws -> [[String]] {
        var batches: [[String]] = []
        var batch: [String] = []
        var byteCount = 0
        for channelID in channelIDs {
            let bytes = channelID.utf8.count
            guard bytes > 0, bytes <= guideChannelQueryLimit else { throw MediaServerError.invalidResponse }
            if !batch.isEmpty, byteCount + 1 + bytes > guideChannelQueryLimit {
                batches.append(batch)
                batch = []
                byteCount = 0
            }
            byteCount += batch.isEmpty ? bytes : 1 + bytes
            batch.append(channelID)
        }
        if !batch.isEmpty { batches.append(batch) }
        return batches
    }

    func recordings(in shelf: LiveTVRecordingShelf = .all) async throws -> [LiveTVItem] {
        var query: [URLQueryItem] = []
        if let limit = shelf.limit {
            query = [
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: "Overview"),
                URLQueryItem(name: "EnableImages", value: "true"),
            ]
        }
        if let filter = shelf.categoryQueryParameter {
            query.append(URLQueryItem(name: filter, value: "true"))
        }
        let received: [LiveTVItem] = try await items("Recordings", query: query)
        let page = received.prefix(shelf.limit ?? received.count)
        var seen = Set<String>()
        return page.filter { !$0.id.isEmpty && seen.insert($0.id.lowercased()).inserted }
    }

    func recordedItem(id: String) async throws -> LiveTVRecordingDetails {
        let recording: LiveTVRecordingDetails = try await exactLiveTVItemResponse(path: ["LiveTv", "Recordings", id])
        guard recording.item.id.caseInsensitiveCompare(id) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
        return recording
    }

    #if os(iOS) || os(tvOS)
    @MainActor
    func completedRecordingSeries(recordingID: String, seriesID: String, isCurrent: () -> Bool) async throws -> MediaItem {
        try Task.checkCancellation()
        guard session.kind == .jellyfin, isCurrent() else { throw CancellationError() }
        let recording = try await recordedItem(id: recordingID)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard recording.completedSeriesID?.caseInsensitiveCompare(seriesID) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
        let series: MediaItem = try await exactLiveTVItemResponse(path: ["Items", seriesID])
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard series.type == "Series", series.id.caseInsensitiveCompare(seriesID) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
        return series
    }
    #endif

    func activeRecordingPlayback(for recording: LiveTVRecordingDetails) async throws -> JellyfinActiveRecording? {
        guard session.kind == .jellyfin, recording.status == "InProgress" else { return nil }
        guard let timerID = JellyfinActiveRecording.activeTimerID(in: recording) else {
            throw MediaServerError.invalidResponse
        }
        let timer: LiveTVRecordingTimer = try await exactLiveTVItemResponse(path: ["LiveTv", "Timers", timerID])
        guard let active = JellyfinActiveRecording(recording: recording, timer: timer, session: session) else {
            throw MediaServerError.invalidResponse
        }
        return active
    }

    private func exactLiveTVItemResponse<Value: Decodable>(path: [String]) async throws -> Value {
        var request = try server.request(path: path, query: [URLQueryItem(name: "UserId", value: session.userID)])
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else {
            throw MediaServerError.invalidURL
        }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                  limit: 2 * 1024 * 1024, oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            bytes.task.cancel()
        }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    func updateRecordingFavorite(id: String, enabled: Bool, isCurrent: () -> Bool) async throws -> LiveTVRecordingDetails {
        try await updateRecordingUserData(id: id, enabled: enabled, isCurrent: isCurrent,
                                          value: { $0.item.userData?.isFavorite },
                                          endpoint: { .favorite($0, enabled: enabled) })
    }

    func updateRecordingPlayed(id: String, enabled: Bool, isCurrent: () -> Bool) async throws -> LiveTVRecordingDetails {
        guard session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        return try await updateRecordingUserData(id: id, enabled: enabled, isCurrent: isCurrent,
                                                 value: { $0.completedWatched },
                                                 endpoint: { .played($0, enabled: enabled) })
    }

    private func updateRecordingUserData(id: String, enabled: Bool, isCurrent: () -> Bool,
                                         value: (LiveTVRecordingDetails) -> Bool?,
                                         endpoint: (String) -> MediaServer.Endpoint) async throws -> LiveTVRecordingDetails {
        guard session.kind == .jellyfin || session.kind == .emby else { throw MediaServerError.invalidURL }
        let recording = try await recordedItem(id: id)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard let original = value(recording) else { throw MediaServerError.invalidResponse }
        if original == enabled { return recording }

        try await submitExactLiveTVUserData(server.request(for: endpoint(recording.item.id)))
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }

        let updated = try await recordedItem(id: id)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard value(updated) == enabled else { throw MediaServerError.invalidResponse }
        return updated
    }

    private func submitExactLiveTVUserData(_ request: URLRequest) async throws {
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else {
            throw MediaServerError.invalidURL
        }
        var request = request
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        bytes.task.cancel()
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
    }

    func seriesTimers() async throws -> [LiveTVItem] {
        try await items("SeriesTimers")
    }

    func recordingAiring(channelID: String) async throws -> LiveTVRecordingAiring? {
        let now = Date.now
        let programs: [LiveTVProgram] = try await items("Programs", query: [
            URLQueryItem(name: "ChannelIds", value: channelID),
            URLQueryItem(name: "MinEndDate", value: now.ISO8601Format()),
            URLQueryItem(name: "MaxStartDate", value: now.addingTimeInterval(60).ISO8601Format()),
            URLQueryItem(name: "Fields", value: "Overview")
        ])
        guard programs.contains(where: { $0.isAiring(at: .now) }) else { return nil }
        let timers = try await recordingTimers()
        return LiveTVRecordingAiring.current(channelID: channelID, programs: programs, timers: timers, at: .now)
    }

    func validateRecording(_ action: LiveTVRecordingAction, airing: LiveTVRecordingAiring) async throws {
        let latest = try await recordingAiring(channelID: airing.channelID)
        try airing.validate(action, against: latest)
        try Task.checkCancellation()
    }

    func record(_ programID: String, seriesEpisodes: SeriesRecordingEpisodes? = nil,
                beforeMutation: (() async throws -> Void)? = nil) async throws {
        let request = try server.request(path: ["LiveTv", "Timers", "Defaults"], query: [
            URLQueryItem(name: "ProgramId", value: programID)
        ])
        let defaults: [String: Any]
        do {
            let data = try await server.send(request)
            defaults = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch {
            try Task.checkCancellation()
            defaults = [:]
        }
        let create = try recordingRequest(programID: programID, defaults: defaults, seriesEpisodes: seriesEpisodes)
        try await beforeMutation?()
        try Task.checkCancellation()
        _ = try await server.send(create)
    }

    func recordingRequest(programID: String, defaults: [String: Any], seriesEpisodes: SeriesRecordingEpisodes?) throws -> URLRequest {
        var values = defaults
        values["ProgramId"] = programID
        _ = seriesEpisodes?.apply(to: &values)
        let data = try JSONSerialization.data(withJSONObject: values)
        return try server.request(path: ["LiveTv", seriesEpisodes == nil ? "Timers" : "SeriesTimers"], method: "POST", body: data)
    }

    @MainActor
    func cancelFutureGuideRecording(_ target: LiveTVGuideFutureCancellation, scope: LiveTVGuideProgramWatch) async throws {
        guard target.channelID == scope.channelID else { throw LiveTVGuideFutureCancellation.Failure.changed }
        _ = try await scope.confirmedChannel(in: channels)
        try scope.requireAuthorization()
        let programs = try await playerGuidePrograms(channelID: target.channelID, at: target.start)
        try scope.requireAuthorization()
        let timers = try await recordingTimers()
        try scope.requireAuthorization()
        try target.validate(programs: programs, timers: timers, now: .now)
        try await cancel(target.timerID, series: false)
        try scope.requireAuthorization()
        let remaining = try await recordingTimers()
        try scope.requireAuthorization()
        try target.confirmCancellation(in: remaining)
    }

    private func recordingTimers() async throws -> [LiveTVRecordingTimer] {
        try await items("Timers")
    }

    func cancel(_ timerID: String, series: Bool) async throws {
        _ = try await server.send(cancellationRequest(timerID, series: series))
    }

    func cancellationRequest(_ timerID: String, series: Bool) throws -> URLRequest {
        try server.request(path: ["LiveTv", series ? "SeriesTimers" : "Timers", timerID], method: "DELETE")
    }

    private func items<T: Decodable>(_ list: String, query: [URLQueryItem] = []) async throws -> [T] {
        let request = try server.request(path: ["LiveTv", list], query: query + [
            URLQueryItem(name: "UserId", value: session.userID)
        ])
        return try await JSONDecoder().decode(Response<T>.self, from: server.send(request)).items
    }
}

enum LiveTVDestination: String, CaseIterable, Identifiable {
    case guide, recordings, schedule, series

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .guide: LocalizedStringResource("Program Guide")
        case .recordings: LocalizedStringResource("Recordings")
        case .schedule: LocalizedStringResource("Scheduled Recordings")
        case .series: LocalizedStringResource("Series Recordings")
        }
    }

    var icon: String {
        switch self {
        case .guide: "rectangle.split.3x3"
        case .recordings: "record.circle"
        case .schedule: "calendar"
        case .series: "calendar.badge.clock"
        }
    }
}

struct LiveTVDestinationView: View {
    let destination: LiveTVDestination
    let client: LiveTVClient
    var authorizesFilteredChannelWatch: (() -> Bool)? = nil
    let play: (_ item: LiveTVItem, _ isLive: Bool, _ resumeTicks: Int64) -> Void
    @State private var confirmedSeriesEdit: UUID?

    private var seriesEditAuthority: (() -> Bool)? {
        #if os(iOS)
        let idiom = UIDevice.current.userInterfaceIdiom
        if client.session.kind == .jellyfin, idiom == .phone || idiom == .pad {
            return authorizesFilteredChannelWatch
        }
        #endif
        return nil
    }

    var body: some View {
        let playRecording = { (item: LiveTVItem, resumeTicks: Int64) in play(item, false, resumeTicks) }
        switch destination {
        case .guide:
            LiveTVGuideView(client: client, authorizesFilteredChannelWatch: authorizesFilteredChannelWatch,
                            playRecording: playRecording) {
                play($0, true, 0)
            }
        case .recordings:
            LiveTVSavedRecordingsView(client: client, play: playRecording)
        case .schedule:
            LiveTVScheduleView(client: client)
        case .series:
            LiveTVList(title: "Series Recordings", empty: "No Series Recordings", load: client.seriesTimers,
                       reloadID: confirmedSeriesEdit) {
                if confirmedSeriesEdit != nil {
                    Label(LiveTVSeriesRecordingView.confirmedSaveMessage, systemImage: "checkmark.circle")
                }
            } row: { timer in
                SeriesRecordingTimerRow(client: client, timer: timer, authorizesSeriesEdit: seriesEditAuthority) {
                    confirmedSeriesEdit = UUID()
                }
            }
        }
    }
}

struct LiveTVView: View {
    let session: ServerSession
    var authorizesFilteredChannelWatch: (() -> Bool)? = nil
    let play: (_ item: LiveTVItem, _ isLive: Bool, _ resumeTicks: Int64) -> Void
    private var client: LiveTVClient { LiveTVClient(session: session) }

    var body: some View {
        LiveTVList(title: "Live TV", empty: "No Channels", load: client.channels) {
            Section("Guide") {
                link(.guide)
            }
            Section("DVR") {
                link(.recordings)
                link(.schedule)
                link(.series)
            }
        } row: { channel in
            NavigationLink {
                LiveTVList(title: channel.name, empty: "No Upcoming Programs", load: {
                    try await client.programs(channelID: channel.id)
                }) {
                    Button("Watch Live", systemImage: "play.fill") { tune(channel) }
                } row: { program in
                    NavigationLink {
                        LiveTVProgramView(client: client, program: program) { tune(channel) }
                    } label: {
                        ProgramLabel(program: program)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.label).font(.headline)
                    if let program = channel.currentProgram {
                        Text(program.title).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func link(_ destination: LiveTVDestination) -> some View {
        NavigationLink {
            LiveTVDestinationView(destination: destination, client: client,
                                  authorizesFilteredChannelWatch: authorizesFilteredChannelWatch) { item, isLive, resumeTicks in
                if isLive { tune(item) }
                else { play(item, false, resumeTicks) }
            }
        } label: {
            Label { Text(destination.title) } icon: { Image(systemName: destination.icon) }
        }
    }

    private func tune(_ channel: LiveTVItem) {
        play(channel, true, 0)
    }
}

struct LiveTVList<Item: Identifiable, Header: View, Row: View>: View {
    let title: String
    let empty: String
    let load: () async throws -> [Item]
    var reloadID: UUID? = nil
    @ViewBuilder let header: () -> Header
    @ViewBuilder let row: (Item) -> Row
    @State private var loaded: [Item]?
    @State private var error: String?

    var body: some View {
        List {
            header()
            if let error {
                VStack(alignment: .leading, spacing: 12) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await reload() } }
                }
            } else if let loaded {
                if loaded.isEmpty {
                    ContentUnavailableView(empty, systemImage: "tv")
                }
                ForEach(loaded, content: row)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .task(id: reloadID) {
            if loaded == nil || reloadID != nil { await reload() }
        }
        #if os(iOS)
        .refreshable { await reload() }
        #endif
    }

    private func reload() async {
        error = nil
        do {
            loaded = try await load()
        } catch where Task.isCancelled {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ProgramLabel: View {
    let program: LiveTVProgram

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(program.title).font(.headline)
            if let start = program.start, let end = program.end, start < end {
                Text(start..<end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct LiveTVScheduledProgramDetail: View {
    let program: LiveTVProgram
    let channel: LiveTVItem

    var body: some View {
        List {
            ProgramLabel(program: program)
            Text(channel.label)
            if let overview = program.overview, !overview.isEmpty { Text(overview) }
        }
        .navigationTitle(program.name)
    }
}

struct LiveTVProgramView: View {
    let client: LiveTVClient
    let program: LiveTVProgram
    let tune: () -> Void
    var requiresFreshSchedule = false
    var guideWatch: LiveTVGuideProgramWatch? = nil
    var standaloneRecordingScope: LiveTVStandaloneGuideRecordingScope? = nil
    var tuneStandaloneGuideChannel: ((LiveTVItem) -> Void)? = nil
    var closeStandaloneGuide: (() -> Void)? = nil
    var onGuideRecordingChanged: (() -> Void)? = nil
    var onGuideFavoriteChanged: (() -> Void)? = nil
    var onStandaloneGuideFavoriteChanged: ((LiveTVItem) -> Void)? = nil
    var allowsRecording = true
    var watchInProgress = false
    var watchAccessibilityIdentifier = ""
    #if os(tvOS)
    @FocusState private var standaloneProgramFocused: Bool
    @State private var recordedStandaloneGuideAiring = false
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @Environment(\.resetFocus) private var resetStandaloneWatchFocus
    @Namespace private var standaloneWatchFocusScope
    @FocusState private var standaloneWatchFocused: Bool
    @State private var restoresStandaloneWatchFocus = false
    #endif
    @State private var scheduled = false
    @State private var scheduledSeries = false
    @State private var chooseSeries = false
    #if os(iOS) || os(tvOS)
    private enum GuideSeriesTarget: Hashable {
        case future(ScheduledLiveTVRecording.Airing)
        case current(LiveTVStandaloneGuideCurrentSeries)
    }

    private struct GuideSeriesCreation: Hashable {
        let target: GuideSeriesTarget
        let episodes: SeriesRecordingEpisodes
    }

    @State private var guideSeriesChoice: GuideSeriesTarget?
    @State private var guideSeriesCreation: GuideSeriesCreation?
    #endif
    @State private var saving = false
    @State private var message: String?
    @State private var watchingGuideChannel = false
    @State private var guideWatchError: String?
    @State private var pendingGuideCancellation: GuideCancellation?
    @State private var confirmedGuideCancellation: GuideCancellation?
    @State private var cancelledGuideTimerID: String?
    @State private var updatedGuideProgram: LiveTVProgram?
    #if os(iOS) || os(tvOS)
    @State private var requestedFutureGuideRecording: LiveTVStandaloneGuideFutureRecording?
    #endif
    #if os(iOS) || os(tvOS)
    @State private var confirmedSkippedSeries: LiveTVStandaloneGuideSeries?
    #endif

    private enum GuideCancellation: Hashable {
        case player(LiveTVGuideFutureCancellation)
        case standalone(LiveTVStandaloneGuideTimer)
        case standaloneSeries(LiveTVStandaloneGuideSeries)

        var singleTimerID: String? {
            switch self {
            case .player(let target): target.timerID
            case .standalone(let target): target.id
            case .standaloneSeries: nil
            }
        }

        var identifierPrefix: String {
            switch self {
            case .player: "playback.guide."
            case .standalone, .standaloneSeries: "liveGuide.standalone."
            }
        }

        var isSeries: Bool {
            if case .standaloneSeries = self { return true }
            return false
        }
    }

    private var airingChannelWatch: LiveTVGuideProgramWatch? {
        if let guideWatch { return guideWatch }
        #if os(iOS) || os(tvOS)
        if let scope = standaloneRecordingScope, let tuneStandaloneGuideChannel {
            return LiveTVGuideProgramWatch(channelID: scope.channelID, authorized: scope.authorized) { channel in
                #if os(tvOS)
                restoresStandaloneWatchFocus = closeStandaloneGuide != nil
                #endif
                tuneStandaloneGuideChannel(channel)
            }
        }
        #endif
        return nil
    }

    private var currentPlayerSeriesScope: LiveTVGuideProgramWatch? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, client.session.kind == .jellyfin,
              standaloneRecordingScope == nil, program.isAiring(at: .now) else { return nil }
        return guideWatch
        #else
        return nil
        #endif
    }

    var body: some View {
        List {
            ProgramLabel(program: program)
                #if os(tvOS)
                .focusable(closeStandaloneGuide != nil && (recordedStandaloneGuideAiring || cancelledGuideTimerID != nil ||
                    updatedGuideProgram.map { $0.seriesTimerID != program.seriesTimerID } == true))
                .focused($standaloneProgramFocused)
                .accessibilityIdentifier("liveGuide.standalone.programHeading")
                #endif
            if let overview = program.overview, !overview.isEmpty {
                Text(overview)
            }
            if let airingChannelWatch {
                let now = Date.now
                let boundaries = [program.start, program.end].compactMap { $0 }.filter { $0 > now }.sorted()
                TimelineView(.explicit([now] + boundaries)) { _ in
                    if let action = airingChannelWatch.action(for: program, at: .now) {
                        Button { watchingGuideChannel = true } label: {
                            Label { Text(action.title) } icon: { Image(systemName: "play.fill") }
                        }
                        .disabled(watchingGuideChannel || confirmedGuideCancellation != nil)
                        .accessibilityIdentifier(guideWatch == nil ? "liveGuide.standalone.watchChannel" : "playback.guide.watchChannel")
                        #if os(tvOS)
                        .focused($standaloneWatchFocused)
                        #endif
                    }
                }
            } else if program.isAiring(at: .now) {
                Button("Watch Live", systemImage: "play.fill", action: tune)
                    .disabled(watchInProgress)
                    .accessibilityIdentifier(watchAccessibilityIdentifier)
            }
            if let guideWatch, program.channelID == guideWatch.channelID {
                LiveTVGuideFavoriteRow(client: client, source: .player(guideWatch, onGuideFavoriteChanged))
            }
            #if os(iOS) || os(tvOS)
            if let scope = standaloneRecordingScope, scope.authorized(), program.channelID == scope.channelID {
                LiveTVGuideFavoriteRow(client: client, source: .standalone(scope, onStandaloneGuideFavoriteChanged))
            }
            #endif
            if allowsRecording { recordingRows }
        }
        .navigationTitle(program.name)
        #if os(tvOS)
        .defaultFocus($standaloneWatchFocused, restoresStandaloneWatchFocus && !tvPlaybackIsPresented, priority: .userInitiated)
        .focusScope(standaloneWatchFocusScope)
        .onChange(of: tvPlaybackIsPresented) { wasPresented, isPresented in
            guard wasPresented, !isPresented, restoresStandaloneWatchFocus else { return }
            Task { @MainActor in
                await Task.yield()
                guard !tvPlaybackIsPresented, restoresStandaloneWatchFocus, standaloneRecordingScope?.authorized() == true else {
                    restoresStandaloneWatchFocus = false
                    return
                }
                if !standaloneWatchFocused {
                    standaloneWatchFocused = true
                    resetStandaloneWatchFocus(in: standaloneWatchFocusScope)
                }
            }
        }
        .onChange(of: standaloneWatchFocused) { wasFocused, isFocused in
            if wasFocused, !isFocused, !tvPlaybackIsPresented { restoresStandaloneWatchFocus = false }
        }
        .onExitCommand(perform: closeStandaloneGuide == nil ? nil : closeStandaloneProgram)
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: skippedSeriesCandidate) { [candidate = skippedSeriesCandidate] in
            await checkSkippedSeriesAiring(candidate)
        }
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: requestedFutureGuideRecording) { [target = requestedFutureGuideRecording] in
            if let target { await recordStandaloneGuideAiring(target) }
        }
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: guideSeriesCreation) { [creation = guideSeriesCreation] in
            if let creation { await createGuideSeries(creation) }
        }
        #endif
        .confirmationDialog("Record Series", isPresented: $chooseSeries, titleVisibility: .visible) {
            ForEach(SeriesRecordingEpisodes.allCases) { mode in
                Button(mode.title) { recordChosenSeries(mode) }
            }
        } message: {
            Text("Which episodes should be recorded?")
        }
        .alert("Recording", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .alert("Live TV Channel", isPresented: Binding(
            get: { guideWatchError != nil }, set: { if !$0 { guideWatchError = nil } }
        )) {
            Button("OK", role: .cancel) { guideWatchError = nil }
        } message: { Text(guideWatchError ?? "") }
        .task(id: watchingGuideChannel) {
            guard watchingGuideChannel, let airingChannelWatch else { return }
            defer { watchingGuideChannel = false }
            do {
                if guideWatch != nil {
                    try await airingChannelWatch.watch(program, channels: client.channels)
                } else if let scope = standaloneRecordingScope {
                    try await airingChannelWatch.watch(program, channel: {
                        try await client.standaloneGuideChannel(in: scope)
                    })
                }
            } catch where Task.isCancelled {
                return
            } catch {
                guideWatchError = error.localizedDescription
            }
        }
        .task(id: confirmedGuideCancellation) {
            guard let cancellation = confirmedGuideCancellation else { return }
            saving = true
            defer {
                saving = false
                confirmedGuideCancellation = nil
            }
            do {
                switch cancellation {
                case .player(let target):
                    guard let guideWatch else { return }
                    try await client.cancelFutureGuideRecording(target, scope: guideWatch)
                    try guideWatch.requireAuthorization()
                case .standalone(let target):
                    guard let standaloneRecordingScope else { return }
                    try await client.cancelStandaloneGuideRecording(target) {
                        confirmedGuideCancellation == cancellation && standaloneRecordingScope.authorized()
                    }
                case .standaloneSeries(let target):
                    guard let standaloneRecordingScope else { return }
                    updatedGuideProgram = try await client.cancelStandaloneGuideSeriesRecording(target) {
                        confirmedGuideCancellation == cancellation && standaloneRecordingScope.authorized()
                    }
                    scheduledSeries = false
                }
                cancelledGuideTimerID = cancellation.singleTimerID
                onGuideRecordingChanged?()
                #if os(tvOS)
                if closeStandaloneGuide != nil {
                    await Task.yield()
                    if !Task.isCancelled { standaloneProgramFocused = true }
                }
                #endif
            } catch where Task.isCancelled {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    #if os(tvOS)
    private func closeStandaloneProgram() {
        if pendingGuideCancellation != nil {
            pendingGuideCancellation = nil
        } else if chooseSeries {
            chooseSeries = false
        } else if message != nil {
            message = nil
        } else {
            closeStandaloneGuide?()
        }
    }
    #endif

    #if os(iOS) || os(tvOS)
    private var skippedSeriesCandidate: LiveTVStandaloneGuideSeries? {
        let airing = updatedGuideProgram ?? program
        guard allowsRecording, !scheduled, airing.timerID == nil, airing.end.map({ $0 > .now }) == true,
              let scope = standaloneRecordingScope, scope.authorized() else { return nil }
        return LiveTVStandaloneGuideSeries(program: airing, channelID: scope.channelID)
    }

    private func checkSkippedSeriesAiring(_ candidate: LiveTVStandaloneGuideSeries?) async {
        confirmedSkippedSeries = nil
        guard let candidate, let scope = standaloneRecordingScope else { return }
        func isCurrent() -> Bool { scope.authorized() && skippedSeriesCandidate == candidate }
        guard let fresh = try? await client.standaloneGuideSeriesAiring(candidate, isCurrent: isCurrent),
              !Task.isCancelled, isCurrent() else { return }
        updatedGuideProgram = fresh
        if fresh.timerID == nil { confirmedSkippedSeries = candidate }
    }
    #endif

    @ViewBuilder
    private var recordingRows: some View {
        let program = updatedGuideProgram ?? self.program
        if scheduled || program.timerID.map({ !$0.isEmpty && $0 != cancelledGuideTimerID }) == true {
            #if os(iOS) || os(tvOS)
            if (standaloneRecordingScope != nil || currentPlayerSeriesScope != nil),
               program.recordingStatus == "InProgress", program.isAiring(at: .now) {
                Label("Recording in Progress", systemImage: "record.circle")
            } else {
                Label("Recording Scheduled", systemImage: "checkmark.circle")
            }
            #else
            Label("Recording Scheduled", systemImage: "checkmark.circle")
            #endif
            if let target = guideCancellation(for: program), target.singleTimerID != cancelledGuideTimerID {
                guideCancellationButton(target)
            }
        } else if program.isAiring(at: .now), let channelID = program.channelID, !channelID.isEmpty {
            currentAiringRecordingButton(program, channelID: channelID)
        } else if let end = program.end, end > .now {
            Button("Record", systemImage: "record.circle") { recordFutureAiring(program) }
                .disabled(saving)
        }
        if scheduledSeries || program.seriesTimerID?.isEmpty == false {
            seriesRecordingStatus
            if let timerID = program.seriesTimerID, !timerID.isEmpty {
                NavigationLink {
                    seriesSettings(for: program, timerID: timerID)
                } label: {
                    Label("Series Settings", systemImage: "calendar.badge.clock")
                }
            }
            #if os(iOS) || os(tvOS)
            if let standaloneRecordingScope, standaloneRecordingScope.authorized(),
               let target = LiveTVStandaloneGuideSeries(program: program, channelID: standaloneRecordingScope.channelID) {
                guideCancellationButton(.standaloneSeries(target))
            }
            #endif
        } else if program.isSeries == true, let end = program.end, end > .now {
            Button("Record Series", systemImage: "calendar.badge.plus") { chooseSeriesForAiring(program) }
                .disabled(saving)
        }
    }

    @ViewBuilder
    private func currentAiringRecordingButton(_ airing: LiveTVProgram, channelID: String) -> some View {
        #if os(iOS) || os(tvOS)
        if let scope = standaloneRecordingScope {
            LiveTVCurrentAiringRecordingButton(client: client, program: airing, channelID: channelID,
                                              title: "Record", busy: $saving, authorize: {
                guard canRecordCurrentGuideAiring(airing, in: scope) else {
                    throw LiveTVPlaybackRecordingError.airingChanged
                }
            }, recordInScope: { captured in
                guard captured.program.id == airing.id, captured.channelID == channelID,
                      captured.program.start == airing.start, captured.program.end == airing.end else {
                    throw LiveTVPlaybackRecordingError.airingChanged
                }
                return try await client.recordStandaloneCurrentAiring(captured) {
                    canRecordCurrentGuideAiring(airing, in: scope)
                }
            }, onConfirmedProgram: { fresh in
                guard canRecordCurrentGuideAiring(airing, in: scope) else { return }
                updatedGuideProgram = fresh
                cancelledGuideTimerID = nil
                confirmedSkippedSeries = nil
                onGuideRecordingChanged?()
                #if os(tvOS)
                Task { await focusAfterStandaloneRecording() }
                #endif
            }) { outcome in
                #if os(tvOS)
                // The confirmed badge and heading provide the current-airing feedback.
                if outcome == .currentScheduled { return }
                #endif
                message = outcome.message
            }
        } else {
            genericCurrentAiringRecordingButton(airing, channelID: channelID)
        }
        #else
        genericCurrentAiringRecordingButton(airing, channelID: channelID)
        #endif
    }

    #if os(iOS) || os(tvOS)
    private func canRecordCurrentGuideAiring(_ airing: LiveTVProgram, in scope: LiveTVStandaloneGuideRecordingScope) -> Bool {
        let current = updatedGuideProgram ?? program
        return scope.authorized() && current.id == airing.id && current.channelID == scope.channelID
            && current.start == airing.start && current.end == airing.end && current.isAiring(at: .now)
            && (current.timerID == nil || current.timerID == cancelledGuideTimerID)
    }
    #endif

    private func genericCurrentAiringRecordingButton(_ airing: LiveTVProgram, channelID: String) -> some View {
        LiveTVCurrentAiringRecordingButton(client: client, program: airing, channelID: channelID,
                                          title: "Record", busy: $saving) { outcome in
            if outcome.recordedCurrentAiring { scheduled = true }
            message = outcome.message
        }
    }

    private func seriesSettings(for airing: LiveTVProgram, timerID: String) -> LiveTVSeriesRecordingView {
        let editor = LiveTVSeriesRecordingView(client: client, timerID: timerID, name: airing.name)
        #if os(iOS) || os(tvOS)
        let playerScope = currentPlayerSeriesScope
        guard let channel = standaloneRecordingScope?.channelID ?? playerScope?.channelID else { return editor }
        var scopedEditor = editor
        guard let target = LiveTVStandaloneGuideSeries(program: airing, channelID: channel) else {
            scopedEditor.beforeSaving = { throw LiveTVStandaloneGuideSeries.Failure.changed }
            return scopedEditor
        }

        func isCurrent() -> Bool {
            let authorized = standaloneRecordingScope?.authorized() ?? playerScope?.authorized() ?? false
            return authorized && LiveTVStandaloneGuideSeries(program: updatedGuideProgram ?? program, channelID: channel) == target
        }

        func resolveAiring(savedEdit: (original: SeriesRecordingSettings, draft: SeriesRecordingSettings)? = nil) async throws
            -> LiveTVProgram {
            #if os(iOS)
            if playerScope != nil {
                return try await client.currentPlayerSeriesAiring(airing, target: target, savedEdit: savedEdit, isCurrent: isCurrent)
            }
            #endif
            return try await client.standaloneGuideSeriesAiring(target, savedEdit: savedEdit, isCurrent: isCurrent)
        }

        scopedEditor.requiresExactResponses = playerScope != nil
        scopedEditor.beforeSaving = {
            _ = try await resolveAiring()
        }
        scopedEditor.onSaved = { original, draft in
            let fresh = try await resolveAiring(savedEdit: (original, draft))
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            updatedGuideProgram = fresh
            scheduled = false
            scheduledSeries = false
            cancelledGuideTimerID = nil
            confirmedSkippedSeries = fresh.timerID == nil ? target : nil
            if playerScope != nil { message = LiveTVSeriesRecordingView.confirmedSaveMessage }
            onGuideRecordingChanged?()
        }
        return scopedEditor
        #else
        return editor
        #endif
    }

    @ViewBuilder
    private var seriesRecordingStatus: some View {
        #if os(iOS) || os(tvOS)
        if let confirmedSkippedSeries, skippedSeriesCandidate == confirmedSkippedSeries {
            Label("The series recording will skip this airing", systemImage: "calendar.badge.exclamationmark")
                .accessibilityIdentifier("liveGuide.standalone.seriesSkippedAiring")
        } else {
            Label("Series Recording Scheduled", systemImage: "calendar.badge.checkmark")
        }
        #else
        Label("Series Recording Scheduled", systemImage: "calendar.badge.checkmark")
        #endif
    }

    private func guideCancellationButton(_ target: GuideCancellation) -> some View {
        let name: LocalizedStringKey = target.isSeries ? "Cancel Series Recording" : "Cancel Recording"
        let prompt: LocalizedStringKey = target.isSeries ? "Cancel Series Recording?" : "Cancel Recording?"
        let suffix = target.isSeries ? "SeriesRecording" : "Recording"

        return Button(name, systemImage: "minus.circle", role: .destructive) {
            pendingGuideCancellation = target
        }
        .disabled(watchingGuideChannel || saving || confirmedGuideCancellation != nil)
        .accessibilityIdentifier(target.identifierPrefix + "cancel" + suffix)
        .confirmationDialog(prompt, isPresented: Binding(
            get: { pendingGuideCancellation == target },
            set: { if !$0, pendingGuideCancellation == target { pendingGuideCancellation = nil } }
        ), titleVisibility: .visible, presenting: target) { selection in
            Button(name, role: .destructive) { confirmedGuideCancellation = selection }
                .accessibilityIdentifier(selection.identifierPrefix + "confirmCancel" + suffix)
            switch selection {
            case .player: EmptyView()
            case .standalone: Button("Keep Recording", role: .cancel) {}
            case .standaloneSeries: Button("Keep Series Recording", role: .cancel) {}
            }
        }
    }

    private func guideCancellation(for program: LiveTVProgram) -> GuideCancellation? {
        if let guideWatch, let target = LiveTVGuideFutureCancellation(program: program, channelID: guideWatch.channelID, now: .now) {
            return .player(target)
        }
        if let standaloneRecordingScope, standaloneRecordingScope.authorized(),
           let target = LiveTVStandaloneGuideTimer(program: program, channelID: standaloneRecordingScope.channelID, at: .now) {
            return .standalone(target)
        }
        return nil
    }

    private func chooseSeriesForAiring(_ airing: LiveTVProgram) {
        #if os(iOS) || os(tvOS)
        guideSeriesChoice = nil
        if let scope = standaloneRecordingScope {
            let now = Date.now
            if airing.isAiring(at: now) {
                guard scope.authorized(),
                      let target = LiveTVStandaloneGuideCurrentSeries(program: airing, channelID: scope.channelID, at: now) else {
                    message = LiveTVStandaloneGuideSeries.Failure.changed.localizedDescription
                    return
                }
                guideSeriesChoice = .current(target)
            } else {
                guard scope.authorized(), let start = airing.start, start > now,
                      let target = LiveTVStandaloneGuideFutureRecording(program: airing, channelID: scope.channelID),
                      case .ordinary(let selected) = target else {
                    message = LiveTVStandaloneGuideSeries.Failure.changed.localizedDescription
                    return
                }
                guideSeriesChoice = .future(selected)
            }
        }
        #endif
        chooseSeries = true
    }

    private func recordChosenSeries(_ episodes: SeriesRecordingEpisodes) {
        #if os(iOS) || os(tvOS)
        if let target = guideSeriesChoice {
            guard !saving, guideSeriesCreation == nil else { return }
            guideSeriesChoice = nil
            guideSeriesCreation = .init(target: target, episodes: episodes)
            return
        }
        #endif
        record(seriesEpisodes: episodes)
    }

    #if os(iOS) || os(tvOS)
    private func createGuideSeries(_ creation: GuideSeriesCreation) async {
        saving = true
        defer {
            saving = false
            guideSeriesCreation = nil
        }
        guard let scope = standaloneRecordingScope else { return }
        func isCurrent() -> Bool {
            guard guideSeriesCreation == creation, scope.authorized() else { return false }
            let current = updatedGuideProgram ?? program
            switch creation.target {
            case .future(let airing):
                return current.isSeries == true && current.seriesTimerID == nil && airing.matches(current)
            case .current(let target):
                return LiveTVStandaloneGuideCurrentSeries(program: current, channelID: scope.channelID, at: .now) == target
            }
        }

        do {
            let fresh: LiveTVProgram
            switch creation.target {
            case .future(let airing):
                fresh = try await client.createStandaloneFutureSeries(airing, episodes: creation.episodes, isCurrent: isCurrent)
            case .current(let target):
                fresh = try await client.createStandaloneCurrentSeries(target, episodes: creation.episodes, isCurrent: isCurrent)
            }
            try Task.checkCancellation()
            guard isCurrent() else { return }
            updatedGuideProgram = fresh
            cancelledGuideTimerID = nil
            confirmedSkippedSeries = fresh.timerID == nil ? LiveTVStandaloneGuideSeries(program: fresh, channelID: scope.channelID) : nil
            onGuideRecordingChanged?()
            #if os(tvOS)
            await focusAfterStandaloneRecording()
            #endif
        } catch where Task.isCancelled {
            return
        } catch {
            message = error.localizedDescription
        }
    }
    #endif

    private func recordFutureAiring(_ airing: LiveTVProgram) {
        #if os(iOS) || os(tvOS)
        if let scope = standaloneRecordingScope {
            guard !saving, requestedFutureGuideRecording == nil else { return }
            guard scope.authorized(), let target = LiveTVStandaloneGuideFutureRecording(program: airing, channelID: scope.channelID)
            else {
                message = LiveTVStandaloneGuideFutureRecording.Failure.changed.localizedDescription
                return
            }
            requestedFutureGuideRecording = target
            return
        }
        #endif
        record()
    }

    #if os(iOS) || os(tvOS)
    private func recordStandaloneGuideAiring(_ target: LiveTVStandaloneGuideFutureRecording) async {
        saving = true
        defer {
            saving = false
            requestedFutureGuideRecording = nil
        }
        guard let scope = standaloneRecordingScope else { return }
        func isCurrent() -> Bool {
            requestedFutureGuideRecording == target && scope.authorized()
                && LiveTVStandaloneGuideFutureRecording(program: updatedGuideProgram ?? program, channelID: scope.channelID) == target
        }

        do {
            let fresh = try await client.recordStandaloneFutureAiring(target, isCurrent: isCurrent)
            try Task.checkCancellation()
            guard isCurrent() else { return }
            updatedGuideProgram = fresh
            cancelledGuideTimerID = nil
            confirmedSkippedSeries = nil
            onGuideRecordingChanged?()
            #if os(tvOS)
            await focusAfterStandaloneRecording()
            #endif
        } catch where Task.isCancelled {
            return
        } catch {
            message = error.localizedDescription
        }
    }
    #endif

    #if os(tvOS)
    private func focusAfterStandaloneRecording() async {
        guard closeStandaloneGuide != nil else { return }
        recordedStandaloneGuideAiring = true
        await Task.yield()
        if !Task.isCancelled { standaloneProgramFocused = true }
    }
    #endif

    private func record(seriesEpisodes: SeriesRecordingEpisodes? = nil) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await client.record(program.id, seriesEpisodes: seriesEpisodes) {
                    if requiresFreshSchedule {
                        try await client.validateGuideRecording(program, series: seriesEpisodes != nil)
                    }
                }
                if seriesEpisodes == nil {
                    scheduled = true
                } else {
                    scheduledSeries = true
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private struct SeriesRecordingTimerRow: View {
    let client: LiveTVClient
    let timer: LiveTVItem
    let authorizesSeriesEdit: (() -> Bool)?
    let didConfirmEdit: () -> Void
    @State private var cancelled = false

    var body: some View {
        if !cancelled {
            NavigationLink {
                editor
            } label: {
                Label(timer.name, systemImage: "calendar.badge.clock")
            }
            .accessibilityIdentifier("dvr.series.rule.\(timer.id)")
        }
    }

    private var editor: LiveTVSeriesRecordingView {
        var view = LiveTVSeriesRecordingView(client: client, timerID: timer.id, name: timer.name, onCancelled: { cancelled = true })
        guard let authorizesSeriesEdit else { return view }
        let isCurrent = { !cancelled && authorizesSeriesEdit() }
        view.requiresExactResponses = true
        view.beforeSaving = {
            guard isCurrent() else { throw CancellationError() }
            try await client.requireScheduledRecordingManagement()
            guard isCurrent() else { throw CancellationError() }
        }
        view.onSaved = { original, draft in
            try await client.confirmStandaloneSeriesRecording(timer.id, original: original, draft: draft, isCurrent: isCurrent)
            didConfirmEdit()
        }
        return view
    }
}
