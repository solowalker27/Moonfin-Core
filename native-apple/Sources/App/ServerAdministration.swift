import Foundation
import ImageIO
import SwiftUI

enum AdministrationConfigurationEdit: Sendable {
    case string(String), strings([String]), nullableStrings([String?]), bool(Bool), integer(Int), decimal(Double), null, omit

    fileprivate var value: Any? {
        switch self {
        case .string(let text): text
        case .strings(let entries): entries
        case .nullableStrings(let entries): entries.map { $0.map { $0 as Any } ?? NSNull() }
        case .bool(let enabled): enabled
        case .integer(let number): number
        case .decimal(let number): number
        case .null: NSNull()
        case .omit: nil
        }
    }
}

enum AdministrationConfigurationError: Error { case unsupported, changed }

enum AdministrationConfigurationDocument {
    static func fragments<Field: RawRepresentable & Hashable>(_ fields: [Field], in values: [String: Any]) throws -> [Field: Data]
    where Field.RawValue == String {
        var snapshot: [Field: Data] = [:]
        for field in fields {
            snapshot[field] = try values[field.rawValue].map(fragment)
        }
        return snapshot
    }

    static func merge<Field: RawRepresentable & Hashable>(_ edits: [Field: AdministrationConfigurationEdit],
                                                          baseline: [Field: Data], into values: inout [String: Any]) throws -> Bool
    where Field.RawValue == String {
        var changed = false
        for (field, edit) in edits {
            let current = try values[field.rawValue].map(fragment)
            let proposed = try edit.value.map(fragment)
            if current == proposed { continue }
            guard current == baseline[field] else { throw AdministrationConfigurationError.changed }
            values[field.rawValue] = edit.value
            changed = true
        }
        return changed
    }

    private static func fragment(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }
}

struct ServerAdministrationClient: Sendable {
    typealias CurrentScope = @MainActor @Sendable () -> Bool

    private let server: MediaServer
    private let send: @Sendable (URLRequest) async throws -> Data
    private let sendReadingServerMessage: @Sendable (URLRequest) async throws -> Data

    init(session: ServerSession, send: (@Sendable (URLRequest) async throws -> Data)? = nil) {
        let server = MediaServer(session: session)
        self.server = server
        self.send = send ?? { try await server.send($0) }
        self.sendReadingServerMessage = send ?? { request in
            let (data, response) = try await MediaServer.response(for: request)
            guard (200..<300).contains(response.statusCode) else {
                if let message = AdministrationServerMessage(data, mimeType: response.mimeType) { throw message }
                throw MediaServerError.http(response.statusCode)
            }
            return data
        }
    }

    func hasAccess() async -> Bool {
        (try? await isAdministrator()) == true
    }

    func hasPlexArtworkAccess(isCurrent: @escaping CurrentScope) async -> Bool {
        (try? await confirmPlexArtworkOwner(isCurrent)) != nil
    }

    var isEmby: Bool { server.session.kind == .emby }
    var currentDeviceID: String { server.session.deviceID }
    var currentUserID: String { server.session.userID }
    var currentAccountID: String { server.session.accountID }
    var providerKind: ServerKind { server.session.kind }

    func administrationRequest(
        path: [String], query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil,
        accept: String = "application/json", contentType: String? = nil, isCurrent: CurrentScope? = nil,
        notFoundError: (any Error)? = nil, timeout: TimeInterval? = nil, includeServerMessage: Bool = false,
        cacheControl: String? = nil
    ) async throws -> Data {
        try await confirmAdministrator(isCurrent)
        var request = try server.request(path: path, query: query, method: method, body: body)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeout { request.timeoutInterval = timeout }
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let cacheControl { request.setValue(cacheControl, forHTTPHeaderField: "Cache-Control") }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let data: Data
        do {
            let transport = includeServerMessage ? sendReadingServerMessage : send
            data = try await transport(request)
        } catch {
            try await checkScope(isCurrent)
            if case MediaServerError.http(404) = error, let notFoundError { throw notFoundError }
            throw error
        }
        try await checkScope(isCurrent)
        return data
    }

    func readAdministrationConfiguration(_ path: [String], isCurrent: @escaping CurrentScope,
                                         cacheControl: String? = nil) async throws -> [String: Any] {
        let data = try await administrationRequest(path: path, isCurrent: isCurrent, cacheControl: cacheControl)
        guard let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return values
    }

