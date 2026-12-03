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

    private static func countryCode(_ value: String?) -> String? {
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

    var title: String { SeasonalHoliday(rawValue: holiday)?.title ?? String(localized: "Seasonal Row") }

    func visible(hiding holidays: Set<String>) -> Self? {
        holidays.contains(holiday) ? nil : self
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
        let items = (payload.items ?? []).compactMap { kind == .plex ? $0.plex : $0.media }.filter { item in
            item.type == "Movie" && !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert(item.id).inserted
        }
        return items.isEmpty ? nil : SeasonalHomeRow(holiday: holiday, items: items)
    }

    private struct Payload: Decodable {
        let holiday: String?
        let items: [OwnedItem]?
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
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    private var preferences: SeasonalHomePreferences { HomeLayout(data: layoutData).seasonalHomePreferences(accountID: accountID) }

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
