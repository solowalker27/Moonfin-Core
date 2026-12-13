import CoreFoundation
import Foundation

enum MoonbaseHomeDeviceProfile: String {
    case mobile, tv

    static var current: Self {
        #if os(tvOS)
        .tv
        #else
        .mobile
        #endif
    }
}

struct MoonbaseHomeLayoutSnapshot: Equatable {
    let profile: MoonbaseHomeDeviceProfile
    let revision: Int64?
    let sections: MoonbaseHomeSections?
    let seasonal: MoonbaseSeasonalPreferences

    init(envelope: Data, profile: MoonbaseHomeDeviceProfile) throws {
        self.profile = profile
        let settings = try MoonbaseHomeJSON.object(envelope)
        revision = MoonbaseHomeJSON.value("lastUpdated", in: settings) as? Int64
        let device = MoonbaseHomeJSON.value(profile.rawValue, in: settings) as? [String: Any]
        sections = try device.flatMap { try MoonbaseHomeSections.fromProfile($0) }
        seasonal = try MoonbaseSeasonalPreferences.fromProfile(device ?? [:])
    }

    func matchesRevision(of current: Self) -> Bool {
        guard let revision, revision > 0, let sections else { return false }
        return profile == current.profile && revision == current.revision && sections == current.sections
    }
}

struct MoonbaseHomeSections: Equatable, Sendable {
    struct ImportedRow {
        let row: ExternalHomeRow
        let enabled: Bool
    }

    struct Append {
        let layout: MoonbaseHomeSections
        let added: [String]
    }

    private let bytes: Data

    private init(_ sections: [[String: Any]]) throws {
        bytes = try JSONSerialization.data(withJSONObject: sections, options: [.sortedKeys])
    }

    fileprivate static func fromProfile(_ profile: [String: Any]) throws -> Self? {
        let raw = MoonbaseHomeJSON.value("homeSections", in: profile)
        guard let items = raw as? [[String: Any]] else { return nil }
        return try Self(items)
    }

    fileprivate func items() throws -> [[String: Any]] {
        guard let items = try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]] else {
            throw MediaServerError.invalidResponse
        }
        return items
    }

    func importedRows() throws -> [ImportedRow] {
        try items().enumerated().sorted { left, right in
            let a = MoonbaseHomeJSON.value("order", in: left.element) as? Int ?? left.offset
            let b = MoonbaseHomeJSON.value("order", in: right.element) as? Int ?? right.offset
            return a == b ? left.offset < right.offset : a < b
        }.compactMap { Self.imported($0.element) }
    }

    func appending(_ rows: [ExternalHomeRow], enabled: (ExternalHomeRow) -> Bool) throws -> Append? {
        var all = try items()
        var ids = Set(all.compactMap(Self.sectionID).map { $0.lowercased() })
        var order = max(all.count - 1, all.compactMap { MoonbaseHomeJSON.value("order", in: $0) as? Int }.max() ?? -1)
        var added: [String] = []
        for row in rows where row.linkedMoonbaseSectionID == nil {
            let id = row.moonbaseSectionID
            guard ids.insert(id.lowercased()).inserted else { continue }
            guard order < Int.max else { throw MediaServerError.invalidResponse }
            order += 1
            all.append(try Self.section(row, enabled: enabled(row), order: order))
            added.append(id)
        }
        guard !added.isEmpty else { return nil }
        return try Append(layout: Self(all), added: added)
    }

    fileprivate func contains(_ ids: [String]) throws -> Bool {
        let present = Set(try items().compactMap(Self.sectionID).map { $0.lowercased() })
        return ids.allSatisfy { present.contains($0.lowercased()) }
    }

    func seasonalVisibility() throws -> Bool? {
        try items().first(where: Self.isSeasonal).flatMap { MoonbaseHomeJSON.boolean("enabled", in: $0) }
    }

    func updatingSeasonalVisibility(_ enabled: Bool) throws -> Self? {
        var all = try items()
        guard let index = all.firstIndex(where: Self.isSeasonal),
              MoonbaseHomeJSON.boolean("enabled", in: all[index]) != enabled else { return nil }
        let key = all[index].keys.first { $0.caseInsensitiveCompare("enabled") == .orderedSame } ?? "enabled"
        all[index][key] = enabled
        return try Self(all)
    }

    private static func isSeasonal(_ row: [String: Any]) -> Bool {
        let kind = MoonbaseHomeJSON.text("kind", in: row)?.lowercased() ?? "builtin"
        return kind == "builtin" && MoonbaseHomeJSON.text("type", in: row)?.lowercased() == "seasonal"
    }

    private static func sectionID(_ section: [String: Any]) -> String? {
        guard MoonbaseHomeJSON.text("kind", in: section)?.lowercased() == "plugindynamic",
              MoonbaseHomeJSON.text("pluginSource", in: section)?.lowercased() == "custom" else { return nil }
        return MoonbaseHomeJSON.text("pluginSection", in: section)
    }

    private static func section(_ row: ExternalHomeRow, enabled: Bool, order: Int) throws -> [String: Any] {
        let definition: [String: Any] = [
            "source": row.kind.source.rawValue,
            "type": row.kind.requestType,
            "params": row.parameters,
            "sort_by": row.sort == .original ? "none" : row.sort.rawValue,
            "sort_order": row.order == .ascending ? "asc" : "desc",
            "show_user_ratings": row.showsUserRatings
        ]
        let bytes = try JSONSerialization.data(withJSONObject: definition, options: [.sortedKeys])
        return [
            "kind": "pluginDynamic", "type": "none", "pluginSource": "custom", "serverId": "custom",
            "pluginSection": row.moonbaseSectionID, "pluginDisplayText": row.title,
            "pluginAdditionalData": String(decoding: bytes, as: UTF8.self), "enabled": enabled, "order": order
        ]
    }

    private static func imported(_ section: [String: Any]) -> ImportedRow? {
        guard let id = sectionID(section),
              let title = MoonbaseHomeJSON.text("pluginDisplayText", in: section),
              let additional = MoonbaseHomeJSON.text("pluginAdditionalData", in: section),
              let definition = try? MoonbaseHomeJSON.object(Data(additional.utf8)),
              let source = MoonbaseHomeJSON.text("source", in: definition),
              let type = MoonbaseHomeJSON.text("type", in: definition),
              let kind = ExternalHomeRow.Kind.allCases.first(where: { $0.source.rawValue == source && $0.requestType == type }),
              let parameters = MoonbaseHomeJSON.value("params", in: definition) as? [String: String] else { return nil }
        let sort = MoonbaseHomeJSON.text("sort_by", in: definition).flatMap(ExternalHomeRow.Sort.init(rawValue:)) ?? .original
        let order: ExternalHomeRow.Order = MoonbaseHomeJSON.text("sort_order", in: definition) == "asc" ? .ascending : .descending
        let raw = ExternalHomeRow(id: UUID(), title: title, kind: kind, parameters: parameters, sort: sort, order: order,
                                  showsUserRatings: MoonbaseHomeJSON.value("show_user_ratings", in: definition) as? Bool == true)
        // Reapply the same provider-domain and identifier validation used by
        // the editor before accepting settings authored on another client.
        guard var validated = try? ExternalHomeRow.Draft(raw).row(id: raw.id) else { return nil }
        validated.linkedMoonbaseSectionID = id
        return ImportedRow(row: validated, enabled: MoonbaseHomeJSON.value("enabled", in: section) as? Bool ?? true)
    }
}

