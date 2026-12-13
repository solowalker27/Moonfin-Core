import Foundation
import SwiftUI

struct SeasonalHomePreferences: Codable, Equatable, Sendable {
    var country = "auto"
    var allYear = false
    var hiddenHolidays: Set<String> = []

    func countryParameter(deviceRegion: String?) -> String? {
        let setting = country.trimmingCharacters(in: .whitespacesAndNewlines)
        switch setting.lowercased() {
        case "other": return "ZZ"
        case "auto": return Self.countryCode(deviceRegion)
        default: return Self.countryCode(setting)
        }
    }

    static func countryCode(_ value: String?) -> String? {
        guard let code = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              code.utf8.count == 2,
              code.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        return code.uppercased()
    }
}

enum SeasonalHoliday: String, CaseIterable, Identifiable, Sendable {
    case newYear, valentines, easter, pride, halloween, thanksgiving, christmas, lunarNewYear, diwali

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newYear: String(localized: "New Year’s")
        case .valentines: String(localized: "Valentine’s Day")
        case .easter: String(localized: "Easter")
        case .pride: String(localized: "Pride")
        case .halloween: String(localized: "Halloween")
        case .thanksgiving: String(localized: "Thanksgiving")
        case .christmas: String(localized: "Christmas Movies")
        case .lunarNewYear: String(localized: "Lunar New Year")
        case .diwali: String(localized: "Diwali")
        }
    }
}

struct SeasonalHomeQuery: Equatable, Sendable {
    let context: MoonbaseFeatureContext
    let country: String?
    let allYear: Bool
    let revision: Int

    static func isAvailable(context: MoonbaseFeatureContext?, active: ServerSession?,
                            availability: ExternalChartsAvailability?, allowsRows: Bool) -> Bool {
        guard allowsRows, let context, context.session == active, let availability else { return false }
        return availability.installed != false && availability.syncEnabled != false
    }

    init?(context: MoonbaseFeatureContext?, active: ServerSession?, availability: ExternalChartsAvailability?,
          allowsRows: Bool, enabled: Bool, preferences: SeasonalHomePreferences, deviceRegion: String?, revision: Int) {
        guard enabled, let context,
              Self.isAvailable(context: context, active: active, availability: availability, allowsRows: allowsRows) else { return nil }
        self.context = context
        self.country = preferences.countryParameter(deviceRegion: deviceRegion)
        self.allYear = preferences.allYear
        self.revision = revision
    }
}

struct SeasonalHomeRow: Sendable {
    let holiday: String
    let items: [MediaItem]
    let suggestions: [SeasonalHomeSuggestion]

    var title: String { SeasonalHoliday(rawValue: holiday)?.title ?? String(localized: "Seasonal Row") }

    func visible(hiding holidays: Set<String>) -> Self? {
        holidays.contains(holiday) ? nil : self
    }

    func visibleSuggestions(owner: ServerSession, authorized: ServerSession?, policy: SeerrDiscoverContentPolicy) -> [SeasonalHomeSuggestion] {
        guard owner == authorized else { return [] }
        var represented = Set(items.flatMap(\.chartLibraryProviderKeys))
        return suggestions.filter { suggestion in
            let keys = suggestion.presentationItem.chartLibraryProviderKeys
            guard represented.isDisjoint(with: keys), !policy.visible([suggestion.title]).isEmpty else { return false }
            represented.formUnion(keys)
            return true
        }
    }
}

struct SeasonalHomeSuggestion: Identifiable, Sendable {
    let title: SeerrTitle
    let artwork: URL?
    let year: Int?
    let rating: String?
    private let imdbID: String?

    var id: Int { title.tmdbID }

    var presentationItem: MediaItem {
        var providers = ["Tmdb": String(id)]
        providers["Imdb"] = imdbID
        return MediaItem(id: "seasonal-seerr:\(id)", name: title.name, type: "Movie", overview: title.overview,
                         productionYear: year, officialRating: rating, providerIDs: providers)
    }