    func postAdministrationConfiguration(_ values: [String: Any], to path: [String], isCurrent: @escaping CurrentScope,
                                         cacheControl: String? = nil) async throws {
        let body = try JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
        _ = try await administrationRequest(path: path, method: "POST", body: body,
                                            contentType: "application/json", isCurrent: isCurrent, cacheControl: cacheControl)
    }

    func jellyfinSplashRequest(_ operation: JellyfinSplashOperation,
                               isCurrent: @escaping CurrentScope) async throws -> JellyfinSplashPicture? {
        guard providerKind == .jellyfin else { throw AdministrationBrandingError.unsupported }
        let branding = try await brandingConfiguration(isCurrent: isCurrent)
        guard branding.splashEnabled else { throw JellyfinSplashError.disabled }
        try await confirmAdministrator(isCurrent)

        let upload = operation.upload
        var request = try server.request(path: ["Branding", "Splashscreen"], method: operation.method,
                                         body: upload?.bytes.base64EncodedData())
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 20
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(JellyfinSplashFormat.acceptedMIMEs, forHTTPHeaderField: "Accept")
        if let upload { request.setValue(upload.format.rawValue, forHTTPHeaderField: "Content-Type") }

        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        try await checkScope(isCurrent)
        guard response.url == request.url else { throw MediaServerError.invalidResponse }
        guard case .preview = operation else {
            guard response.statusCode == 204 else { throw MediaServerError.http(response.statusCode) }
            return nil
        }
        if response.statusCode == 404 {
            try await confirmAdministrator(isCurrent)
            return nil
        }
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        let declaredMIME = response.value(forHTTPHeaderField: "Content-Type")
        guard JellyfinSplashFormat(contentType: declaredMIME) != nil else { throw JellyfinSplashError.invalidImage }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                  limit: JellyfinSplashPicture.maximumBytes, oversizedError: JellyfinSplashError.invalidImage)
        } onCancel: {
            bytes.task.cancel()
        }
        try await confirmAdministrator(isCurrent)
        return try JellyfinSplashPicture(data, declaredMIME: declaredMIME)
    }

    func prepareAnalyticsArtworkRequest(_ artwork: AdministrationAnalyticsArtwork, layout: AdministrationAnalyticsArtworkLayout,
                                        isCurrent: @escaping CurrentScope) async throws -> URLRequest {
        guard providerKind == .jellyfin || providerKind == .emby else { throw MediaServerError.invalidResponse }
        try await confirmAdministrator(isCurrent)
        let query = [
            URLQueryItem(name: "maxHeight", value: String(Int(layout.size.height * 3))),
            URLQueryItem(name: "quality", value: "90"),
            URLQueryItem(name: "tag", value: artwork.tag),
        ]
        var request = try server.request(path: ["Items", artwork.ownerID, "Images", "Primary"], query: query)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 15
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    func analyticsArtwork(_ artwork: AdministrationAnalyticsArtwork, layout: AdministrationAnalyticsArtworkLayout,
                          isCurrent: @escaping CurrentScope) async throws -> CGImage {
        let request = try await prepareAnalyticsArtworkRequest(artwork, layout: layout, isCurrent: isCurrent)
        try await checkScope(isCurrent)
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        try await checkScope(isCurrent)
        if response.statusCode == 401 || response.statusCode == 403 {
            try await confirmAdministrator(isCurrent)
        }
        guard response.statusCode == 200, response.url == request.url, response.mimeType?.hasPrefix("image/") == true
        else { throw MediaServerError.invalidResponse }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength, limit: 4 * 1_048_576,
                                                  oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            bytes.task.cancel()
        }
        try await confirmAdministrator(isCurrent)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...16_384).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...min(16_384, 24_000_000 / width)).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 288,
              ] as CFDictionary) else { throw MediaServerError.invalidResponse }
        try await checkScope(isCurrent)
        return image
    }

    private func confirmAdministrator(_ isCurrent: CurrentScope?) async throws {
        try await checkScope(isCurrent)
        let authorized: Bool
        do {
            authorized = try await isAdministrator()
        } catch {
            try await checkScope(isCurrent)
            throw error
        }
        try await checkScope(isCurrent)
        guard authorized else { throw MediaServerError.http(403) }
    }

    func plexArtworkRequest(_ route: PlexCatalog.Route, isCurrent: @escaping CurrentScope) async throws -> Data {
        try await confirmPlexArtworkOwner(isCurrent)
        let request = try plexArtworkHTTP(requesting: route)
        try await checkScope(isCurrent)
        let data = try await send(request)
        try await checkScope(isCurrent)
        return data
    }

    private func confirmPlexArtworkOwner(_ isCurrent: @escaping CurrentScope) async throws {
        try await checkScope(isCurrent)
        guard providerKind == .plex, !server.session.token.isEmpty else { throw MediaServerError.http(403) }
        // Plex keeps its account-status route private to the actual server owner's token.
        let data = try await send(plexArtworkHTTP(requesting: PlexCatalog.Route(path: "/myplex/account")))
        try await checkScope(isCurrent)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["MyPlex"] as? [String: Any], let state = account["signInState"] as? String,
              !state.isEmpty else { throw MediaServerError.invalidResponse }
    }

    private func plexArtworkHTTP(requesting route: PlexCatalog.Route) throws -> URLRequest {
        let url = try PlexCatalog.url(base: server.session.baseURL, path: route.path, query: route.query)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = route.method
        server.authorize(&request)
        return request
    }

    private func checkScope(_ isCurrent: CurrentScope?) async throws {
        guard let isCurrent else { return }
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    func load() async throws -> ServerAdministrationSnapshot {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        let isEmby = server.session.kind == .emby
        let users = isEmby ? ["Users", "Query"] : ["Users"]
        let folders = isEmby ? ["Library", "VirtualFolders", "Query"] : ["Library", "VirtualFolders"]
        let activity = URLQueryItem(name: isEmby ? "ActiveWithinSeconds" : "activeWithinSeconds", value: "960")
        let visibleTasks = URLQueryItem(name: isEmby ? "IsHidden" : "isHidden", value: "false")

        async let system = read(AdministrationSystem.self, path: ["System", "Info"])
        async let userList = section(AdministrationUser.self, path: users)
        async let libraryList = section(AdministrationLibrary.self, path: folders)
        async let sessions = section(AdministrationSession.self, path: ["Sessions"], query: [activity])
        async let tasks = section(AdministrationTask.self, path: ["ScheduledTasks"], query: [visibleTasks])
        return try await ServerAdministrationSnapshot(
            system: system, users: userList, libraries: libraryList, sessions: sessions, scheduledTasks: tasks
        )
    }

    func task(id: String) async throws -> AdministrationTask {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        return try await read(AdministrationTask.self, path: ["ScheduledTasks", id])
    }

    func setTaskRunning(_ running: Bool, id: String) async throws {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        let request = try server.request(path: ["ScheduledTasks", "Running", id], method: running ? "POST" : "DELETE")
        _ = try await send(request)
    }

    func updateTaskTriggers(id: String, previous: [AdministrationTaskTrigger], proposed: [AdministrationTaskTrigger]) async throws {
        let latest = try await task(id: id)
        guard (latest.triggers ?? []) == previous else { throw AdministrationTaskError.staleSchedule }
        let request = try server.request(path: ["ScheduledTasks", id, "Triggers"], method: "POST",
                                         body: JSONEncoder().encode(proposed))
        _ = try await send(request)
    }

    private func isAdministrator() async throws -> Bool {
        guard server.session.kind != .plex else { return false }
        let userID = server.session.kind == .emby ? server.session.userID : "Me"
        var request = try server.request(path: ["Users", userID])
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data = try await send(request)
        let account = try JSONDecoder().decode(AdministrationAccount.self, from: data)
        return account.policy?.isAdministrator == true && account.policy?.isDisabled != true
    }

    private func read<T: Decodable>(_ type: T.Type, path: [String], query: [URLQueryItem] = []) async throws -> T {
        let request = try server.request(path: path, query: query)
        let data = try await send(request)
        return try JSONDecoder().decode(type, from: data)
    }

    private func section<T: Decodable & Sendable>(
        _ type: T.Type,
        path: [String],
        query: [URLQueryItem] = []
    ) async -> AdministrationSection<T> {
        do {
            let response = try await read(AdministrationIndex<T>.self, path: path, query: query)
            return AdministrationSection(values: response.items, error: nil)
        } catch {
            return AdministrationSection(values: [], error: error.localizedDescription)
        }
    }

    private struct AdministrationIndex<Item: Decodable>: Decodable {
        let items: [Item]

        private enum CodingKeys: String, CodingKey { case items = "Items" }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let values = try? container.decode([Item].self) {
                items = values
            } else {
                items = try decoder.container(keyedBy: CodingKeys.self).decode([Item].self, forKey: .items)
            }
        }
    }

    private struct AdministrationAccount: Decodable {
        let policy: AdministrationPolicy?
        enum CodingKeys: String, CodingKey { case policy = "Policy" }
    }
}

