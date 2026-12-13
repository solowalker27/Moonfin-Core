import Foundation
import Observation

enum RemoteSearchMode: Equatable {
    case replacement, explicit

    static func mode(clientName: String?) -> Self {
        let known = [
            "moonfin", "moonfin for tvos", "moonfin for android tv", "moonfin for web", "moonfin on github",
            "moonfin for android", "moonfin for ios", "moonfin for macos", "moonfin for windows", "moonfin for linux",
        ]
        let normalized = clientName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.map(known.contains) == true ? .replacement : .explicit
    }
}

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
    private var supportedCommands: [String] { commands ?? capabilities?.commands ?? [] }
    var isControllable: Bool { canControlPlayback || !supportedCommands.isEmpty }
    var runtime: Int64? { nowPlaying?.runtimeTicks.flatMap { $0 > 0 ? $0 : nil } }
    var searchMode: RemoteSearchMode? {
        guard supportedCommands.contains("GoToSearch"), supportedCommands.contains("SendString") else { return nil }
        return .mode(clientName: clientName)
    }

    func supports(_ command: RemoteControlCommand) -> Bool {
        switch command {
        case .seek:
            return canControlPlayback && state?.canSeek != false && runtime != nil
        case .pause, .resume, .stop, .next, .previous, .play:
            return canControlPlayback
        case .openSearch(let inputID):
            return searchMode == (inputID == nil ? .explicit : .replacement)
        case .replaceSearch(_, _, let revision):
            return searchMode == .replacement && revision > 0
        case .sendSearch:
            return searchMode == .explicit
        case .navigate, .volume, .volumeUp, .volumeDown, .mute, .unmute:
            guard let name = command.generalName else { return false }
            return supportedCommands.contains(name)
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
    case openSearch(UUID?), replaceSearch(String, inputID: UUID, revision: Int), sendSearch(String)

    var generalName: String? {
        switch self {
        case .navigate(let direction): direction.rawValue
        case .volume: "SetVolume"
        case .volumeUp: "VolumeUp"
        case .volumeDown: "VolumeDown"
        case .mute: "Mute"
        case .unmute: "Unmute"
        case .openSearch: "GoToSearch"
        case .replaceSearch, .sendSearch: "SendString"
        default: nil
        }
    }

    var generalArguments: [String: String]? {
        switch self {
        case .volume(let level):
            return ["Volume": String(min(100, max(0, level)))]
        case .openSearch(let inputID):
            return inputID.map { ["MoonfinInputId": $0.uuidString] } ?? [:]
        case .replaceSearch(let text, let inputID, let revision):
            return ["String": String(text.prefix(2_000)), "MoonfinInputId": inputID.uuidString, "MoonfinRevision": String(revision)]
        case .sendSearch(let text):
            return ["String": String(text.prefix(2_000))]
        default:
            return nil
        }
    }
}

enum RemoteSearchError: Error {
    case receiverUnavailable
}

struct RemoteControlClient {
    let server: MediaServer
    var transport: (URLRequest) async throws -> Data = MediaServer.sendRequest

    func sessionsRequest() throws -> URLRequest {
        let parameter = server.session.kind == .emby ? "ControllableByUserId" : "controllableByUserId"
        return try server.request(path: ["Sessions"], query: [URLQueryItem(name: parameter, value: server.session.userID)])
    }

    func devices() async throws -> [RemoteDevice] {
        var seen = Set<String>()
        return try await deviceList().filter { device in
            isRemote(device) && device.isControllable && seen.insert(device.sessionID).inserted
        }
    }

    private func deviceList() async throws -> [RemoteDevice] {
        struct Entry: Decodable {
            let device: RemoteDevice?
            init(from decoder: Decoder) throws { device = try? RemoteDevice(from: decoder) }
        }
        let data = try await transport(sessionsRequest())
        return try JSONDecoder().decode([Entry].self, from: data).compactMap(\.device)
    }

    func send(_ command: RemoteControlCommand, to device: RemoteDevice) async throws {
        _ = try await transport(commandRequest(command, to: device))
    }

    @MainActor
    func sendSearch(_ command: RemoteControlCommand, to selected: RemoteDevice.ID, mode: RemoteSearchMode,
                    allowed: () -> Bool) async throws {
        guard allowed() else { throw CancellationError() }
        switch command {
        case .openSearch, .replaceSearch, .sendSearch: break
        default: throw MediaServerError.invalidResponse
        }
        try Task.checkCancellation()
        let matches = try await deviceList().filter { $0.sessionID == selected.session }
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        guard let device = matches.first, matches.allSatisfy({ isRemote($0) && $0.id == selected && $0.searchMode == mode }) else {
            throw RemoteSearchError.receiverUnavailable
        }
        try await send(command, to: device)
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
            return try server.request(path: root + ["Command"], method: "POST",
                                      body: JSONEncoder().encode(Message(name: name, arguments: command.generalArguments)))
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

@MainActor @Observable
final class RemoteSearchSender {
    private let mode: RemoteSearchMode
    private let inputID: UUID
    private let send: (RemoteControlCommand) async throws -> Void
    private var pending: String?
    private var delivered = ""
    private var opened = false
    private var closed = false
    private var revision = 0
    @ObservationIgnored private var flight: Task<Void, Error>?
    private(set) var attemptedExplicitText = false

    init(mode: RemoteSearchMode, inputID: UUID = UUID(), send: @escaping (RemoteControlCommand) async throws -> Void) {
        self.mode = mode
        self.inputID = inputID
        self.send = send
    }

    func setText(_ value: String) {
        guard mode == .replacement, !closed else { return }
        pending = value
    }

    func finish(text: String) async throws {
        if mode == .replacement { setText(text) }
        else if !attemptedExplicitText && !text.isEmpty { pending = text }
        try await flush()
    }

    func flush() async throws {
        guard !closed else { throw CancellationError() }
        if let flight { return try await flight.value }
        let task = Task {
            defer { flight = nil }
            try await drain()
        }
        flight = task
        try await task.value
    }

    func close() {
        closed = true
        pending = nil
        flight?.cancel()
    }

    private func drain() async throws {
        if !opened {
            try Task.checkCancellation()
            try await send(.openSearch(mode == .replacement ? inputID : nil))
            try Task.checkCancellation()
            opened = true
        }
        while !closed, let text = pending {
            pending = nil
            try Task.checkCancellation()
            if mode == .explicit {
                guard !attemptedExplicitText else { continue }
                attemptedExplicitText = true
                try await send(.sendSearch(text))
                return
            }
            guard text != delivered else { continue }
            revision += 1
            do {
                try await send(.replaceSearch(text, inputID: inputID, revision: revision))
                delivered = text
            } catch {
                if !closed, pending == nil { pending = text }
                throw error
            }
        }
        try Task.checkCancellation()
    }
}
