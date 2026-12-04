import Foundation

struct LibraryBrowseFacets: Sendable {
    struct Source: Equatable, Sendable {
        let session: ServerSession
        let parentID: String?
        let itemTypes: String?
    }

    struct Values: Equatable, Sendable {
        var years: [Int] = []
        var contentRatings: [String] = []
        var audioLanguages: [Language] = []
        var subtitleLanguages: [Language] = []
        var tags: [String] = []
    }

    struct Language: Equatable, Sendable {
        let value: String
        let label: String
    }

    enum Facet: String, CaseIterable, Sendable {
        case years = "year"
        case contentRatings = "contentRating"
        case tags = "label"
        case audioLanguages = "audioLanguage"
        case subtitleLanguages = "subtitleLanguage"

        var isLanguage: Bool { self == .audioLanguages || self == .subtitleLanguages }
    }

    typealias Loader = @Sendable (Source) async throws -> Values
    let load: Loader

    init(load: @escaping Loader = { source in await Self.loadSource(source) }) {
        self.load = load
    }

    func available(in sources: [Source], authorized: [ServerSession]) async throws -> Values {
        let authorizedSources = sources.filter { authorized.contains($0.session) }
        let results = await withTaskGroup(of: (Int, Values).self) { tasks in
            for (index, source) in authorizedSources.enumerated() {
                tasks.addTask { (index, (try? await load(source)) ?? Values()) }
            }
            var results = Array(repeating: Values(), count: authorizedSources.count)
            for await (index, values) in tasks { results[index] = values }
            return results
        }
        try Task.checkCancellation()
        return Self.union(results)
    }

    private static func loadSource(_ source: Source) async -> Values {
        if source.session.kind != .plex {
            async let legacy = try? loadFacet(.years, from: source)
            async let modern = try? loadFacet(.audioLanguages, from: source)
            return await mediaValues(legacy: legacy ?? Values(), modern: modern ?? Values())
        }
        return await withTaskGroup(of: Values?.self) { tasks in
            for facet in Facet.allCases {
                tasks.addTask { try? await loadFacet(facet, from: source) }
            }
            var results: [Values] = []
            for await result in tasks {
                if let result { results.append(result) }
            }
            return union(results)
        }
    }

    static func mediaValues(legacy: Values, modern: Values) -> Values {
        Values(years: legacy.years, contentRatings: legacy.contentRatings,
               audioLanguages: modern.audioLanguages, subtitleLanguages: modern.subtitleLanguages,
               tags: legacy.tags.isEmpty ? modern.tags : legacy.tags)
    }

    private static func union(_ values: [Values]) -> Values {
        Values(years: Set(values.flatMap(\.years).filter(isYear)).sorted(),
               contentRatings: Set(values.flatMap(\.contentRatings).filter { !$0.isEmpty }).sorted(),
               audioLanguages: languageUnion(values.flatMap(\.audioLanguages)),
               subtitleLanguages: languageUnion(values.flatMap(\.subtitleLanguages)),
               tags: Set(values.flatMap(\.tags).filter { !$0.isEmpty }).sorted())
    }

    private static func languageUnion(_ languages: [Language]) -> [Language] {
        let byValue = Dictionary(languages.map { ($0.value, $0) }, uniquingKeysWith: { _, last in last })
        return byValue.values.sorted {
            if $0.label == $1.label { return $0.value < $1.value }
            return $0.label < $1.label
        }
    }

    private static func loadFacet(_ facet: Facet, from source: Source) async throws -> Values {
        let request = try request(for: source, facet: facet)
        let data = try await MediaServer.sendRequest(request)
        return try decode(data, kind: source.session.kind, facet: facet)
    }

    static func request(for source: Source, facet: Facet) throws -> URLRequest {
        let server = MediaServer(session: source.session)
        guard !source.session.token.isEmpty else { throw MediaServerError.http(401) }
        if source.session.kind == .plex {
            guard let parentID = source.parentID, let section = PlexCatalog.sectionKey(parentID) else {
                throw MediaServerError.invalidURL
            }
            let type = source.itemTypes?.split(separator: ",").first.map(String.init).flatMap(PlexCatalog.itemTypeNumber)
            let query = type.map { [URLQueryItem(name: "type", value: $0)] } ?? []
            let url = try PlexCatalog.url(base: source.session.baseURL, path: "/library/sections/\(section)/\(facet.rawValue)", query: query)
            var request = URLRequest(url: url)
            server.authorize(&request)
            return request
        }
        let values = [("UserId", Optional(source.session.userID)), ("ParentId", source.parentID),
                      ("IncludeItemTypes", source.itemTypes)]
        let query = values.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return try server.request(path: ["Items", facet.isLanguage ? "Filters2" : "Filters"], query: query)
    }

