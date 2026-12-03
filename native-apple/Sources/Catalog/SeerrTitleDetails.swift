import Foundation

enum SeerrRelatedGroup: String, CaseIterable, Sendable {
    case recommendations, similar

    var title: String {
        switch self {
        case .recommendations: "Recommendations"
        case .similar: "Similar Titles"
        }
    }

    func displayTitles(_ items: [SeerrTitle], excluding origin: String) -> [SeerrTitle] {
        var seen: Set<String> = [origin]
        return items.filter { item in
            item.isVisibleInSeerrDiscovery && seen.insert(item.id).inserted
        }
    }
}

struct SeerrPublicSettings: Decodable, Sendable {
    let streamingRegion: String?
    let movie4kEnabled: Bool?
    let series4kEnabled: Bool?
}

struct SeerrTitleDetails: Decodable, Sendable {
    let title: SeerrTitle
    let collection: SeerrCollectionReference?
    let cast: [SeerrPersonCredit]
    let crew: [SeerrPersonCredit]
    private let watchRegions: [SeerrStreamingAvailability]

    private enum CodingKeys: String, CodingKey { case credits, watchProviders, collection }
    private struct Credits: Decodable {
        let cast: [SeerrPersonCredit]?
        let crew: [SeerrPersonCredit]?
    }

    init(from decoder: Decoder) throws {
        title = try SeerrTitle(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let collection = try? values.decodeIfPresent(SeerrCollectionReference.self, forKey: .collection)
        self.collection = title.kind == .movie && (collection?.id ?? 0) > 0 ? collection : nil
        let credits = try? values.decodeIfPresent(Credits.self, forKey: .credits)
        cast = (credits?.cast ?? []).orderedPeople(cast: true)
        crew = (credits?.crew ?? []).orderedPeople(cast: false)
        watchRegions = (try? values.decodeIfPresent([SeerrStreamingAvailability].self, forKey: .watchProviders)) ?? []
    }

    func streaming(userRegion: String?, serverRegion: String?) -> SeerrStreamingAvailability? {
        let region = [userRegion, serverRegion, "US"].compactMap { value in
            value?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().nilIfEmpty
        }.first
        return watchRegions.first { $0.region == region && !$0.providers.isEmpty }
    }
}

struct SeerrStreamingAvailability: Decodable, Sendable {
    struct Provider: Decodable, Identifiable, Sendable {
        let id: Int
        let name: String
        private let logoPath: String?

        var logoURL: URL? { seerrArtworkURL(logoPath, size: "w92") }
    }

    let region: String
    private let link: String?
    private let flatrate: [Provider]?

    private enum CodingKeys: String, CodingKey { case region = "iso_3166_1", link, flatrate }

    var providers: [Provider] {
        var found: Set<Int> = []
        return (flatrate ?? []).filter { $0.id > 0 && !$0.name.isEmpty && found.insert($0.id).inserted }
    }

    var sourceURL: URL? {
        guard let link, let components = URLComponents(string: link), components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), ["themoviedb.org", "www.themoviedb.org"].contains(host),
              components.user == nil, components.password == nil, components.port == nil else { return nil }
        return components.url
    }
}

struct SeerrPersonCredit: Decodable, Identifiable, Sendable {
    let id: Int
    let name: String
    private let character: String?
    private let job: String?
    private let department: String?
    private let profilePath: String?
    fileprivate let order: Int?
    fileprivate var roles: [String] = []

    private enum CodingKeys: String, CodingKey { case id, name, character, job, department, profilePath, order }

    var role: String? { roles.joined(separator: ", ").nilIfEmpty }
    var profileURL: URL? { seerrArtworkURL(profilePath, size: "w185") }

    fileprivate var offeredRole: String? {
        [character, job, department].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }.first
    }
}

struct SeerrPerson: Decodable, Sendable {
    let id: Int
    let name: String
    let biography: String?
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let knownForDepartment: String?
    private let profilePath: String?

    var profileURL: URL? { seerrArtworkURL(profilePath, size: "w185") }
}

struct SeerrPersonCredits: Decodable, Sendable {
    private let cast: [SeerrTitle]?
    private let crewCredits: [SeerrTitle]?
    private enum CodingKeys: String, CodingKey { case cast, crewCredits = "crew" }

    var acting: [SeerrTitle] { filmography(cast ?? []) }
    var crew: [SeerrTitle] { filmography(crewCredits ?? []) }

    private func filmography(_ titles: [SeerrTitle]) -> [SeerrTitle] {
        var found: Set<String> = []
        return titles.filter { title in
            title.isVisibleInSeerrDiscovery &&
                (title.posterURL != nil || title.mediaInfo?.jellyfinMediaId?.nilIfEmpty != nil) &&
                found.insert(title.id).inserted
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension SeerrTitle {
    var isVisibleInSeerrDiscovery: Bool { kind != nil && tmdbID > 0 && mediaInfo?.status != 6 }
}

private extension Array where Element == SeerrPersonCredit {
    func orderedPeople(cast: Bool) -> [SeerrPersonCredit] {
        let credits = cast ? enumerated().sorted {
            ($0.element.order ?? Int.max, $0.offset) < ($1.element.order ?? Int.max, $1.offset)
        }.map(\.element) : self
        var ids: [Int: Int] = [:]
        var people: [SeerrPersonCredit] = []
        for var credit in credits where credit.id > 0 && !credit.name.isEmpty {
            if let index = ids[credit.id] {
                if let role = credit.offeredRole, !people[index].roles.contains(role) {
                    people[index].roles.append(role)
                }
            } else {
                credit.roles = credit.offeredRole.map { [$0] } ?? []
                ids[credit.id] = people.count
                people.append(credit)
            }
        }
        return people
    }
}

func seerrArtworkURL(_ path: String?, size: String) -> URL? {
    guard let path, path.first == "/" else { return nil }
    let name = String(path.dropFirst())
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
    return URL(string: "https://image.tmdb.org/t/p")?.appendingPathComponent(size).appendingPathComponent(name)
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
