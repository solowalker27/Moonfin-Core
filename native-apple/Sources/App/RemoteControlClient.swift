import Foundation

struct RemoteDevice: Decodable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let session: String
        let device: String
    }

    struct State: Decodable, Sendable {
        let position: Int64?
        let volume: Int?
        let canSeek: Bool?
        let paused: Bool?
        let muted: Bool?

        enum CodingKeys: String, CodingKey {
            case position = "PositionTicks", volume = "VolumeLevel", canSeek = "CanSeek", paused = "IsPaused", muted = "IsMuted"
        }
    }

    struct NowPlaying: Decodable, Sendable {
        let id: String?
        let name: String?
        let runtimeTicks: Int64?

        enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", runtimeTicks = "RunTimeTicks" }
    }

    private struct Capabilities: Decodable, Sendable {
        let commands: [String]?
        enum CodingKeys: String, CodingKey { case commands = "SupportedCommands" }
    }

    let sessionID: String
    let deviceID: String
    private let deviceName: String?
    let clientName: String?
    let nowPlaying: NowPlaying?
    let state: State?
    private let supportsRemote: Bool?
    private let supportsMedia: Bool?
    private let commands: [String]?
    private let capabilities: Capabilities?

    enum CodingKeys: String, CodingKey {
        case sessionID = "Id", deviceID = "DeviceId", deviceName = "DeviceName", clientName = "Client"
        case nowPlaying = "NowPlayingItem", state = "PlayState", supportsRemote = "SupportsRemoteControl"
        case supportsMedia = "SupportsMediaControl", commands = "SupportedCommands", capabilities = "Capabilities"
    }

    var id: ID { ID(session: sessionID, device: deviceID) }
    var name: String { deviceName?.isEmpty == false ? deviceName ?? deviceID : deviceID }
    var canControlPlayback: Bool { supportsRemote == true || supportsMedia == true }
    var isControllable: Bool { canControlPlayback || !(commands ?? capabilities?.commands ?? []).isEmpty }
    var runtime: Int64? { nowPlaying?.runtimeTicks.flatMap { $0 > 0 ? $0 : nil } }

    func supports(_ command: RemoteControlCommand) -> Bool {
        switch command {
        case .seek:
            return canControlPlayback && state?.canSeek != false && runtime != nil
        case .pause, .resume, .stop, .next, .previous, .play:
            return canControlPlayback
        case .navigate, .volume, .volumeUp, .volumeDown, .mute, .unmute:
            guard let name = command.generalName else { return false }
            return (commands ?? capabilities?.commands ?? []).contains(name)
        }
    }
}

enum RemoteControlCommand: Equatable {
    enum Direction: String, CaseIterable, Identifiable {
        case up = "MoveUp", down = "MoveDown", left = "MoveLeft", right = "MoveRight"
        case select = "Select", back = "Back", home = "GoHome"

        var id: Self { self }
    }

    case pause, resume, stop, next, previous, seek(Int64), play(String)
    case navigate(Direction), volume(Int), volumeUp, volumeDown, mute, unmute

    var generalName: String? {
        switch self {
        case .navigate(let direction): direction.rawValue
        case .volume: "SetVolume"
        case .volumeUp: "VolumeUp"
        case .volumeDown: "VolumeDown"
        case .mute: "Mute"
        case .unmute: "Unmute"
        default: nil
        }
    }
}

struct RemoteControlClient {
    let server: MediaServer
    var transport: (URLRequest) async throws -> Data = MediaServer.sendRequest

    func sessionsRequest() throws -> URLRequest {
        let parameter = server.session.kind == .emby ? "ControllableByUserId" : "controllableByUserId"
        return try server.request(path: ["Sessions"], query: [URLQueryItem(name: parameter, value: server.session.userID)])
    }

    func devices() async throws -> [RemoteDevice] {
        struct Entry: Decodable {
            let device: RemoteDevice?
            init(from decoder: Decoder) throws { device = try? RemoteDevice(from: decoder) }
        }
        let data = try await transport(sessionsRequest())
        var seen = Set<String>()
        return try JSONDecoder().decode([Entry].self, from: data).compactMap(\.device).filter { device in
            isRemote(device) && device.isControllable && seen.insert(device.sessionID).inserted
        }
    }

    func send(_ command: RemoteControlCommand, to device: RemoteDevice) async throws {
        _ = try await transport(commandRequest(command, to: device))
    }

    func commandRequest(_ command: RemoteControlCommand, to device: RemoteDevice) throws -> URLRequest {
        guard isRemote(device), device.supports(command) else { throw MediaServerError.invalidResponse }
        let root = ["Sessions", device.sessionID]
        if let name = command.generalName {
            struct Message: Encodable {
                let name: String
                let arguments: [String: String]?
                enum CodingKeys: String, CodingKey { case name = "Name", arguments = "Arguments" }
            }
            let arguments: [String: String]?
            if case .volume(let level) = command { arguments = ["Volume": String(min(100, max(0, level)))] }
            else { arguments = nil }
            return try server.request(path: root + ["Command"], method: "POST",
                                      body: JSONEncoder().encode(Message(name: name, arguments: arguments)))
        }

        let transport = root + ["Playing"]
        switch command {
        case .pause: return try server.request(path: transport + ["Pause"], method: "POST")
        case .resume: return try server.request(path: transport + ["Unpause"], method: "POST")
        case .stop: return try server.request(path: transport + ["Stop"], method: "POST")
        case .next: return try server.request(path: transport + ["NextTrack"], method: "POST")
        case .previous: return try server.request(path: transport + ["PreviousTrack"], method: "POST")
        case .seek(let ticks):
            let position = min(device.runtime ?? 0, max(0, ticks))
            return try server.request(path: transport + ["Seek"],
                                      query: [URLQueryItem(name: "seekPositionTicks", value: String(position))], method: "POST")
        case .play(let id):
            guard !id.isEmpty, !id.contains(",") else { throw MediaServerError.invalidResponse }
            return try server.request(path: transport, query: [URLQueryItem(name: "playCommand", value: "PlayNow"),
                URLQueryItem(name: "itemIds", value: id)], method: "POST")
        default: throw MediaServerError.invalidResponse
        }
    }

    private func isRemote(_ device: RemoteDevice) -> Bool {
        !device.sessionID.isEmpty && !device.deviceID.isEmpty && device.deviceID != server.session.deviceID
            && [.jellyfin, .emby].contains(server.session.kind)
    }
}