struct MoonbaseSeasonalPreferences: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var country: String? = nil
    var allYear: Bool? = nil
    var hiddenHolidays: Set<String>? = nil

    var isEmpty: Bool { self == Self() }

    fileprivate var fields: [String: Any] {
        var fields: [String: Any] = [:]
        fields["seasonalRowEnabled"] = enabled
        fields["seasonalRowCountry"] = country
        fields["seasonalRowAllYear"] = allYear
        fields["seasonalRowHiddenHolidays"] = hiddenHolidays?.sorted()
        return fields
    }

    static func fromProfile(_ profile: [String: Any]) throws -> Self {
        let sections = try MoonbaseHomeSections.fromProfile(profile)
        let hidden = MoonbaseHomeJSON.value("seasonalRowHiddenHolidays", in: profile) as? [Any]
        let rawCountry = MoonbaseHomeJSON.text("seasonalRowCountry", in: profile)?.lowercased()
        let country = switch rawCountry {
        case "auto", "other": rawCountry
        default: SeasonalHomePreferences.countryCode(rawCountry)
        }
        return try Self(enabled: sections?.seasonalVisibility() ?? MoonbaseHomeJSON.boolean("seasonalRowEnabled", in: profile),
                        country: country, allYear: MoonbaseHomeJSON.boolean("seasonalRowAllYear", in: profile),
                        hiddenHolidays: hidden.map { Set($0.compactMap { $0 as? String }) })
    }

    func updating(_ changes: Self) -> Self {
        Self(enabled: changes.enabled ?? enabled, country: changes.country ?? country,
             allYear: changes.allYear ?? allYear, hiddenHolidays: changes.hiddenHolidays ?? hiddenHolidays)
    }
}

