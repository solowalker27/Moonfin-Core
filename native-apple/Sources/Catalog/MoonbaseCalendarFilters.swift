#if os(iOS)
import CoreFoundation
import Foundation

struct MoonbaseCalendarPresentation: Codable, Equatable {
    var showsNavigation: Bool?
    var weekStart: ReleaseCalendarWeekStart?
    var showsBadges: Bool?
    var colorMode: ReleaseCalendarColorMode?
    var artwork: ReleaseCalendarArtworkStyle?
    var selection: ReleaseCalendarSelectionAction?
    var offersRequests: Bool?
    var offersReminders: Bool?

    var wire: [String: Any] {
        var fields: [String: Any] = [:]
        fields["showCalendarButton"] = showsNavigation
        fields["calendarWeekStart"] = weekStart?.rawValue
        fields["calendarShowBadges"] = showsBadges
        fields["calendarColorBy"] = colorMode?.rawValue
        fields["calendarImageType"] = artwork?.rawValue
        fields["calendarSelectAction"] = selection?.rawValue
        fields["calendarRequestButton"] = offersRequests
        fields["calendarReminders"] = offersReminders
        return fields
    }

    func inheriting(_ fallback: Self) -> Self {
        .init(showsNavigation: showsNavigation ?? fallback.showsNavigation, weekStart: weekStart ?? fallback.weekStart,
              showsBadges: showsBadges ?? fallback.showsBadges, colorMode: colorMode ?? fallback.colorMode,
              artwork: artwork ?? fallback.artwork, selection: selection ?? fallback.selection,
              offersRequests: offersRequests ?? fallback.offersRequests, offersReminders: offersReminders ?? fallback.offersReminders)
    }

    func changes(comparedWith effective: Self) -> Self {
        .init(showsNavigation: showsNavigation == effective.showsNavigation ? nil : showsNavigation,
              weekStart: weekStart == effective.weekStart ? nil : weekStart,
              showsBadges: showsBadges == effective.showsBadges ? nil : showsBadges,
              colorMode: colorMode == effective.colorMode ? nil : colorMode,
              artwork: artwork == effective.artwork ? nil : artwork,
              selection: selection == effective.selection ? nil : selection,
              offersRequests: offersRequests == effective.offersRequests ? nil : offersRequests,
              offersReminders: offersReminders == effective.offersReminders ? nil : offersReminders)
    }

    func contradicts(_ patch: Self, since original: Self) -> Bool {
        func changed<Value: Equatable>(_ saved: Value?, _ desired: Value?, _ before: Value?) -> Bool {
            desired != nil && saved != desired && saved != before
        }
        return changed(showsNavigation, patch.showsNavigation, original.showsNavigation)
            || changed(weekStart, patch.weekStart, original.weekStart)
            || changed(showsBadges, patch.showsBadges, original.showsBadges)
            || changed(colorMode, patch.colorMode, original.colorMode)
            || changed(artwork, patch.artwork, original.artwork)
            || changed(selection, patch.selection, original.selection)
            || changed(offersRequests, patch.offersRequests, original.offersRequests)
            || changed(offersReminders, patch.offersReminders, original.offersReminders)
    }

    func apply(to options: inout ReleaseCalendarPreferences.Options) {
        options.showsNavigation = showsNavigation ?? options.showsNavigation
        options.weekStart = weekStart ?? options.weekStart
        options.showsBadges = showsBadges ?? options.showsBadges
        options.colorMode = colorMode ?? options.colorMode
        options.countdownArtwork = artwork ?? options.countdownArtwork
        options.selectionAction = selection ?? options.selectionAction
        options.offersRequests = offersRequests ?? options.offersRequests
        options.offersReminders = offersReminders ?? options.offersReminders
    }
}