private struct AdministrationServerMessage: LocalizedError {
    private struct Payload: Decodable {
        let message: String?
        let errorMessage: String?

        private enum CodingKeys: String, CodingKey {
            case message = "Message", errorMessage = "ErrorMessage"
        }
    }

    let errorDescription: String?

    init?(_ data: Data, mimeType: String?) {
        guard data.count <= 1024 else { return nil }
        let message: String?
        switch mimeType {
        case "text/plain":
            message = String(data: data, encoding: .utf8)
        case "application/json", "application/problem+json":
            let decoder = JSONDecoder()
            let payload = try? decoder.decode(Payload.self, from: data)
            message = payload?.message ?? payload?.errorMessage ?? (try? decoder.decode(String.self, from: data))
        default:
            return nil
        }
        guard let detail = message?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return nil }
        errorDescription = detail
    }
}

enum AdministrationMediaMetric: String, CaseIterable, Identifiable, Sendable {
    case movies, series, episodes, albums, songs, books, collections, musicVideos, audiobooks, photos, videos

    fileprivate static let dashboardMetrics: [Self] = [.movies, .series, .episodes, .albums, .songs, .books, .collections, .musicVideos]

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .movies: "Movies"
        case .series: "Series"
        case .episodes: "Episodes"
        case .albums: "Albums"
        case .songs: "Songs"
        case .books: "Books"
        case .collections: "Collections"
        case .musicVideos: "Music Videos"
        case .audiobooks: "Audiobooks"
        case .photos: "Photos"
        case .videos: "Videos"
        }
    }

    var itemType: String { fields.itemType }

    fileprivate var fields: (count: String?, itemType: String) {
        switch self {
        case .movies: ("MovieCount", "Movie")
        case .series: ("SeriesCount", "Series")
        case .episodes: ("EpisodeCount", "Episode")
        case .albums: ("AlbumCount", "MusicAlbum")
        case .songs: ("SongCount", "Audio")
        case .books: ("BookCount", "Book")
        case .collections: ("BoxSetCount", "BoxSet")
        case .musicVideos: ("MusicVideoCount", "MusicVideo")
        case .audiobooks: (nil, "AudioBook")
        case .photos: (nil, "Photo")
        case .videos: (nil, "Video")
        }
    }
}

