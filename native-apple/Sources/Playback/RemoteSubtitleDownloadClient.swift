import Foundation

struct RemoteSubtitleResult: Decodable, RemoteSubtitleListItem, Sendable {
    let id: String
    let name: String?
    let provider: String?
    let language: String?
    let format: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", author = "Author", provider = "ProviderName", language = "Language", format = "Format"
        case isoLanguage = "ThreeLetterISOLanguageName"
        case plexID = "id", plexTitle = "title", plexProvider = "providerTitle"
        case plexLanguage = "languageCode", plexFormat = "format"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ keys: CodingKeys...) -> String? {
            keys.lazy.compactMap { try? fields.decode(String.self, forKey: $0) }.first
        }
        id = string(.id, .plexID) ?? [CodingKeys.id, .plexID].lazy.compactMap {
            (try? fields.decode(Int.self, forKey: $0)).map(String.init)
        }.first ?? ""
        name = string(.name, .author, .plexTitle)
        provider = string(.provider, .plexProvider)
        language = string(.isoLanguage, .language, .plexLanguage)
        format = string(.format, .plexFormat)
    }

    var label: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Subtitle") }

    var details: String {
        let localizedLanguage = language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
        return [provider, localizedLanguage, format?.uppercased()].compactMap { $0 }.joined(separator: " · ")
    }
}

struct DownloadedSubtitleSelection {
    let track: PlaybackSubtitleTrack
    let tracks: [PlaybackSubtitleTrack]
}

struct RemoteSubtitleDownloadClient: Sendable {
    static let appearanceDelays: [Duration] = [
        .milliseconds(300), .milliseconds(300), .milliseconds(500), .milliseconds(700), .seconds(1), .seconds(1),
        .milliseconds(1500), .seconds(2), .seconds(2), .seconds(3), .seconds(3), .seconds(4)
    ]

    let server: MediaServer
    let itemID: String
    let sourceID: String
    var plexPartID: Int? = nil
    var jellyfinPreplayParentID: String? = nil
    var transport: @Sendable (URLRequest) async throws -> Data = MediaServer.sendRequest

    private var hasBoundSource: Bool {
        !server.session.token.isEmpty && !server.session.userID.isEmpty && !itemID.isEmpty && !sourceID.isEmpty
    }

    func hasPermission() async throws -> Bool {
        guard hasBoundSource else { return false }
        if server.session.kind == .plex {
            guard Self.isPlexID(itemID), Self.isPlexID(sourceID) else { return false }
            // Plex authorizes subtitle operations separately from original-file downloads.
            _ = try await transport(server.request(path: []))
            return true
        }
        return try await permittedViewer() != nil
    }

    #if os(tvOS)
    struct JellyfinPreplaySearchApproval {
        let primarySubtitleLanguage: String?
    }

    func approveJellyfinPreplaySearch() async throws -> JellyfinPreplaySearchApproval? {
        guard hasBoundSource, server.session.kind == .jellyfin, jellyfinPreplayParentID != nil,
              let account = try await permittedViewer() else { return nil }
        return .init(primarySubtitleLanguage: account.primarySubtitleLanguage)
    }
    #endif

    private func permittedViewer() async throws -> Account? {
        let session = server.session
        let user = session.kind == .emby ? session.userID : "Me"
        let data = try await transport(server.request(path: ["Users", user]))
        let account = try JSONDecoder().decode(Account.self, from: data)
        guard account.id.caseInsensitiveCompare(session.userID) == .orderedSame,
              account.policy?.canDownload == true else { return nil }
        if let jellyfinPreplayParentID, try await !isAuthorizedJellyfinPreplayEdition(parentID: jellyfinPreplayParentID) {
            return nil
        }
        return account
    }

    func search(language: String) async throws -> [RemoteSubtitleResult] {
        guard Self.isSearchLanguage(language) else { throw MediaServerError.invalidURL }
        guard try await hasPermission() else { throw MediaServerError.http(403) }
        return try await searchAuthorized(language: language)
    }

