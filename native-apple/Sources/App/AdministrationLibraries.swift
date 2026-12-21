import Foundation

func administrationIsAbsoluteServerPath(_ path: String) -> Bool {
    path.hasPrefix("/") || path.hasPrefix("\\\\")
        || path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil
}

enum AdministrationLibraryScanningField: String, CaseIterable, Sendable {
    case monitor = "EnableRealtimeMonitor"
    case refreshDays = "AutomaticRefreshIntervalDays"
    case extractChapterImages = "EnableChapterImageExtraction"
    case extractChapterImagesDuringScan = "ExtractChapterImagesDuringLibraryScan"
    case extractTrickplayImages = "EnableTrickplayImageExtraction"
    case extractTrickplayImagesDuringScan = "ExtractTrickplayImagesDuringLibraryScan"
    case saveTrickplayWithMedia = "SaveTrickplayWithMedia"
    case previewThumbnailInterval = "ThumbnailImagesIntervalSeconds"
    case savePreviewThumbnailsWithMedia = "SaveLocalThumbnailSets"
    case saveSubtitlesWithMedia = "SaveSubtitlesWithMedia"
    case requirePerfectSubtitleMatch = "RequirePerfectSubtitleMatch"
    case skipSubtitlesIfAudioTrackMatches = "SkipSubtitlesIfAudioTrackMatches"
    case skipSubtitlesIfEmbeddedSubtitlesPresent = "SkipSubtitlesIfEmbeddedSubtitlesPresent"
    case forcedSubtitlesOnly = "ForcedSubtitlesOnly"
    case disabledSubtitleFetchers = "DisabledSubtitleFetchers"
    case subtitleDownloadLanguages = "SubtitleDownloadLanguages"

    static let subtitleRuleFields: [Self] = [
        .requirePerfectSubtitleMatch, .skipSubtitlesIfAudioTrackMatches,
        .skipSubtitlesIfEmbeddedSubtitlesPresent, .forcedSubtitlesOnly,
    ]

    var subtitleRuleTitle: LocalizedStringResource? {
        switch self {
        case .requirePerfectSubtitleMatch: LocalizedStringResource("Require a perfect subtitle match")
        case .skipSubtitlesIfAudioTrackMatches: LocalizedStringResource("Skip download if the audio track matches the download language")
        case .skipSubtitlesIfEmbeddedSubtitlesPresent: LocalizedStringResource("Skip download if embedded subtitles are present")
        case .forcedSubtitlesOnly: LocalizedStringResource("Download forced subtitles only")
        default: nil
        }
    }
}

struct AdministrationLibraryScanningSettings: Sendable {
    static let refreshPresets = [0, 30, 60, 90]

    let library: AdministrationLibrary
    fileprivate let accountID: String
    fileprivate let fields: [AdministrationLibraryScanningField: Data]
    fileprivate let subtitleFetchers: Set<Data>
    private let provider: ServerKind

    var monitor: Bool? { value(.monitor) }
    var refreshDays: Int? { value(.refreshDays) }
    var extractChapterImages: Bool? { supportsLibraryImages ? value(.extractChapterImages) : nil }
    var extractChapterImagesDuringScan: Bool? { supportsLibraryImages ? value(.extractChapterImagesDuringScan) : nil }
    var extractTrickplayImages: Bool? { supportsTrickplay ? value(.extractTrickplayImages) : nil }
    var extractTrickplayImagesDuringScan: Bool? { supportsTrickplay ? value(.extractTrickplayImagesDuringScan) : nil }
    var saveTrickplayWithMedia: Bool? { supportsTrickplay ? value(.saveTrickplayWithMedia) : nil }
    var previewThumbnailInterval: Int? { supportsPreviewThumbnails ? value(.previewThumbnailInterval) : nil }
    var savePreviewThumbnailsWithMedia: Bool? { supportsPreviewThumbnails ? value(.savePreviewThumbnailsWithMedia) : nil }
    var saveSubtitlesWithMedia: Bool? {
        switch library.collectionType {
        case "movies", "tvshows", "musicvideos", "mixed": value(.saveSubtitlesWithMedia)
        default: nil
        }
    }
    var subtitleRules: [AdministrationLibraryScanningField: Bool] {
        guard !subtitleFetchers.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: AdministrationLibraryScanningField.subtitleRuleFields.compactMap { field in
            guard let enabled: Bool = value(field) else { return nil }
            return (field, enabled)
        })
    }

    var canEditSubtitleDownloadLanguages: Bool {
        let stored: [String]? = value(.subtitleDownloadLanguages)
        return !subtitleFetchers.isEmpty && stored != nil
    }

    var editableSubtitleFetchers: [Data] {
        guard disabledSubtitleFetcherNames != nil else { return [] }
        return subtitleFetchers.sorted { $0.lexicographicallyPrecedes($1) }
    }

    func subtitleFetcherEnabled(_ provider: Data) -> Bool {
        guard subtitleFetchers.contains(provider), let disabled = disabledSubtitleFetcherNames else { return false }
        return !disabled.contains { Data($0.utf8) == provider }
    }

    func subtitleFetcherEdit(_ choices: [Data: Bool]) -> AdministrationConfigurationEdit? {
        guard let stored = disabledSubtitleFetcherNames, let desired = disabledSubtitleFetcherList(with: choices),
              stored.map({ Data($0.utf8) }) != desired.map({ Data($0.utf8) }) else { return nil }
        return .strings(desired)
    }

    fileprivate func acceptsDisabledSubtitleFetcherList(_ proposed: [String]) -> Bool {
        let proposedIDs = Set(proposed.map { Data($0.utf8) })
        let choices = Dictionary(uniqueKeysWithValues: editableSubtitleFetchers.map { ($0, !proposedIDs.contains($0)) })
        guard let expected = disabledSubtitleFetcherList(with: choices) else { return false }
        return expected.map { Data($0.utf8) } == proposed.map { Data($0.utf8) }
    }

    private var disabledSubtitleFetcherNames: [String]? { value(.disabledSubtitleFetchers) }

    private func disabledSubtitleFetcherList(with choices: [Data: Bool]) -> [String]? {
        guard let stored = disabledSubtitleFetcherNames, !choices.isEmpty,
              choices.keys.allSatisfy(subtitleFetchers.contains) else { return nil }
        let storedIDs = Set(stored.map { Data($0.utf8) })
        let retained = stored.filter { choices[Data($0.utf8)] != true }
        let added = editableSubtitleFetchers.filter { choices[$0] == false && !storedIDs.contains($0) }
        return retained + added.map { String(decoding: $0, as: UTF8.self) }
    }

    var previewThumbnailIntervals: [Int] {
        guard let stored = previewThumbnailInterval else { return [] }
        let presets = [10, -1]
        return presets.contains(stored) ? presets : presets + [stored]
    }

    var hasEditableSettings: Bool {
        monitor != nil || refreshDays != nil || hasImageSettings || saveSubtitlesWithMedia != nil
            || !subtitleRules.isEmpty || !editableSubtitleFetchers.isEmpty || canEditSubtitleDownloadLanguages
    }
    var hasImageSettings: Bool {
        extractChapterImages != nil || extractChapterImagesDuringScan != nil
            || extractTrickplayImages != nil || extractTrickplayImagesDuringScan != nil || saveTrickplayWithMedia != nil
            || previewThumbnailInterval != nil || savePreviewThumbnailsWithMedia != nil
    }

    private var supportsTrickplay: Bool { provider == .jellyfin && supportsLibraryImages }
    private var supportsPreviewThumbnails: Bool { provider == .emby && supportsLibraryImages }

    private var supportsLibraryImages: Bool {
        switch library.collectionType {
        case nil, "", "homevideos", "movies", "musicvideos", "tvshows": true
        default: false
        }
    }

    fileprivate init(_ library: AdministrationLibrary, accountID: String, provider: ServerKind, options: [String: Any],
                     subtitleFetchers: Set<Data>) throws {
        self.library = library
        self.accountID = accountID
        self.provider = provider
        self.subtitleFetchers = subtitleFetchers
        fields = try AdministrationConfigurationDocument.fragments(AdministrationLibraryScanningField.allCases, in: options)
    }

    private func value<T: Decodable>(_ field: AdministrationLibraryScanningField) -> T? {
        guard let fragment = fields[field] else { return nil }
        return try? JSONDecoder().decode(T.self, from: fragment)
    }
}

struct AdministrationLibrarySubtitleLanguageSettings: Sendable {
    let library: AdministrationLibrary
    let choices: [AdministrationGeneralOption]
    fileprivate let accountID: String
    fileprivate let stored: [String]
    fileprivate let fetchers: Set<Data>

    var selectedCodes: [String] {
        let selected = Set(stored)
        return choices.map(\.code).filter(selected.contains)
    }
}

enum AdministrationLibraryMetadataField: String, CaseIterable, Sendable {
    case language = "PreferredMetadataLanguage"
    case country = "MetadataCountryCode"
    case embeddedTitles = "EnableEmbeddedTitles"
    case embeddedExtrasTitles = "EnableEmbeddedExtrasTitles"
    case embeddedEpisodeInfos = "EnableEmbeddedEpisodeInfos"
}

struct AdministrationLibraryMetadataSettings: Sendable {
    let library: AdministrationLibrary
    let choices: [AdministrationLibraryMetadataField: [AdministrationGeneralOption]]
    fileprivate let accountID: String
    fileprivate let fields: [AdministrationLibraryMetadataField: Data]
    private let provider: ServerKind

    fileprivate init(_ library: AdministrationLibrary, accountID: String, provider: ServerKind, options: [String: Any],
                     choices: [AdministrationLibraryMetadataField: [AdministrationGeneralOption]]) throws {
        self.library = library
        self.accountID = accountID
        self.provider = provider
        self.choices = choices
        fields = try AdministrationConfigurationDocument.fragments(AdministrationLibraryMetadataField.allCases, in: options)
    }

    func text(_ field: AdministrationLibraryMetadataField) -> String? {
        guard field == .language || field == .country else { return nil }
        guard let fragment = fields[field], fragment != Data("null".utf8) else { return "" }
        return try? JSONDecoder().decode(String.self, from: fragment)
    }

