import Foundation

enum SyncPlayQueueMode: String {
    case append = "Queue", next = "QueueNext"
}

enum SyncPlayRequest: Equatable {
    case create(String), join(String), leave
    case setQueue([String], index: Int, position: TimeInterval)
    case play, pause, seek(TimeInterval), stop
    case next(String), previous(String), select(String)
    case enqueue([String], mode: SyncPlayQueueMode)
    case move(String, index: Int)
    case remove([String], clear: Bool, clearPlayingItem: Bool)
    case repeatMode(SyncPlayQueue.RepeatMode), shuffle(SyncPlayQueue.ShuffleMode), ignoreWait(Bool)
    case ready(String, position: TimeInterval, playing: Bool, when: Date)
    case buffering(String, position: TimeInterval, playing: Bool, when: Date)
    case ping(Int)

    var route: String {
        switch self {
        case .create: "New"
        case .join: "Join"
        case .leave: "Leave"
        case .setQueue: "SetNewQueue"
        case .play: "Unpause"
        case .pause: "Pause"
        case .seek: "Seek"
        case .stop: "Stop"
        case .next: "NextItem"
        case .previous: "PreviousItem"
        case .select: "SetPlaylistItem"
        case .enqueue: "Queue"
        case .move: "MovePlaylistItem"
        case .remove: "RemoveFromPlaylist"
        case .repeatMode: "SetRepeatMode"
        case .shuffle: "SetShuffleMode"
        case .ignoreWait: "SetIgnoreWait"
        case .ready: "Ready"
        case .buffering: "Buffering"
        case .ping: "Ping"
        }
    }

    var payload: [String: Any]? {
        switch self {
        case .create(let name): ["GroupName": name]
        case .join(let id): ["GroupId": id]
        case .setQueue(let ids, let index, let position):
            ["PlayingQueue": ids, "PlayingItemPosition": index, "StartPositionTicks": SyncPlayTime.ticks(position)]
        case .seek(let position): ["PositionTicks": SyncPlayTime.ticks(position)]
        case .next(let id), .previous(let id), .select(let id): ["PlaylistItemId": id]
        case .enqueue(let ids, let mode): ["ItemIds": ids, "Mode": mode.rawValue]
        case .move(let id, let index): ["PlaylistItemId": id, "NewIndex": index]
        case .remove(let ids, let clear, let clearPlayingItem):
            ["PlaylistItemIds": ids, "ClearPlaylist": clear, "ClearPlayingItem": clearPlayingItem]
        case .repeatMode(let mode): ["Mode": mode.rawValue]
        case .shuffle(let mode): ["Mode": mode.rawValue]
        case .ignoreWait(let enabled): ["IgnoreWait": enabled]
        case .ready(let id, let position, let playing, let when), .buffering(let id, let position, let playing, let when):
            ["PlaylistItemId": id, "PositionTicks": SyncPlayTime.ticks(position), "IsPlaying": playing,
             "When": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(when)]
        case .ping(let value): ["Ping": value]
        case .leave, .play, .pause, .stop: nil
        }
    }
}

enum SyncPlayPausedSuccessor: Equatable {
    case confirmPredecessor, legacy, invalid

    init(item: MediaItem, expectedID: String, sourcePosition: TimeInterval) {
        guard !expectedID.isEmpty, item.id == expectedID, sourcePosition.isFinite, sourcePosition >= 0 else {
            self = .invalid
            return
        }
        let mediaType: String
        switch item.type {
        case "Movie", "Episode", "Video", "MusicVideo", "Trailer": mediaType = "Video"
        case "Audio", "AudioBook", "Audiobook": mediaType = "Audio"
        default:
            self = .invalid
            return
        }
        let sources = item.mediaSources ?? []
        guard item.mediaType == nil || item.mediaType == mediaType,
              sources.allSatisfy({ !$0.id.isEmpty }), Set(sources.map(\.id)).count == sources.count else {
            self = .invalid
            return
        }
        guard item.type == "Movie", item.locationType == "FileSystem",
              sources.count == 1, let source = sources.first, source.id == item.id,
              source.container?.lowercased() == "mp4" else {
            self = .legacy
            return
        }
        if let runtime = source.runtimeTicks ?? item.runtimeTicks, SyncPlayTime.ticks(sourcePosition) < runtime {
            self = .confirmPredecessor
        } else {
            self = .invalid
        }
    }
}

struct SyncPlayClient {
    let server: MediaServer

    func request(_ action: SyncPlayRequest) throws -> URLRequest {
        try server.request(path: ["SyncPlay", action.route], method: "POST",
                           body: action.payload.map { try JSONSerialization.data(withJSONObject: $0) })
    }

    func send(_ action: SyncPlayRequest) async throws -> Data {
        try await server.send(request(action))
    }

    func groups() async throws -> [SyncPlayGroup] {
        let data = try await server.send(server.request(path: ["SyncPlay", "List"]))
        return try JSONDecoder().decode([SyncPlayGroup].self, from: data)
    }

    func authorizedSuccessor(_ id: String) async throws -> MediaItem {
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty else {
            throw MediaServerError.http(403)
        }
        var request = try server.request(for: .detail(id))
        guard let url = request.url, PlaybackHTTP.sameOrigin(server.session.baseURL, url) else {
            throw MediaServerError.invalidURL
        }
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                        limit: 4 * 1_024 * 1_024, oversizedError: MediaServerError.invalidResponse)
        let item = try JSONDecoder().decode(MediaItem.self, from: data)
        guard item.id == id else { throw MediaServerError.invalidResponse }
        return item
    }

    func timeSample() async throws -> SyncPlayTimeSample {
        struct Reply: Decodable {
            let received: String
            let sent: String

            enum CodingKeys: String, CodingKey {
                case received = "RequestReceptionTime", sent = "ResponseTransmissionTime"
            }
        }

        let request = try server.request(path: ["GetUtcTime"])
        let sent = Date()
        let data = try await server.send(request)
        let received = Date()
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard let serverReceived = SyncPlayTime.date(reply.received),
              let serverSent = SyncPlayTime.date(reply.sent) else { throw MediaServerError.invalidResponse }
        return SyncPlayTimeSample(sent: sent, received: received, serverReceived: serverReceived, serverSent: serverSent)
    }

    func queueTitles(_ itemIDs: [String]) async throws -> [String: String] {
        guard !itemIDs.isEmpty else { return [:] }
        let query = [
            URLQueryItem(name: "UserId", value: server.session.userID),
            URLQueryItem(name: "Ids", value: itemIDs.joined(separator: ","))
        ]
        let data = try await server.send(server.request(path: ["Items"], query: query))
        let listing = try JSONDecoder().decode(MediaPage.self, from: data)
        return listing.items.reduce(into: [:]) { $0[$1.id] = $1.name }
    }

    func socketRequest() throws -> URLRequest {
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        var request = try server.request(path: ["socket"], query: [
            URLQueryItem(name: "ApiKey", value: server.session.token),
            URLQueryItem(name: "deviceId", value: server.session.deviceID)
        ])
        guard let url = request.url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MediaServerError.invalidURL
        }
        switch parts.scheme {
        case "http": parts.scheme = "ws"
        case "https": parts.scheme = "wss"
        default: throw MediaServerError.invalidURL
        }
        guard let socketURL = parts.url else { throw MediaServerError.invalidURL }
        request.url = socketURL
        request.timeoutInterval = 15
        return request
    }
}
