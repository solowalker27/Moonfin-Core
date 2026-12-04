import Foundation

struct SiloCollection: Identifiable, Equatable, Sendable {
    enum Scope: Hashable, Sendable {
        case personal
        case library(String)
    }

    struct ID: Hashable, Sendable {
        let scope: Scope
        let providerID: String

        var accessibilitySuffix: String {
            switch scope {
            case .personal: "personal.\(providerID)"
            case .library(let libraryID): "library.\(libraryID).\(providerID)"
            }
        }
    }

    let id: ID
    let name: String
    let description: String?
    let itemCount: Int?
    let poster: String?
    let backdrop: String?
    fileprivate let collectionType: String?
    fileprivate let creatorProfileID: String?

    func isEditable(by profile: SiloClient.ProfileIdentity) -> Bool {
        id.scope == .personal && collectionType == "manual" && creatorProfileID == profile.id
    }

    var itemCountLabel: String? {
        itemCount.map(Self.itemCountLabel)
    }

    static func itemCountLabel(_ count: Int) -> String {
        count == 1 ? String(localized: "1 Title") : String(localized: "\(count) Titles")
    }
}

private struct SiloCollectionEnvelope: Decodable {
    let items: [Card]?
    let collections: [Card]?
    let libraryID: String?
    let isLibraryScoped: Bool

    private enum CodingKeys: String, CodingKey {
        case items, collections
        case libraryID = "library_id"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        items = try fields.decodeIfPresent([Card].self, forKey: .items)
        collections = try fields.decodeIfPresent([Card].self, forKey: .collections)
        libraryID = try? fields.identifier(forKey: .libraryID)
        isLibraryScoped = fields.contains(.libraryID) && (try? fields.decodeNil(forKey: .libraryID)) != true
    }

    static func distinctCollections(_ cards: [Card], in scope: SiloCollection.Scope) -> [SiloCollection] {
        var seen = Set<SiloCollection.ID>()
        return cards.compactMap { $0.collection(in: scope) }.filter { seen.insert($0.id).inserted }
    }

    struct Card: Decodable {
        let id: String?
        let title: String?
        let name: String?
        let description: String?
        let itemCount: Int?
        let poster: String?
        let backdrop: String?
        let collectionType: String?
        let creatorProfileID: String?
        let containsTitle: Bool?
        let isLibraryScoped: Bool
        let hasCreatorProfile: Bool

        private enum CodingKeys: String, CodingKey {
            case id, title, name, description
            case itemCount = "item_count"
            case poster = "poster_url"
            case backdrop = "backdrop_url"
            case collectionType = "collection_type"
            case creatorProfileID = "creator_profile_id"
            case containsTitle = "contains"
            case libraryID = "library_id"
        }

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            id = try? fields?.identifier(forKey: .id)
            title = Self.content(try? fields?.decode(String.self, forKey: .title))
            name = Self.content(try? fields?.decode(String.self, forKey: .name))
            description = Self.content(try? fields?.decode(String.self, forKey: .description))
            itemCount = (try? fields?.decode(Int.self, forKey: .itemCount)).flatMap { $0 >= 0 ? $0 : nil }
            poster = Self.content(try? fields?.decode(String.self, forKey: .poster))
            backdrop = Self.content(try? fields?.decode(String.self, forKey: .backdrop))
            collectionType = try? fields?.decode(String.self, forKey: .collectionType)
            creatorProfileID = try? fields?.identifier(forKey: .creatorProfileID)
            containsTitle = try? fields?.decode(Bool.self, forKey: .containsTitle)
            isLibraryScoped = fields?.contains(.libraryID) == true && (try? fields?.decodeNil(forKey: .libraryID)) != true
            hasCreatorProfile = fields?.contains(.creatorProfileID) == true && (try? fields?.decodeNil(forKey: .creatorProfileID)) != true
        }

        func confirmsMembership(for profile: SiloClient.ProfileIdentity) -> Bool {
            containsTitle == true && !isLibraryScoped && (!hasCreatorProfile || creatorProfileID == profile.id)
        }

        func collection(in scope: SiloCollection.Scope) -> SiloCollection? {
            guard let id, Self.content(id) != nil, let name = title ?? self.name else { return nil }
            return SiloCollection(id: .init(scope: scope, providerID: id), name: name, description: description,
                                  itemCount: itemCount, poster: poster, backdrop: backdrop,
                                  collectionType: collectionType, creatorProfileID: creatorProfileID)
        }

        private static func content(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
    }
}