fileprivate extension MoonbaseCalendarPresentation {
    init(_ options: ReleaseCalendarPreferences.Options) {
        self.init(showsNavigation: options.showsNavigation, weekStart: options.weekStart, showsBadges: options.showsBadges,
                  colorMode: options.colorMode, artwork: options.countdownArtwork, selection: options.selectionAction,
                  offersRequests: options.offersRequests, offersReminders: options.offersReminders)
    }

    init(json: [String: Any]) throws {
        func choice<Value: RawRepresentable>(_ key: String) throws -> Value? where Value.RawValue == String {
            try MoonbaseCalendarFilters.field(key, in: json) { ($0 as? String).flatMap(Value.init(rawValue:)) }
        }
        self.init(showsNavigation: try MoonbaseCalendarFilters.boolean("showCalendarButton", in: json),
                  weekStart: try choice("calendarWeekStart"),
                  showsBadges: try MoonbaseCalendarFilters.boolean("calendarShowBadges", in: json),
                  colorMode: try choice("calendarColorBy"),
                  artwork: try choice("calendarImageType"),
                  selection: try choice("calendarSelectAction"),
                  offersRequests: try MoonbaseCalendarFilters.boolean("calendarRequestButton", in: json),
                  offersReminders: try MoonbaseCalendarFilters.boolean("calendarReminders", in: json))
    }
}

struct MoonbaseUpcomingReleases: Codable, Equatable {
    enum Field: String, CaseIterable, Codable, Identifiable {
        case cinema = "radarrCalendarShowCinema"
        case digital = "radarrCalendarShowDigital"
        case physical = "radarrCalendarShowPhysical"
        case movieDates = "radarrCalendarShowDate"
        case episodeDates = "sonarrCalendarShowDate"
        case episodeNumbers = "sonarrCalendarShowEpisodeInfo"
        case hideDownloadedMovies = "radarrCalendarHideDownloaded"
        case hideDownloadedShows = "sonarrCalendarHideDownloaded"
        case seeAll = "calendarRowSeeAll"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .cinema: ReleaseCalendarEntry.Release.cinema.title
            case .digital: ReleaseCalendarEntry.Release.digital.title
            case .physical: ReleaseCalendarEntry.Release.physical.title
            case .movieDates: "Show Movie Release Dates"
            case .episodeDates: "Show Episode Air Dates"
            case .episodeNumbers: "Show Episode Numbers"
            case .hideDownloadedMovies: "Hide Downloaded Movies"
            case .hideDownloadedShows: "Hide Downloaded Episodes"
            case .seeAll: "See All card"
            }
        }

        private enum Option {
            case format(ReleaseCalendarEntry.Release)
            case toggle(WritableKeyPath<HomeReleaseCalendarOptions, Bool>)
        }

        private var option: Option {
            switch self {
            case .cinema: .format(.cinema)
            case .digital: .format(.digital)
            case .physical: .format(.physical)
            case .movieDates: .toggle(\.showMovieDates)
            case .episodeDates: .toggle(\.showEpisodeDates)
            case .episodeNumbers: .toggle(\.showEpisodeNumbers)
            case .hideDownloadedMovies: .toggle(\.hideDownloadedMovies)
            case .hideDownloadedShows: .toggle(\.hideDownloadedShows)
            case .seeAll: .toggle(\.showsSeeAllCard)
            }
        }

        func value(in options: HomeReleaseCalendarOptions) -> Bool {
            switch option {
            case .format(let release): options.releases.contains(release)
            case .toggle(let keyPath): options[keyPath: keyPath]
            }
        }

        func set(_ value: Bool, in options: inout HomeReleaseCalendarOptions) {
            switch option {
            case .format(let release):
                if value { options.releases.insert(release) } else { options.releases.remove(release) }
            case .toggle(let keyPath):
                options[keyPath: keyPath] = value
            }
        }
    }

    private var values: [Field: Bool]

    fileprivate init(_ values: [Field: Bool] = [:]) { self.values = values }

    fileprivate init(_ options: HomeReleaseCalendarOptions) {
        values = Dictionary(uniqueKeysWithValues: Field.allCases.map { ($0, $0.value(in: options)) })
    }

    fileprivate init(json: [String: Any]) throws {
        values = [:]
        for field in Field.allCases {
            values[field] = try MoonbaseCalendarFilters.boolean(field.rawValue, in: json)
        }
    }

    subscript(_ field: Field) -> Bool? { values[field] }

    var wire: [String: Any] { Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) }) }

    func inheriting(_ fallback: Self) -> Self {
        .init(fallback.values.merging(values) { _, override in override })
    }

    func changes(comparedWith effective: Self) -> Self {
        .init(values.filter { effective.values[$0.key] != $0.value })
    }

    func contradicts(_ patch: Self, since original: Self) -> Bool {
        patch.values.contains { field, desired in
            values[field] != desired && values[field] != original.values[field]
        }
    }

    func applying(to local: HomeReleaseCalendarOptions) -> HomeReleaseCalendarOptions {
        var options = local
        for (field, value) in values { field.set(value, in: &options) }
        return options
    }
}

