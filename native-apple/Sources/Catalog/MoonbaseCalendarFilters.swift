#if os(iOS)
import CoreFoundation
import Foundation

struct MoonbaseCalendarFilters: Codable, Equatable {
    var showsMovies: Bool?
    var showsEpisodes: Bool?
    var showsSpecials: Bool?
    var libraryIDs: Set<String>?

    private init(movies: Bool?, episodes: Bool?, specials: Bool?, libraries: Set<String>?) {
        showsMovies = movies
        showsEpisodes = episodes
        showsSpecials = specials
        libraryIDs = libraries
    }

    init(_ options: ReleaseCalendarPreferences.Options) {
        self.init(movies: options.showsMovies, episodes: options.showsEpisodes,
                  specials: options.showsSpecials, libraries: options.libraryIDs)
    }

    init(json: [String: Any] = [:]) throws {
        func boolean(_ key: String) throws -> Bool? {
            try Self.field(key, in: json) {
                guard let number = $0 as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                return number.boolValue
            }
        }
        showsMovies = try boolean("calendarShowMovies")
        showsEpisodes = try boolean("calendarShowEpisodes")
        showsSpecials = try boolean("calendarShowSpecials")
        libraryIDs = try Self.field("calendarLibraryIds", in: json) { value in
            guard let ids = value as? [String], ids.allSatisfy({
                !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }) else { return nil }
            return Set(ids)
        }
    }

    var isEmpty: Bool { showsMovies == nil && showsEpisodes == nil && showsSpecials == nil && libraryIDs == nil }

    func inheriting(_ fallback: Self) -> Self {
        .init(movies: showsMovies ?? fallback.showsMovies, episodes: showsEpisodes ?? fallback.showsEpisodes,
              specials: showsSpecials ?? fallback.showsSpecials, libraries: libraryIDs ?? fallback.libraryIDs)
    }

    var wire: [String: Any] {
        var fields: [String: Any] = [:]
        fields["calendarShowMovies"] = showsMovies
        fields["calendarShowEpisodes"] = showsEpisodes
        fields["calendarShowSpecials"] = showsSpecials
        fields["calendarLibraryIds"] = libraryIDs?.sorted()
        return fields
    }

    func changes(comparedWith remote: Self) -> Self {
        let effective = remote.inheriting(Self(ReleaseCalendarPreferences.Options()))
        return .init(movies: showsMovies == effective.showsMovies ? nil : showsMovies,
                     episodes: showsEpisodes == effective.showsEpisodes ? nil : showsEpisodes,
                     specials: showsSpecials == effective.showsSpecials ? nil : showsSpecials,
                     libraries: libraryIDs == effective.libraryIDs ? nil : libraryIDs)
    }

    func contains(_ patch: Self) -> Bool { patch.inheriting(self) == self }

    func contradicts(_ patch: Self, since original: Self) -> Bool {
        func changed<Value: Equatable>(_ saved: Value?, _ desired: Value?, _ before: Value?) -> Bool {
            desired != nil && saved != desired && saved != before
        }
        return changed(showsMovies, patch.showsMovies, original.showsMovies)
            || changed(showsEpisodes, patch.showsEpisodes, original.showsEpisodes)
            || changed(showsSpecials, patch.showsSpecials, original.showsSpecials)
            || changed(libraryIDs, patch.libraryIDs, original.libraryIDs)
    }

    func applying(to local: ReleaseCalendarPreferences.Options, authorizedLibraries: Set<String>)
        throws -> ReleaseCalendarPreferences.Options {
        guard libraryIDs?.isSubset(of: authorizedLibraries) != false else { throw MediaServerError.invalidResponse }
        var preferences = local
        preferences.showsMovies = showsMovies ?? preferences.showsMovies
        preferences.showsEpisodes = showsEpisodes ?? preferences.showsEpisodes
        preferences.showsSpecials = showsSpecials ?? preferences.showsSpecials
        preferences.libraryIDs = libraryIDs ?? preferences.libraryIDs
        return preferences
    }

    fileprivate static func field<T>(_ name: String, in json: [String: Any], cast: (Any) -> T?) throws -> T? {
        let keys = json.keys.filter { $0.caseInsensitiveCompare(name) == .orderedSame }
        guard keys.count <= 1 else { throw MediaServerError.invalidResponse }
        guard let key = keys.first, let value = json[key], !(value is NSNull) else { return nil }
        guard let typed = cast(value) else { throw MediaServerError.invalidResponse }
        return typed
    }
}

@MainActor
struct MoonbaseCalendarFilterSync {
    struct Selection {
        let filters: MoonbaseCalendarFilters
        let authorizedLibraries: Set<String>
    }

    struct Review: Equatable {
        let local: MoonbaseCalendarFilters
        let patch: MoonbaseCalendarFilters
        let libraryNames: [String]
        fileprivate let snapshot: Snapshot
    }

    struct Pending: Codable, Equatable {
        enum Verification: Equatable { case confirmed, reviewAgain, uncertain }

        let patch: MoonbaseCalendarFilters
        let reviewedMobile: MoonbaseCalendarFilters
        let reviewedRevision: Int64
        var explicitlyRefused = false

        func verification(revision: Int64, mobile: MoonbaseCalendarFilters, effective: MoonbaseCalendarFilters) -> Verification {
            if mobile.contains(patch), effective.contains(patch) { return .confirmed }
            if explicitlyRefused || (revision > reviewedRevision && mobile.contradicts(patch, since: reviewedMobile)) {
                return .reviewAgain
            }
            return .uncertain
        }
    }

    enum PublishError: Error { case refused }

