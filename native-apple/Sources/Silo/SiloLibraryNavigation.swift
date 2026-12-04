import Foundation

private enum SiloLibraryNavigationField: String, CaseIterable {
    case order = "ui.library_order"
    case hidden = "ui.disabled_library_ids"

    var configurationField: WritableKeyPath<MediaServer.LatestConfiguration, [String]?> {
        switch self {
        case .order: \.orderedViews
        case .hidden: \.hiddenViews
        }
    }
}

private struct SiloLibraryNavigationValues: Decodable {
    struct Entry: Decodable {
        let field: SiloLibraryNavigationField?
        let ids: [Int]?

        enum CodingKeys: String, CodingKey {
            case key, value
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            field = SiloLibraryNavigationField(rawValue: try fields.decode(String.self, forKey: .key))
            ids = field == nil ? nil : try fields.decodeIfPresent([Int].self, forKey: .value)
        }
    }

    let items: [Entry]

    var configuration: MediaServer.LatestConfiguration {
        var configuration = MediaServer.LatestConfiguration()
        for entry in items {
            guard let field = entry.field, let ids = entry.ids else { continue }
            configuration[keyPath: field.configurationField] = ids.filter { $0 > 0 }.map(String.init)
        }
        return configuration
    }
}

extension SiloClient {
    func visibleNavigationLibraries(forProfile expected: ProfileIdentity? = nil) async throws -> [SiloLibrary] {
        guard let profile = expected ?? activeProfile else { throw SiloClientError.profileRequired }
        async let requested = libraries(forProfile: profile)
        let configuration = try? await libraryNavigationConfiguration(forProfile: profile)
        let libraries = try await requested
        try Task.checkCancellation()
        guard activeProfile == profile else { throw CancellationError() }
        guard let configuration else { return libraries }
        let ordered = LibraryNavigationSettingsClient.arranged(libraries.map(\.navigationItem),
            configuration: configuration, includeHidden: false)
        let byID = Dictionary(libraries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ordered.compactMap { byID[$0.id] }
    }

    func libraryNavigationSettings(forProfile profile: ProfileIdentity) async throws -> LibraryNavigationSettingsClient.Snapshot {
        async let requested = libraries(includeHidden: true, forProfile: profile)
        let configuration = try await libraryNavigationConfiguration(forProfile: profile)
        let libraries = try await requested
        try Task.checkCancellation()
        guard activeProfile == profile else { throw CancellationError() }
        return .init(libraries: LibraryNavigationSettingsClient.arranged(libraries.map(\.navigationItem),
            configuration: configuration, includeHidden: true), configuration: configuration)
    }

    func setLibraryNavigationVisible(_ visible: Bool, libraryID: String,
                                     forProfile profile: ProfileIdentity) async throws -> MediaServer.LatestConfiguration {
        guard let id = Int(libraryID), id > 0 else { throw SiloClientError.invalidItem }
        let canonical = String(id)
        return try await updateLibraryNavigation(.hidden, forProfile: profile) { hidden in
            if visible { return hidden.filter { $0 != canonical } }
            return hidden.contains(canonical) ? hidden : hidden + [canonical]
        }
    }

    func setLibraryNavigationOrder(_ ids: [String],
                                   forProfile profile: ProfileIdentity) async throws -> MediaServer.LatestConfiguration {
        let numeric = ids.compactMap(Int.init).filter { $0 > 0 }
        let order = numeric.map(String.init)
        let managed = Set(order)
        guard !ids.isEmpty, ids.count == order.count, managed.count == order.count else {
            throw SiloClientError.invalidItem
        }
        return try await updateLibraryNavigation(.order, forProfile: profile) { current in
            var remaining = order[...]
            var adjusted: [String] = []
            for id in current {
                if managed.contains(id) {
                    if let replacement = remaining.popFirst() { adjusted.append(replacement) }
                } else {
                    adjusted.append(id)
                }
            }
            return adjusted + Array(remaining)
        }
    }

    private func libraryNavigationConfiguration(forProfile profile: ProfileIdentity) async throws -> MediaServer.LatestConfiguration {
        let keys = SiloLibraryNavigationField.allCases.map { URLQueryItem(name: "keys", value: $0.rawValue) }
        let result: SiloLibraryNavigationValues = try await decoded(["settings", "values", "effective"], query: keys,
                                                                    forProfile: profile)
        return result.configuration
    }

    private func updateLibraryNavigation(_ field: SiloLibraryNavigationField, forProfile profile: ProfileIdentity,
                                         replacing: ([String]) -> [String]) async throws -> MediaServer.LatestConfiguration {
        var configuration = try await libraryNavigationConfiguration(forProfile: profile)
        try Task.checkCancellation()
        guard activeProfile == profile else { throw CancellationError() }
        let prior = configuration[keyPath: field.configurationField] ?? []
        let next = replacing(prior)
        guard prior != next else { return configuration }
        let data = try JSONEncoder().encode(["value": next.compactMap(Int.init)])
        try await send(["settings", "values", field.rawValue], query: [URLQueryItem(name: "scope", value: "profile")],
                       method: "PUT", body: data, forProfile: profile)
        configuration[keyPath: field.configurationField] = next
        return configuration
    }
}

private extension SiloLibrary {
    var navigationItem: MediaItem {
        MediaItem(id: id, name: name, type: "CollectionFolder", collectionType: type)
    }
}