struct MoonbaseUpcomingMerge: Codable, Equatable {
    static let field = "mergeRadarrSonarrCalendars"
    var enabled: Bool?
}

struct MoonbaseCalendarViewChoices: Codable, Equatable {
    var display: ReleaseCalendarDisplay?
    var scope: ReleaseCalendarScope?
    var spoilerSafe: Bool?
    var includeUnmonitored: Bool?

    var wire: [String: Any] {
        var fields: [String: Any] = [:]
        fields["calendarStyle"] = display?.rawValue
        fields["calendarScope"] = scope?.rawValue
        fields["calendarSpoilerSafe"] = spoilerSafe
        fields["calendarIncludeUnmonitored"] = includeUnmonitored
        return fields
    }

    func inheriting(_ fallback: Self) -> Self {
        .init(display: display ?? fallback.display, scope: scope ?? fallback.scope,
              spoilerSafe: spoilerSafe ?? fallback.spoilerSafe, includeUnmonitored: includeUnmonitored ?? fallback.includeUnmonitored)
    }

    func changes(comparedWith effective: Self) -> Self {
        .init(display: display == effective.display ? nil : display, scope: scope == effective.scope ? nil : scope,
              spoilerSafe: spoilerSafe == effective.spoilerSafe ? nil : spoilerSafe,
              includeUnmonitored: includeUnmonitored == effective.includeUnmonitored ? nil : includeUnmonitored)
    }

    func contradicts(_ patch: Self, since original: Self) -> Bool {
        func changed<Value: Equatable>(_ saved: Value?, _ desired: Value?, _ before: Value?) -> Bool {
            desired != nil && saved != desired && saved != before
        }
        return changed(display, patch.display, original.display) || changed(scope, patch.scope, original.scope)
            || changed(spoilerSafe, patch.spoilerSafe, original.spoilerSafe)
            || changed(includeUnmonitored, patch.includeUnmonitored, original.includeUnmonitored)
    }

    func applying(to local: ReleaseCalendarViewPreferences) -> ReleaseCalendarViewPreferences {
        .init(display: display ?? local.display, scope: scope ?? local.scope,
              spoilerSafe: spoilerSafe ?? local.spoilerSafe, includeUnmonitored: includeUnmonitored ?? local.includeUnmonitored)
    }
}

fileprivate extension MoonbaseCalendarViewChoices {
    init(_ options: ReleaseCalendarViewPreferences) {
        self.init(display: options.display == .month ? nil : options.display, scope: options.scope,
                  spoilerSafe: options.spoilerSafe, includeUnmonitored: options.includeUnmonitored)
    }

    init(json: [String: Any]) throws {
        let display: ReleaseCalendarDisplay? = try MoonbaseCalendarFilters.field("calendarStyle", in: json) {
            switch $0 as? String {
            case "agenda": .agenda
            case "countdown": .countdown
            default: nil
            }
        }
        let scope: ReleaseCalendarScope? = try MoonbaseCalendarFilters.field("calendarScope", in: json) {
            ($0 as? String).flatMap(ReleaseCalendarScope.init(rawValue:))
        }
        self.init(display: display, scope: scope,
                  spoilerSafe: try MoonbaseCalendarFilters.boolean("calendarSpoilerSafe", in: json),
                  includeUnmonitored: try MoonbaseCalendarFilters.boolean("calendarIncludeUnmonitored", in: json))
    }
}

struct MoonbaseUpcomingHomeRows: Codable, Equatable {
    private static let moviesField = "enableRadarrCalendar"
    private static let showsField = "enableSonarrCalendar"
    private static let sectionKeys: Set<String> = [
        "type", "kind", "enabled", "order", "serverId", "pluginSource",
        "pluginSection", "pluginAdditionalData", "pluginDisplayText",
    ]

    var movies: Bool?
    var shows: Bool?
    private var sections: Data?