struct MoonbaseHomeSettingsClient {
    enum Endpoint {
        case settings, resolved(MoonbaseHomeDeviceProfile), publish(MoonbaseHomeDeviceProfile, MoonbaseHomeSections)
        case publishRowImages(MoonbaseHomeDeviceProfile, MoonbaseHomeRowImages)
        case publishRatingSources(MoonbaseHomeDeviceProfile, [NativeMediaBarRatingSource])
        case publishSeasonalPreferences(MoonbaseHomeDeviceProfile, MoonbaseSeasonalPreferences, MoonbaseHomeSections?)
    }

    struct Receipt {
        let incoming: [MoonbaseHomeSections.ImportedRow]
        let published: Int
        var deferred = false
    }

    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    private var connection: MoonbaseFeatureConnection { .init(server: server, companion: companion) }

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        guard !server.session.token.isEmpty else { throw MediaServerError.http(401) }
        var request: URLRequest
        switch endpoint {
        case .settings:
            request = try connection.request(path: ["Moonfin", "Settings"])
        case .resolved(let profile):
            request = try connection.request(path: ["Moonfin", "Settings", "Resolved", profile.rawValue])
        case .publish(let profile, let sections):
            request = try profileRequest(profile, fields: ["homeSections": sections.items()])
        case .publishRowImages(let profile, let images):
            request = try profileRequest(profile, fields: [MoonbaseHomeRowImages.field: images.wire])
        case .publishRatingSources(let profile, let sources):
            request = try profileRequest(profile, fields: ["mediaBarMdblistRatingSources": sources.map(\.rawValue)])
        case .publishSeasonalPreferences(let profile, let preferences, let sections):
            var fields = preferences.fields
            fields["homeSections"] = try sections?.items()
            request = try profileRequest(profile, fields: fields)
        }
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func profileRequest(_ profile: MoonbaseHomeDeviceProfile, fields: [String: Any]) throws -> URLRequest {
        let body = try JSONSerialization.data(withJSONObject: ["profile": fields, "clientId": "moonfin-native-apple"])
        return try connection.request(path: ["Moonfin", "Settings", "Profile", profile.rawValue], method: "POST", body: body)
    }

    @MainActor
    func synchronizeSeasonalPreferences(profile: MoonbaseHomeDeviceProfile = .current,
                                        changes: MoonbaseSeasonalPreferences,
                                        canPublish: () -> Bool) async throws -> MoonbaseSeasonalPreferences {
        guard !changes.isEmpty else { return try await resolvedSeasonalPreferences(profile).preferences }
        let initial = try await snapshot(profile)
        let resolved = try await resolvedSeasonalPreferences(profile)
        let expected = resolved.preferences.updating(changes)
        if expected == resolved.preferences { return resolved.preferences }

        let sections = try changes.enabled.flatMap { enabled in
            try (initial?.sections ?? resolved.sections)?.updatingSeasonalVisibility(enabled)
        }
        guard initial.map({ ($0.revision ?? 0) > 0 }) != false,
              initial == (try await snapshot(profile)) else { throw MoonbaseHomeSyncError.changed }
        if sections != nil && initial?.sections == nil {
            guard resolved.sections == (try await resolvedSeasonalPreferences(profile).sections) else {
                throw MoonbaseHomeSyncError.changed
            }
        }
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        let reply = try MoonbaseHomeJSON.object(await connection.send(request(.publishSeasonalPreferences(profile, changes, sections))))
        guard MoonbaseHomeJSON.boolean("success", in: reply) == true else { throw MediaServerError.invalidResponse }
        let confirmed = try await resolvedSeasonalPreferences(profile).preferences
        guard confirmed.updating(changes) == confirmed else { throw MoonbaseHomeSyncError.unconfirmedSeasonal }
        return confirmed
    }

    private func resolvedSeasonalPreferences(_ profile: MoonbaseHomeDeviceProfile) async throws
        -> (preferences: MoonbaseSeasonalPreferences, sections: MoonbaseHomeSections?) {
        do {
            let raw = try MoonbaseHomeJSON.object(await connection.send(request(.resolved(profile))))
            return try (MoonbaseSeasonalPreferences.fromProfile(raw), MoonbaseHomeSections.fromProfile(raw))
        } catch MediaServerError.http(404) {
            return (.init(), nil)
        }
    }

    @MainActor
    func synchronizeRowImages(profile: MoonbaseHomeDeviceProfile = .current,
                              changes: [String: MoonbaseHomeRowImages.Change],
                              canPublish: () -> Bool) async throws -> MoonbaseHomeRowImages? {
        guard !changes.isEmpty else { return try await resolvedRowImages(profile) }
        let initial = try await rowImageSnapshot(profile)
        let resolved = try await resolvedRowImages(profile)
        let updated = (resolved ?? MoonbaseHomeRowImages(wire: "")).updating(changes)
        if updated.wire == (resolved?.wire ?? "") { return resolved }

        // Moonbase merges profile fields but writes the row image types as a whole.
        // Read again before saving and leave local choices pending if the document moved.
        guard initial.map({ ($0.revision ?? 0) > 0 }) != false,
              initial == (try await rowImageSnapshot(profile)) else {
            throw MoonbaseHomeSyncError.changed
        }
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        let response = try MoonbaseHomeJSON.object(await connection.send(request(.publishRowImages(profile, updated))))
        guard MoonbaseHomeJSON.value("success", in: response) as? Bool == true else { throw MediaServerError.invalidResponse }
        guard try await rowImageSnapshot(profile)?.device == updated else { throw MoonbaseHomeSyncError.unconfirmed }
        return updated
    }