extension ServerAdministrationClient {
    func mediaSummary(isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationMediaMetric: Int] {
        var result: [AdministrationMediaMetric: Int]
        do {
            let data = try await administrationRequest(path: ["Items", "Counts"], isCurrent: isCurrent)
            result = try JSONDecoder().decode(AdministrationMediaCounts.self, from: data).counts
        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
            throw MediaServerError.http(status)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            result = [:]
        }

        for metric in AdministrationMediaMetric.dashboardMetrics where result[metric] == nil {
            do {
                result[metric] = try await mediaCount(metric, parent: nil, isCurrent: isCurrent)
            } catch MediaServerError.http(let status) where status == 401 || status == 403 {
                throw MediaServerError.http(status)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        try await checkScope(isCurrent)
        return result
    }

    func mediaCount(_ metric: AdministrationMediaMetric, parent: String?, isCurrent: @escaping CurrentScope) async throws -> Int? {
        var query = [
            URLQueryItem(name: "IncludeItemTypes", value: metric.itemType),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Limit", value: "1"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
        ]
        if let parent { query.append(URLQueryItem(name: "ParentId", value: parent)) }
        let data = try await administrationRequest(path: ["Items"], query: query, isCurrent: isCurrent)
        let page = try JSONDecoder().decode(AdministrationMediaCountPage.self, from: data)
        return parent == nil ? page.count : page.total.flatMap { $0 >= 0 ? $0 : nil }
    }
}

private struct AdministrationMediaCounts: Decodable {
    let counts: [AdministrationMediaMetric: Int]

    private struct CountKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CountKey.self)
        counts = Dictionary(uniqueKeysWithValues: AdministrationMediaMetric.dashboardMetrics.compactMap { metric in
            guard let countKey = metric.fields.count else { return nil }
            let raw = try? values.decode(Double.self, forKey: CountKey(stringValue: countKey))
            return Self.validCount(raw).map { (metric, $0) }
        })
    }