    init(movies: Bool? = nil, shows: Bool? = nil) {
        self.movies = movies
        self.shows = shows
    }

    init(json: [String: Any]) throws {
        movies = try MoonbaseCalendarFilters.boolean(Self.moviesField, in: json)
        shows = try MoonbaseCalendarFilters.boolean(Self.showsField, in: json)
        if let rows = try MoonbaseCalendarFilters.field("homeSections", in: json, cast: { $0 as? [[String: Any]] }) {
            sections = try Self.encode(rows)
        }
    }

    private var sectionRecords: [[String: Any]]? {
        guard let sections else { return nil }
        return (try? JSONSerialization.jsonObject(with: sections)) as? [[String: Any]]
    }

    private static func encode(_ rows: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
    }

    private static func rowIndex(_ section: HomeReleaseSection, in rows: [[String: Any]]) throws -> Int? {
        let type = section == .movies ? "radarr_calendar" : "sonarr_calendar"
        let matches = try rows.indices.filter { index in
            let stored = try MoonbaseCalendarFilters.field("type", in: rows[index], cast: { $0 as? String })
            return stored == type
        }
        guard matches.count < 2 else { throw MediaServerError.invalidResponse }
        guard let index = matches.first else { return nil }
        let row = rows[index]
        let kind = try MoonbaseCalendarFilters.field("kind", in: row, cast: { $0 as? String })
        guard kind == nil || kind == "builtin",
              !Self.sectionKeys.subtracting(["type", "kind", "enabled", "order"]).contains(where: { field in
                  MoonbaseHomeJSON.value(field, in: row).map { !($0 is NSNull) } == true
              }) else { throw MediaServerError.invalidResponse }
        return index
    }

    var wire: [String: Any] {
        var fields: [String: Any] = [:]
        fields[Self.moviesField] = movies
        fields[Self.showsField] = shows
        fields["homeSections"] = sectionRecords
        return fields
    }

    func visible(_ section: HomeReleaseSection) -> Bool? {
        guard let rows = sectionRecords, !rows.isEmpty else { return section == .movies ? movies : shows }
        do {
            guard let index = try Self.rowIndex(section, in: rows) else { return nil }
            return try MoonbaseCalendarFilters.boolean("enabled", in: rows[index]) ?? true
        } catch {
            return nil
        }
    }

    func inheriting(_ fallback: Self) -> Self {
        var result = Self(movies: movies ?? fallback.movies, shows: shows ?? fallback.shows)
        result.sections = sections ?? fallback.sections
        return result
    }

    func patch(comparedWith remote: Self, owning mobile: Self) throws -> Self {
        guard let current = remote.sectionRecords, !current.isEmpty else {
            return .init(movies: movies == (remote.movies ?? false) ? nil : movies,
                         shows: shows == (remote.shows ?? false) ? nil : shows)
        }
        let movie = try Self.rowIndex(.movies, in: current)
        let show = try Self.rowIndex(.shows, in: current)
        var patch = Self()
        var rows = current
        if let movie, let movies, movies != (try MoonbaseCalendarFilters.boolean("enabled", in: current[movie]) ?? true) {
            patch.movies = movies
            rows[movie]["enabled"] = movies
        }
        if let show, let shows, shows != (try MoonbaseCalendarFilters.boolean("enabled", in: current[show]) ?? true) {
            patch.shows = shows
            rows[show]["enabled"] = shows
        }
        guard patch.movies != nil || patch.shows != nil else { return patch }
        guard mobile.sections == remote.sections,
              current.allSatisfy({ Set($0.keys).isSubset(of: Self.sectionKeys) }) else {
            throw MediaServerError.invalidResponse
        }
        patch.sections = try Self.encode(rows)
        return patch
    }

    func contradicts(_ patch: Self, since original: Self) -> Bool {
        func changed<Value: Equatable>(_ saved: Value?, _ desired: Value?, _ before: Value?) -> Bool {
            desired != nil && saved != desired && saved != before
        }
        return changed(movies, patch.movies, original.movies) || changed(shows, patch.shows, original.shows)
            || changed(sections, patch.sections, original.sections)
    }

