import Foundation

struct MoonbaseFeatureContext: Equatable, Sendable {
    let session: ServerSession
    let companion: PlexMoonbaseEndpoint?

    init?(session: ServerSession, companion: PlexMoonbaseEndpoint?) {
        guard session.kind != .plex || companion != nil else { return nil }
        self.session = session
        self.companion = session.kind == .plex ? companion : nil
    }
}

extension Accounts {
    func featureMoonbaseContext(for session: ServerSession?) -> MoonbaseFeatureContext? {
        guard let session else { return nil }
        let endpoint = session.kind == .plex ? plexFeatureMoonbaseEndpoint(for: session) : nil
        return MoonbaseFeatureContext(session: session, companion: endpoint)
    }
}

struct MoonbaseFeatureConnection: Sendable {
    let server: MediaServer
    let companion: PlexMoonbaseEndpoint?

    func request(path: [String], query: [URLQueryItem] = [], method: String = "GET",
                 body: Data? = nil) throws -> URLRequest {
        guard server.session.kind == .plex else {
            return try server.request(path: path, query: query, method: method, body: body)
        }

        let account = server.session
        guard let companion, let cloud = account.plexHome?.cloudToken, !cloud.isEmpty,
              !account.token.isEmpty, account.token != cloud else {
            throw PlexMoonbaseError.unavailableAccount
        }
        let target = path.reduce(companion.baseURL) { $0.appendingPathComponent($1) }
        guard var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) else {
            throw MediaServerError.invalidURL
        }
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw MediaServerError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(account.token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    func response(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard server.session.kind == .plex else { return try await MediaServer.response(for: request) }
        let result = try await PlexMoonbaseCompanion.defaultTransport(request)
        guard result.1.url == request.url else { throw MediaServerError.invalidResponse }
        return result
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await response(for: request)
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return data
    }
}
