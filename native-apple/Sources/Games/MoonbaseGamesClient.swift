import Foundation

enum MoonbaseGamesError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "Moonbase games are currently unavailable for this account."
    }
}

enum MoonbaseRecentGameSort: String, CaseIterable, Hashable, Sendable {
    case added, released
}

struct MoonbaseGamesClient: Sendable {
    private static let recentLimit = 16
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    enum Route {
        case probe
        case libraries
        case account(RommAccountAction)
        case systems(String)
        case games(libraryID: String, systemID: String?)
        case recent(libraryID: String, sort: MoonbaseRecentGameSort)
        case game(libraryID: String, gameID: String)
        case artwork(libraryID: String, gameID: String)
        case rom(libraryID: String, gameID: String)
        case bios(libraryID: String, biosID: String)
        case save(MoonbaseGameSaveKey, body: Data?)
    }

    struct Identity: Equatable, Sendable {
        let account: ServerSession
        let companion: PlexMoonbaseEndpoint?
    }

    private let server: MediaServer
    private let companion: PlexMoonbaseEndpoint?
    private let transport: Transport
    private let companionProbe = CompanionProbe()

    var identity: Identity { Identity(account: server.session, companion: companion) }

    init(server: MediaServer, companion: PlexMoonbaseEndpoint? = nil, transport: Transport? = nil) {
        self.server = server
        self.companion = companion
        if let transport {
            self.transport = transport
        } else if server.session.kind == .plex {
            self.transport = PlexMoonbaseCompanion.defaultTransport
        } else {
            self.transport = { try await MediaServer.response(for: $0) }
        }
    }