    @discardableResult
    func apply(to layout: inout HomeLayout, accountID: String) -> Bool {
        var changed = false
        for section in HomeReleaseSection.allCases {
            if let enabled = visible(section), layout.isEnabled(row: section.id, accountID: accountID) != enabled {
                layout.setEnabled(enabled, row: section.id, accountID: accountID)
                changed = true
            }
        }
        return changed
    }
}

struct MoonbaseCalendarFilters: Codable, Equatable {
    enum Group: Equatable { case filters, presentation, upcoming, merge, views, homeRows }

    var showsMovies: Bool?
    var showsEpisodes: Bool?
    var showsSpecials: Bool?
    var libraryIDs: Set<String>?
    var presentation: MoonbaseCalendarPresentation?
    var upcomingReleases: MoonbaseUpcomingReleases?
    var upcomingMerge: MoonbaseUpcomingMerge?
    var calendarViews: MoonbaseCalendarViewChoices?
    var upcomingHomeRows: MoonbaseUpcomingHomeRows?

    var group: Group {
        if upcomingHomeRows != nil { return .homeRows }
        if calendarViews != nil { return .views }
        if upcomingMerge != nil { return .merge }
        if upcomingReleases != nil { return .upcoming }
        return presentation == nil ? .filters : .presentation
    }

    private init(movies: Bool? = nil, episodes: Bool? = nil, specials: Bool? = nil, libraries: Set<String>? = nil,
                 presentation: MoonbaseCalendarPresentation? = nil, upcoming: MoonbaseUpcomingReleases? = nil,
                 merge: MoonbaseUpcomingMerge? = nil, views: MoonbaseCalendarViewChoices? = nil,
                 homeRows: MoonbaseUpcomingHomeRows? = nil) {
        showsMovies = movies
        showsEpisodes = episodes
        showsSpecials = specials
        libraryIDs = libraries
        self.presentation = presentation
        upcomingReleases = upcoming
        upcomingMerge = merge
        calendarViews = views
        upcomingHomeRows = homeRows
    }

    init(_ options: ReleaseCalendarPreferences.Options, group: Group = .filters) {
        switch group {
        case .filters:
            self.init(movies: options.showsMovies, episodes: options.showsEpisodes,
                      specials: options.showsSpecials, libraries: options.libraryIDs)
        case .presentation:
            self.init(presentation: .init(options))
        case .upcoming:
            self.init(upcomingReleases: HomeReleaseCalendarOptions())
        case .merge:
            self.init(upcomingMergeEnabled: HomeReleaseCalendarOptions().merge)
        case .views:
            self.init(calendarViews: ReleaseCalendarViewPreferences())
        case .homeRows:
            self.init(upcomingHomeRows: .init())
        }
    }

    init(upcomingReleases: HomeReleaseCalendarOptions) {
        self.init(upcoming: .init(upcomingReleases))
    }

    init(upcomingMergeEnabled: Bool) {
        self.init(merge: .init(enabled: upcomingMergeEnabled))
    }

    init(calendarViews: ReleaseCalendarViewPreferences) {
        self.init(views: .init(calendarViews))
    }

    init(upcomingHomeRows: MoonbaseUpcomingHomeRows) {
        self.init(homeRows: upcomingHomeRows)
    }

    init(json: [String: Any] = [:], group: Group = .filters) throws {
        if group == .homeRows {
            self.init(homeRows: try .init(json: json))
            return
        }
        if group == .views {
            self.init(views: try .init(json: json))
            return
        }
        if group == .merge {
            self.init(merge: .init(enabled: try Self.boolean(MoonbaseUpcomingMerge.field, in: json)))
            return
        }
        if group == .upcoming {
            self.init(upcoming: try .init(json: json))
            return
        }
        if group == .presentation {
            self.init(presentation: try .init(json: json))
            return
        }
        let movies = try Self.boolean("calendarShowMovies", in: json)
        let episodes = try Self.boolean("calendarShowEpisodes", in: json)
        let specials = try Self.boolean("calendarShowSpecials", in: json)
        let libraries: Set<String>? = try Self.field("calendarLibraryIds", in: json) { value in
            guard let ids = value as? [String], ids.allSatisfy({
                !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }) else { return nil }
            return Set(ids)
        }
        self.init(movies: movies, episodes: episodes, specials: specials, libraries: libraries)
    }

