import Foundation

enum SyncPlayRequest: Equatable {
    case create(String), join(String), leave
    case setQueue([String], index: Int, position: TimeInterval)
    case play, pause, seek(TimeInterval), stop
    case next(String), previous(String), select(String)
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
        case .ready(let id, let position, let playing, let when), .buffering(let id, let position, let playing, let when):
            ["PlaylistItemId": id, "PositionTicks": SyncPlayTime.ticks(position), "IsPlaying": playing,
             "When": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(when)]
        case .ping(let value): ["Ping": value]
        case .leave, .play, .pause, .stop: nil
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