    private func rowImageSnapshot(_ profile: MoonbaseHomeDeviceProfile) async throws -> MoonbaseHomeRowImageSnapshot? {
        do {
            return try MoonbaseHomeRowImageSnapshot(envelope: await connection.send(request(.settings)), profile: profile)
        } catch MediaServerError.http(404) {
            return nil
        }
    }

    private func resolvedRowImages(_ profile: MoonbaseHomeDeviceProfile) async throws -> MoonbaseHomeRowImages? {
        do {
            return try MoonbaseHomeRowImages.fromProfile(MoonbaseHomeJSON.object(
                await connection.send(request(.resolved(profile)))
            ))
        } catch MediaServerError.http(404) {
            return nil
        }
    }

    func synchronize(profile: MoonbaseHomeDeviceProfile = .current, layout: HomeLayout) async throws -> Receipt {
        let accountID = server.session.accountID
        let rows = layout.externalRows(accountID: accountID)
        let unlinked = rows.filter { $0.linkedMoonbaseSectionID == nil }
        guard !unlinked.isEmpty else { return try await Receipt(incoming: resolved(profile), published: 0) }
        guard let initial = try await snapshot(profile), let revision = initial.revision, revision > 0,
              let remote = initial.sections else {
            return try await Receipt(incoming: resolved(profile), published: 0, deferred: true)
        }

        let orderedIDs = layout.rows(defaults: unlinked.map { $0.chart.homeRowID }, accountID: accountID)
        let ordered = orderedIDs.compactMap { id in unlinked.first { $0.chart.homeRowID == id } }
        guard let append = try remote.appending(ordered, enabled: {
            layout.isEnabled(row: $0.chart.homeRowID, accountID: accountID)
        }) else {
            return try await Receipt(incoming: resolved(profile), published: 0)
        }

        // Moonbase merges fields but replaces this array. The envelope
        // revision is metadata, so recheck the complete layout before POST.
        guard let current = try await snapshot(profile), initial.matchesRevision(of: current) else {
            throw MoonbaseHomeSyncError.changed
        }
        try Task.checkCancellation()
        let response = try MoonbaseHomeJSON.object(await connection.send(request(.publish(profile, append.layout))))
        guard MoonbaseHomeJSON.value("success", in: response) as? Bool == true else { throw MediaServerError.invalidResponse }
        guard let written = try await snapshot(profile)?.sections, try written.contains(append.added) else {
            throw MoonbaseHomeSyncError.unconfirmed
        }
        return try Receipt(incoming: written.importedRows(), published: append.added.count)
    }

    private func snapshot(_ profile: MoonbaseHomeDeviceProfile) async throws -> MoonbaseHomeLayoutSnapshot? {
        do {
            return try MoonbaseHomeLayoutSnapshot(envelope: await connection.send(request(.settings)), profile: profile)
        } catch MediaServerError.http(404) {
            return nil
        }
    }

    private func resolved(_ profile: MoonbaseHomeDeviceProfile) async throws -> [MoonbaseHomeSections.ImportedRow] {
        do {
            let raw = try MoonbaseHomeJSON.object(await connection.send(request(.resolved(profile))))
            return try MoonbaseHomeSections.fromProfile(raw)?.importedRows() ?? []
        } catch MediaServerError.http(404) {
            return []
        }
    }
}

private enum MoonbaseHomeSyncError: LocalizedError {
    case changed, unconfirmed, unconfirmedSeasonal

    var errorDescription: String? {
        switch self {
        case .changed: "The server’s Home layout changed during sync. Try again to use its latest layout."
        case .unconfirmed: "Moonbase couldn’t confirm the new rows. Sync again to check its current layout."
        case .unconfirmedSeasonal: "Moonbase couldn’t confirm the seasonal settings."
        }
    }
}

enum MoonbaseHomeJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return object
    }

    static func value(_ key: String, in object: [String: Any]) -> Any? {
        object[key] ?? object.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    static func text(_ key: String, in object: [String: Any]) -> String? {
        guard let token = value(key, in: object) as? String else { return nil }
        let stripped = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    static func boolean(_ key: String, in object: [String: Any]) -> Bool? {
        guard let number = value(key, in: object) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
