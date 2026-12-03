import Foundation

struct MoonbaseLiveTVConnection {
    struct Capabilities: Decodable {
        let incompleteRecordingsSupported: Bool?
        let extendedCompleteShowingsSupported: Bool?
    }

    private struct User: Decodable {
        struct Policy: Decodable {
            let canManageLiveTV: Bool?
            enum CodingKeys: String, CodingKey { case canManageLiveTV = "EnableLiveTvManagement" }
        }

        let id: String
        let policy: Policy?
        enum CodingKeys: String, CodingKey { case id = "Id", policy = "Policy" }
    }

    typealias Transport = (URLRequest) async throws -> Data

    let session: ServerSession
    let transport: Transport

    private var server: MediaServer { MediaServer(session: session) }

    func capabilities() async throws -> Capabilities? {
        guard session.kind != .plex, !session.token.isEmpty else { return nil }
        return try await read(Capabilities.self, request: request(["Moonfin", "Ping"]))
    }

    func canManageLiveTV() async throws -> Bool {
        let path = ["Users", session.kind == .emby ? session.userID : "Me"]
        var request = try server.request(path: path)
        request.timeoutInterval = 3
        let user = try await read(User.self, request: request)
        return user?.id.caseInsensitiveCompare(session.userID) == .orderedSame && user?.policy?.canManageLiveTV == true
    }

    func request(_ path: [String], query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) throws -> URLRequest {
        var request = try server.request(path: path, query: query, method: method, body: body)
        if let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + auth.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        if method == "GET" { request.timeoutInterval = 3 }
        return request
    }

    private func read<Value: Decodable>(_ type: Value.Type, request: URLRequest) async throws -> Value? {
        do {
            let data = try await transport(request)
            try Task.checkCancellation()
            return try JSONDecoder().decode(type, from: data)
        } catch where Task.isCancelled || error is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}