    var isEmpty: Bool {
        if let upcomingHomeRows { return upcomingHomeRows.wire.isEmpty }
        if let calendarViews { return calendarViews.wire.isEmpty }
        if let upcomingMerge { return upcomingMerge.enabled == nil }
        if let upcomingReleases { return upcomingReleases.wire.isEmpty }
        if let presentation { return presentation.wire.isEmpty }
        return showsMovies == nil && showsEpisodes == nil && showsSpecials == nil && libraryIDs == nil
    }

    func inheriting(_ fallback: Self) -> Self {
        if let upcomingHomeRows {
            return .init(homeRows: upcomingHomeRows.inheriting(fallback.upcomingHomeRows ?? .init()))
        }
        if let calendarViews {
            return .init(views: calendarViews.inheriting(fallback.calendarViews ?? .init()))
        }
        if let upcomingMerge {
            return .init(merge: .init(enabled: upcomingMerge.enabled ?? fallback.upcomingMerge?.enabled))
        }
        if let upcomingReleases {
            return .init(upcoming: upcomingReleases.inheriting(fallback.upcomingReleases ?? .init()))
        }
        if let presentation {
            return .init(presentation: presentation.inheriting(fallback.presentation ?? .init()))
        }
        return .init(movies: showsMovies ?? fallback.showsMovies, episodes: showsEpisodes ?? fallback.showsEpisodes,
                     specials: showsSpecials ?? fallback.showsSpecials, libraries: libraryIDs ?? fallback.libraryIDs)
    }

    var wire: [String: Any] {
        if let upcomingHomeRows { return upcomingHomeRows.wire }
        if let calendarViews { return calendarViews.wire }
        if let upcomingMerge {
            guard let enabled = upcomingMerge.enabled else { return [:] }
            return [MoonbaseUpcomingMerge.field: enabled]
        }
        if let upcomingReleases { return upcomingReleases.wire }
        if let presentation { return presentation.wire }
        var fields: [String: Any] = [:]
        fields["calendarShowMovies"] = showsMovies
        fields["calendarShowEpisodes"] = showsEpisodes
        fields["calendarShowSpecials"] = showsSpecials
        fields["calendarLibraryIds"] = libraryIDs?.sorted()
        return fields
    }

    func changes(comparedWith remote: Self) -> Self {
        let effective = remote.inheriting(Self(ReleaseCalendarPreferences.Options(), group: group))
        if let calendarViews {
            return .init(views: calendarViews.changes(comparedWith: effective.calendarViews ?? .init()))
        }
        if let upcomingMerge {
            let enabled = upcomingMerge.enabled
            return .init(merge: .init(enabled: enabled == effective.upcomingMerge?.enabled ? nil : enabled))
        }
        if let upcomingReleases {
            return .init(upcoming: upcomingReleases.changes(comparedWith: effective.upcomingReleases ?? .init()))
        }
        if let presentation {
            return .init(presentation: presentation.changes(comparedWith: effective.presentation ?? .init()))
        }
        return .init(movies: showsMovies == effective.showsMovies ? nil : showsMovies,
                     episodes: showsEpisodes == effective.showsEpisodes ? nil : showsEpisodes,
                     specials: showsSpecials == effective.showsSpecials ? nil : showsSpecials,
                     libraries: libraryIDs == effective.libraryIDs ? nil : libraryIDs)
    }

    func contains(_ patch: Self) -> Bool { patch.inheriting(self) == self }

    func contradicts(_ patch: Self, since original: Self) -> Bool {
        if let upcomingHomeRows, let desired = patch.upcomingHomeRows {
            return upcomingHomeRows.contradicts(desired, since: original.upcomingHomeRows ?? .init())
        }
        if let calendarViews, let desired = patch.calendarViews {
            return calendarViews.contradicts(desired, since: original.calendarViews ?? .init())
        }
        if let upcomingMerge, let desired = patch.upcomingMerge?.enabled {
            return upcomingMerge.enabled != desired && upcomingMerge.enabled != original.upcomingMerge?.enabled
        }
        if let upcomingReleases, let desired = patch.upcomingReleases {
            return upcomingReleases.contradicts(desired, since: original.upcomingReleases ?? .init())
        }
        if let presentation, let desired = patch.presentation {
            return presentation.contradicts(desired, since: original.presentation ?? .init())
        }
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
        presentation?.apply(to: &preferences)
        return preferences
    }