    static func validCount(_ raw: Double?) -> Int? {
        guard let raw, raw >= 0 else { return nil }
        return Int(exactly: raw.rounded(.towardZero))
    }
}

private struct AdministrationMediaCountPage: Decodable {
    let count: Int?
    let total: Int?

    private enum CodingKeys: String, CodingKey {
        case total = "TotalRecordCount"
        case items = "Items"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try? values.decode(Double.self, forKey: .total)
        total = try? values.decode(Int.self, forKey: .total)
        count = AdministrationMediaCounts.validCount(raw) ?? (try? values.nestedUnkeyedContainer(forKey: .items))?.count
    }
}

struct ServerAdministrationSnapshot: Sendable {
    let system: AdministrationSystem
    let users: AdministrationSection<AdministrationUser>
    let libraries: AdministrationSection<AdministrationLibrary>
    let sessions: AdministrationSection<AdministrationSession>
    let scheduledTasks: AdministrationSection<AdministrationTask>
}

struct AdministrationSection<Value: Sendable>: Sendable {
    let values: [Value]
    let error: String?
}

struct AdministrationSystem: Decodable, Sendable {
    let serverName: String?
    let version: String?
    let operatingSystem: String?
    let hasPendingRestart: Bool?

    enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
        case version = "Version"
        case operatingSystem = "OperatingSystem"
        case hasPendingRestart = "HasPendingRestart"
    }
}

private struct AdministrationPolicy: Decodable, Sendable {
    let isAdministrator: Bool?
    let isDisabled: Bool?

    enum CodingKeys: String, CodingKey {
        case isAdministrator = "IsAdministrator"
        case isDisabled = "IsDisabled"
    }
}

struct AdministrationUser: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let imageTag: String?
    private let activity: String?
    private let policy: AdministrationPolicy?

    var isAdministrator: Bool { policy?.isAdministrator == true }
    var isDisabled: Bool { policy?.isDisabled == true }
    var lastActivity: Date? { parseAdministrationDate(activity) }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case imageTag = "PrimaryImageTag"
        case activity = "LastActivityDate"
        case policy = "Policy"
    }
}

struct AdministrationLibrary: Decodable, Identifiable, Sendable {
    private let itemID: String?
    private let alternateID: String?
    let name: String
    let collectionType: String?
    let locations: [String]?

    var serverID: String? { [itemID, alternateID].compactMap { $0 }.first { !$0.isEmpty } }
    var id: String { serverID ?? name }

    enum CodingKeys: String, CodingKey {
        case itemID = "ItemId"
        case alternateID = "Id"
        case name = "Name"
        case collectionType = "CollectionType"
        case locations = "Locations"
    }
}

struct AdministrationSession: Decodable, Identifiable, Sendable {
    let id: String
    let userName: String?
    let deviceName: String?
    let client: String?
    private let nowPlaying: NowPlaying?
    private let state: PlayState?
    private let transcoding: Transcoding?

    var title: String? { nowPlaying?.name }
    var isPaused: Bool { state?.isPaused == true }

