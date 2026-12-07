import CoreFoundation
import Foundation

enum RemoteReceiverEvent: Equatable {
    struct Start: Equatable {
        let items: [String]
        let startIndex: Int
        let positionTicks: Int64?
        let sourceID: String?
    }

    enum Transport: Equatable {
        case pause, resume, toggle, stop, next, previous, seek(Int64), skip(PlaybackSkipDirection)
    }

    enum Navigation: Equatable {
        case home, search(inputID: String?), text(RemoteSearchEdit), move(RemoteCatalogDirection), select, back
    }

    case navigation(Navigation)
    case volume(RemotePlaybackVolume)
    case playNow(Start)
    case transport(Transport)
    case message(title: String, body: String)

    static let maximumMessageSize = 128 * 1024

    static func decode(_ data: Data) -> Self? {
        guard data.count <= maximumMessageSize,
              let packet = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = string(packet["MessageType"]), let fields = packet["Data"] as? [String: Any] else { return nil }
        switch type.lowercased() {
        case "play":
            guard string(fields["PlayCommand"])?.lowercased() == "playnow",
                  let source = fields["ItemIds"] as? [String], !source.isEmpty, source.count <= 40,
                  source.allSatisfy({ validID($0) }) else { return nil }
            let index = min(source.count - 1, max(0, fields["StartIndex"] as? Int ?? 0))
            let sourceID = string(fields["MediaSourceId"]).flatMap { validID($0) ? $0 : nil }
            return .playNow(Start(items: source, startIndex: index, positionTicks: ticks(fields["StartPositionTicks"]), sourceID: sourceID))
        case "playstate":
            guard let action = string(fields["Command"])?.lowercased() else { return nil }
            return switch action {
            case "pause": .transport(.pause)
            case "unpause", "play": .transport(.resume)
            case "playpause": .transport(.toggle)
            case "stop": .transport(.stop)
            case "nexttrack": .transport(.next)
            case "previoustrack": .transport(.previous)
            case "rewind": .transport(.skip(.backward))
            case "fastforward": .transport(.skip(.forward))
            case "seek": ticks(fields["SeekPositionTicks"]).map { .transport(.seek($0)) }
            default: nil
            }
        case "generalcommand":
            guard let name = string(fields["Name"]) else { return nil }
            return generalCommand(name.lowercased(), arguments: fields["Arguments"] as? [String: Any] ?? [:])
        default: return nil
        }
    }

    private static func generalCommand(_ name: String, arguments: [String: Any]) -> Self? {
        switch name {
        case "displaymessage":
            guard let text = string(arguments["Text"]) else { return nil }
            let title = string(arguments["Header"]) ?? "Remote Message"
            return .message(title: String(title.prefix(160)), body: String(text.prefix(2_000)))
        case "gohome": return .navigation(.home)
        case "gotosearch":
            let inputID = string(arguments["MoonfinInputId"])
            guard arguments["MoonfinInputId"] == nil || inputID != nil else { return nil }
            return .navigation(.search(inputID: inputID))
        case "sendstring":
            guard let raw = arguments["String"] as? String else { return nil }
            let inputID = string(arguments["MoonfinInputId"])
            let revision = string(arguments["MoonfinRevision"]).flatMap(Int.init)
            guard arguments["MoonfinInputId"] == nil || (inputID != nil && (revision ?? -1) >= 0) else { return nil }
            return .navigation(.text(.init(value: String(raw.prefix(2_000)), inputID: inputID, revision: revision)))
        case "moveup": return .navigation(.move(.up))
        case "movedown": return .navigation(.move(.down))
        case "moveleft": return .navigation(.move(.left))
        case "moveright": return .navigation(.move(.right))
        case "select": return .navigation(.select)
        case "back": return .navigation(.back)
        case "setvolume":
            let raw = arguments["Volume"]
            let value: Double?
            if let string = string(raw) { value = Double(string) }
            else if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { value = number.doubleValue }
            else { value = nil }
            guard let value, value.isFinite else { return nil }
            let gain = value > 0 && value < 1 ? value : value / 100
            return .volume(.set(Float(min(1, max(0, gain)))))
        case "volumeup": return .volume(.step(1))
        case "volumedown": return .volume(.step(-1))
        case "mute": return .volume(.mute(true))
        case "unmute": return .volume(.mute(false))
        case "togglemute": return .volume(.toggleMute)
        default: return nil
        }
    }