    static func canOpen(status: SeerrAccountStatus?, owner: ServerSession, active: ServerSession?, allowsRequests: Bool) -> Bool {
        allowsRequests && owner == active && status?.enabled == true && status?.authenticated == true
    }

    fileprivate init?(_ decoder: any Decoder) {
        guard let fields = try? ExternalChartWire(decoder), let name = fields.text("name"),
              (fields.text("type") ?? "movie").caseInsensitiveCompare("movie") == .orderedSame else { return nil }

        let providers = fields.value("providerIds", as: ProviderIDs.self)
        let rawID = fields.value("id", as: Int.self).map(String.init) ?? fields.text("id")
        // Moonbase supplies either the explicit TMDB movie ID or a numeric suggestion ID.
        // IMDb-only suggestions cannot enter a title search in place of that ID.
        guard let candidate = providers?.tmdb ?? rawID, let tmdbID = Int(candidate), tmdbID > 0 else { return nil }
        title = SeerrTitle(tmdbID: tmdbID, kind: .movie, name: name, overview: fields.text("overview"),
                           adult: fields.value("adult", as: Bool.self) == true,
                           mediaInfo: fields.value("mediaInfo", as: SeerrTitle.MediaInfo.self))
        imdbID = providers?.imdb
        year = fields.value("productionYear", as: Int.self)
        rating = fields.text("officialRating")
        artwork = Self.tmdbArtwork(fields.text("posterUrl"))
    }

    private static func tmdbArtwork(_ source: String?) -> URL? {
        guard let source else { return nil }
        if source.hasPrefix("/") { return seerrArtworkURL(source, size: "w500") }
        guard let address = URLComponents(string: source), address.scheme?.lowercased() == "https",
              address.host?.lowercased() == "image.tmdb.org",
              address.user == nil, address.password == nil, address.port == nil else { return nil }
        let parts = address.path.split(separator: "/")
        guard parts.count == 4, parts[0] == "t", parts[1] == "p" else { return nil }
        return seerrArtworkURL("/" + String(parts[3]), size: "w500")
    }

    private struct ProviderIDs: Decodable {
        let tmdb: String?
        let imdb: String?

        init(from decoder: any Decoder) throws {
            let fields = try ExternalChartWire(decoder)
            tmdb = fields.value("tmdb", as: Int.self).map(String.init) ?? fields.text("tmdb")
            imdb = fields.text("imdb")
        }
    }
}

struct SeasonalHomeClient: Sendable {
    let server: MediaServer
    var companion: PlexMoonbaseEndpoint?

    private var connection: MoonbaseFeatureConnection {
        MoonbaseFeatureConnection(server: server, companion: companion)
    }

    func request(country: String?, allYear: Bool) throws -> URLRequest {
        var parameters: [URLQueryItem] = []
        if let country { parameters.append(URLQueryItem(name: "country", value: country)) }
        if allYear { parameters.append(URLQueryItem(name: "allYear", value: "true")) }
        return try connection.request(path: ["Moonfin", "Seasonal", "Row"], query: parameters)
    }

    func load(country: String?, allYear: Bool) async throws -> SeasonalHomeRow? {
        let data = try await connection.send(request(country: country, allYear: allYear))
        return try Self.decode(data, kind: server.session.kind)
    }

    static func decode(_ data: Data, kind: ServerKind) throws -> SeasonalHomeRow? {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let holiday = payload.holiday?.trimmingCharacters(in: .whitespacesAndNewlines), !holiday.isEmpty else { return nil }
        var seen = Set<String>()
        let items = payload.items.compactMap { kind == .plex ? $0.plex : $0.media }.filter { item in
            item.type == "Movie" && !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert(item.id).inserted
        }
        let suggestions = payload.suggestions.compactMap(\.value)
        guard !items.isEmpty || !suggestions.isEmpty else { return nil }
        return SeasonalHomeRow(holiday: holiday, items: items, suggestions: suggestions)
    }