    fileprivate static func boolean(_ name: String, in json: [String: Any]) throws -> Bool? {
        try field(name, in: json) {
            guard let number = $0 as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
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

        init(json: [String: Any], group: MoonbaseCalendarFilters.Group) throws {
            guard let revision = MoonbaseHomeJSON.positiveRevision(in: json) else { throw MediaServerError.invalidResponse }
            self.revision = revision
            func profile(_ key: String) throws -> MoonbaseCalendarFilters {
                let values = try MoonbaseCalendarFilters.field(key, in: json) { $0 as? [String: Any] }
                return try MoonbaseCalendarFilters(json: values ?? [:], group: group)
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

    func selection(group: MoonbaseCalendarFilters.Group = .filters, whileCurrent: () -> Bool) async throws -> Selection? {
        let initial: Snapshot
        do {
            initial = try await raw(group: group, whileCurrent: whileCurrent)
        } catch MediaServerError.http(404) {
            return nil
        }
        let filters = initial.effective
        guard !filters.isEmpty else { return nil }
        if let rows = filters.upcomingHomeRows,
           !HomeReleaseSection.allCases.contains(where: { rows.visible($0) != nil }) { return nil }
        let libraries = try await confirm(initial, libraries: filters.libraryIDs, whileCurrent: whileCurrent)
        return Selection(filters: filters, authorizedLibraries: Set(libraries.map(\.id)))
    }

    func review(local: MoonbaseCalendarFilters, whileCurrent: () -> Bool) async throws -> Review? {
        let snapshot = try await raw(group: local.group, whileCurrent: whileCurrent)
        let patch: MoonbaseCalendarFilters
        if let rows = local.upcomingHomeRows {
            patch = .init(upcomingHomeRows: try rows.patch(comparedWith: snapshot.effective.upcomingHomeRows ?? .init(),
                                                           owning: snapshot.mobile.upcomingHomeRows ?? .init()))
        } else {
            patch = local.changes(comparedWith: snapshot.effective)
        }
        let libraries = try await confirm(snapshot, libraries: patch.isEmpty ? nil : local.libraryIDs,
                                          whileCurrent: whileCurrent)
        guard !patch.isEmpty else { return nil }
        let reviewedNames = patch.libraryIDs == nil ? [] : libraries.map(\.name).sorted()
        return Review(local: local, patch: patch, libraryNames: reviewedNames, snapshot: snapshot)
    }

    func publish(_ review: Review, whileCurrent: () -> Bool, willSubmit: (Pending) throws -> Void) async throws {
        let current = try await raw(group: review.local.group, whileCurrent: whileCurrent)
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
        let snapshot = try await raw(group: pending.patch.group, whileCurrent: whileCurrent)
        _ = try await confirm(snapshot, libraries: nil, whileCurrent: whileCurrent)
        return pending.verification(revision: snapshot.revision, mobile: snapshot.mobile, effective: snapshot.effective)
    }

    private func raw(group: MoonbaseCalendarFilters.Group, whileCurrent: () -> Bool) async throws -> Snapshot {
        try Snapshot(json: await read(.settings, whileCurrent: whileCurrent), group: group)
    }

    private func confirm(_ snapshot: Snapshot, libraries: Set<String>?, whileCurrent: () -> Bool) async throws -> [MediaItem] {
        let group = snapshot.effective.group
        let resolved = try MoonbaseCalendarFilters(json: await read(.resolved(.mobile), whileCurrent: whileCurrent), group: group)
        guard snapshot.effective.inheriting(resolved) == resolved else { throw MediaServerError.invalidResponse }
        var authorized: [MediaItem] = []
        if let libraries, !libraries.isEmpty {
            try checkScope(whileCurrent)
            let views = try await server.page(.latestLibraries, timeout: 10)
            try checkScope(whileCurrent)
            authorized = ReleaseCalendarLibrarySelection.eligible(views.items).filter { libraries.contains($0.id) }
            guard Set(authorized.map(\.id)) == libraries else { throw MediaServerError.invalidResponse }
        }
        guard snapshot == (try await raw(group: group, whileCurrent: whileCurrent)) else { throw MediaServerError.invalidResponse }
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
