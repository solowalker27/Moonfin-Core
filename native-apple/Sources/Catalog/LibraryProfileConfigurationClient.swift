import Foundation

struct LibraryProfileConfigurationClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> Data
    typealias Configuration = MediaServer.LatestConfiguration

    enum Field: String {
        case latest = "LatestItemsExcludes"
        case hidden = "MyMediaExcludes"
        case order = "OrderedViews"

        var value: WritableKeyPath<Configuration, [String]?> {
            switch self {
            case .latest: \.excluded
            case .hidden: \.hiddenViews
            case .order: \.orderedViews
            }
        }
    }

    let server: MediaServer
    var transport: Transport = { try await MediaServer.sendRequest($0) }

    static func supports(_ kind: ServerKind) -> Bool {
        kind == .jellyfin || kind == .emby
    }

    func load() async throws -> Configuration {
        let data = try await profile()
        _ = try ownedConfiguration(from: data)
        return try Configuration.decode(data)
    }

    func update(_ field: Field, whileActive: @MainActor @Sendable () -> Bool,
                replacing: @Sendable ([String]) -> [String]) async throws -> Configuration {
        guard await whileActive() else { throw MediaServerError.http(403) }
        let data = try await profile()
        var document = try ownedConfiguration(from: data)
        var configuration = try Configuration.decode(data)
        let old = configuration[keyPath: field.value] ?? []
        let new = replacing(old)
        guard new != old else { return configuration }
        let key = field.rawValue
        document.removeValue(forKey: key.prefix(1).lowercased() + key.dropFirst())
        document[key] = new
        let body = try JSONSerialization.data(withJSONObject: document)
        let session = server.session
        let path = session.kind == .jellyfin ? ["Users", "Configuration"] : ["Users", session.userID, "Configuration"]
        try Task.checkCancellation()
        guard await whileActive() else { throw MediaServerError.http(403) }
        _ = try await transport(server.request(path: path, method: "POST", body: body))
        configuration[keyPath: field.value] = new
        return configuration
    }

    private func profile() async throws -> Data {
        guard Self.supports(server.session.kind), let request = try server.latestConfigurationRequest() else {
            throw MediaServerError.http(403)
        }
        return try await transport(request)
    }

    private func ownedConfiguration(from data: Data) throws -> [String: Any] {
        guard let profile = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (profile["Id"] ?? profile["id"]) as? String,
              id.caseInsensitiveCompare(server.session.userID) == .orderedSame,
              let configuration = (profile["Configuration"] ?? profile["configuration"]) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return configuration
    }
}
