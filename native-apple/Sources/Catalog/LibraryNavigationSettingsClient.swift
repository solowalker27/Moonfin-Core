import Foundation

struct LibraryNavigationSettingsClient: Sendable {
    struct Snapshot: Sendable {
        let libraries: [MediaItem]
        let configuration: MediaServer.LatestConfiguration
    }

    let server: MediaServer
    var transport: LibraryProfileConfigurationClient.Transport = { try await MediaServer.sendRequest($0) }

    private var profile: LibraryProfileConfigurationClient { .init(server: server, transport: transport) }

    static func supports(_ kind: ServerKind) -> Bool {
        LibraryProfileConfigurationClient.supports(kind)
    }

    static func isVisible(_ library: MediaItem, excluded: Set<String>) -> Bool {
        !excluded.contains(library.id) && (library.guid.map { !excluded.contains($0) } ?? true)
    }

    static func compatibleHomeParents(in libraries: [MediaItem], for scope: HomeRecommendationOptions.Scope) -> [String] {
        let types: Set<String>
        switch scope {
        case .movies: types = ["movies"]
        case .shows: types = ["tvshows"]
        case .both: types = ["movies", "tvshows"]
        }
        var seen = Set<String>()
        return libraries.compactMap { library in
            let type = library.collectionType?.lowercased() ?? ""
            guard !library.id.isEmpty, type.isEmpty || types.contains(type), seen.insert(library.id).inserted else { return nil }
            return library.id
        }
    }

    static func arranged(_ libraries: [MediaItem], configuration: MediaServer.LatestConfiguration,
                         includeHidden: Bool) -> [MediaItem] {
        let hidden = Set(configuration.hiddenViews ?? [])
        let ranks = Dictionary((configuration.orderedViews ?? []).enumerated().map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return libraries.enumerated().filter { entry in
            let library = entry.element
            return !library.id.isEmpty && !library.name.isEmpty && seen.insert(library.id).inserted
                && (includeHidden || isVisible(library, excluded: hidden))
        }.sorted { left, right in
            let a = ranks[left.element.id] ?? left.element.guid.flatMap { ranks[$0] } ?? Int.max
            let b = ranks[right.element.id] ?? right.element.guid.flatMap { ranks[$0] } ?? Int.max
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
    }

    func load() async throws -> Snapshot {
        let configuration = try await profile.load()
        let libraries = try await server.latestHomeAccess(configuration: configuration).libraries
        return Snapshot(libraries: Self.arranged(libraries, configuration: configuration, includeHidden: true),
                        configuration: configuration)
    }

    func setVisible(_ visible: Bool, for library: MediaItem,
                    whileActive: @MainActor @Sendable () -> Bool) async throws -> MediaServer.LatestConfiguration {
        guard !library.id.isEmpty else { throw MediaServerError.invalidResponse }
        return try await profile.update(.hidden, whileActive: whileActive) { hidden in
            if visible { return hidden.filter { $0 != library.id && $0 != library.guid } }
            return Self.isVisible(library, excluded: Set(hidden)) ? hidden + [library.id] : hidden
        }
    }

    func setOrder(_ libraries: [MediaItem],
                  whileActive: @MainActor @Sendable () -> Bool) async throws -> MediaServer.LatestConfiguration {
        let ordered = libraries.map(\.id)
        guard !ordered.isEmpty, !ordered.contains(""), Set(ordered).count == ordered.count else {
            throw MediaServerError.invalidResponse
        }
        return try await profile.update(.order, whileActive: whileActive) { _ in ordered }
    }
}

extension MediaServer {
    func visibleJellyfinHomeLibraries() async -> [MediaItem] {
        guard session.kind == .jellyfin,
              let configuration = try? await LibraryProfileConfigurationClient(server: self).load(),
              configuration.hiddenViews?.isEmpty == false else { return [] }
        return (try? await navigationLibraries(configuration: configuration)) ?? []
    }

    func navigationLibraries(configuration: LatestConfiguration? = nil) async throws -> [MediaItem] {
        guard LibraryNavigationSettingsClient.supports(session.kind) else { return try await page(.libraries).items }
        async let response = page(.libraries)
        let settings: LatestConfiguration?
        if let configuration { settings = configuration }
        else { settings = try? await latestConfiguration() }
        let libraries = try await response.items
        guard let settings else { return libraries }
        return LibraryNavigationSettingsClient.arranged(libraries, configuration: settings, includeHidden: false)
    }
}
