import Foundation

struct LatestLibraryVisibilityClient: Sendable {
    let server: MediaServer
    var transport: @Sendable (URLRequest) async throws -> Data = { try await MediaServer.sendRequest($0) }

    static func supports(_ kind: ServerKind) -> Bool {
        kind == .jellyfin || kind == .emby
    }

    static func isEligible(_ library: MediaItem) -> Bool {
        !library.id.isEmpty && !library.name.isEmpty
            && !["playlists", "boxsets", "livetv"].contains(library.collectionType?.lowercased() ?? "")
    }

    static func includes(_ library: MediaItem, excluded: Set<String>) -> Bool {
        !excluded.contains(library.id) && (library.guid.map { !excluded.contains($0) } ?? true)
    }

    func load() async throws -> FederatedHomeLatest.Access {
        let data = try await profile()
        _ = try ownedConfiguration(from: data)
        let configuration = try MediaServer.LatestConfiguration.decode(data)
        let result = try await server.latestHomeAccess(configuration: configuration)
        var seen = Set<String>()
        return .init(libraries: result.libraries.filter { Self.isEligible($0) && seen.insert($0.id).inserted },
                     excluded: result.excluded)
    }

    func setVisible(_ visible: Bool, for library: MediaItem,
                    whileActive: @MainActor @Sendable () -> Bool) async throws -> Set<String> {
        guard Self.isEligible(library), await whileActive() else { throw MediaServerError.http(403) }
        let data = try await profile()
        var configuration = try ownedConfiguration(from: data)
        let excluded = try MediaServer.LatestConfiguration.decode(data).excluded ?? []
        let includes = Self.includes(library, excluded: Set(excluded))
        guard visible != includes else { return Set(excluded) }

        let updated = if visible {
            excluded.filter { $0 != library.id && $0 != library.guid }
        } else {
            excluded + [library.id]
        }
        configuration.removeValue(forKey: "latestItemsExcludes")
        configuration["LatestItemsExcludes"] = updated
        let body = try JSONSerialization.data(withJSONObject: configuration)
        let session = server.session
        let path = session.kind == .jellyfin ? ["Users", "Configuration"] : ["Users", session.userID, "Configuration"]
        try Task.checkCancellation()
        guard await whileActive() else { throw MediaServerError.http(403) }
        _ = try await transport(server.request(path: path, method: "POST", body: body))
        return Set(updated)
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
