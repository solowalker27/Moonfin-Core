import SwiftUI

struct AdministrationSchedulesDirectOption: Identifiable, Sendable {
    let id: String
    let name: String
}

struct AdministrationSchedulesDirectSettings: Sendable {
    let country: String
    let postalCode: String
    let listingsID: String
    let hasStoredLogin: Bool

    init(values: [String: Any]) {
        country = Self.text(values["Country"]).uppercased()
        postalCode = Self.text(values["ZipCode"])
        listingsID = administrationLiveTVDisplayLocation(Self.text(values["ListingsId"]))
        hasStoredLogin = !Self.text(values["Username"]).isEmpty && !(values["Password"] as? String ?? "").isEmpty
    }

    var hasValidLocation: Bool {
        Self.isCountryCode(country) && !postalCode.isEmpty && postalCode.utf8.allSatisfy { byte in
            // Jellyfin interpolates the postal code into the Schedules Direct headends query.
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 32 || byte == 45
        }
    }

    fileprivate static func isCountryCode(_ text: String) -> Bool {
        text.utf8.count == 3 && text.utf8.allSatisfy { (65...90).contains($0) } && text != "ZZZ"
    }

    fileprivate static func text(_ value: Any?) -> String {
        (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AdministrationSchedulesDirectLineups: Sendable {
    let settings: AdministrationSchedulesDirectSettings
    let options: [AdministrationSchedulesDirectOption]?
}

extension ServerAdministrationClient {
    func jellyfinSchedulesDirectCountries(isCurrent: @escaping CurrentScope = { true }) async throws
        -> [AdministrationSchedulesDirectOption] {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(
            path: ["LiveTv", "ListingProviders", "SchedulesDirect", "Countries"], isCurrent: isCurrent,
            cacheControl: "no-store"
        )
        guard let regions = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }

        var countries: [String: AdministrationSchedulesDirectOption] = [:]
        for key in regions.keys.sorted() where key.uppercased() != "ZZZ" {
            guard let rows = regions[key] as? [Any] else { continue }
            for case let row as [String: Any] in rows {
                let id = AdministrationSchedulesDirectSettings.text(row["shortName"]).uppercased()
                let name = AdministrationSchedulesDirectSettings.text(row["fullName"])
                guard AdministrationSchedulesDirectSettings.isCountryCode(id), !name.isEmpty, countries[id] == nil else {
                    continue
                }
                countries[id] = AdministrationSchedulesDirectOption(id: id, name: name)
            }
        }
        return countries.values.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    func jellyfinSchedulesDirectLineups(for provider: AdministrationJellyfinGuideProvider,
                                       isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationSchedulesDirectLineups {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard provider.isSchedulesDirect, provider.accountID == currentAccountID,
              !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let current = try await jellyfinGuideDataInventory(isCurrent: isCurrent)
        guard let settings = current.schedulesDirectSettings(for: provider) else {
            throw AdministrationConfigurationError.changed
        }
        guard settings.hasStoredLogin, settings.hasValidLocation else {
            return AdministrationSchedulesDirectLineups(settings: settings, options: nil)
        }

        let data = try await administrationRequest(
            path: ["LiveTv", "ListingProviders", "Lineups"],
            query: [URLQueryItem(name: "Id", value: provider.id),
                    URLQueryItem(name: "Location", value: settings.postalCode),
                    URLQueryItem(name: "Country", value: settings.country)],
            isCurrent: isCurrent, cacheControl: "no-store"
        )
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw MediaServerError.invalidResponse
        }
        var seen: Set<String> = []
        let options = rows.compactMap { row -> AdministrationSchedulesDirectOption? in
            guard let fields = row as? [String: Any], let id = fields["Id"] as? String,
                  !AdministrationSchedulesDirectSettings.text(id).isEmpty, seen.insert(id).inserted else { return nil }
            let name = AdministrationSchedulesDirectSettings.text(fields["Name"])
            return AdministrationSchedulesDirectOption(id: id, name: name.isEmpty ? id : name)
        }
        return AdministrationSchedulesDirectLineups(settings: settings, options: options)
    }
}

struct AdministrationSchedulesDirectCountriesView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var countries: [AdministrationSchedulesDirectOption]?
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var revision = 0

    var body: some View {
        List {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
            } else if let countries {
                if countries.isEmpty {
                    Text("No Schedules Direct countries returned").foregroundStyle(.secondary)
                }
                ForEach(countries) { country in
                    LabeledContent {
                        Text(verbatim: country.id)
                    } label: {
                        Text(verbatim: country.name)
                    }
                }
            } else {
                ProgressView("Loading Countries…")
            }
        }
        .navigationTitle("Schedules Direct Countries")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(denied || !isCurrent())
            }
        }
        .task(id: revision) { await load() }
    }

    private func load() async {
        guard isCurrent() else { return }
        countries = nil
        failure = nil
        do {
            let loaded = try await client.jellyfinSchedulesDirectCountries(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            countries = loaded
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            denied = administrationLiveTVAccessDenied(error)
            failure = "Could not load Schedules Direct countries"
        }
    }
}

struct AdministrationSchedulesDirectLineupsView: View {
    let client: ServerAdministrationClient
    let provider: AdministrationJellyfinGuideProvider
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var lineups: AdministrationSchedulesDirectLineups?
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var revision = 0

    var body: some View {
        List {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
            } else if let lineups {
                Section("Guide Provider") {
                    LabeledContent("Country", value: lineups.settings.country)
                    LabeledContent {
                        Text(verbatim: lineups.settings.postalCode)
                    } label: {
                        Text("Postal code")
                    }
                    if !lineups.settings.listingsID.isEmpty {
                        LabeledContent {
                            Text(verbatim: lineups.settings.listingsID)
                        } label: {
                            Text("Lineup")
                        }
                    }
                }
                Section("Available Lineups") {
                    if !lineups.settings.hasStoredLogin {
                        Text("Schedules Direct account required").foregroundStyle(.secondary)
                    } else if let options = lineups.options {
                        if options.isEmpty {
                            Text("No lineups found for this location").foregroundStyle(.secondary)
                        }
                        ForEach(options) { option in
                            VStack(alignment: .leading) {
                                Text(verbatim: option.name)
                                if option.name != option.id {
                                    Text(verbatim: option.id).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Text("A valid saved country and postal code are required").foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView("Loading Lineups…")
            }
        }
        .navigationTitle("Schedules Direct")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Lineups", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(denied || !isCurrent())
                    .accessibilityIdentifier("admin.livetv.guide.schedulesDirect.refreshLineups")
            }
        }
        .task(id: revision) { await load() }
    }

    private func load() async {
        guard isCurrent() else { return }
        lineups = nil
        failure = nil
        do {
            let loaded = try await client.jellyfinSchedulesDirectLineups(for: provider, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            lineups = loaded
        } catch is CancellationError {
            return
        } catch AdministrationConfigurationError.changed {
            guard !Task.isCancelled, isCurrent() else { return }
            failure = "Guide provider changed on the server"
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            denied = administrationLiveTVAccessDenied(error)
            failure = "Could not load Schedules Direct lineups"
        }
    }
}