    func embedded(_ field: AdministrationLibraryMetadataField) -> Bool? {
        guard library.collectionType == "movies" || library.collectionType == "tvshows" else { return nil }
        switch field {
        case .language, .country:
            return nil
        case .embeddedTitles:
            break
        case .embeddedExtrasTitles:
            guard provider == .jellyfin, embedded(.embeddedTitles) != nil else { return nil }
        case .embeddedEpisodeInfos:
            guard provider == .jellyfin, library.collectionType == "tvshows" else { return nil }
        }
        guard let fragment = fields[field] else { return nil }
        return try? JSONDecoder().decode(Bool.self, from: fragment)
    }

    fileprivate func titlesEnabled(with edit: AdministrationConfigurationEdit?) -> Bool {
        if case .bool(let enabled)? = edit { return enabled }
        return embedded(.embeddedTitles) == true
    }

    fileprivate func advertised(_ code: String, for field: AdministrationLibraryMetadataField) -> Bool {
        choices[field, default: []].contains { $0.code.utf8.elementsEqual(code.utf8) }
    }
}

enum AdministrationLibraryImageOptionField: String, CaseIterable, Sendable {
    case limit = "Limit"
    case minWidth = "MinWidth"

    fileprivate static func number(_ fragment: Data?) -> Int32? {
        fragment.flatMap { Int32(String(decoding: $0, as: UTF8.self)) }
    }
}

struct AdministrationLibraryBackdropSettings: Sendable {
    let library: AdministrationLibrary
    let canEdit: Bool
    fileprivate let scope: AdministrationLibraryDownloaderScope
    fileprivate let accountID: String
    fileprivate let fields: [AdministrationLibraryImageOptionField: Data]
    private let limit: Int32
    private let minWidth: Int32

    fileprivate init(_ library: AdministrationLibrary, scope: AdministrationLibraryDownloaderScope, accountID: String,
                     backdrop: AdministrationLibraryTypeOptions, defaults: [AdministrationLibraryImageOptionField: Data]) throws {
        self.library = library
        self.scope = scope
        self.accountID = accountID
        canEdit = backdrop.hasStoredRow
        fields = try AdministrationConfigurationDocument.fragments(AdministrationLibraryImageOptionField.allCases, in: backdrop.options)
        let displayed = canEdit ? fields : defaults
        guard let limit = AdministrationLibraryImageOptionField.number(displayed[.limit]),
              let minWidth = AdministrationLibraryImageOptionField.number(displayed[.minWidth]) else {
            throw AdministrationConfigurationError.unsupported
        }
        self.limit = limit
        self.minWidth = minWidth
    }

    func value(_ field: AdministrationLibraryImageOptionField) -> Int32 {
        switch field {
        case .limit: limit
        case .minWidth: minWidth
        }
    }
}

enum AdministrationLibraryImageType: String, CaseIterable, Identifiable, Sendable {
    case primary = "Primary"
    case art = "Art"
    case banner = "Banner"
    case disc = "Disc"
    case logo = "Logo"
    case thumb = "Thumb"

    var id: Self { self }
}

struct AdministrationLibraryImageTypeSettings: Sendable {
    enum Row: Equatable, Sendable {
        case configured(Bool)
        case inherited(Bool)
        case unavailable
    }

    let library: AdministrationLibrary
    let rows: [AdministrationLibraryImageType: Row]
    fileprivate let scope: AdministrationLibraryDownloaderScope
    fileprivate let accountID: String
    fileprivate let limits: [AdministrationLibraryImageType: Data]

    fileprivate init(_ library: AdministrationLibrary, scope: AdministrationLibraryDownloaderScope, accountID: String,
                     typeOptions: AdministrationLibraryTypeOptions, catalog: [String: Any], advertised: [AdministrationLibraryImageType]) {
        self.library = library
        self.scope = scope
        self.accountID = accountID
        var rows: [AdministrationLibraryImageType: Row] = [:]
        var limits: [AdministrationLibraryImageType: Data] = [:]
        for type in advertised {
            guard let row = try? AdministrationLibraryTypeOptions(type: type.rawValue, arrayKey: "ImageOptions", in: typeOptions.options) else {
                rows[type] = .unavailable
                continue
            }
            if row.hasStoredRow {
                guard let values = try? AdministrationConfigurationDocument.fragments(AdministrationLibraryImageOptionField.allCases, in: row.options),
                      let fragment = values[.limit],
                      let limit = AdministrationLibraryImageOptionField.number(fragment),
                      AdministrationLibraryImageOptionField.number(values[.minWidth]) != nil else {
                    rows[type] = .unavailable
                    continue
                }
                rows[type] = .configured(limit > 0)
                limits[type] = fragment
            } else if let defaults = try? AdministrationLibraryTypeOptions(type: type.rawValue, arrayKey: "DefaultImageOptions", in: catalog) {
                if !defaults.hasStoredRow {
                    rows[type] = .inherited(type == .primary)
                } else if let values = try? AdministrationConfigurationDocument.fragments([AdministrationLibraryImageOptionField.limit], in: defaults.options),
                          let limit = AdministrationLibraryImageOptionField.number(values[.limit]) {
                    rows[type] = .inherited(limit > 0)
                } else {
                    rows[type] = .unavailable
                }
            } else {
                rows[type] = .unavailable
            }
        }
        self.rows = rows
        self.limits = limits
    }
}

enum AdministrationLibraryDownloaderKind: CaseIterable, Hashable, Sendable {
    case metadata
    case artwork

    fileprivate var enabledField: AdministrationLibraryDownloaderSettings.Field {
        switch self {
        case .metadata: .metadataEnabled
        case .artwork: .artworkEnabled
        }
    }

    fileprivate var orderField: AdministrationLibraryDownloaderSettings.Field {
        switch self {
        case .metadata: .metadataOrder
        case .artwork: .artworkOrder
        }
    }
}

enum AdministrationLibraryDownloaderScope: String, Sendable {
    case movie = "Movie"
    case series = "Series"
    case season = "Season"
    case episode = "Episode"

    var libraryKind: AdministrationLibraryKind {
        switch self {
        case .movie: .movies
        case .series, .season, .episode: .shows
        }
    }

    var selectableScopes: [Self] {
        switch self {
        case .movie: [.movie]
        case .series, .season, .episode: [.series, .season, .episode]
        }
    }
}

struct AdministrationLibraryDownloader: Decodable, Identifiable, Sendable {
    let name: String
    let defaultEnabled: Bool?

    var id: Data { Data(name.utf8) }

    private enum CodingKeys: String, CodingKey {
        case name = "Name", defaultEnabled = "DefaultEnabled"
    }
}

struct AdministrationLibraryMetadataSaversSettings: Sendable {
    let library: AdministrationLibrary
    let providers: [AdministrationLibraryDownloader]
    fileprivate let accountID: String
    fileprivate let enabledNames: [String]

    fileprivate init(_ library: AdministrationLibrary, accountID: String, options: [String: Any],
                     providers: [AdministrationLibraryDownloader]) throws {
        self.library = library
        self.accountID = accountID
        self.providers = providers
        if let stored = options["MetadataSavers"], !(stored is NSNull) {
            guard let names = stored as? [String] else { throw AdministrationConfigurationError.unsupported }
            let canonical = Dictionary(uniqueKeysWithValues: providers.map { ($0.name.lowercased(), $0.id) })
            guard !names.contains(where: { name in
                guard let id = canonical[name.lowercased()] else { return false }
                return id != Data(name.utf8)
            }) else { throw AdministrationConfigurationError.unsupported }
            enabledNames = names
        } else {
            enabledNames = providers.filter { $0.defaultEnabled == true }.map(\.name)
        }
    }

    func isEnabled(_ id: Data) -> Bool {
        enabledNames.contains { Data($0.utf8) == id }
    }
}

struct AdministrationLibraryDownloaderSettings: Sendable {
    fileprivate struct Offer {
        let providers: [AdministrationLibraryDownloader]
        let offersBackdrop: Bool
        let offersImageTypes: Bool
    }

    fileprivate typealias Catalog = [AdministrationLibraryDownloaderScope: Offer]

    fileprivate enum Field: String {
        case metadataEnabled = "MetadataFetchers"
        case metadataOrder = "MetadataFetcherOrder"
        case artworkEnabled = "ImageFetchers"
        case artworkOrder = "ImageFetcherOrder"
    }

    let library: AdministrationLibrary
    let kind: AdministrationLibraryDownloaderKind
    let scope: AdministrationLibraryDownloaderScope
    let availableScopes: [AdministrationLibraryDownloaderScope]
    let providers: [AdministrationLibraryDownloader]
    let canEdit: Bool
    let offersBackdrop: Bool
    let offersImageTypes: Bool
    fileprivate let accountID: String
    fileprivate let enabled: [String]
    fileprivate let fields: [Field: Data]
    private let storedOrder: [String?]?

    fileprivate init(_ library: AdministrationLibrary, accountID: String, kind: AdministrationLibraryDownloaderKind,
                     scope: AdministrationLibraryDownloaderScope, typeOptions: AdministrationLibraryTypeOptions,
                     catalog: Catalog) throws {
        guard let offer = catalog[scope] else { throw AdministrationConfigurationError.unsupported }
        let advertised = offer.providers
        self.library = library
        self.accountID = accountID
        self.kind = kind
        self.scope = scope
        availableScopes = scope.selectableScopes.filter { catalog[$0] != nil }
        canEdit = typeOptions.hasStoredRow
        offersBackdrop = offer.offersBackdrop
        offersImageTypes = offer.offersImageTypes
        let rawFields = try AdministrationConfigurationDocument.fragments([kind.enabledField, kind.orderField], in: typeOptions.options)
        fields = rawFields
        let storedOrder = rawFields[kind.orderField].flatMap { try? JSONDecoder().decode([String?].self, from: $0) }
        self.storedOrder = storedOrder
        let names = storedOrder?.compactMap { $0 } ?? []
        let order = names.map { Data($0.utf8) } + advertised.map(\.id)
        let byID = Dictionary(uniqueKeysWithValues: advertised.map { ($0.id, $0) })
        var used: Set<Data> = []
        providers = order.compactMap { id in
            guard let provider = byID[id], used.insert(id).inserted else { return nil }
            return provider
        }
        if canEdit {
            guard let names = typeOptions.options[kind.enabledField.rawValue] as? [String] else {
                throw AdministrationConfigurationError.unsupported
            }
            enabled = names
        } else {
            enabled = advertised.filter { $0.defaultEnabled == true }.map(\.name)
        }
    }

