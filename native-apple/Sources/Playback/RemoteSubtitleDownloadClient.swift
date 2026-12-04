import Foundation

struct RemoteSubtitleResult: Decodable, Identifiable {
    let id: String
    let name: String?
    let provider: String?
    let language: String?
    let format: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", author = "Author", provider = "ProviderName", language = "Language", format = "Format"
        case isoLanguage = "ThreeLetterISOLanguageName"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? fields.decode(String.self, forKey: .id))
            ?? (try? fields.decode(Int.self, forKey: .id)).map(String.init) ?? ""
        name = (try? fields.decode(String.self, forKey: .name)) ?? (try? fields.decode(String.self, forKey: .author))
        provider = try? fields.decode(String.self, forKey: .provider)
        language = (try? fields.decode(String.self, forKey: .isoLanguage)) ?? (try? fields.decode(String.self, forKey: .language))
        format = try? fields.decode(String.self, forKey: .format)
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

struct RemoteSubtitleDownloadClient {
    static let appearanceDelays: [Duration] = [
        .milliseconds(300), .milliseconds(300), .milliseconds(500), .milliseconds(700), .seconds(1), .seconds(1),
        .milliseconds(1500), .seconds(2), .seconds(2), .seconds(3), .seconds(3), .seconds(4)
    ]

    let server: MediaServer
    let itemID: String
    let sourceID: String
    var transport: @Sendable (URLRequest) async throws -> Data = MediaServer.sendRequest

    func hasPermission() async throws -> Bool {
        let session = server.session
        guard (session.kind == .jellyfin || session.kind == .emby), !session.token.isEmpty,
              !session.userID.isEmpty, !itemID.isEmpty, !sourceID.isEmpty else { return false }
        let user = session.kind == .emby ? session.userID : "Me"
        let data = try await transport(server.request(path: ["Users", user]))
        let account = try JSONDecoder().decode(Account.self, from: data)
        return account.id.caseInsensitiveCompare(session.userID) == .orderedSame && account.policy?.canDownload == true
    }

    func search(language: String) async throws -> [RemoteSubtitleResult] {
        guard (2...3).contains(language.utf8.count), language.utf8.allSatisfy({ (97...122).contains($0) }) else {
            throw MediaServerError.invalidURL
        }
        guard try await hasPermission() else { throw MediaServerError.http(403) }
        try Task.checkCancellation()
        let data = try await transport(server.request(path: route + [language]))
        var seen = Set<String>()
        let matches = try JSONDecoder().decode([RemoteSubtitleResult].self, from: data)
        return matches.filter { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0.id).inserted }
    }

    @MainActor
    func download(_ result: RemoteSubtitleResult, delays: [Duration] = Self.appearanceDelays,
                  isCurrent: () -> Bool) async throws -> DownloadedSubtitleSelection? {
        try checkCurrent(isCurrent)
        guard try await hasPermission() else { throw MediaServerError.http(403) }
        let before = try await sourceTracks()
        try checkCurrent(isCurrent)
        guard let before else { throw PlaybackFailure("The selected media version is no longer available.") }
        guard !result.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MediaServerError.invalidURL }

        _ = try await transport(server.request(path: route + [result.id], method: "POST"))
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

    private func sourceTracks() async throws -> [PlaybackSubtitleTrack]? {
        var request = try server.request(path: ["Users", server.session.userID, "Items", itemID], query: [
            URLQueryItem(name: "Fields", value: "MediaSources,MediaStreams"),
        ])
        request.timeoutInterval = 4
        let data = try await transport(request)
        let detail = try JSONDecoder().decode(Detail.self, from: data)
        guard let source = detail.sources?.first(where: { $0.id.caseInsensitiveCompare(sourceID) == .orderedSame }) else {
            return nil
        }
        return source.streams?.tracks ?? []
    }

    @MainActor
    private func checkCurrent(_ isCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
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

        enum CodingKeys: String, CodingKey { case id = "Id", policy = "Policy" }
    }

    private struct Detail: Decodable {
        struct Source: Decodable {
            let id: String
            let streams: PlaybackSubtitleTrack.MediaStreams?

            enum CodingKeys: String, CodingKey { case id = "Id", streams = "MediaStreams" }
        }

        let sources: [Source]?

        enum CodingKeys: String, CodingKey { case sources = "MediaSources" }
    }
}

struct RemoteSubtitleDownloadTarget: Equatable, Identifiable {
    let id: ObjectIdentifier
    let generation: Int
    let sourceID: String
}