    #if os(tvOS)
    func searchSavedLanguages(_ languages: [String]) async throws -> [RemoteSubtitleResult] {
        guard server.session.kind == .jellyfin, jellyfinPreplayParentID != nil,
              (1...JellyfinTVSavedSubtitleSearchLanguages.limit).contains(languages.count),
              languages.allSatisfy(Self.isSearchLanguage) else { throw MediaServerError.invalidURL }
        guard try await hasPermission() else { throw MediaServerError.http(403) }
        try Task.checkCancellation()

        var byLanguage = Array(repeating: [RemoteSubtitleResult](), count: languages.count)
        var firstError: Error?
        await withTaskGroup(of: (Int, Result<[RemoteSubtitleResult], Error>).self) { group in
            for (index, language) in languages.enumerated() {
                group.addTask {
                    do { return (index, .success(try await searchAuthorized(language: language))) }
                    catch { return (index, .failure(error)) }
                }
            }
            for await (index, result) in group {
                switch result {
                case .success(let matches): byLanguage[index] = matches
                case .failure(let error): if firstError == nil { firstError = error }
                }
            }
        }
        try Task.checkCancellation()
        var seen = Set<String>()
        let matches = byLanguage.flatMap { $0 }.filter { seen.insert($0.id).inserted }
        if matches.isEmpty, let firstError { throw firstError }
        return matches
    }
    #endif

    private static func isSearchLanguage(_ language: String) -> Bool {
        (2...3).contains(language.utf8.count) && language.utf8.allSatisfy { (97...122).contains($0) }
    }

    private func searchAuthorized(language: String) async throws -> [RemoteSubtitleResult] {
        try Task.checkCancellation()
        let matches: [RemoteSubtitleResult]
        if server.session.kind == .plex {
            let code = try Self.plexLanguage(language)
            let query = [URLQueryItem(name: "language", value: code)]
            let data = try await transport(server.request(path: plexRoute, query: query))
            matches = try JSONDecoder().decode(PlexSearchPage.self, from: data).container.streams ?? []
        } else {
            let data = try await transport(server.request(path: route + [language]))
            matches = try JSONDecoder().decode([RemoteSubtitleResult].self, from: data)
        }
        var seen = Set<String>()
        return matches.filter { result in
            let valid = server.session.kind == .plex ? Self.isPlexID(result.id)
                : !result.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return valid && seen.insert(result.id).inserted
        }
    }

    @MainActor
    func download(_ result: RemoteSubtitleResult, delays: [Duration] = Self.appearanceDelays,
                  isCurrent: () -> Bool) async throws -> DownloadedSubtitleSelection? {
        try checkCurrent(isCurrent)
        guard try await hasPermission() else { throw MediaServerError.http(403) }
        let before = try await sourceTracks()
        try checkCurrent(isCurrent)
        guard let before else { throw PlaybackFailure("The selected media version is no longer available.") }
        _ = try await transport(downloadRequest(result.id))
        try checkCurrent(isCurrent)
        let deadline = ContinuousClock.now + .seconds(20)
        for attempt in 0...delays.count {
            try checkCurrent(isCurrent)
            guard ContinuousClock.now < deadline else { return nil }
            let refreshed: [PlaybackSubtitleTrack]?
            do {
                refreshed = try await sourceTracks()
            } catch MediaServerError.http(let code) where code == 401 || code == 403 {
                throw MediaServerError.http(code)
            } catch {
                try Task.checkCancellation()
                refreshed = nil
            }
            try checkCurrent(isCurrent)
            if let refreshed {
                // Adding a sidecar can renumber every following stream in Jellyfin.
                let newTracks = refreshed.filter { candidate in
                    !before.contains { candidate.matchesSourceMetadata(of: $0) }
                }
                if newTracks.count == 1, let track = newTracks.first {
                    return DownloadedSubtitleSelection(track: track, tracks: refreshed)
                }
            }
            if attempt == delays.count { return nil }
            try await Task.sleep(until: min(deadline, ContinuousClock.now + delays[attempt]), clock: .continuous)
        }
        return nil
    }

    private var route: [String] { ["Items", itemID, "RemoteSearch", "Subtitles"] }
    private var plexItem: [String] { ["library", "metadata", itemID] }
    private var plexRoute: [String] { plexItem + ["subtitles"] }