    private static func string(_ object: Any?) -> String? {
        guard let value = (object as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func ticks(_ object: Any?) -> Int64? {
        guard let value = object as? Int64, value >= 0 else { return nil }
        return value
    }

    private static func validID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 180 && text != "." && text != ".." && !text.contains("/")
            && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

struct RemotePlaybackSignal: Equatable {
    let id = UUID()
    let command: RemoteReceiverEvent.Transport
}

struct RemoteReceiverClient {
    static let enabledKey = "receiveMediaServerRemoteControl"
    let server: MediaServer

    func socketRequest() throws -> URLRequest {
        if server.session.kind == .jellyfin { return try SyncPlayClient(server: server).socketRequest() }
        guard server.session.kind == .emby else { throw MediaServerError.invalidURL }
        var request = try server.request(path: ["embywebsocket"], query: [
            URLQueryItem(name: "api_key", value: server.session.token),
            URLQueryItem(name: "deviceId", value: server.session.deviceID)
        ])
        guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MediaServerError.invalidURL
        }
        switch parts.scheme {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: throw MediaServerError.invalidURL
        }
        guard let endpoint = parts.url else { throw MediaServerError.invalidURL }
        request.url = endpoint
        request.timeoutInterval = 15
        return request
    }

    func capabilityRequest(enabled: Bool) throws -> URLRequest {
        struct Capabilities: Encodable {
            let PlayableMediaTypes: [String]
            let SupportsMediaControl: Bool
            let SupportedCommands: [String]
        }
        let data = try JSONEncoder().encode(Capabilities(PlayableMediaTypes: enabled ? ["Audio", "Video"] : [],
            SupportsMediaControl: enabled, SupportedCommands: enabled ? [
                "DisplayMessage", "GoHome", "GoToSearch", "SendString", "MoveUp", "MoveDown", "MoveLeft", "MoveRight",
                "Select", "Back", "SetVolume", "VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute",
            ] : []))
        return try server.request(path: ["Sessions", "Capabilities", "Full"], method: "POST", body: data)
    }

    func listen(deliver: (RemoteReceiverEvent) async -> Void) async {
        await listenSession(registeringRemoteControl: true) { frame in
            if let event = RemoteReceiverEvent.decode(frame) { await deliver(event) }
        }
    }

    func listenSession(registeringRemoteControl: Bool, receive: (Data) async -> Void) async {
        guard let request = try? socketRequest() else { return }
        while !Task.isCancelled {
            do { try await connect(request, registeringRemoteControl: registeringRemoteControl, receive: receive) }
            catch is CancellationError { return }
            catch {
                // WebSocket transport errors may include the authenticated request URL.
            }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }

    static func embyKeepAliveInterval(_ frame: Data) -> Duration? {
        guard frame.count <= RemoteReceiverEvent.maximumMessageSize,
              let packet = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
              packet["MessageType"] as? String == "ForceKeepAlive" else { return nil }
        let interval = (packet["Data"] as? NSNumber).flatMap { number in
            CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.doubleValue
        } ?? 60
        return .seconds(Int(min(30, max(1, (interval / 2).rounded(.down)))))
    }

    private func connect(_ request: URLRequest, registeringRemoteControl: Bool, receive: (Data) async -> Void) async throws {
        let delegate = MediaServerSocketConnection()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = RemoteReceiverEvent.maximumMessageSize
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            socket.resume()
            try await delegate.waitUntilOpen()
            if registeringRemoteControl { _ = try await server.send(capabilityRequest(enabled: true)) }
            var interval = Duration.seconds(12)
            var keepAlive = sendKeepAlives(on: socket, every: interval)
            defer { keepAlive.cancel() }
            while !Task.isCancelled {
                let message = try await socket.receive()
                try Task.checkCancellation()
                let payload: Data
                switch message {
                case .data(let data): payload = data
                case .string(let string): payload = Data(string.utf8)
                @unknown default: continue
                }
                if server.session.kind == .emby, let requested = Self.embyKeepAliveInterval(payload) {
                    if requested != interval {
                        keepAlive.cancel()
                        interval = requested
                        keepAlive = sendKeepAlives(on: socket, every: interval)
                    }
                } else {
                    await receive(payload)
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    private func sendKeepAlives(on socket: URLSessionWebSocketTask, every interval: Duration) -> Task<Void, Error> {
        Task {
            while !Task.isCancelled {
                try await Task.sleep(for: interval)
                try await socket.send(.string(#"{"MessageType":"KeepAlive"}"#))
            }
        }
    }
}