    func isEnabled(_ id: Data) -> Bool {
        enabled.contains { Data($0.utf8) == id }
    }

    var canReorder: Bool {
        guard canEdit, providers.count > 1, let storedOrder else { return false }
        let offered = Dictionary(uniqueKeysWithValues: providers.map { ($0.name.lowercased(), $0.id) })
        var seen: Set<Data> = []
        for case let name? in storedOrder {
            guard let id = offered[name.lowercased()] else { continue }
            guard id == Data(name.utf8), seen.insert(id).inserted else { return false }
        }
        return true
    }

    fileprivate func reorderedProviders(_ priority: [Data]) throws -> [String?]? {
        guard canReorder, let storedOrder else { throw AdministrationConfigurationError.unsupported }
        let names = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0.name) })
        guard priority.count == names.count, Set(priority) == Set(names.keys) else {
            throw AdministrationConfigurationError.unsupported
        }
        guard priority != providers.map(\.id) else { return nil }
        var incoming = priority.compactMap { names[$0] }.makeIterator()
        // Only advertised slots are replaced. Retired names, blank strings and null stay in place.
        var reordered = storedOrder.map { name -> String? in
            guard let name, names[Data(name.utf8)] != nil else { return name }
            return incoming.next()
        }
        while let name = incoming.next() { reordered.append(name) }
        return reordered
    }

    fileprivate var advertisedDefaults: [Data: Bool] {
        Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0.defaultEnabled == true) })
    }
}

fileprivate struct AdministrationLibraryTypeOptions {
    var options: [String: Any]
    private let rows: [Any]
    private let index: Int?

    var hasStoredRow: Bool { index != nil }

    init(_ scope: AdministrationLibraryDownloaderScope, in options: [String: Any]) throws {
        try self.init(type: scope.rawValue, arrayKey: "TypeOptions", in: options)
    }

    init(type expectedType: String, arrayKey: String, in options: [String: Any]) throws {
        let storedRows: [Any]
        if let stored = options[arrayKey], !(stored is NSNull) {
            guard let stored = stored as? [Any] else { throw AdministrationConfigurationError.changed }
            storedRows = stored
        } else {
            storedRows = []
        }
        let matches = storedRows.indices.filter { index in
            let type = (storedRows[index] as? [String: Any])?["Type"] as? String
            return type?.caseInsensitiveCompare(expectedType) == .orderedSame
        }
        guard matches.count <= 1 else { throw AdministrationConfigurationError.changed }
        rows = storedRows
        index = matches.first
        if let index = matches.first {
            guard let row = storedRows[index] as? [String: Any], let type = row["Type"] as? String,
                  type.utf8.elementsEqual(expectedType.utf8) else { throw AdministrationConfigurationError.changed }
            self.options = row
        } else {
            self.options = [:]
        }
    }

    func replacingStoredRow() throws -> [Any] {
        // Creating a row can replace inherited settings.
        guard let index else { throw AdministrationConfigurationError.changed }
        var updated = rows
        updated[index] = options
        return updated
    }
}

extension ServerAdministrationClient {
    private var managedLibraryRoute: [String] {
        isEmby ? ["Library", "VirtualFolders", "Query"] : ["Library", "VirtualFolders"]
    }

    func managedLibraries(isCurrent: CurrentScope? = nil, cacheControl: String? = nil) async throws -> [AdministrationLibrary] {
        let data = try await administrationRequest(path: managedLibraryRoute, isCurrent: isCurrent, cacheControl: cacheControl)
        return try JSONDecoder().decode(AdministrationRecords<AdministrationLibrary>.self, from: data).items
    }