    private struct Payload: Decodable {
        let holiday: String?
        let items: [OwnedItem]
        let suggestions: [DecodedSuggestion]

        enum CodingKeys: String, CodingKey { case holiday, items, suggestions }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            holiday = try values.decodeIfPresent(String.self, forKey: .holiday)
            items = (try? values.decode([OwnedItem].self, forKey: .items)) ?? []
            suggestions = (try? values.decode([DecodedSuggestion].self, forKey: .suggestions)) ?? []
        }
    }

    private struct DecodedSuggestion: Decodable {
        let value: SeasonalHomeSuggestion?

        init(from decoder: any Decoder) throws { value = SeasonalHomeSuggestion(decoder) }
    }

    private struct OwnedItem: Decodable {
        let media: MediaItem?
        let plex: MediaItem?

        init(from decoder: any Decoder) throws {
            media = try? MediaItem(from: decoder)
            plex = PlexCatalog.decodeOwnedItem(from: decoder)
        }
    }
}

struct SeasonalHomeSettingsView: View {
    let accountID: String
    let allowsSync: Bool
    let retrySync: () -> Void
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    private var layout: HomeLayout { HomeLayout(data: layoutData) }
    private var preferences: SeasonalHomePreferences { layout.seasonalHomePreferences(accountID: accountID) }

    var body: some View {
        Form {
            Section {
                Picker("Country", selection: binding(\.country)) {
                    Text("Automatic").tag("auto")
                    Text("United States").tag("US")
                    Text("Canada").tag("CA")
                    Text("Other").tag("other")
                    if !["auto", "US", "CA", "other"].contains(preferences.country) {
                        Text(preferences.country).tag(preferences.country)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("home.seasonal.country")
                Toggle("Show All Year", isOn: binding(\.allYear))
                    .accessibilityIdentifier("home.seasonal.all-year")
            }
            if allowsSync || layout.syncsSeasonalPreferences(accountID: accountID) {
                Section {
                    Toggle("Sync With Moonbase", isOn: Binding {
                        layout.syncsSeasonalPreferences(accountID: accountID)
                    } set: { enabled in
                        var current = layout
                        current.setSyncsSeasonalPreferences(enabled, accountID: accountID)
                        layoutData = current.data
                    })
                    .accessibilityIdentifier("home.seasonal.sync")
                    if layout.syncsSeasonalPreferences(accountID: accountID) {
                        Button("Sync Now", action: retrySync)
                            .accessibilityIdentifier("home.seasonal.sync-now")
                            .disabled(!allowsSync)
                    }
                }
            }
            Section("Holidays") {
                ForEach(SeasonalHoliday.allCases) { holiday in
                    Toggle(holiday.title, isOn: visible(holiday))
                        .accessibilityIdentifier("home.seasonal.holiday.\(holiday.rawValue)")
                }
            }
        }
        .navigationTitle("Seasonal Row")
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<SeasonalHomePreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: keyPath] }, set: { value in
            update { $0[keyPath: keyPath] = value }
        })
    }

    private func visible(_ holiday: SeasonalHoliday) -> Binding<Bool> {
        Binding(get: { !preferences.hiddenHolidays.contains(holiday.rawValue) }, set: { visible in
            update { preferences in
                if visible { preferences.hiddenHolidays.remove(holiday.rawValue) }
                else { preferences.hiddenHolidays.insert(holiday.rawValue) }
            }
        })
    }

    private func update(_ change: (inout SeasonalHomePreferences) -> Void) {
        var layout = HomeLayout(data: layoutData)
        var preferences = layout.seasonalHomePreferences(accountID: accountID)
        change(&preferences)
        layout.setSeasonalHomePreferences(preferences, accountID: accountID)
        layoutData = layout.data
    }
}
