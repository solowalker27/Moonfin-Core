import Foundation

enum ScreensaverMaximumAge: String, Codable, CaseIterable, Identifiable, Sendable {
    case any
    case age0 = "0"
    case age6 = "6"
    case age12 = "12"
    case age16 = "16"
    case age18 = "18"

    var id: Self { self }
    var serverValue: String? { self == .any ? nil : rawValue }
}

struct ScreensaverArtworkRules: Codable, Equatable, Sendable {
    static let storageKey = "screensaver.libraryRules"
    var parents: Set<String> = []
    var requireRating = false
    var excludedGenres = ""
    private var literalExcludedGenres: [String] = []
    var maximumAge: ScreensaverMaximumAge = .any

    init(parents: Set<String> = [], requireRating: Bool = false,
         excludedGenres: String = "", maximumAge: ScreensaverMaximumAge = .any) {
        self.parents = parents
        self.requireRating = requireRating
        self.excludedGenres = excludedGenres
        self.maximumAge = maximumAge
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        parents = try values.decode(Set<String>.self, forKey: .parents)
        requireRating = try values.decode(Bool.self, forKey: .requireRating)
        excludedGenres = try values.decode(String.self, forKey: .excludedGenres)
        literalExcludedGenres = try values.decodeIfPresent([String].self, forKey: .literalExcludedGenres) ?? []
        maximumAge = try values.decodeIfPresent(ScreensaverMaximumAge.self, forKey: .maximumAge) ?? .any
    }

    static func read(for account: String, in data: Data) -> Self {
        (try? JSONDecoder().decode([String: Self].self, from: data))?[account] ?? Self()
    }

    static func save(_ rules: Self, for account: String, in data: Data) -> Data {
        var values = (try? JSONDecoder().decode([String: Self].self, from: data)) ?? [:]
        values[account] = rules
        return (try? JSONEncoder().encode(values)) ?? data
    }

    var excludedGenreNames: [String] {
        excludedGenres.split(separator: ",").map(String.init) + literalExcludedGenres
    }

    mutating func updateExcludedGenres(available: [String], selected: Set<String>) {
        let availableKeys = Set(available.map(Self.genreKey))
        let omitted = excludedGenreNames.filter { !availableKeys.contains(Self.genreKey($0)) }
        let chosen = available.filter { selected.contains(Self.genreKey($0)) }
        let names = omitted + chosen
        excludedGenres = names.filter { !$0.contains(",") }.joined(separator: ",")
        literalExcludedGenres = names.filter { $0.contains(",") }
    }

    func slides(from items: [MediaItem], scope: ScreensaverArtwork) -> [MediaItem] {
        let excluded = Set(excludedGenreNames.map(Self.genreKey))
        var seen = Set<String>()
        return items.filter { item in
            guard scope.includes(item), item.taggedBackdrop != nil,
                  !requireRating || item.officialRating?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  !(item.genres ?? []).contains(where: { excluded.contains(Self.genreKey($0)) }) else { return false }
            return seen.insert(item.id).inserted
        }
    }

    func cachedSlides(from items: [MediaItem], scope: ScreensaverArtwork) -> [MediaItem] {
        guard parents.isEmpty, maximumAge == .any else { return [] }
        return slides(from: items, scope: scope)
    }

    static func genreKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct ScreensaverArtworkClient: Sendable {
    let server: MediaServer

    var supportsMaximumAge: Bool { server.session.kind != .plex }

    func request(parent: String?, scope: ScreensaverArtwork, rules: ScreensaverArtworkRules) throws -> URLRequest {
        let mediaTypes: String = switch scope {
        case .movies: "Movie"
        case .shows: "Series"
        case .moviesAndShows: "Movie,Series"
        }
        var query = [
            URLQueryItem(name: "IncludeItemTypes", value: mediaTypes),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: "Random"),
            URLQueryItem(name: "Limit", value: "60"),
            URLQueryItem(name: "Fields", value: "OfficialRating,Genres,ImageTags,BackdropImageTags,ParentBackdropItemId,ParentBackdropImageTags"),
            URLQueryItem(name: "EnableImageTypes", value: "Backdrop,Logo"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
        ]
        if let parent { query.append(URLQueryItem(name: "ParentId", value: parent)) }
        if supportsMaximumAge, let age = rules.maximumAge.serverValue {
            query.append(URLQueryItem(name: "MaxOfficialRating", value: age))
        }
        if rules.requireRating { query.append(URLQueryItem(name: "HasParentalRating", value: "true")) }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: query)
    }

    func slides(scope: ScreensaverArtwork, rules: ScreensaverArtworkRules) async -> [MediaItem] {
        guard supportsMaximumAge || rules.maximumAge == .any else { return [] }
        let sources: [String?]
        if !rules.parents.isEmpty {
            sources = rules.parents.sorted().map(Optional.some)
        } else if server.session.kind == .plex {
            let libraries = (try? await server.page(.libraries).items) ?? []
            sources = libraries.filter { ["movies", "tvshows"].contains($0.collectionType ?? "") }.map { $0.id }
        } else {
            sources = [nil]
        }
        let items: [MediaItem] = await withTaskGroup(of: [MediaItem].self) { group in
            var pending = sources.makeIterator()
            func enqueue() {
                guard let parent = pending.next() else { return }
                group.addTask {
                    if server.session.kind == .plex {
                        return (try? await server.page(.items(parentID: parent, startIndex: 0, sort: .newest, filter: .all)).items) ?? []
                    }
                    guard let request = try? request(parent: parent, scope: scope, rules: rules),
                          let data = try? await server.send(request) else { return [] }
                    return (try? JSONDecoder().decode(MediaPage.self, from: data).items) ?? []
                }
            }
            for _ in 0..<4 { enqueue() }
            var items: [MediaItem] = []
            for await result in group {
                items += result
                guard !Task.isCancelled else { return [] }
                enqueue()
            }
            return items
        }
        return Array(rules.slides(from: items.shuffled(), scope: scope).prefix(60))
    }
}