    func request(_ route: Route) throws -> URLRequest {
        let path: [String]
        var query: [URLQueryItem] = []
        var method = "GET"
        var body: Data?
        let prefix = ["Moonfin", "Games"]
        switch route {
        case .probe:
            path = ["Moonfin", "Ping"]
        case .libraries:
            path = prefix + ["Libraries"]
        case .account(let action):
            path = prefix + ["Romm", "Account"]
            method = action.rawValue
        case .systems(let library):
            path = prefix + [library, "Systems"]
        case .games(let library, let system):
            path = prefix + [library, "Games"]
            if let system, !system.isEmpty { query = [URLQueryItem(name: "system", value: system)] }
        case .recent(let library, let sort):
            path = prefix + [library, "Recent"]
            query = [URLQueryItem(name: "sort", value: sort.rawValue), URLQueryItem(name: "limit", value: String(Self.recentLimit))]
        case .game(let library, let id):
            path = prefix + [library, "Games", id]
        case .artwork(let library, let id):
            path = prefix + [library, "Thumb", id]
            query = [URLQueryItem(name: "type", value: "boxart"), URLQueryItem(name: "artVersion", value: "2")]
        case .rom(let library, let id):
            path = prefix + [library, "Rom", id]
        case .bios(let library, let id):
            path = prefix + [library, "Bios", id]
        case .save(let key, let payload):
            path = prefix + ["Saves", key.id]
            query = [URLQueryItem(name: "kind", value: key.kind.rawValue)]
            body = payload
            method = payload == nil ? "GET" : "PUT"
        }
        guard path.allSatisfy({ !$0.isEmpty }) else { throw MediaServerError.invalidURL }

        let account = server.session
        guard !account.token.isEmpty else { throw MoonbaseGamesError.unavailable }
        let destination: MediaServer
        if account.kind == .plex {
            guard let companion, let home = account.plexHome, !home.cloudToken.isEmpty,
                  account.token != home.cloudToken else { throw MoonbaseGamesError.unavailable }
            destination = MediaServer(session: ServerSession(baseURL: companion.baseURL,
                serverName: account.serverName, kind: account.kind, userID: account.userID,
                userName: account.userName, token: account.token, deviceID: account.deviceID))
        } else {
            destination = server
        }
        var request = try destination.request(path: path, query: query, method: method, body: body)
        if case .artwork = route { request.setValue("image/*", forHTTPHeaderField: "Accept") }
        switch route {
        case .rom, .bios, .save:
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            if body != nil { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        default:
            break
        }
        if account.kind == .plex, case .probe = route { request.timeoutInterval = 5 }
        return request
    }

    func libraries() async throws -> [MoonbaseGameLibrary] {
        try await collection(.libraries)
    }

    func systems(in libraryID: String) async throws -> [MoonbaseGameSystem] {
        try await collection(.systems(libraryID))
    }

    func games(in libraryID: String, systemID: String? = nil) async throws -> [MoonbaseGame] {
        try await collection(.games(libraryID: libraryID, systemID: systemID))
    }

    func recentGames(in libraryID: String, sort: MoonbaseRecentGameSort) async throws -> [MoonbaseGame] {
        let recent: [MoonbaseGame] = try await collection(.recent(libraryID: libraryID, sort: sort))
        return Array(recent.prefix(Self.recentLimit))
    }

    func game(in libraryID: String, id: String) async throws -> MoonbaseGame {
        let game = try JSONDecoder().decode(MoonbaseGame.self, from: await send(.game(libraryID: libraryID, gameID: id)))
        guard game.id == id else { throw MediaServerError.invalidResponse }
        return game
    }

    func artwork(in libraryID: String, gameID: String) async throws -> Data {
        let data = try await send(.artwork(libraryID: libraryID, gameID: gameID))
        guard data.count <= 12 * 1024 * 1024 else { throw MediaServerError.invalidResponse }
        return data
    }

    func downloadROM(in libraryID: String, gameID: String, to destination: URL) async throws {
        try await download(.rom(libraryID: libraryID, gameID: gameID), to: destination, maximumBytes: 2_000_000_000)
    }

    func downloadBIOS(in libraryID: String, biosID: String, expectedSize: Int, to destination: URL) async throws {
        do {
            try await download(.bios(libraryID: libraryID, biosID: biosID), to: destination,
                maximumBytes: NativeGameContent.maximumBIOSBytes, expectedSize: expectedSize)
        } catch NativeGameError.invalidDownload {
            throw NativeGameContentError.invalidFirmware
        }
    }

    private func download(_ route: Route, to destination: URL, maximumBytes: Int, expectedSize: Int = 0) async throws {
        let request = try request(route)
        try await verifyCompanion()
        try Task.checkCancellation()
        let (file, response) = try await Self.downloads.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw MediaServerError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        let mime = response.mimeType?.lowercased() ?? ""
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard !mime.hasPrefix("text/"), mime != "application/json", !mime.hasSuffix("+json"),
              (1...maximumBytes).contains(size), expectedSize == 0 || expectedSize == size else {
            throw NativeGameError.invalidDownload
        }
        try FileManager.default.moveItem(at: file, to: destination)
    }

    func saveRequest(_ key: MoonbaseGameSaveKey, body: Data? = nil) throws -> URLRequest {
        if let body, !(1...MoonbaseGameSaveRemote.maximumBytes).contains(body.count) {
            throw NativeGameError.invalidSave
        }
        return try request(.save(key, body: body))
    }

    var saveRemote: MoonbaseGameSaveRemote {
        MoonbaseGameSaveRemote(read: { key in
            do {
                let bytes = try await send(saveRequest(key))
                guard (1...MoonbaseGameSaveRemote.maximumBytes).contains(bytes.count) else { throw NativeGameError.invalidSave }
                return bytes
            } catch MediaServerError.http(404) {
                return nil
            }
        }, write: { key, bytes in
            _ = try await send(saveRequest(key, body: bytes))
        })
    }

    func account(_ action: RommAccountAction = .read) async throws -> RommAccount {
        do {
            let data = try await send(.account(action))
            return (try? JSONDecoder().decode(RommAccount.self, from: data)) ?? .unavailable
        } catch MediaServerError.http(404) {
            return .unavailable
        }
    }

    private func collection<Entry: Decodable & Identifiable>(_ route: Route) async throws -> [Entry] where Entry.ID == String {
        let items = try JSONDecoder().decode(GameCollection<Entry>.self, from: await send(route)).items
        var seen: Set<String> = []
        return items.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    private func send(_ route: Route) async throws -> Data {
        try await send(request(route))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        try await verifyCompanion()
        try Task.checkCancellation()
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        if server.session.kind == .plex, response.url != request.url { throw MoonbaseGamesError.unavailable }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return data
    }

    private func verifyCompanion() async throws {
        guard server.session.kind == .plex else { return }
        try await companionProbe.verify {
            let ping = try self.request(.probe)
            let (data, response) = try await self.transport(ping)
            guard response.url == ping.url, response.statusCode == 200,
                  let status = try? JSONDecoder().decode(CompanionStatus.self, from: data), status.installed else {
                throw MoonbaseGamesError.unavailable
            }
        }
    }

    private static let downloads: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: GameDownloadRedirects(), delegateQueue: nil)
    }()

    private final class GameDownloadRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct CompanionStatus: Decodable { let installed: Bool }

    private actor CompanionProbe {
        private let clock = ContinuousClock()
        private var expires: ContinuousClock.Instant?

        func verify(_ operation: @Sendable () async throws -> Void) async throws {
            if let expires, expires > clock.now { return }
            try await operation()
            expires = clock.now + .seconds(300)
        }
    }

    private struct GameCollection<Entry: Decodable>: Decodable {
        let items: [Entry]

        init(from decoder: Decoder) throws {
            var array = try decoder.unkeyedContainer()
            var result: [Entry] = []
            while !array.isAtEnd {
                let entry = try array.superDecoder()
                if let value = try? Entry(from: entry) { result.append(value) }
            }
            items = result
        }
    }
}
