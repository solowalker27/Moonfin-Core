import Foundation

struct LatestLibraryVisibilityClient: Sendable {
    let server: MediaServer
    var transport: LibraryProfileConfigurationClient.Transport = { try await MediaServer.sendRequest($0) }

    private var profile: LibraryProfileConfigurationClient { .init(server: server, transport: transport) }

    static func supports(_ kind: ServerKind) -> Bool {
        LibraryProfileConfigurationClient.supports(kind)
    }

    static func isEligible(_ library: MediaItem) -> Bool {
        !library.id.isEmpty && !library.name.isEmpty
            && !["playlists", "boxsets", "livetv"].contains(library.collectionType?.lowercased() ?? "")
    }

    static func includes(_ library: MediaItem, excluded: Set<String>) -> Bool {
        !excluded.contains(library.id) && (library.guid.map { !excluded.contains($0) } ?? true)
    }

    func load() async throws -> FederatedHomeLatest.Access {
        let configuration = try await profile.load()
        let result = try await server.latestHomeAccess(configuration: configuration)
        var seen = Set<String>()
        return .init(libraries: result.libraries.filter { Self.isEligible($0) && seen.insert($0.id).inserted },
                     excluded: result.excluded)
    }

    func setVisible(_ visible: Bool, for library: MediaItem,
                    whileActive: @MainActor @Sendable () -> Bool) async throws -> Set<String> {
        guard Self.isEligible(library) else { throw MediaServerError.http(403) }
        let configuration = try await profile.update(.latest, whileActive: whileActive) { excluded in
            if visible { return excluded.filter { $0 != library.id && $0 != library.guid } }
            return Self.includes(library, excluded: Set(excluded)) ? excluded + [library.id] : excluded
        }
        return Set(configuration.excluded ?? [])
    }
}