    static func decode(_ data: Data, kind: ServerKind, facet: Facet) throws -> Values {
        let decoder = JSONDecoder()
        let values: Values
        if kind == .plex {
            let entries = try decoder.decode(PlexResponse.self, from: data).container.directory ?? []
            switch facet {
            case .years:
                values = Values(years: entries.compactMap(\.year))
            case .contentRatings:
                values = Values(contentRatings: entries.compactMap(\.title))
            case .tags:
                values = Values(tags: entries.compactMap(\.title))
            case .audioLanguages:
                values = Values(audioLanguages: entries.compactMap { language(value: $0.key, label: $0.title) })
            case .subtitleLanguages:
                values = Values(subtitleLanguages: entries.compactMap { language(value: $0.key, label: $0.title) })
            }
        } else if facet.isLanguage {
            let response = try decoder.decode(LanguageResponse.self, from: data)
            values = Values(audioLanguages: response.audio.compactMap(\.language),
                            subtitleLanguages: response.subtitles.compactMap(\.language),
                            tags: response.tags.compactMap(\.value))
        } else {
            let response = try decoder.decode(MediaResponse.self, from: data)
            values = Values(years: response.years.compactMap(\.value),
                            contentRatings: response.ratings.compactMap(\.value),
                            tags: response.tags.compactMap(\.value))
        }
        return union([values])
    }

    private static func language(value: String?, label: String?) -> Language? {
        guard let value, !value.isEmpty else { return nil }
        return Language(value: value, label: label.flatMap { $0.isEmpty ? nil : $0 } ?? value)
    }

    static func isYear(_ value: Int) -> Bool { (1...9999).contains(value) }

    private struct Year: Decodable {
        let value: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            value = (try? container.decode(Int.self)) ?? (try? container.decode(String.self)).flatMap(Int.init)
        }
    }

    private struct TextValue: Decodable {
        let value: String?

        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    private struct MediaResponse: Decodable {
        let years: [Year]
        let ratings: [TextValue]
        let tags: [TextValue]

        enum CodingKeys: String, CodingKey { case years = "Years", ratings = "OfficialRatings", tags = "Tags" }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            years = (try? container.decode([Year].self, forKey: .years)) ?? []
            ratings = (try? container.decode([TextValue].self, forKey: .ratings)) ?? []
            tags = (try? container.decode([TextValue].self, forKey: .tags)) ?? []
        }
    }

    private struct LanguageResponse: Decodable {
        let audio: [Entry]
        let subtitles: [Entry]
        let tags: [TextValue]

        enum CodingKeys: String, CodingKey { case audio = "AudioLanguages", subtitles = "SubtitleLanguages", tags = "Tags" }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            audio = (try? container.decode([Entry].self, forKey: .audio)) ?? []
            subtitles = (try? container.decode([Entry].self, forKey: .subtitles)) ?? []
            tags = (try? container.decode([TextValue].self, forKey: .tags)) ?? []
        }

        struct Entry: Decodable {
            let language: Language?

            enum CodingKeys: String, CodingKey { case value = "Value", label = "Name" }

            init(from decoder: Decoder) throws {
                let container = try? decoder.container(keyedBy: CodingKeys.self)
                let value = try? container?.decode(String.self, forKey: .value)
                let label = try? container?.decode(String.self, forKey: .label)
                language = LibraryBrowseFacets.language(value: value, label: label)
            }
        }
    }

    private struct PlexResponse: Decodable {
        let container: Container
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }

        struct Container: Decodable {
            let directory: [Entry]?
            enum CodingKeys: String, CodingKey { case directory = "Directory" }
        }

        struct Entry: Decodable {
            let key: String?
            let year: Int?
            let title: String?

            enum CodingKeys: String, CodingKey { case key, title }

            init(from decoder: Decoder) throws {
                let container = try? decoder.container(keyedBy: CodingKeys.self)
                let rawKey = try? container?.decode(String.self, forKey: .key)
                key = rawKey
                year = rawKey.flatMap(Int.init) ?? (try? container?.decode(Int.self, forKey: .key))
                title = try? container?.decode(String.self, forKey: .title)
            }
        }
    }
}
