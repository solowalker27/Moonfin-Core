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

    var itemCountLabel: String? {
        itemCount.map { $0 == 1 ? String(localized: "1 Title") : String(localized: "\($0) Titles") }
    }
}

private struct SiloCollectionEnvelope: Decodable {
    let items: [Card]?
    let collections: [Card]?
    let libraryID: String?

    private enum CodingKeys: String, CodingKey {
        case items, collections
        case libraryID = "library_id"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        items = try fields.decodeIfPresent([Card].self, forKey: .items)
        collections = try fields.decodeIfPresent([Card].self, forKey: .collections)
        libraryID = try? fields.identifier(forKey: .libraryID)
    }

    struct Card: Decodable {
        let id: String?
        let title: String?
        let name: String?
        let description: String?
        let itemCount: Int?
        let poster: String?
        let backdrop: String?

        private enum CodingKeys: String, CodingKey {
            case id, title, name, description
            case itemCount = "item_count"
            case poster = "poster_url"
            case backdrop = "backdrop_url"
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
        }

        func collection(in scope: SiloCollection.Scope) -> SiloCollection? {
            guard let id, Self.content(id) != nil, let name = title ?? self.name else { return nil }
            return SiloCollection(id: .init(scope: scope, providerID: id), name: name, description: description,
                                  itemCount: itemCount, poster: poster, backdrop: backdrop)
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
        var seen = Set<SiloCollection.ID>()
        return cards.compactMap { $0.collection(in: scope) }.filter { seen.insert($0.id).inserted }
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
