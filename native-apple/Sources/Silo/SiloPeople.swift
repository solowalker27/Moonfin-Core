import Foundation

struct SiloPersonCredit: Identifiable, Sendable {
    enum Kind: String, CaseIterable, Hashable, Sendable {
        case cast, creator, director, writer, producer, composer, editor

        var title: String {
            switch self {
            case .cast: String(localized: "Actor")
            case .creator: String(localized: "Creator")
            case .director: String(localized: "Director")
            case .writer: String(localized: "Writer")
            case .producer: String(localized: "Producer")
            case .composer: String(localized: "Composer")
            case .editor: String(localized: "Editor")
            }
        }

        init?(job: String) {
            switch job.lowercased() {
            case "creator": self = .creator
            case "director", "co-director": self = .director
            case "writer", "screenplay", "story", "teleplay", "novel", "author", "characters": self = .writer
            case "producer", "executive producer", "co-producer", "co-executive producer", "associate producer": self = .producer
            case "composer", "original music composer", "music": self = .composer
            case "editor": self = .editor
            default: return nil
            }
        }
    }

    struct ID: Hashable, Sendable {
        let kind: Kind
        let credit: String
    }

    let personID: String?
    let name: String
    let kind: Kind
    let role: String?
    let photo: String?
    var id: ID { ID(kind: kind, credit: personID ?? name) }

    struct Record: Decodable {
        let personID: String?
        let name: String?
        let character: String?
        let photo: String?
        let order: Int?
        let job: String?

        private enum CodingKeys: String, CodingKey {
            case personID = "person_id"
            case photo = "photo_url"
            case name, character, order, job
        }

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            personID = try? fields?.identifier(forKey: .personID)
            name = nonblank(try? fields?.decode(String.self, forKey: .name))
            character = nonblank(try? fields?.decode(String.self, forKey: .character))
            photo = nonblank(try? fields?.decode(String.self, forKey: .photo))
            order = try? fields?.decode(Int.self, forKey: .order)
            job = nonblank(try? fields?.decode(String.self, forKey: .job))
        }
    }

    static func from(cast: [Record], crew: [Record]) -> [Self] {
        let castCredits = cast.enumerated().sorted { lhs, rhs in
            let left = lhs.element.order ?? .max
            let right = rhs.element.order ?? .max
            return left == right ? lhs.offset < rhs.offset : left < right
        }.compactMap { _, record -> Self? in
            guard let name = record.name else { return nil }
            return Self(personID: record.personID, name: name, kind: .cast, role: record.character, photo: record.photo)
        }
        let crewCredits = crew.compactMap { record -> Self? in
            guard let name = record.name, let job = record.job, let kind = Kind(job: job) else { return nil }
            let role = job.lowercased() == kind.rawValue ? nil : job
            return Self(personID: record.personID, name: name, kind: kind, role: role, photo: record.photo)
        }
        let groupedCrew = Dictionary(grouping: crewCredits, by: \.kind)
        var seen = Set<ID>()
        return (castCredits + Kind.allCases.flatMap { groupedCrew[$0] ?? [] }).filter { seen.insert($0.id).inserted }
    }
}

struct SiloPerson: Decodable, Identifiable, Sendable {
    struct ProfileLink: Identifiable, Sendable {
        enum Site: String, Sendable {
            case imdb, tmdb

            var title: String { self == .imdb ? "IMDb" : "TMDB" }
        }

        let site: Site
        let url: URL
        var id: Site { site }
    }

    let id: String
    let name: String
    let biography: String?
    let birthDate: Date?
    let deathDate: Date?
    let birthplace: String?
    let photo: String?
    let profileLinks: [ProfileLink]

    private enum CodingKeys: String, CodingKey {
        case id, name, birthplace
        case biography = "bio"
        case birthDate = "birth_date"
        case deathDate = "death_date"
        case photo = "photo_url"
        case imdbID = "imdb_id", tmdbID = "tmdb_id"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.identifier(forKey: .id)
        guard let name = nonblank(try fields.decode(String.self, forKey: .name)) else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: fields, debugDescription: "Missing Silo person name.")
        }
        self.name = name
        biography = nonblank(try? fields.decode(String.self, forKey: .biography))
        birthplace = nonblank(try? fields.decode(String.self, forKey: .birthplace))
        photo = nonblank(try? fields.decode(String.self, forKey: .photo))
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateSeparator(.dash)
        birthDate = (try? fields.decode(String.self, forKey: .birthDate)).flatMap { try? format.parse($0) }
        deathDate = (try? fields.decode(String.self, forKey: .deathDate)).flatMap { try? format.parse($0) }

        var links: [ProfileLink] = []
        if let imdb = try? fields.decode(String.self, forKey: .imdbID), imdb.hasPrefix("nm"),
           Self.isPositiveDecimal(imdb.dropFirst(2)),
           let base = URL(string: "https://www.imdb.com/name") {
            links.append(ProfileLink(site: .imdb, url: base.appendingPathComponent(imdb, isDirectory: true)))
        }
        if let tmdb = try? fields.identifier(forKey: .tmdbID), Self.isPositiveDecimal(tmdb[...]),
           let base = URL(string: "https://www.themoviedb.org/person") {
            links.append(ProfileLink(site: .tmdb, url: base.appendingPathComponent(tmdb)))
        }
        profileLinks = links
    }

    private static func isPositiveDecimal(_ text: Substring) -> Bool {
        text.utf8.allSatisfy { (48...57).contains($0) } && (UInt64(text) ?? 0) > 0
    }
}

struct SiloPeopleSearchResults: Decodable {
    private struct Entry: Decodable {
        let person: SiloPerson?

        init(from decoder: Decoder) throws {
            person = try? SiloPerson(from: decoder)
        }
    }

    private let items: [Entry]?

    var people: [SiloPerson] {
        var seen = Set<String>()
        return (items ?? []).compactMap(\.person).filter { seen.insert($0.id).inserted }
    }
}

extension SiloClient {
    func person(_ id: String, forProfile profile: ProfileIdentity) async throws -> SiloPerson {
        let person: SiloPerson = try await decoded(["catalog", "people", id], forProfile: profile)
        guard person.id == id else { throw SiloClientError.invalidResponse }
        return person
    }

    func personFilmography(_ id: String, cursor: String?, forProfile profile: ProfileIdentity) async throws -> SiloCatalogPage {
        var query = [URLQueryItem(name: "source", value: "person"),
                     URLQueryItem(name: "person_id", value: id),
                     URLQueryItem(name: "sort", value: "-release_date"),
                     URLQueryItem(name: "image_size", value: "medium"),
                     URLQueryItem(name: "limit", value: String(Self.catalogPageSize))]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await decoded(["catalog"], query: query, forProfile: profile)
    }
}

private func nonblank(_ value: String?) -> String? {
    guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}