    private func downloadRequest(_ id: String) throws -> URLRequest {
        if server.session.kind == .plex {
            guard Self.isPlexID(id) else { throw MediaServerError.invalidURL }
            let query = [URLQueryItem(name: "key", value: "/library/streams/\(id)")]
            return try server.request(path: plexRoute, query: query, method: "PUT")
        }
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MediaServerError.invalidURL }
        return try server.request(path: route + [id], method: "POST")
    }

    private func sourceTracks() async throws -> [PlaybackSubtitleTrack]? {
        if server.session.kind == .plex {
            guard let plexPartID, plexPartID > 0 else { return nil }
            var request = try server.request(path: plexItem)
            request.timeoutInterval = 4
            let data = try await transport(request)
            return try PlexCatalog.decodeExternalSubtitles(data, itemID: itemID, sourceID: sourceID, partID: plexPartID,
                                                           baseURL: server.session.baseURL)
        }
        let detail = try await jellyfinOrEmbyDetail(itemID)
        guard let source = detail.sources?.first(where: { $0.id.caseInsensitiveCompare(sourceID) == .orderedSame }) else {
            return nil
        }
        return source.streams?.tracks ?? []
    }

    private func isAuthorizedJellyfinPreplayEdition(parentID: String) async throws -> Bool {
        guard server.session.kind == .jellyfin, itemID == sourceID else { return false }
        let parent = try await jellyfinOrEmbyDetail(parentID)
        guard parent.isVideoItem(parentID), parent.sources?.filter({
            $0.id.caseInsensitiveCompare(sourceID) == .orderedSame
        }).count == 1 else { return false }
        // Jellyfin searches and saves against the addressed Video's file.
        let edition = parentID.caseInsensitiveCompare(itemID) == .orderedSame ? parent : try await jellyfinOrEmbyDetail(itemID)
        return edition.isVideoItem(itemID) && edition.sources?.first?.id.caseInsensitiveCompare(sourceID) == .orderedSame
    }

    private func jellyfinOrEmbyDetail(_ id: String) async throws -> Detail {
        var request = try server.request(path: ["Users", server.session.userID, "Items", id], query: [
            URLQueryItem(name: "Fields", value: "MediaSources,MediaStreams"),
        ])
        request.timeoutInterval = 4
        let data = try await transport(request)
        return try JSONDecoder().decode(Detail.self, from: data)
    }

    @MainActor
    private func checkCurrent(_ isCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }

    private static func isPlexID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func plexLanguage(_ language: String) throws -> String {
        guard let code = twoLetterLanguage(language) else { throw MediaServerError.invalidURL }
        return code
    }

    static func twoLetterLanguage(_ language: String) -> String? {
        let bibliographic = [
            "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho",
            "cze": "ces", "dut": "nld", "fre": "fra", "geo": "kat", "ger": "deu",
            "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa",
            "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym"
        ]
        let identifier = Locale.Language(identifier: bibliographic[language] ?? language)
        guard let code = identifier.languageCode?.identifier(.alpha2), code.utf8.count == 2 else { return nil }
        return code
    }

    private struct PlexSearchPage: Decodable {
        struct Container: Decodable {
            let streams: [RemoteSubtitleResult]?
            enum CodingKeys: String, CodingKey { case streams = "Stream" }
        }

        let container: Container
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
    }

    private struct Account: Decodable {
        struct Policy: Decodable {
            let administrator: Bool?
            let disabled: Bool?
            let management: Bool?
            let downloading: Bool?

            var canDownload: Bool {
                disabled != true && (administrator == true || management == true || downloading == true)
            }

            enum CodingKeys: String, CodingKey {
                case administrator = "IsAdministrator", disabled = "IsDisabled"
                case management = "EnableSubtitleManagement", downloading = "EnableSubtitleDownloading"
            }
        }

        let id: String
        let policy: Policy?
        let primarySubtitleLanguage: String?

        enum CodingKeys: String, CodingKey { case id = "Id", policy = "Policy", configuration = "Configuration" }
        enum ConfigurationKeys: String, CodingKey { case primarySubtitleLanguage = "SubtitleLanguagePreference" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            policy = try fields.decodeIfPresent(Policy.self, forKey: .policy)
            let configuration = try? fields.nestedContainer(keyedBy: ConfigurationKeys.self, forKey: .configuration)
            primarySubtitleLanguage = try? configuration?.decode(String.self, forKey: .primarySubtitleLanguage)
        }
    }

    private struct Detail: Decodable {
        struct Source: Decodable {
            let id: String
            let streams: PlaybackSubtitleTrack.MediaStreams?

            enum CodingKeys: String, CodingKey { case id = "Id", streams = "MediaStreams" }
        }

        let id: String?
        let mediaType: String?
        let sources: [Source]?

        enum CodingKeys: String, CodingKey { case id = "Id", mediaType = "MediaType", sources = "MediaSources" }

        func isVideoItem(_ expectedID: String) -> Bool {
            id?.caseInsensitiveCompare(expectedID) == .orderedSame && mediaType?.lowercased() == "video"
        }
    }
}

struct RemoteSubtitleDownloadTarget: Equatable, Identifiable {
    let id: ObjectIdentifier
    let generation: Int
    let sourceID: String
    let plexPartID: Int?
}