extension SiloClient {
    func collections(in scope: SiloCollection.Scope, forProfile profile: ProfileIdentity) async throws -> [SiloCollection] {
        let cards: [SiloCollectionEnvelope.Card]
        switch scope {
        case .personal:
            let envelope: SiloCollectionEnvelope = try await decoded(["collections"], forProfile: profile)
            cards = envelope.items ?? []
        case .library(let libraryID):
            let envelope: SiloCollectionEnvelope = try await decoded(["library", libraryID, "collections"], forProfile: profile)
            if let reported = envelope.libraryID, reported != libraryID { throw SiloClientError.invalidResponse }
            cards = envelope.collections ?? []
        }
        return SiloCollectionEnvelope.distinctCollections(cards, in: scope)
    }

    func collectionsContainingTitle(_ titleID: String, forProfile profile: ProfileIdentity) async throws -> [SiloCollection] {
        guard !titleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SiloClientError.invalidItem }
        let response: SiloCollectionEnvelope = try await decoded(
            ["collections"], query: [URLQueryItem(name: "contains_item", value: titleID)], forProfile: profile
        )
        guard !response.isLibraryScoped else { throw SiloClientError.invalidResponse }
        let confirmed = (response.items ?? []).filter { $0.confirmsMembership(for: profile) }
        return SiloCollectionEnvelope.distinctCollections(confirmed, in: .personal)
    }

    func homeCollectionCards(visibleLibraryIDs: [String], forProfile profile: ProfileIdentity) async throws -> [SiloCollection] {
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()

        var uniqueIDs = Set<String>()
        let scopes: [SiloCollection.Scope] = [.personal] + visibleLibraryIDs
            .filter { uniqueIDs.insert($0).inserted }.map(SiloCollection.Scope.library)
        return try await withThrowingTaskGroup(of: (Int, Result<[SiloCollection], any Error>).self) { group in
            for (index, scope) in scopes.enumerated() {
                group.addTask {
                    do { return (index, .success(try await self.collections(in: scope, forProfile: profile))) }
                    catch { return (index, .failure(error)) }
                }
            }
            var results = [[SiloCollection]](repeating: [], count: scopes.count)
            var sessionError: SiloClientError?
            for try await (index, result) in group {
                switch result {
                case .success(let collections):
                    results[index] = collections
                case .failure(SiloClientError.pinRequired):
                    if sessionError == nil { sessionError = .pinRequired }
                    group.cancelAll()
                case .failure(SiloClientError.signedOut):
                    sessionError = .signedOut
                    group.cancelAll()
                case .failure:
                    break
                }
            }
            try Task.checkCancellation()
            if let sessionError { throw sessionError }
            guard activeProfile == profile else { throw CancellationError() }
            return results.joined().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    func editableCollections(forProfile profile: ProfileIdentity) async throws -> [SiloCollection] {
        try await collections(in: .personal, forProfile: profile)
            .filter { $0.isEditable(by: profile) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func createCollection(named name: String, forProfile profile: ProfileIdentity) async throws -> SiloCollection {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SiloClientError.invalidItem }
        let body = try JSONEncoder().encode(["name": name, "collection_type": "manual"])
        let data = try await send(["collections"], method: "POST", body: body, retryUnauthorized: false, forProfile: profile)
        guard let card = try? JSONDecoder().decode(SiloCollectionEnvelope.Card.self, from: data),
              let collection = card.collection(in: .personal), collection.isEditable(by: profile) else {
            throw SiloClientError.invalidResponse
        }
        return collection
    }

    func addTitle(_ titleID: String, to collection: SiloCollection, forProfile profile: ProfileIdentity) async throws {
        let path = try collectionItemPath(titleID, collection: collection, profile: profile)
        let body = try JSONEncoder().encode(["position": 0])
        try await send(path, method: "PUT", body: body, forProfile: profile)
    }

    func removeTitle(_ titleID: String, from collection: SiloCollection, forProfile profile: ProfileIdentity) async throws {
        let path = try collectionItemPath(titleID, collection: collection, profile: profile)
        try await send(path, method: "DELETE", forProfile: profile)
    }

    private func collectionItemPath(_ titleID: String, collection: SiloCollection, profile: ProfileIdentity) throws -> [String] {
        guard collection.isEditable(by: profile), !titleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SiloClientError.invalidItem
        }
        return ["collections", collection.id.providerID, "items", titleID]
    }

    func collectionMembers(_ collection: SiloCollection.ID, cursor: String?, forProfile profile: ProfileIdentity) async throws -> SiloCatalogPage {
        var query = [URLQueryItem(name: "collection_id", value: collection.providerID),
                     URLQueryItem(name: "image_size", value: "medium"),
                     URLQueryItem(name: "limit", value: String(Self.catalogPageSize))]
        switch collection.scope {
        case .personal:
            query.append(URLQueryItem(name: "source", value: "user_collection"))
        case .library(let libraryID):
            query += [URLQueryItem(name: "source", value: "library_collection"), URLQueryItem(name: "library_id", value: libraryID)]
        }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await decoded(["catalog"], query: query, forProfile: profile)
    }
}