    func addLibraryFolder(_ path: String, to library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibrary {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        try requireLocalServerPath(path)
        let components = libraryFolderComponents(path)
        guard administrationIsAbsoluteServerPath(path), !components.contains("..") else {
            throw AdministrationServerPathError.invalidLocalPath
        }
        let candidate = libraryFolderIdentity(path)
        guard library.locations?.contains(where: { libraryFolderIdentity($0) == candidate }) != true else {
            throw AdministrationLibraryError.folderAlreadyPresent
        }
        try await validateLibraryFolder(path, isCurrent: isCurrent)
        let current = try await refreshLibraryFolders(for: library, isCurrent: isCurrent)
        guard let id = current.serverID, let locations = current.locations else { throw AdministrationLibraryError.libraryChanged }
        let existing = Set(locations.map(libraryFolderIdentity))
        guard !existing.contains(candidate) else { throw AdministrationLibraryError.folderAlreadyPresent }

        let values: [String: Any]
        if isEmby {
            values = ["Name": current.name, "Id": id, "PathInfo": ["Path": path]]
        } else {
            values = ["Name": current.name, "Path": path]
        }
        let data = try JSONSerialization.data(withJSONObject: values)
        do {
            _ = try await administrationRequest(path: ["Library", "VirtualFolders", "Paths"],
                query: [URLQueryItem(name: "refreshLibrary", value: "true")], method: "POST", body: data,
                contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            // A failure response can arrive after the server saved the path.
        }
        do {
            let confirmed = try await refreshLibraryFolders(for: current, isCurrent: isCurrent)
            let folders = (confirmed.locations ?? []).map(libraryFolderIdentity)
            guard folders.filter({ $0 == candidate }).count == 1, existing.isSubset(of: Set(folders)) else {
                throw AdministrationLibraryError.folderAddUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.folderAddUnconfirmed
        }
    }

    func removeLibraryFolder(_ path: String, from library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibrary {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              path.rangeOfCharacter(from: .controlCharacters) == nil else { throw AdministrationLibraryError.libraryChanged }
        let candidate = libraryFolderIdentity(path)
        func exactFolder(in locations: [String]) -> String? {
            let matches = locations.filter { libraryFolderIdentity($0) == candidate }
            guard matches.count == 1, let folder = matches.first, folder.utf8.elementsEqual(path.utf8) else { return nil }
            return folder
        }
        guard let selectedLocations = library.locations, exactFolder(in: selectedLocations) != nil else {
            throw AdministrationLibraryError.libraryChanged
        }
        let current = try await refreshLibraryFolders(for: library, isCurrent: isCurrent)
        guard let id = current.serverID, let locations = current.locations, let folder = exactFolder(in: locations),
              (selectedLocations.count == 1) == (locations.count == 1) else { throw AdministrationLibraryError.libraryChanged }
        let retained = locations.filter { libraryFolderIdentity($0) != candidate }
        let expected = Dictionary(grouping: retained, by: libraryFolderIdentity).mapValues(\.count)
        var query = [URLQueryItem(name: "name", value: current.name), URLQueryItem(name: "path", value: folder),
                     URLQueryItem(name: "refreshLibrary", value: "true")]
        if isEmby { query.append(URLQueryItem(name: "Id", value: id)) }
        do {
            _ = try await administrationRequest(path: ["Library", "VirtualFolders", "Paths"],
                query: query, method: "DELETE", isCurrent: isCurrent, cacheControl: "no-store")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            // A failure response can arrive after the server removed the configured path.
        }
        do {
            let confirmed = try await refreshLibraryFolders(for: current, isCurrent: isCurrent)
            guard let folders = confirmed.locations else { throw AdministrationLibraryError.folderRemovalUnconfirmed }
            let actual = Dictionary(grouping: folders, by: libraryFolderIdentity).mapValues(\.count)
            guard actual[candidate] == nil, expected.allSatisfy({ actual[$0.key, default: 0] >= $0.value }) else {
                throw AdministrationLibraryError.folderRemovalUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.folderRemovalUnconfirmed
        }
    }

    func refreshLibraryFolders(for library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibrary {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard let id = library.serverID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AdministrationLibraryError.missingIdentity
        }
        let inventory = try await managedLibraries(isCurrent: isCurrent, cacheControl: "no-store")
        return inventory[try selectedLibraryIndex(id, matching: library, in: inventory)]
    }

    func libraryScanningSettings(for library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibraryScanningSettings {
        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        let fetchers = try await librarySubtitleFetchers(for: document.library, options: document.options, isCurrent: isCurrent)
        return try AdministrationLibraryScanningSettings(document.library, accountID: currentAccountID,
                                                         provider: providerKind, options: document.options, subtitleFetchers: fetchers)
    }

    func saveLibraryScanningSettings(_ edits: [AdministrationLibraryScanningField: AdministrationConfigurationEdit],
                                    from previous: AdministrationLibraryScanningSettings,
                                    isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryScanningSettings {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard edits.allSatisfy({ field, edit in
            switch (field, edit) {
            case (.monitor, .bool):
                return previous.monitor != nil
            case (.extractChapterImages, .bool):
                return previous.extractChapterImages != nil
            case (.extractChapterImagesDuringScan, .bool):
                return previous.extractChapterImagesDuringScan != nil
            case (.extractTrickplayImages, .bool):
                return previous.extractTrickplayImages != nil
            case (.extractTrickplayImagesDuringScan, .bool):
                return previous.extractTrickplayImagesDuringScan != nil
            case (.saveTrickplayWithMedia, .bool):
                return previous.saveTrickplayWithMedia != nil
            case (.previewThumbnailInterval, .integer(let seconds)):
                return previous.previewThumbnailIntervals.contains(seconds)
            case (.savePreviewThumbnailsWithMedia, .bool):
                return previous.savePreviewThumbnailsWithMedia != nil
            case (.saveSubtitlesWithMedia, .bool):
                return previous.saveSubtitlesWithMedia != nil
            case (.disabledSubtitleFetchers, .strings(let proposed)):
                return previous.acceptsDisabledSubtitleFetcherList(proposed)
            case (let rule, .bool) where AdministrationLibraryScanningField.subtitleRuleFields.contains(rule):
                return previous.subtitleRules[rule] != nil
            case (.refreshDays, .integer(let days)):
                return previous.refreshDays != nil && (AdministrationLibraryScanningSettings.refreshPresets.contains(days)
                    || previous.refreshDays == days)
            default:
                return false
            }
        }) else { throw AdministrationConfigurationError.unsupported }
        guard !edits.isEmpty else { return previous }

        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        if edits[.disabledSubtitleFetchers] != nil
            || edits.keys.contains(where: AdministrationLibraryScanningField.subtitleRuleFields.contains) {
            let fetchers = try await librarySubtitleFetchers(for: current.library, options: current.options, isCurrent: isCurrent)
            guard fetchers == previous.subtitleFetchers else { throw AdministrationConfigurationError.changed }
        }
        var merged = current.options
        guard try AdministrationConfigurationDocument.merge(edits, baseline: previous.fields, into: &merged) else {
            return try AdministrationLibraryScanningSettings(current.library, accountID: currentAccountID,
                                                             provider: providerKind, options: current.options,
                                                             subtitleFetchers: previous.subtitleFetchers)
        }
        let requested = try AdministrationConfigurationDocument.fragments(Array(edits.keys), in: merged)
        try await submitLibraryOptions(merged, for: current.library, isCurrent: isCurrent)
        do {
            let confirmed = try await libraryScanningSettings(for: current.library, isCurrent: isCurrent)
            guard requested.allSatisfy({ confirmed.fields[$0.key] == $0.value }) else {
                throw AdministrationLibraryError.scanningOptionsUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.scanningOptionsUnconfirmed
        }
    }

    func librarySubtitleLanguageSettings(for library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibrarySubtitleLanguageSettings {
        guard isEmby else { throw AdministrationConfigurationError.unsupported }
        let field = AdministrationLibraryScanningField.subtitleDownloadLanguages.rawValue
        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        guard let stored = document.options[field] as? [String] else { throw AdministrationConfigurationError.unsupported }
        let fetchers = try await librarySubtitleFetchers(for: document.library, options: document.options, isCurrent: isCurrent)
        guard !fetchers.isEmpty else { throw AdministrationConfigurationError.unsupported }
        let choices = try await librarySubtitleLanguageChoices(isCurrent: isCurrent)
        guard !choices.isEmpty else { throw AdministrationConfigurationError.unsupported }
        return AdministrationLibrarySubtitleLanguageSettings(library: document.library, choices: choices,
                                                               accountID: currentAccountID, stored: stored, fetchers: fetchers)
    }

    func saveLibrarySubtitleLanguageSettings(_ selected: [String], from previous: AdministrationLibrarySubtitleLanguageSettings,
                                             isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibrarySubtitleLanguageSettings {
        guard isEmby else { throw AdministrationConfigurationError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let offered = Set(previous.choices.map(\.code))
        let selection = Set(selected)
        guard selection.count == selected.count, selection.isSubset(of: offered) else {
            throw AdministrationConfigurationError.unsupported
        }
        let original = Set(previous.selectedCodes)
        let changed = original.symmetricDifference(selection)
        guard !changed.isEmpty else { return previous }

        let field = AdministrationLibraryScanningField.subtitleDownloadLanguages.rawValue
        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        guard let stored = current.options[field] as? [String],
              stored.map({ Data($0.utf8) }) == previous.stored.map({ Data($0.utf8) }) else {
            throw AdministrationConfigurationError.changed
        }
        let fetchers = try await librarySubtitleFetchers(for: current.library, options: current.options, isCurrent: isCurrent)
        guard fetchers == previous.fetchers else { throw AdministrationConfigurationError.changed }
        let choices = try await librarySubtitleLanguageChoices(isCurrent: isCurrent)
        guard changed.isSubset(of: Set(choices.map(\.code))) else { throw AdministrationConfigurationError.changed }

        let removed = original.subtracting(selection)
        let added = selection.subtracting(original)
        let expected = stored.filter { !removed.contains($0) } + previous.choices.map(\.code).filter(added.contains)
        var merged = current.options
        merged[field] = expected
        try await submitLibraryOptions(merged, for: current.library, isCurrent: isCurrent)
        do {
            let confirmed = try await readLibraryOptionsDocument(for: current.library, isCurrent: isCurrent)
            guard let confirmedLanguages = confirmed.options[field] as? [String],
                  confirmedLanguages.map({ Data($0.utf8) }) == expected.map({ Data($0.utf8) }) else {
                throw AdministrationLibraryError.scanningOptionsUnconfirmed
            }
            return AdministrationLibrarySubtitleLanguageSettings(library: confirmed.library, choices: choices,
                                                                   accountID: currentAccountID, stored: confirmedLanguages,
                                                                   fetchers: fetchers)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.scanningOptionsUnconfirmed
        }
    }

    func libraryMetadataSettings(for library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibraryMetadataSettings {
        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        async let languages = libraryMetadataChoices(for: .language, isCurrent: isCurrent)
        async let countries = libraryMetadataChoices(for: .country, isCurrent: isCurrent)
        let (languageChoices, countryChoices) = try await (languages, countries)
        guard !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        return try AdministrationLibraryMetadataSettings(document.library, accountID: currentAccountID, provider: providerKind, options: document.options,
                                                         choices: [.language: languageChoices, .country: countryChoices])
    }

    func saveLibraryMetadataSettings(_ selections: [AdministrationLibraryMetadataField: AdministrationConfigurationEdit],
                                     from previous: AdministrationLibraryMetadataSettings,
                                     isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryMetadataSettings {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        var edits: [AdministrationLibraryMetadataField: AdministrationConfigurationEdit] = [:]
        for (field, selection) in selections {
            switch selection {
            case .string(let code):
                guard let stored = previous.text(field) else { throw AdministrationConfigurationError.unsupported }
                if stored.utf8.elementsEqual(code.utf8) { continue }
                guard code.isEmpty || previous.advertised(code, for: field) else { throw AdministrationConfigurationError.unsupported }
            case .bool(let enabled):
                guard let stored = previous.embedded(field) else { throw AdministrationConfigurationError.unsupported }
                if stored == enabled { continue }
            default:
                throw AdministrationConfigurationError.unsupported
            }
            edits[field] = selection
        }
        guard !edits.isEmpty else { return previous }
        if edits[.embeddedExtrasTitles] != nil, !previous.titlesEnabled(with: edits[.embeddedTitles]) {
            throw AdministrationConfigurationError.unsupported
        }

        var choices = previous.choices
        for field in AdministrationLibraryMetadataField.allCases {
            guard case .string(let code)? = edits[field], !code.isEmpty else { continue }
            let advertised = try await libraryMetadataChoices(for: field, isCurrent: isCurrent)
            guard advertised.contains(where: { $0.code.utf8.elementsEqual(code.utf8) }) else {
                throw AdministrationConfigurationError.changed
            }
            choices[field] = advertised
        }

        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        let refreshed = try AdministrationLibraryMetadataSettings(current.library, accountID: currentAccountID, provider: providerKind,
                                                                  options: current.options, choices: choices)
        if edits[.embeddedExtrasTitles] != nil, !refreshed.titlesEnabled(with: edits[.embeddedTitles]) {
            throw AdministrationConfigurationError.changed
        }
        var merged = current.options
        guard try AdministrationConfigurationDocument.merge(edits, baseline: previous.fields, into: &merged) else { return refreshed }
        let requested = try AdministrationConfigurationDocument.fragments(Array(edits.keys), in: merged)
        try await submitLibraryOptions(merged, for: current.library, isCurrent: isCurrent)
        do {
            let document = try await readLibraryOptionsDocument(for: current.library, isCurrent: isCurrent)
            let confirmed = try AdministrationLibraryMetadataSettings(document.library, accountID: currentAccountID, provider: providerKind, options: document.options,
                                                                       choices: choices)
            guard requested.allSatisfy({ confirmed.fields[$0.key] == $0.value }) else {
                throw AdministrationLibraryError.metadataOptionsUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.metadataOptionsUnconfirmed
        }
    }

    func metadataSaversCollection(for library: AdministrationLibrary) -> AdministrationLibraryKind? {
        guard isEmby || providerKind == .jellyfin,
              let kind = library.collectionType.flatMap(AdministrationLibraryKind.init(rawValue:)) else { return nil }
        switch kind {
        case .movies, .shows, .music: return kind
        default: return nil
        }
    }

    func libraryMetadataSavers(for library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> AdministrationLibraryMetadataSaversSettings {
        guard let collection = metadataSaversCollection(for: library) else { throw AdministrationConfigurationError.unsupported }
        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        let providers = try await metadataSaverProviders(for: collection, isCurrent: isCurrent)
        return try AdministrationLibraryMetadataSaversSettings(document.library, accountID: currentAccountID,
                                                               options: document.options, providers: providers)
    }

    func saveLibraryMetadataSavers(_ selections: [Data: Bool], from previous: AdministrationLibraryMetadataSaversSettings,
                                   isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryMetadataSaversSettings {
        guard let collection = metadataSaversCollection(for: previous.library) else { throw AdministrationConfigurationError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let advertised = Dictionary(uniqueKeysWithValues: previous.providers.map { ($0.id, $0.defaultEnabled == true) })
        guard selections.keys.allSatisfy({ advertised[$0] != nil }) else { throw AdministrationConfigurationError.unsupported }
        let edits = selections.filter { previous.isEnabled($0.key) != $0.value }
        guard !edits.isEmpty else { return previous }

        let providers: [AdministrationLibraryDownloader]
        do {
            providers = try await metadataSaverProviders(for: collection, isCurrent: isCurrent)
        } catch AdministrationConfigurationError.unsupported {
            throw AdministrationConfigurationError.changed
        }
        guard Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0.defaultEnabled == true) }) == advertised else {
            throw AdministrationConfigurationError.changed
        }
        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        guard let refreshed = try? AdministrationLibraryMetadataSaversSettings(current.library, accountID: currentAccountID,
                                                                               options: current.options, providers: providers) else {
            throw AdministrationConfigurationError.changed
        }
        let pending = edits.filter { refreshed.isEnabled($0.key) != $0.value }
        guard !pending.isEmpty else { return refreshed }
        var desired = refreshed.enabledNames.filter { pending[Data($0.utf8)] != false }
        desired.append(contentsOf: providers.filter { pending[$0.id] == true }.map(\.name))
        var options = current.options
        options["MetadataSavers"] = desired

        try await submitLibraryOptions(options, for: current.library, isCurrent: isCurrent)
        do {
            let confirmed = try await readLibraryOptionsDocument(for: current.library, isCurrent: isCurrent)
            guard let stored = confirmed.options["MetadataSavers"] as? [String],
                  stored.map({ Data($0.utf8) }) == desired.map({ Data($0.utf8) }) else {
                throw AdministrationLibraryError.metadataSaversUnconfirmed
            }
            return try AdministrationLibraryMetadataSaversSettings(confirmed.library, accountID: currentAccountID,
                                                                   options: confirmed.options, providers: providers)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.metadataSaversUnconfirmed
        }
    }

    private func metadataSaverProviders(for collection: AdministrationLibraryKind, isCurrent: @escaping CurrentScope) async throws
        -> [AdministrationLibraryDownloader] {
        let available = try await availableLibraryOptions(type: collection, isCurrent: isCurrent, cacheControl: "no-store")
        guard let providers = Self.advertisedLibraryProviders(available["MetadataSavers"]) else {
            throw AdministrationConfigurationError.unsupported
        }
        return providers
    }

    func libraryBackdropSettings(for library: AdministrationLibrary, scope: AdministrationLibraryDownloaderScope,
                                 isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryBackdropSettings {
        guard supportsImageOptionsScope(scope, for: library) else { throw AdministrationConfigurationError.unsupported }
        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        let type = try AdministrationLibraryTypeOptions(scope, in: document.options)
        let backdrop = try AdministrationLibraryTypeOptions(type: "Backdrop", arrayKey: "ImageOptions", in: type.options)
        let defaults = try await libraryBackdropDefaults(scope, isCurrent: isCurrent)
        return try AdministrationLibraryBackdropSettings(document.library, scope: scope, accountID: currentAccountID, backdrop: backdrop,
                                                         defaults: defaults)
    }

    func saveLibraryBackdropSettings(_ selections: [AdministrationLibraryImageOptionField: Int32], from previous: AdministrationLibraryBackdropSettings,
                                   isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryBackdropSettings {
        let scope = previous.scope
        guard supportsImageOptionsScope(scope, for: previous.library), previous.canEdit else {
            throw AdministrationConfigurationError.unsupported
        }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let edits = selections.filter { previous.value($0.key) != $0.value }.mapValues { AdministrationConfigurationEdit.integer(Int($0)) }
        guard !edits.isEmpty else { return previous }

        let defaults: [AdministrationLibraryImageOptionField: Data]
        do {
            defaults = try await libraryBackdropDefaults(scope, isCurrent: isCurrent)
        } catch AdministrationConfigurationError.unsupported {
            throw AdministrationConfigurationError.changed
        }
        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        var type = try AdministrationLibraryTypeOptions(scope, in: current.options)
        var backdrop = try AdministrationLibraryTypeOptions(type: "Backdrop", arrayKey: "ImageOptions", in: type.options)
        guard let settings = try? AdministrationLibraryBackdropSettings(current.library, scope: scope, accountID: currentAccountID,
                                                                        backdrop: backdrop, defaults: defaults), settings.canEdit else {
            throw AdministrationConfigurationError.changed
        }
        guard try AdministrationConfigurationDocument.merge(edits, baseline: previous.fields, into: &backdrop.options) else {
            return settings
        }
        let requested = try AdministrationConfigurationDocument.fragments(Array(edits.keys), in: backdrop.options)
        type.options["ImageOptions"] = try backdrop.replacingStoredRow()
        var options = current.options
        options["TypeOptions"] = try type.replacingStoredRow()
        try await submitLibraryOptions(options, for: current.library, isCurrent: isCurrent)
        do {
            let document = try await readLibraryOptionsDocument(for: current.library, isCurrent: isCurrent)
            let type = try AdministrationLibraryTypeOptions(scope, in: document.options)
            let backdrop = try AdministrationLibraryTypeOptions(type: "Backdrop", arrayKey: "ImageOptions", in: type.options)
            let confirmed = try AdministrationLibraryBackdropSettings(document.library, scope: scope, accountID: currentAccountID,
                                                                        backdrop: backdrop, defaults: defaults)
            guard confirmed.canEdit, requested.allSatisfy({ confirmed.fields[$0.key] == $0.value }) else {
                throw AdministrationLibraryError.backdropSettingsUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.backdropSettingsUnconfirmed
        }
    }

    func libraryImageTypeSettings(for library: AdministrationLibrary, scope: AdministrationLibraryDownloaderScope,
                                  isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryImageTypeSettings {
        guard supportsImageOptionsScope(scope, for: library) else { throw AdministrationConfigurationError.unsupported }
        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        let typeOptions = try AdministrationLibraryTypeOptions(scope, in: document.options)
        let catalog = try await libraryImageOptionsCatalog(scope, isCurrent: isCurrent)
        let advertised = Self.advertisedImageTypes(catalog.types, for: scope)
        guard !advertised.isEmpty else { throw AdministrationConfigurationError.unsupported }
        return AdministrationLibraryImageTypeSettings(document.library, scope: scope, accountID: currentAccountID, typeOptions: typeOptions,
                                                    catalog: catalog.row, advertised: advertised)
    }

    func saveLibraryImageTypeSettings(_ selections: [AdministrationLibraryImageType: Bool], from previous: AdministrationLibraryImageTypeSettings,
                                    isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryImageTypeSettings {
        let scope = previous.scope
        guard supportsImageOptionsScope(scope, for: previous.library),
              selections.keys.allSatisfy({ previous.limits[$0] != nil }) else {
            throw AdministrationConfigurationError.unsupported
        }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let edits = selections.filter { previous.rows[$0.key] != .configured($0.value) }
        guard !edits.isEmpty else { return previous }

        let catalog: (row: [String: Any], types: [String])
        do {
            catalog = try await libraryImageOptionsCatalog(scope, isCurrent: isCurrent)
        } catch AdministrationConfigurationError.unsupported {
            throw AdministrationConfigurationError.changed
        }
        let advertised = Self.advertisedImageTypes(catalog.types, for: scope)
        guard edits.keys.allSatisfy({ advertised.contains($0) }) else { throw AdministrationConfigurationError.changed }
        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        var typeOptions = try AdministrationLibraryTypeOptions(scope, in: current.options)
        let settings = AdministrationLibraryImageTypeSettings(current.library, scope: scope, accountID: currentAccountID, typeOptions: typeOptions,
                                                            catalog: catalog.row, advertised: advertised)
        guard edits.keys.allSatisfy({ settings.limits[$0] != nil }) else { throw AdministrationConfigurationError.changed }
        var changed = false
        for (type, enabled) in edits {
            var row = try AdministrationLibraryTypeOptions(type: type.rawValue, arrayKey: "ImageOptions", in: typeOptions.options)
            guard let limit = previous.limits[type] else { throw AdministrationConfigurationError.unsupported }
            let baseline: [AdministrationLibraryImageOptionField: Data] = [.limit: limit]
            if try AdministrationConfigurationDocument.merge([.limit: .integer(enabled ? 1 : 0)], baseline: baseline, into: &row.options) {
                typeOptions.options["ImageOptions"] = try row.replacingStoredRow()
                changed = true
            }
        }
        guard changed else { return settings }
        var options = current.options
        options["TypeOptions"] = try typeOptions.replacingStoredRow()
        try await submitLibraryOptions(options, for: current.library, isCurrent: isCurrent)
        do {
            let document = try await readLibraryOptionsDocument(for: current.library, isCurrent: isCurrent)
            let typeOptions = try AdministrationLibraryTypeOptions(scope, in: document.options)
            let confirmed = AdministrationLibraryImageTypeSettings(document.library, scope: scope, accountID: currentAccountID, typeOptions: typeOptions,
                                                                 catalog: catalog.row, advertised: advertised)
            guard edits.allSatisfy({ AdministrationLibraryImageOptionField.number(confirmed.limits[$0.key]) == ($0.value ? 1 : 0) }) else {
                throw AdministrationLibraryError.imageTypesUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.imageTypesUnconfirmed
        }
    }

    private static func advertisedImageTypes(_ types: [String], for scope: AdministrationLibraryDownloaderScope)
        -> [AdministrationLibraryImageType] {
        let candidates: [AdministrationLibraryImageType]
        switch scope {
        case .movie, .series: candidates = AdministrationLibraryImageType.allCases
        case .season: candidates = [.primary, .banner, .thumb]
        case .episode: return []
        }
        let advertised = candidates.filter { type in types.contains { $0.utf8.elementsEqual(type.rawValue.utf8) } }
        if scope == .season, advertised == [.primary], !Self.advertisesBackdrop(types) { return [] }
        return advertised
    }

    private static func advertisesBackdrop(_ types: [String]) -> Bool {
        types.contains { $0.utf8.elementsEqual("Backdrop".utf8) }
    }

    private func libraryImageOptionsCatalog(_ scope: AdministrationLibraryDownloaderScope,
                                            isCurrent: @escaping CurrentScope) async throws -> (row: [String: Any], types: [String]) {
        let available = try await availableLibraryOptions(type: scope.libraryKind, isCurrent: isCurrent, cacheControl: "no-store")
        let type = try AdministrationLibraryTypeOptions(scope, in: available)
        guard let types = type.options["SupportedImageTypes"] as? [String],
              let providers = type.options["ImageFetchers"] as? [[String: Any]], !providers.isEmpty else {
            throw AdministrationConfigurationError.unsupported
        }
        return (type.options, types)
    }

    private func libraryBackdropDefaults(_ scope: AdministrationLibraryDownloaderScope,
                                         isCurrent: @escaping CurrentScope) async throws -> [AdministrationLibraryImageOptionField: Data] {
        let catalog = try await libraryImageOptionsCatalog(scope, isCurrent: isCurrent)
        guard Self.advertisesBackdrop(catalog.types) else {
            throw AdministrationConfigurationError.unsupported
        }
        let backdrop = try AdministrationLibraryTypeOptions(type: "Backdrop", arrayKey: "DefaultImageOptions", in: catalog.row)
        return try AdministrationConfigurationDocument.fragments(AdministrationLibraryImageOptionField.allCases, in: backdrop.options)
    }

    func downloaderScope(for library: AdministrationLibrary) -> AdministrationLibraryDownloaderScope? {
        guard isEmby || providerKind == .jellyfin,
              let collection = library.collectionType.flatMap(AdministrationLibraryKind.init(rawValue:)) else { return nil }
        switch collection {
        case .movies: return .movie
        case .shows: return .series
        default: return nil
        }
    }

    func supportsImageOptionsScope(_ scope: AdministrationLibraryDownloaderScope, for library: AdministrationLibrary) -> Bool {
        let primary = downloaderScope(for: library)
        return primary == scope || (isEmby && primary == .series && scope == .season)
    }

    func libraryDownloaders(for library: AdministrationLibrary, kind: AdministrationLibraryDownloaderKind = .metadata,
                            scope requested: AdministrationLibraryDownloaderScope? = nil,
                            isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryDownloaderSettings {
        guard let initial = downloaderScope(for: library) else { throw AdministrationConfigurationError.unsupported }
        let preferred = requested ?? initial
        guard initial.selectableScopes.contains(preferred) else { throw AdministrationConfigurationError.unsupported }

        let document = try await readLibraryOptionsDocument(for: library, isCurrent: isCurrent)
        let preferredOptions = try AdministrationLibraryTypeOptions(preferred, in: document.options)
        let catalog = try await downloaderCatalog(for: initial, kind: kind, isCurrent: isCurrent)
        let scope = if requested == nil, catalog[preferred] == nil {
            initial.selectableScopes.first { catalog[$0] != nil } ?? preferred
        } else {
            preferred
        }
        let typeOptions = scope == preferred ? preferredOptions : try AdministrationLibraryTypeOptions(scope, in: document.options)
        return try AdministrationLibraryDownloaderSettings(document.library, accountID: currentAccountID, kind: kind, scope: scope,
                                                            typeOptions: typeOptions, catalog: catalog)
    }

    func saveLibraryDownloaders(_ selections: [Data: Bool], order: [Data]? = nil,
                                from previous: AdministrationLibraryDownloaderSettings,
                                isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryDownloaderSettings {
        let scope = previous.scope
        let kind = previous.kind
        guard downloaderScope(for: previous.library)?.selectableScopes.contains(scope) == true else {
            throw AdministrationConfigurationError.unsupported
        }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard previous.canEdit else { throw AdministrationConfigurationError.unsupported }
        let advertised = previous.advertisedDefaults
        guard selections.keys.allSatisfy({ advertised[$0] != nil }) else { throw AdministrationConfigurationError.unsupported }
        let changes = selections.filter { id, enabled in previous.isEnabled(id) != enabled }
        var edits: [AdministrationLibraryDownloaderSettings.Field: AdministrationConfigurationEdit] = [:]
        if !changes.isEmpty {
            var desired = previous.enabled.filter { changes[Data($0.utf8)] != false }
            desired.append(contentsOf: previous.providers.filter { changes[$0.id] == true }.map(\.name))
            edits[kind.enabledField] = .strings(desired)
        }
        if let order, let reordered = try previous.reorderedProviders(order) {
            edits[kind.orderField] = .nullableStrings(reordered)
        }
        guard !edits.isEmpty else { return previous }

        let catalog = try await downloaderCatalog(for: scope, kind: kind, isCurrent: isCurrent)
        guard let offered = catalog[scope]?.providers,
              Dictionary(uniqueKeysWithValues: offered.map { ($0.id, $0.defaultEnabled == true) }) == advertised else {
            throw AdministrationConfigurationError.changed
        }

        let current = try await readLibraryOptionsDocument(for: previous.library, isCurrent: isCurrent)
        var typeOptions = try AdministrationLibraryTypeOptions(scope, in: current.options)
        guard typeOptions.hasStoredRow,
              typeOptions.options[kind.enabledField.rawValue] is [String] else {
            throw AdministrationConfigurationError.changed
        }
        guard try AdministrationConfigurationDocument.merge(edits, baseline: previous.fields, into: &typeOptions.options) else {
            return try AdministrationLibraryDownloaderSettings(current.library, accountID: currentAccountID, kind: kind, scope: scope,
                                                                typeOptions: typeOptions, catalog: catalog)
        }
        let requested = try AdministrationConfigurationDocument.fragments(Array(edits.keys), in: typeOptions.options)
        var options = current.options
        options["TypeOptions"] = try typeOptions.replacingStoredRow()
        try await submitLibraryOptions(options, for: current.library, isCurrent: isCurrent)
        do {
            let document = try await readLibraryOptionsDocument(for: current.library, isCurrent: isCurrent)
            let typeOptions = try AdministrationLibraryTypeOptions(scope, in: document.options)
            let confirmed = try AdministrationLibraryDownloaderSettings(document.library, accountID: currentAccountID, kind: kind, scope: scope,
                                                                         typeOptions: typeOptions, catalog: catalog)
            guard requested.allSatisfy({ confirmed.fields[$0.key] == $0.value }) else {
                throw AdministrationLibraryError.libraryDownloadersUnconfirmed
            }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationLibraryError.libraryDownloadersUnconfirmed
        }
    }

    private func downloaderCatalog(for scope: AdministrationLibraryDownloaderScope, kind: AdministrationLibraryDownloaderKind,
                                   isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryDownloaderSettings.Catalog {
        let available = try await availableLibraryOptions(type: scope.libraryKind, isCurrent: isCurrent, cacheControl: "no-store")
        var catalog: AdministrationLibraryDownloaderSettings.Catalog = [:]
        for candidate in scope.selectableScopes {
            guard let row = try? AdministrationLibraryTypeOptions(candidate, in: available),
                  let providers = Self.advertisedLibraryProviders(row.options[kind.enabledField.rawValue]) else { continue }
            let imageTypes = row.options["SupportedImageTypes"] as? [String] ?? []
            catalog[candidate] = .init(providers: providers, offersBackdrop: Self.advertisesBackdrop(imageTypes),
                                       offersImageTypes: !Self.advertisedImageTypes(imageTypes, for: candidate).isEmpty)
        }
        return catalog
    }

    private static func advertisedLibraryProviders(_ value: Any?) -> [AdministrationLibraryDownloader]? {
        guard let raw = value as? [[String: Any]], !raw.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: raw),
              let providers = try? JSONDecoder().decode([AdministrationLibraryDownloader].self, from: data),
              providers.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  && $0.name.rangeOfCharacter(from: .controlCharacters) == nil }),
              Set(providers.map { $0.name.lowercased() }).count == providers.count else { return nil }
        return providers
    }

    private func libraryMetadataChoices(for field: AdministrationLibraryMetadataField,
                                        isCurrent: @escaping CurrentScope) async throws -> [AdministrationGeneralOption] {
        switch field {
        case .language: try await metadataLanguageOptions(isCurrent: isCurrent, cacheControl: "no-store")
        case .country: try await metadataCountryOptions(isCurrent: isCurrent, cacheControl: "no-store")
        default: throw AdministrationConfigurationError.unsupported
        }
    }

    private func submitLibraryOptions(_ options: [String: Any], for library: AdministrationLibrary,
                                      isCurrent: @escaping CurrentScope) async throws {
        guard let id = library.serverID else { throw AdministrationLibraryError.libraryChanged }
        let body = try JSONSerialization.data(withJSONObject: ["Id": id, "LibraryOptions": options])
        do {
            _ = try await administrationRequest(path: ["Library", "VirtualFolders", "LibraryOptions"], method: "POST", body: body,
                                                 contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            // Confirm the server state once if the save acknowledgement is lost.
        }
    }

    private func readLibraryOptionsDocument(for library: AdministrationLibrary, isCurrent: @escaping CurrentScope) async throws
        -> (library: AdministrationLibrary, options: [String: Any]) {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard let id = library.serverID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AdministrationLibraryError.missingIdentity
        }
        let data = try await administrationRequest(path: managedLibraryRoute, isCurrent: isCurrent, cacheControl: "no-store")
        let inventory = try JSONDecoder().decode(AdministrationRecords<AdministrationLibrary>.self, from: data)
        let raw = try JSONSerialization.jsonObject(with: data)
        let rows = (raw as? [[String: Any]]) ?? ((raw as? [String: Any])?["Items"] as? [[String: Any]])
        guard let rows, rows.count == inventory.items.count,
              inventory.totalCount == nil || inventory.totalCount == rows.count else {
            throw AdministrationLibraryError.libraryChanged
        }
        let selected = try selectedLibraryIndex(id, matching: library, in: inventory.items)
        let current = inventory.items[selected]
        guard let options = rows[selected]["LibraryOptions"] as? [String: Any] else {
            throw AdministrationConfigurationError.unsupported
        }
        guard let locations = current.locations, let pathInfos = options["PathInfos"] as? [[String: Any]] else {
            throw AdministrationConfigurationError.changed
        }
        let paths = pathInfos.compactMap { $0["Path"] as? String }
        let advertised = Dictionary(grouping: paths, by: libraryFolderIdentity).mapValues(\.count)
        let registered = Dictionary(grouping: locations, by: libraryFolderIdentity).mapValues(\.count)
        guard paths.count == pathInfos.count, advertised == registered else { throw AdministrationConfigurationError.changed }
        return (current, options)
    }

    private func selectedLibraryIndex(_ id: String, matching library: AdministrationLibrary, in inventory: [AdministrationLibrary]) throws -> Int {
        let identified = inventory.indices.filter { inventory[$0].serverID?.caseInsensitiveCompare(id) == .orderedSame }
        let named = inventory.filter { $0.name.caseInsensitiveCompare(library.name) == .orderedSame }
        guard identified.count == 1, named.count == 1, let index = identified.first else {
            throw AdministrationLibraryError.libraryChanged
        }
        let current = inventory[index]
        guard let serverID = current.serverID, serverID.utf8.elementsEqual(id.utf8),
              current.name.utf8.elementsEqual(library.name.utf8), current.collectionType == library.collectionType,
              current.locations != nil else { throw AdministrationLibraryError.libraryChanged }
        return index
    }

    func libraryScanTask() async throws -> AdministrationTask? {
        let visibility = URLQueryItem(name: isEmby ? "IsHidden" : "isHidden", value: "false")
        let data = try await administrationRequest(path: ["ScheduledTasks"], query: [visibility])
        return try JSONDecoder().decode(AdministrationRecords<AdministrationTask>.self, from: data).items
            .first { $0.key == "RefreshLibrary" }
    }

    func scanAllLibraries() async throws -> Bool {
        guard let task = try await libraryScanTask() else { throw AdministrationLibraryError.scanUnavailable }
        guard task.state == "Idle" else { return false }
        try await setTaskRunning(true, id: task.id)
        return true
    }

    func scanLibrary(id: String, mode: AdministrationLibraryScanMode, replaceImages: Bool, regenerateTrickplay: Bool) async throws {
        guard !id.isEmpty else { throw AdministrationLibraryError.missingIdentity }
        let options = [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "MetadataRefreshMode", value: mode.serverMode),
            URLQueryItem(name: "ImageRefreshMode", value: mode.serverMode),
            URLQueryItem(name: "ReplaceAllMetadata", value: String(mode == .replaceAll)),
            URLQueryItem(name: "ReplaceAllImages", value: String(mode != .scan && replaceImages)),
            URLQueryItem(name: "RegenerateTrickplay", value: String(mode != .scan && regenerateTrickplay))
        ]
        _ = try await administrationRequest(path: ["Items", id, "Refresh"], query: options, method: "POST")
    }

    func createLibrary(name: String, type: AdministrationLibraryKind, paths: [String]) async throws {
        let name = try libraryName(name)
        var seen: Set<String> = []
        let paths = paths.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted }
        guard !paths.isEmpty else { throw AdministrationLibraryError.missingFolders }
        for path in paths { try await validateLibraryFolder(path) }
        let available = try await availableLibraryOptions(type: type)
        var options = AdministrationLibraryDefaults.options(available: available)
        options["PathInfos"] = paths.map { ["Path": $0] }
        let payload = try JSONSerialization.data(withJSONObject: ["LibraryOptions": options])
        var query = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "refreshLibrary", value: "true")]
        if type != .mixed { query.append(URLQueryItem(name: "collectionType", value: type.rawValue)) }
        _ = try await administrationRequest(path: ["Library", "VirtualFolders"], query: query, method: "POST", body: payload)
    }

    func renameLibrary(_ library: AdministrationLibrary, name: String) async throws {
        let name = try libraryName(name)
        guard name != library.name else { return }
        var query = try await libraryIdentityQuery(library)
        query.append(URLQueryItem(name: "newName", value: name))
        _ = try await administrationRequest(path: ["Library", "VirtualFolders", "Name"], query: query, method: "POST")
    }

    func removeLibrary(_ library: AdministrationLibrary) async throws {
        let query = try await libraryIdentityQuery(library)
        _ = try await administrationRequest(path: ["Library", "VirtualFolders"], query: query, method: "DELETE")
    }

    func libraryFolders(path: String?, isCurrent: CurrentScope? = nil) async throws -> [AdministrationServerPathEntry] {
        try await environmentEntries(path: path, includeFiles: false, isCurrent: isCurrent)
    }

    func jellyfinServerFiles(path: String?, isCurrent: @escaping CurrentScope = { true }) async throws
        -> [AdministrationServerPathEntry] {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        return try await serverFileEntries(path: path, requiringAbsolutePath: false, isCurrent: isCurrent)
    }

    func embyServerFiles(path: String?, isCurrent: @escaping CurrentScope = { true }) async throws
        -> [AdministrationServerPathEntry] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        return try await serverFileEntries(path: path, requiringAbsolutePath: true, isCurrent: isCurrent)
    }

    private func serverFileEntries(path: String?, requiringAbsolutePath: Bool, isCurrent: @escaping CurrentScope) async throws
        -> [AdministrationServerPathEntry] {
        func isAccepted(_ candidate: String) -> Bool {
            (try? requireLocalServerPath(candidate)) != nil
                && (!requiringAbsolutePath || administrationIsAbsoluteServerPath(candidate))
        }
        if let path, !isAccepted(path) { throw AdministrationServerPathError.invalidLocalPath }
        let entries = try await environmentEntries(path: path, includeFiles: true, isCurrent: isCurrent)
        return entries.filter {
            guard isAccepted($0.path) else { return false }
            return path == nil ? $0.kind != .file : $0.kind != .unknown
        }
    }

    private func environmentEntries(path: String?, includeFiles: Bool, isCurrent: CurrentScope?) async throws
        -> [AdministrationServerPathEntry] {
        let data: Data
        if let path {
            let query = [
                URLQueryItem(name: isEmby ? "Path" : "path", value: path),
                URLQueryItem(name: isEmby ? "IncludeFiles" : "includeFiles", value: String(includeFiles)),
                URLQueryItem(name: isEmby ? "IncludeDirectories" : "includeDirectories", value: "true")
            ]
            data = try await administrationRequest(path: ["Environment", "DirectoryContents"], query: query, isCurrent: isCurrent)
        } else {
            data = try await administrationRequest(path: ["Environment", "Drives"], isCurrent: isCurrent)
        }
        return try JSONDecoder().decode(AdministrationRecords<AdministrationServerPathEntry>.self, from: data).items
            .filter { !$0.path.isEmpty }
    }

    func libraryParentPath(_ path: String, isCurrent: CurrentScope? = nil) async throws -> String? {
        let query = [URLQueryItem(name: isEmby ? "Path" : "path", value: path)]
        let data = try await administrationRequest(path: ["Environment", "ParentPath"], query: query, isCurrent: isCurrent)
        if let decoded = try? JSONDecoder().decode(String?.self, from: data) { return decoded.isEmpty ? nil : decoded }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text == "null" ? nil : text
    }

    func validateLibraryFolder(_ path: String, writable: Bool = false, isCurrent: CurrentScope? = nil) async throws {
        if isEmby && writable {
            // Emby probes writability only when IsFile is omitted.
            try await validateEnvironmentPath(path, isFile: false, writable: false, isCurrent: isCurrent)
            try await validateEnvironmentPath(path, isFile: nil, writable: true, isCurrent: isCurrent)
            return
        }
        try await validateEnvironmentPath(path, isFile: false, writable: writable, isCurrent: isCurrent)
    }

    func validateJellyfinWritableFolder(_ path: String, isCurrent: @escaping CurrentScope = { true }) async throws {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        try requireLocalServerPath(path)
        try await validateLibraryFolder(path, isCurrent: isCurrent)
        // Jellyfin probes write access only when IsFile is omitted.
        try await validateEnvironmentPath(path, isFile: nil, writable: true, isCurrent: isCurrent)
    }

    func validateJellyfinServerFile(_ path: String, isCurrent: @escaping CurrentScope = { true }) async throws {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        try requireLocalServerPath(path)
        try await validateEnvironmentPath(path, isFile: true, writable: false, isCurrent: isCurrent)
    }

    func validateEmbyServerFile(_ path: String, isCurrent: @escaping CurrentScope = { true }) async throws {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        try requireLocalServerPath(path)
        guard administrationIsAbsoluteServerPath(path) else { throw AdministrationServerPathError.invalidLocalPath }
        try await validateEnvironmentPath(path, isFile: true, writable: false, isCurrent: isCurrent)
    }

    private func validateEnvironmentPath(_ path: String, isFile: Bool?, writable: Bool, isCurrent: CurrentScope?) async throws {
        var values: [String: Any] = [isEmby ? "ValidateWriteable" : "ValidateWritable": writable, "Path": path]
        if let isFile { values["IsFile"] = isFile }
        let body = try JSONSerialization.data(withJSONObject: values)
        _ = try await administrationRequest(path: ["Environment", "ValidatePath"], method: "POST", body: body, isCurrent: isCurrent)
    }

    private func requireLocalServerPath(_ path: String) throws {
        let candidate = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AdministrationServerPathError.invalidLocalPath
        }
        if let scheme = candidate.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#,
                                        options: .regularExpression) {
            let windowsPath = candidate[scheme].count == 2 && !candidate[scheme.upperBound...].hasPrefix("//")
            guard windowsPath else { throw AdministrationServerPathError.invalidLocalPath }
        }
    }

    private func libraryName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AdministrationLibraryError.missingName }
        return name
    }

    private func libraryIdentityQuery(_ library: AdministrationLibrary) async throws -> [URLQueryItem] {
        var query = [URLQueryItem(name: "name", value: library.name), URLQueryItem(name: "refreshLibrary", value: "true")]
        if isEmby {
            guard let id = library.serverID else { throw AdministrationLibraryError.missingIdentity }
            query.append(URLQueryItem(name: "Id", value: id))
        } else {
            let current = try await managedLibraries().first { $0.name == library.name }
            guard let current, current.serverID == library.serverID,
                  current.serverID != nil || current.locations == library.locations else {
                throw AdministrationLibraryError.libraryChanged
            }
        }
        return query
    }

    private func librarySubtitleFetchers(for library: AdministrationLibrary, options: [String: Any],
                                         isCurrent: @escaping CurrentScope) async throws -> Set<Data> {
        guard isEmby, let type = library.collectionType.flatMap(AdministrationLibraryKind.init(rawValue:)),
              [.movies, .shows, .musicVideos, .mixed].contains(type),
              options[AdministrationLibraryScanningField.disabledSubtitleFetchers.rawValue] is [String]
                || options[AdministrationLibraryScanningField.subtitleDownloadLanguages.rawValue] is [String]
                || AdministrationLibraryScanningField.subtitleRuleFields.contains(where: { options[$0.rawValue] != nil }) else { return [] }
        do {
            let available = try await availableLibraryOptions(type: type, isCurrent: isCurrent,
                                                               cacheControl: "no-store", includeMixedType: true)
            guard let offers = available["SubtitleFetchers"] as? [[String: Any]] else { return [] }
            let names: Set<Data> = Set(offers.compactMap { offer in
                guard let name = offer["Name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return Data(name.utf8)
            })
            return names.count == offers.count ? names : []
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            return []
        }
    }

    private func librarySubtitleLanguageChoices(isCurrent: @escaping CurrentScope) async throws -> [AdministrationGeneralOption] {
        let response: Data
        do {
            response = try await administrationRequest(path: ["Localization", "Cultures"],
                                                       isCurrent: isCurrent, cacheControl: "no-store")
        } catch MediaServerError.http(404) {
            return []
        }
        guard let rows = try? JSONSerialization.jsonObject(with: response) as? [Any] else { return [] }
        var seen: Set<String> = []
        return rows.compactMap { entry in
            guard let row = entry as? [String: Any],
                  let advertised = row["ThreeLetterISOLanguageName"] as? String,
                  advertised.utf8.count == 3,
                  advertised.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),
                  let title = ["DisplayName", "Name"].compactMap({ row[$0] as? String })
                    .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            else { return nil }
            let code = advertised.lowercased()
            guard seen.insert(code).inserted else { return nil }
            return AdministrationGeneralOption(code: code, title: title)
        }
    }

    private func availableLibraryOptions(type: AdministrationLibraryKind, isCurrent: CurrentScope? = nil,
                                         cacheControl: String? = nil, includeMixedType: Bool = false) async throws -> [String: Any] {
        var query = [URLQueryItem(name: isEmby ? "IsNewLibrary" : "isNewLibrary", value: "false")]
        if type != .mixed || includeMixedType {
            query.append(URLQueryItem(name: isEmby ? "LibraryContentType" : "libraryContentType", value: type.rawValue))
        }
        do {
            let response = try await administrationRequest(path: ["Libraries", "AvailableOptions"], query: query,
                                                           isCurrent: isCurrent, cacheControl: cacheControl)
            return try JSONSerialization.jsonObject(with: response) as? [String: Any] ?? [:]
        } catch MediaServerError.http(404) {
            return [:]
        }
    }
}

private func libraryUsesWindowsPath(_ path: String) -> Bool {
    path.hasPrefix("\\\\") || path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil
}

private func libraryFolderComponents(_ path: String) -> [String] {
    let separators = libraryUsesWindowsPath(path) ? CharacterSet(charactersIn: "/\\") : CharacterSet(charactersIn: "/")
    return path.components(separatedBy: separators).filter { !$0.isEmpty && $0 != "." }
}

private func libraryFolderIdentity(_ path: String) -> Data {
    let compact = libraryFolderComponents(path).joined(separator: "/")
    // Fold case for Windows paths and preserve POSIX spelling as bytes.
    let normalized = libraryUsesWindowsPath(path) ? "windows:" + compact.lowercased() : "posix:" + compact
    return Data(normalized.utf8)
}

enum AdministrationLibraryError: LocalizedError {
    case missingName
    case missingFolders
    case missingIdentity
    case libraryChanged
    case folderAlreadyPresent
    case folderAddUnconfirmed
    case folderRemovalUnconfirmed
    case scanningOptionsUnconfirmed
    case metadataOptionsUnconfirmed
    case metadataSaversUnconfirmed
    case libraryDownloadersUnconfirmed
    case backdropSettingsUnconfirmed
    case imageTypesUnconfirmed
    case scanUnavailable

    var errorDescription: String? {
        switch self {
        case .missingName: "Enter a library name."
        case .missingFolders: "Add at least one folder from the server."
        case .missingIdentity: "The server did not provide a library ID."
        case .libraryChanged: "The library changed on the server. Refresh the list and confirm it again."
        case .folderAlreadyPresent: "This folder is already in the library."
        case .folderAddUnconfirmed: "The server did not confirm the folder addition. Refresh the folders before trying again."
        case .folderRemovalUnconfirmed: "The server did not confirm the folder removal. Refresh the folders before trying again."
        case .scanningOptionsUnconfirmed: "The server did not confirm the library scanning settings."
        case .metadataOptionsUnconfirmed: "The server did not confirm the library metadata settings."
        case .metadataSaversUnconfirmed: "The server did not confirm the metadata savers."
        case .libraryDownloadersUnconfirmed: "The server did not confirm the library downloaders."
        case .backdropSettingsUnconfirmed: "The server did not confirm the backdrop settings."
        case .imageTypesUnconfirmed: "The server did not confirm the image types."
        case .scanUnavailable: "The server did not provide a library scan task."
        }
    }
}

enum AdministrationLibraryScanMode: String, CaseIterable, Identifiable, Sendable {
    case scan = "Scan for New and Updated Files"
    case search = "Search for Missing Metadata"
    case replaceAll = "Replace All Metadata"

    var id: Self { self }
    var serverMode: String { self == .scan ? "Default" : "FullRefresh" }
}

enum AdministrationLibraryKind: String, CaseIterable, Identifiable, Sendable {
    case movies
    case shows = "tvshows"
    case music
    case musicVideos = "musicvideos"
    case books
    case homeVideos = "homevideos"
    case mixed

    var id: Self { self }

    var title: String {
        switch self {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .music: "Music"
        case .musicVideos: "Music Videos"
        case .books: "Books"
        case .homeVideos: "Home Videos and Photos"
        case .mixed: "Mixed Movies and Shows"
        }
    }
}

enum AdministrationServerPathError: Error {
    case invalidLocalPath
}

struct AdministrationServerPathEntry: Decodable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable { case directory, file, unknown }

    let name: String
    let path: String
    let kind: Kind

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name = "Name", path = "Path", type = "Type", isDirectory = "IsDirectory"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decodeIfPresent(String.self, forKey: .path) ?? ""
        let label = try values.decodeIfPresent(String.self, forKey: .name)
        name = label?.isEmpty == false ? label ?? path : path
        let flag = (try? values.decodeIfPresent(Bool.self, forKey: .isDirectory)).map { $0 ? Kind.directory : .file }
        let declared: Kind? = switch try? values.decodeIfPresent(String.self, forKey: .type) {
        case "Directory": .directory
        case "File": .file
        default: nil
        }
        kind = if let declared, let flag, declared != flag { .unknown } else { declared ?? flag ?? .unknown }
    }
}

private enum AdministrationLibraryDefaults {
    static func options(available: [String: Any]) -> [String: Any] {
        var options = available["DefaultLibraryOptions"] as? [String: Any] ?? jellyfin
        let savers = providers(available["MetadataSavers"])
        if !savers.isEmpty, options["MetadataSavers"] == nil {
            options["MetadataSavers"] = savers.filter(\.enabled).map(\.name)
        }
        let readers = providers(available["MetadataReaders"])
        if !readers.isEmpty {
            options["LocalMetadataReaderOrder"] = order(readers, existing: options["LocalMetadataReaderOrder"])
        }
        for (source, disabled, ranking) in [
            ("SubtitleFetchers", "DisabledSubtitleFetchers", "SubtitleFetcherOrder"),
            ("LyricFetchers", "DisabledLyricFetchers", "LyricFetcherOrder"),
            ("LyricsFetchers", "DisabledLyricsFetchers", "LyricsFetcherOrder"),
            ("MediaSegmentProviders", "DisabledMediaSegmentProviders", "MediaSegmentProviderOrder")
        ] {
            let list = providers(available[source])
            guard !list.isEmpty else { continue }
            options[ranking] = order(list, existing: options[ranking])
            if options[disabled] == nil { options[disabled] = list.filter { !$0.enabled }.map(\.name) }
        }
        var typeOptions = options["TypeOptions"] as? [[String: Any]] ?? []
        for availableType in available["TypeOptions"] as? [[String: Any]] ?? [] {
            guard let type = availableType["Type"] as? String else { continue }
            let index = typeOptions.firstIndex { $0["Type"] as? String == type }
            var configuration = index.map { typeOptions[$0] } ?? ["Type": type]
            var changed = false
            for (key, ranking) in [("MetadataFetchers", "MetadataFetcherOrder"), ("ImageFetchers", "ImageFetcherOrder"),
                                   ("SimilarItemProviders", "SimilarItemProviderOrder")] {
                let list = providers(availableType[key])
                guard !list.isEmpty else { continue }
                changed = true
                configuration[ranking] = order(list, existing: configuration[ranking])
                if configuration[key] == nil { configuration[key] = list.filter(\.enabled).map(\.name) }
            }
            if let index {
                typeOptions[index] = configuration
            } else if changed {
                typeOptions.append(configuration)
            }
        }
        options["TypeOptions"] = typeOptions
        return options
    }

    private static func providers(_ raw: Any?) -> [(name: String, enabled: Bool)] {
        (raw as? [[String: Any]] ?? []).compactMap { provider in
            guard let name = provider["Name"] as? String else { return nil }
            return (name, provider["DefaultEnabled"] as? Bool == true)
        }
    }

    private static func order(_ providers: [(name: String, enabled: Bool)], existing: Any?) -> [String] {
        var seen: Set<String> = []
        return ((existing as? [String] ?? []) + providers.map(\.name)).filter { seen.insert($0).inserted }
    }

    private static var jellyfin: [String: Any] {
        [
            "Enabled": true, "EnablePhotos": true, "EnableRealtimeMonitor": true, "EnableLUFSScan": true,
            "ExtractTrickplayImagesDuringLibraryScan": false, "SaveTrickplayWithMedia": false,
            "EnableTrickplayImageExtraction": false, "ExtractChapterImagesDuringLibraryScan": false,
            "EnableChapterImageExtraction": false, "EnableInternetProviders": true, "SaveLocalMetadata": false,
            "EnableAutomaticSeriesGrouping": false, "PreferredMetadataLanguage": "", "MetadataCountryCode": "",
            "SeasonZeroDisplayName": "Specials", "AutomaticRefreshIntervalDays": 0, "EnableEmbeddedTitles": false,
            "EnableEmbeddedExtrasTitles": false, "EnableEmbeddedEpisodeInfos": false, "AllowEmbeddedSubtitles": "AllowAll",
            "SkipSubtitlesIfEmbeddedSubtitlesPresent": false, "SkipSubtitlesIfAudioTrackMatches": false,
            "SaveSubtitlesWithMedia": true, "SaveLyricsWithMedia": false, "RequirePerfectSubtitleMatch": true,
            "AutomaticallyAddToCollection": false, "PreferNonstandardArtistsTag": false, "UseCustomTagDelimiters": false,
            "SubtitleDownloadLanguages": [String](), "CustomTagDelimiters": ["/", "|", ";", "\\"],
            "DelimiterWhitelist": [String](), "TypeOptions": [[String: Any]]()
        ]
    }
}
