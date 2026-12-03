import Foundation

enum MoonbaseGamesError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "Moonbase games are currently unavailable for this account."
    }
}

struct MoonbaseGamesClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    enum Route {
        case probe
        case libraries
        case account(RommAccountAction)
        case systems(String)
        case games(libraryID: String, systemID: String)
        case game(libraryID: String, gameID: String)
        case artwork(libraryID: String, gameID: String)
    }

    struct Identity: Equatable {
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
            query = [URLQueryItem(name: "system", value: system)]
        case .game(let library, let id):
            path = prefix + [library, "Games", id]
        case .artwork(let library, let id):
            path = prefix + [library, "Thumb", id]
            query = [URLQueryItem(name: "type", value: "boxart"), URLQueryItem(name: "artVersion", value: "2")]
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
        var request = try destination.request(path: path, query: query, method: method)
        if case .artwork = route { request.setValue("image/*", forHTTPHeaderField: "Accept") }
        if account.kind == .plex, case .probe = route { request.timeoutInterval = 5 }
        return request
    }

    func libraries() async throws -> [MoonbaseGameLibrary] {
        try await collection(.libraries)
    }

    func systems(in libraryID: String) async throws -> [MoonbaseGameSystem] {
        try await collection(.systems(libraryID))
    }

    func games(in libraryID: String, systemID: String) async throws -> [MoonbaseGame] {
        try await collection(.games(libraryID: libraryID, systemID: systemID))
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
        let request = try request(route)
        if server.session.kind == .plex {
            try await companionProbe.verify {
                let ping = try self.request(.probe)
                let (data, response) = try await self.transport(ping)
                guard response.url == ping.url, response.statusCode == 200,
                      let status = try? JSONDecoder().decode(CompanionStatus.self, from: data), status.installed else {
                    throw MoonbaseGamesError.unavailable
                }
            }
        }
        try Task.checkCancellation()
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        if server.session.kind == .plex, response.url != request.url { throw MoonbaseGamesError.unavailable }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return data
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