    fileprivate struct Snapshot: Equatable {
        let revision: Int64
        let global: MoonbaseCalendarFilters
        let mobile: MoonbaseCalendarFilters

        init(json: [String: Any]) throws {
            guard let revision = MoonbaseHomeJSON.positiveRevision(in: json) else { throw MediaServerError.invalidResponse }
            self.revision = revision
            func profile(_ key: String) throws -> MoonbaseCalendarFilters {
                let values = try MoonbaseCalendarFilters.field(key, in: json) { $0 as? [String: Any] }
                return try MoonbaseCalendarFilters(json: values ?? [:])
            }
            global = try profile("global")
            mobile = try profile("mobile")
        }

        var effective: MoonbaseCalendarFilters { mobile.inheriting(global) }
    }

    let server: MediaServer

    func supportsSync(whileCurrent: () -> Bool) async throws -> Bool {
        let status = try await read(.ping, whileCurrent: whileCurrent)
        return MoonbaseHomeJSON.boolean("installed", in: status) == true
            && MoonbaseHomeJSON.boolean("settingsSyncEnabled", in: status) == true
    }

    func selection(whileCurrent: () -> Bool) async throws -> Selection? {
        let initial: Snapshot
        do {
            initial = try await raw(whileCurrent: whileCurrent)
        } catch MediaServerError.http(404) {
            return nil
        }
        let filters = initial.effective
        guard !filters.isEmpty else { return nil }
        let libraries = try await confirm(initial, libraries: filters.libraryIDs, whileCurrent: whileCurrent)
        return Selection(filters: filters, authorizedLibraries: Set(libraries.map(\.id)))
    }

    func review(local: MoonbaseCalendarFilters, whileCurrent: () -> Bool) async throws -> Review? {
        let snapshot = try await raw(whileCurrent: whileCurrent)
        let patch = local.changes(comparedWith: snapshot.effective)
        let libraries = try await confirm(snapshot, libraries: patch.isEmpty ? nil : local.libraryIDs,
                                          whileCurrent: whileCurrent)
        guard !patch.isEmpty else { return nil }
        let reviewedNames = patch.libraryIDs == nil ? [] : libraries.map(\.name).sorted()
        return Review(local: local, patch: patch, libraryNames: reviewedNames, snapshot: snapshot)
    }

    func publish(_ review: Review, whileCurrent: () -> Bool, willSubmit: (Pending) throws -> Void) async throws {
        let current = try await raw(whileCurrent: whileCurrent)
        guard current == review.snapshot else { throw MediaServerError.invalidResponse }
        _ = try await confirm(current, libraries: review.local.libraryIDs, whileCurrent: whileCurrent)
        let body = try JSONSerialization.data(withJSONObject: [
            "profile": review.patch.wire, "clientId": "moonfin-native-apple"
        ])
        let request = try server.request(path: ["Moonfin", "Settings", "Profile", "mobile"], method: "POST", body: body)
        try checkScope(whileCurrent)
        try willSubmit(.init(patch: review.patch, reviewedMobile: current.mobile, reviewedRevision: current.revision))
        let response: [String: Any]
        do {
            response = try await receive(request, whileCurrent: whileCurrent)
        } catch MediaServerError.http(let status) where [400, 401, 403, 404, 422].contains(status) {
            throw PublishError.refused
        }
        guard MoonbaseHomeJSON.boolean("success", in: response) == true else { throw MediaServerError.invalidResponse }
    }

    func verify(_ pending: Pending, whileCurrent: () -> Bool) async throws -> Pending.Verification {
        let snapshot = try await raw(whileCurrent: whileCurrent)
        _ = try await confirm(snapshot, libraries: nil, whileCurrent: whileCurrent)
        return pending.verification(revision: snapshot.revision, mobile: snapshot.mobile, effective: snapshot.effective)
    }

    private func raw(whileCurrent: () -> Bool) async throws -> Snapshot {
        try Snapshot(json: await read(.settings, whileCurrent: whileCurrent))
    }

    private func confirm(_ snapshot: Snapshot, libraries: Set<String>?, whileCurrent: () -> Bool) async throws -> [MediaItem] {
        let resolved = try MoonbaseCalendarFilters(json: await read(.resolved(.mobile), whileCurrent: whileCurrent))
        guard snapshot.effective.inheriting(resolved) == resolved else { throw MediaServerError.invalidResponse }
        var authorized: [MediaItem] = []
        if let libraries, !libraries.isEmpty {
            try checkScope(whileCurrent)
            let views = try await server.page(.latestLibraries, timeout: 10)
            try checkScope(whileCurrent)
            authorized = ReleaseCalendarLibrarySelection.eligible(views.items).filter { libraries.contains($0.id) }
            guard Set(authorized.map(\.id)) == libraries else { throw MediaServerError.invalidResponse }
        }
        guard snapshot == (try await raw(whileCurrent: whileCurrent)) else { throw MediaServerError.invalidResponse }
        return authorized
    }

    private func read(_ endpoint: MoonbaseHomeSettingsClient.Endpoint, whileCurrent: () -> Bool) async throws -> [String: Any] {
        try await receive(MoonbaseHomeSettingsClient(server: server).request(endpoint), whileCurrent: whileCurrent)
    }

    private func receive(_ prepared: URLRequest, whileCurrent: () -> Bool) async throws -> [String: Any] {
        try checkScope(whileCurrent)
        var request = prepared
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, server.session.baseURL) else { throw MediaServerError.invalidURL }
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        try checkScope(whileCurrent)
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                        limit: 4 * 1_024 * 1_024, oversizedError: MediaServerError.invalidResponse)
        try checkScope(whileCurrent)
        return try MoonbaseHomeJSON.object(data)
    }

    private func checkScope(_ whileCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty else {
            throw MediaServerError.http(403)
        }
    }
}
#endif
