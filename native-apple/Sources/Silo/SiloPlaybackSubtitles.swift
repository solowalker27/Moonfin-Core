import Foundation

struct SiloSubtitleTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let syncKey: String?
    let url: URL
    let format: TextSubtitleFormat
    let storedID: String?

    func matches(_ previous: Self) -> Bool {
        if storedID != nil || previous.storedID != nil { return storedID == previous.storedID }
        if let syncKey, let previousKey = previous.syncKey { return syncKey == previousKey }
        return syncKey == nil && previous.syncKey == nil && id == previous.id
    }
}

struct SiloSubtitleInventory: Decodable, Sendable {
    let mode: String?
    let trackID: String?
    let inventory: [Entry]?

    enum CodingKeys: String, CodingKey {
        case mode, inventory
        case trackID = "track_id"
    }

    struct Entry: Decodable, Sendable {
        let trackID: String?
        let index: Int?
        let source: String?
        let delivery: String?
        let label: String?
        let language: String?
        let url: String?
        let syncKey: String?

        enum CodingKeys: String, CodingKey {
            case source, delivery, label, language, url
            case trackID = "track_id"
            case index = "combined_index"
            case syncKey = "sync_key"
        }

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            trackID = try? fields?.decode(String.self, forKey: .trackID)
            index = try? fields?.decode(Int.self, forKey: .index)
            source = try? fields?.decode(String.self, forKey: .source)
            delivery = try? fields?.decode(String.self, forKey: .delivery)
            label = try? fields?.decode(String.self, forKey: .label)
            language = try? fields?.decode(String.self, forKey: .language)
            url = try? fields?.decode(String.self, forKey: .url)
            syncKey = try? fields?.decode(String.self, forKey: .syncKey)
        }

        func track(client: SiloClient, sessionID: String, fileID: String) -> SiloSubtitleTrack? {
            guard delivery == "sidecar", source == "external" || source == "downloaded", let index, index >= 0,
                  let trackID, trackID == "file:\(fileID):subtitle:\(index)", let url,
                  let address = client.subtitleURL(url, sessionID: sessionID, fileID: fileID, index: index),
                  let format = TextSubtitleFormat(sidecarExtension: address.pathExtension) else { return nil }
            let name = label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = name.flatMap { $0.isEmpty ? nil : $0 }
                ?? language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
                ?? String(localized: "Subtitle \(index)")
            let storedIDs = URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems?
                .filter { $0.name == "downloaded_subtitle_id" } ?? []
            let storedID = source == "downloaded" && storedIDs.count == 1 ? storedIDs.first?.value : nil
            return SiloSubtitleTrack(id: trackID, title: title, syncKey: syncKey, url: address, format: format, storedID: storedID)
        }
    }

    func tracks(client: SiloClient, sessionID: String, fileID: String) -> [SiloSubtitleTrack] {
        let tracks = (inventory ?? []).compactMap { $0.track(client: client, sessionID: sessionID, fileID: fileID) }
        let counts = Dictionary(grouping: tracks, by: \.id)
        return tracks.filter { counts[$0.id]?.count == 1 }
    }
}

extension SiloClient {
    nonisolated func subtitleURL(_ value: String, sessionID: String, fileID: String, index: Int) -> URL? {
        var path = value.hasPrefix("/api/v1/") ? String(value.dropFirst(7)) : value
        if path.hasPrefix("/stream/") { path = "/api/v2" + path }
        guard let url = artworkURL(path), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == base.scheme?.lowercased(), parts.host?.lowercased() == base.host?.lowercased(),
              (parts.port ?? (parts.scheme?.lowercased() == "https" ? 443 : 80)) ==
                (base.port ?? (base.scheme?.lowercased() == "https" ? 443 : 80)),
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        let prefix = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let basePath = prefix.isEmpty ? "" : "/" + prefix
        let expected = "\(basePath)/api/v2/stream/\(sessionID)/subtitles/\(index).\(url.pathExtension)"
        let query = parts.queryItems ?? []
        guard parts.path == expected, !parts.path.split(separator: "/").contains(".."),
              !parts.path.split(separator: "/").contains("."),
              query.filter({ $0.name == "file_id" }).map(\.value) == [fileID],
              !query.contains(where: { $0.name.caseInsensitiveCompare("token") == .orderedSame }) else { return nil }
        return url
    }
}