    var playMethod: String? {
        guard nowPlaying != nil else { return nil }
        if (transcoding?.isVideoDirect == true || transcoding?.videoCodec == nil),
           transcoding?.isAudioDirect == true {
            return "Remux"
        }
        if transcoding?.isVideoDirect == true { return "Direct Stream" }
        switch state?.method {
        case "Transcode": return "Transcode"
        case "DirectPlay", "DirectStream": return "Direct Play"
        default: return nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case userName = "UserName"
        case deviceName = "DeviceName"
        case client = "Client"
        case nowPlaying = "NowPlayingItem"
        case state = "PlayState"
        case transcoding = "TranscodingInfo"
    }

    private struct NowPlaying: Decodable, Sendable {
        let name: String?
        enum CodingKeys: String, CodingKey { case name = "Name" }
    }

    private struct PlayState: Decodable, Sendable {
        let method: String?
        let isPaused: Bool?

        enum CodingKeys: String, CodingKey {
            case method = "PlayMethod"
            case isPaused = "IsPaused"
        }
    }

    private struct Transcoding: Decodable, Sendable {
        let isVideoDirect: Bool?
        let isAudioDirect: Bool?
        let videoCodec: String?

        enum CodingKeys: String, CodingKey {
            case isVideoDirect = "IsVideoDirect"
            case isAudioDirect = "IsAudioDirect"
            case videoCodec = "VideoCodec"
        }
    }
}

struct AdministrationTask: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let key: String?
    let state: String?
    let progress: Double?
    let description: String?
    let triggers: [AdministrationTaskTrigger]?
    private let lastResult: TaskResult?

    var lastStatus: String? { lastResult.map { $0.status ?? "Completed" } }
    var lastStarted: Date? { parseAdministrationDate(lastResult?.startTime) }
    var lastEnded: Date? { parseAdministrationDate(lastResult?.endTime) }
    var lastDuration: Duration? {
        guard let lastStarted, let lastEnded, lastEnded >= lastStarted else { return nil }
        return .seconds(lastEnded.timeIntervalSince(lastStarted))
    }

    var lastError: String? {
        let message = lastResult?.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        return message?.isEmpty == false ? message : nil
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case key = "Key"
        case state = "State"
        case progress = "CurrentProgressPercentage"
        case description = "Description"
        case triggers = "Triggers"
        case lastResult = "LastExecutionResult"
    }

    private struct TaskResult: Decodable, Sendable {
        let status: String?
        let startTime: String?
        let endTime: String?
        let errorMessage: String?
        enum CodingKeys: String, CodingKey {
            case status = "Status", startTime = "StartTimeUtc", endTime = "EndTimeUtc", errorMessage = "ErrorMessage"
        }
    }
}

