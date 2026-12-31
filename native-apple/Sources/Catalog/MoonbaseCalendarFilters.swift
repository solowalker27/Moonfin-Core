#if os(iOS)
import CoreFoundation
import Foundation

struct MoonbaseCalendarFilters: Equatable {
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
struct MoonbaseCalendarFilterImport {
    struct Selection {
        let filters: MoonbaseCalendarFilters
        let authorizedLibraries: Set<String>
    }

    private struct Snapshot: Equatable {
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
            initial = try Snapshot(json: await read(.settings, whileCurrent: whileCurrent))
        } catch MediaServerError.http(404) {
            return nil
        }
        let filters = initial.effective
        guard !filters.isEmpty else { return nil }
        let resolved = try MoonbaseCalendarFilters(json: await read(.resolved(.mobile), whileCurrent: whileCurrent))
        guard filters.inheriting(resolved) == resolved else { throw MediaServerError.invalidResponse }

        var authorized = Set<String>()
        if let selected = filters.libraryIDs, !selected.isEmpty {
            try checkScope(whileCurrent)
            let views = try await server.page(.latestLibraries, timeout: 10)
            try checkScope(whileCurrent)
            authorized = Set(ReleaseCalendarLibrarySelection.eligible(views.items).map(\.id))
            guard selected.isSubset(of: authorized) else { throw MediaServerError.invalidResponse }
        }

        let current = try Snapshot(json: await read(.settings, whileCurrent: whileCurrent))
        guard initial == current else { throw MediaServerError.invalidResponse }
        return Selection(filters: filters, authorizedLibraries: authorized)
    }

    private func read(_ endpoint: MoonbaseHomeSettingsClient.Endpoint, whileCurrent: () -> Bool) async throws -> [String: Any] {
        try checkScope(whileCurrent)
        var request = try MoonbaseHomeSettingsClient(server: server).request(endpoint)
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