func parseAdministrationDate(_ value: String?) -> Date? {
    guard let value else { return nil }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

enum AdministrationTaskError: LocalizedError {
    case staleSchedule

    var errorDescription: String? { "The server’s schedule changed. Review the latest schedule and try again." }
}

struct ServerAdministrationView: View {
    let session: ServerSession
    let isCurrent: ServerAdministrationClient.CurrentScope
    @State private var summary: ServerAdministrationSnapshot?
    @State private var error: String?
    @State private var refreshing = false
    @State private var refreshCount = 0
    @State private var mediaOverviewRevision = 0

    var body: some View {
        List {
            if let summary {
                Section("Server") {
                    LabeledContent("Name", value: summary.system.serverName ?? session.serverName)
                    if let version = summary.system.version {
                        LabeledContent("Version", value: version)
                    }
                    if let operatingSystem = summary.system.operatingSystem {
                        LabeledContent("Operating System", value: operatingSystem)
                    }
                    if summary.system.hasPendingRestart == true {
                        Label("Restart Pending", systemImage: "arrow.clockwise")
                    }
                }
                if isCurrent() {
                    AdministrationMediaOverview(session: session, revision: mediaOverviewRevision, isCurrent: isCurrent)
                }
                Section("Operations") {
                    if session.kind == .jellyfin, isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationBackupsView(
                                client: JellyfinBackupsClient(session: session),
                                isCurrent: { @MainActor @Sendable in isCurrent() }
                            )
                        } label: {
                            Label("Backups", systemImage: "archivebox")
                        }
                    } else if session.kind == .emby, isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationEmbyBackupsView(
                                client: ServerAdministrationClient(session: session),
                                isCurrent: { @MainActor @Sendable in isCurrent() }
                            )
                        } label: {
                            Label("Backups", systemImage: "archivebox")
                        }
                        .accessibilityIdentifier("admin.emby.backups")
                    }
                    let client = ServerAdministrationClient(session: session)
                    if client.supportsGeneralSettings, isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationGeneralSettingsView(client: client, isCurrent: { @MainActor @Sendable in isCurrent() })
                        } label: {
                            Label("General Settings", systemImage: "gearshape")
                        }
                        .accessibilityIdentifier("admin.general.open")
                    }
                    if let provider = AdministrationEncodingProvider(client.providerKind), isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationEncodingSettingsView(client: client, provider: provider, isCurrent: isCurrent)
                        } label: {
                            Label("Transcoding", systemImage: "arrow.left.arrow.right")
                        }
                        .accessibilityIdentifier("\(provider.accessibilityPrefix).open")
                    }
                    if session.kind == .jellyfin, isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationJellyfinTunersView(client: client, isCurrent: isCurrent)
                        } label: {
                            Label("Live TV", systemImage: "tv")
                        }
                        .accessibilityIdentifier("admin.livetv.tuners")
                        NavigationLink { [isCurrent] in
                            AdministrationJellyfinGuideDataView(client: client, isCurrent: isCurrent)
                        } label: {
                            Label("Guide Data Providers", systemImage: "calendar")
                        }
                        .accessibilityIdentifier("admin.livetv.guide")
                    } else if session.kind == .emby, isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationEmbyTunerInventoryView(client: client, isCurrent: { @MainActor @Sendable in isCurrent() })
                        } label: {
                            Label("Live TV", systemImage: "tv")
                        }
                        .accessibilityIdentifier("admin.emby.livetv.tuners")
                        NavigationLink { [isCurrent] in
                            AdministrationEmbyGuideInventoryView(client: client, isCurrent: isCurrent)
                        } label: {
                            Label("Guide Data Providers", systemImage: "calendar")
                        }
                        .accessibilityIdentifier("admin.emby.livetv.guide")
                    }
                    if (session.kind == .jellyfin || session.kind == .emby), isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationRecordingDefaultsView(client: client, isCurrent: isCurrent)
                        } label: {
                            Label("Recording Settings", systemImage: "record.circle")
                        }
                        .accessibilityIdentifier(client.isEmby ? "admin.emby.livetv.recordingDefaults.open" : "admin.livetv.recordingDefaults.open")
                    }
                    if client.supportsBranding, isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationBrandingView(client: client, isCurrent: { @MainActor @Sendable in isCurrent() })
                        } label: {
                            Label("Branding", systemImage: "paintbrush")
                        }
                        .accessibilityIdentifier("admin.branding.open")
                    }
                    if isCurrent() {
                        NavigationLink { [isCurrent] in
                            AdministrationMediaAnalyticsView(client: client, isCurrent: { @MainActor @Sendable in isCurrent() })
                        } label: {
                            Label("Content Analytics", systemImage: "chart.bar")
                        }
                        .accessibilityIdentifier("admin.analytics.open")
                    }
                    NavigationLink {
                        AdministrationActivityView(client: client, session: session)
                    } label: {
                        Label("Activity Log", systemImage: "clock.arrow.circlepath")
                    }
                    NavigationLink {
                        AdministrationLogsView(client: client)
                    } label: {
                        Label("Server Logs", systemImage: "doc.text")
                    }
                    NavigationLink {
                        AdministrationAPIKeysView(client: client)
                    } label: {
                        Label("API Keys", systemImage: "key")
                    }
                    NavigationLink {
                        AdministrationDevicesView(client: client)
                    } label: {
                        Label("Devices", systemImage: "laptopcomputer.and.iphone")
                    }
                    NavigationLink {
                        AdministrationUsersView(client: client)
                    } label: {
                        Label("Manage Users", systemImage: "person.2")
                    }
                    NavigationLink {
                        AdministrationLibrariesView(client: client, isCurrent: isCurrent)
                    } label: {
                        Label("Manage Libraries", systemImage: "rectangle.stack")
                    }
                    NavigationLink {
                        AdministrationPluginsView(client: client)
                    } label: {
                        Label("Plugins", systemImage: "puzzlepiece.extension")
                    }
                }
                section("Active Sessions", entries: summary.sessions, empty: "No recent sessions.") { session in
                    VStack(alignment: .leading) {
                        Text(session.userName ?? session.deviceName ?? "Unknown Device")
                        Text([session.deviceName, session.client].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let title = session.title {
                            Label(title, systemImage: session.isPaused ? "pause.fill" : "play.fill")
                        }
                        if let method = session.playMethod {
                            Text(method)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                section("Libraries", entries: summary.libraries, empty: "No libraries.") { library in
                    VStack(alignment: .leading) {
                        Text(library.name)
                        if let locations = library.locations, !locations.isEmpty {
                            Text(locations.joined(separator: "\n"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                section("Users", entries: summary.users, empty: "No users.") { user in
                    LabeledContent(user.name) {
                        if user.isDisabled {
                            Text("Disabled")
                        } else if user.isAdministrator {
                            Text("Administrator")
                        }
                    }
                }
                section("Scheduled Tasks", entries: summary.scheduledTasks, empty: "No scheduled tasks.") { task in
                    NavigationLink {
                        AdministrationTaskView(client: ServerAdministrationClient(session: session), initial: task)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.name)
                            if task.state == "Running", let progress = task.progress, progress.isFinite {
                                ProgressView(value: min(100, max(0, progress)), total: 100) {
                                    Text("Running")
                                }
                            } else if let status = task.lastStatus ?? task.state {
                                Text(status)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                if let date = task.lastEnded {
                                    Text("Last run \(date, format: .relative(presentation: .numeric))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else if let error {
                ContentUnavailableView("Administration Unavailable", systemImage: "server.rack", description: Text(error))
            } else {
                ProgressView("Loading Server Administration…")
            }
        }
        .navigationTitle("Server Administration")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { refreshCount += 1 }
                    .disabled(refreshing)
            }
        }
        .task(id: refreshCount) { await refresh() }
        #if os(iOS)
        .refreshable { await refresh() }
        #endif
    }

    private func section<Item: Identifiable & Sendable, Content: View>(
        _ title: String,
        entries: AdministrationSection<Item>,
        empty: String,
        @ViewBuilder row: @escaping (Item) -> Content
    ) -> some View {
        Section(title) {
            if let error = entries.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            } else if entries.values.isEmpty {
                Text(empty).foregroundStyle(.secondary)
            } else {
                ForEach(entries.values, content: row)
            }
        }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let dashboard = try await ServerAdministrationClient(session: session).load()
            try Task.checkCancellation()
            summary = dashboard
            mediaOverviewRevision += 1
            error = nil
        } catch where Task.isCancelled {
            return
        } catch {
            summary = nil
            self.error = error.localizedDescription
        }
    }
}

private struct AdministrationMediaOverview: View {
    let session: ServerSession
    let revision: Int
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var result: (revision: Int, values: [AdministrationMediaMetric: Int])?

    var body: some View {
        Section("Media Overview") {
            if let result, result.revision == revision {
                if result.values.isEmpty {
                    Text("Could not load server media totals.").foregroundStyle(.secondary)
                } else {
                    ForEach(AdministrationMediaMetric.dashboardMetrics) { metric in
                        let value = result.values[metric]?.formatted()
                        Group {
                            if (result.values[metric] ?? 0) > 0 {
                                NavigationLink { [isCurrent] in
                                    AdministrationMediaAnalyticsView(client: ServerAdministrationClient(session: session),
                                                                     isCurrent: { @MainActor @Sendable in isCurrent() })
                                } label: {
                                    metricContent(metric, value: value)
                                }
                            } else {
                                metricContent(metric, value: value).accessibilityElement(children: .ignore)
                            }
                        }
                        .accessibilityLabel(Text(metric.title))
                        .accessibilityValue(value.map { Text($0) } ?? Text("Unavailable"))
                        .accessibilityIdentifier("admin.media-summary.\(metric.rawValue)")
                    }
                }
            } else {
                ProgressView()
                    .accessibilityLabel("Loading Media Overview")
            }
        }
        .task(id: revision) { await load(revision) }
    }

    private func metricContent(_ metric: AdministrationMediaMetric, value: String?) -> some View {
        LabeledContent {
            if let value {
                Text(value).monospacedDigit()
            } else {
                Text("Unavailable").foregroundStyle(.secondary)
            }
        } label: {
            Text(metric.title)
        }
    }

    private func load(_ revision: Int) async {
        guard isCurrent(), result?.revision != revision else { return }
        let values: [AdministrationMediaMetric: Int]
        do {
            values = try await ServerAdministrationClient(session: session).mediaSummary(isCurrent: isCurrent)
        } catch is CancellationError {
            return
        } catch {
            values = [:]
        }
        guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
        result = (revision, values)
    }
}
