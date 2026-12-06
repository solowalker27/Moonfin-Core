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

struct SiloEmbeddedSubtitleTrack: Identifiable, Equatable, Sendable {
    let id: String
    let index: Int
    let title: String
    let isBitmap: Bool
}

struct SiloEmbeddedSubtitles: Sendable {
    static let empty = Self(choices: [], selected: nil, sidecar: nil, missingSidecar: false, burnedSubtitleID: nil)

    let choices: [SiloEmbeddedSubtitleTrack]
    let selected: SiloEmbeddedSubtitleTrack?
    let sidecar: SiloSubtitleTrack?
    let missingSidecar: Bool
    let burnedSubtitleID: String?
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
        let codec: String?
        let delivery: String?
        let label: String?
        let language: String?
        let forced: Bool
        let hearingImpaired: Bool
        let url: String?
        let syncKey: String?

        enum CodingKeys: String, CodingKey {
            case source, codec, delivery, label, language, forced, url
            case hearingImpaired = "hearing_impaired"
            case trackID = "track_id"
            case index = "combined_index"
            case syncKey = "sync_key"
        }

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            trackID = try? fields?.decode(String.self, forKey: .trackID)
            index = try? fields?.decode(Int.self, forKey: .index)
            source = try? fields?.decode(String.self, forKey: .source)
            codec = try? fields?.decode(String.self, forKey: .codec)
            delivery = try? fields?.decode(String.self, forKey: .delivery)
            label = try? fields?.decode(String.self, forKey: .label)
            language = try? fields?.decode(String.self, forKey: .language)
            forced = (try? fields?.decode(Bool.self, forKey: .forced)) ?? false
            hearingImpaired = (try? fields?.decode(Bool.self, forKey: .hearingImpaired)) ?? false
            url = try? fields?.decode(String.self, forKey: .url)
            syncKey = try? fields?.decode(String.self, forKey: .syncKey)
        }

        func embeddedTrack(fileID: String) -> SiloEmbeddedSubtitleTrack? {
            guard source == "embedded", let codec = codec?.lowercased(),
                  let index, let id = validatedID(fileID: fileID) else { return nil }
            let isPGS = ["hdmv_pgs_subtitle", "pgssub", "pgs", "sup"].contains(codec)
            let isText = TextSubtitleFormat(sidecarExtension: codec) != nil || ["mov_text", "tx3g"].contains(codec)
            guard (delivery == "sidecar" && isText) || (isPGS && (delivery == "sidecar" || delivery == "burn_in")) else {
                return nil
            }
            return SiloEmbeddedSubtitleTrack(id: id, index: index, title: title, isBitmap: isPGS)
        }

        private func validatedID(fileID: String) -> String? {
            guard let index, index >= 0, let trackID, trackID == "file:\(fileID):subtitle:\(index)" else { return nil }
            return trackID
        }

        func seriesPreference(fileID: String) -> SiloSeriesSubtitlePreference? {
            guard let source, source == "external" || source == "embedded",
                  let index, validatedID(fileID: fileID) != nil else { return nil }
            let language = nonblank(language)
            let signature = SiloSeriesSubtitlePreference.TrackSignature(
                source: source, language: language, codec: nonblank(codec), label: nonblank(label),
                forced: forced, hearingImpaired: hearingImpaired
            )
            return .init(index: index, language: language ?? "", mode: "always", signature: signature)
        }

        private func nonblank(_ text: String?) -> String? {
            guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }

        private var title: String {
            let name = label?.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.flatMap { $0.isEmpty ? nil : $0 }
                ?? language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
                ?? String(localized: "Subtitle \(index ?? 0)")
        }

        func sidecar(client: SiloClient, sessionID: String, fileID: String) -> SiloSubtitleTrack? {
            guard delivery == "sidecar", let index, let trackID = validatedID(fileID: fileID), let url,
                  let address = client.subtitleURL(url, sessionID: sessionID, fileID: fileID, index: index),
                  let format = TextSubtitleFormat(sidecarExtension: address.pathExtension) else { return nil }
            let storedIDs = URLComponents(url: address, resolvingAgainstBaseURL: false)?.queryItems?
                .filter { $0.name == "downloaded_subtitle_id" } ?? []
            let storedID = source == "downloaded" && storedIDs.count == 1 ? storedIDs.first?.value : nil
            return SiloSubtitleTrack(id: trackID, title: title, syncKey: syncKey, url: address, format: format, storedID: storedID)
        }
    }

    func seriesPreference(trackID: String, fileID: String) -> SiloSeriesSubtitlePreference? {
        let matches = (inventory ?? []).filter { $0.trackID == trackID }
        return matches.count == 1 ? matches.first?.seriesPreference(fileID: fileID) : nil
    }

    func tracks(client: SiloClient, sessionID: String, fileID: String) -> [SiloSubtitleTrack] {
        let tracks = (inventory ?? []).filter { $0.source == "external" || $0.source == "downloaded" }
            .compactMap { $0.sidecar(client: client, sessionID: sessionID, fileID: fileID) }
        let counts = Dictionary(grouping: tracks, by: \.id)
        return tracks.filter { counts[$0.id]?.count == 1 }
    }

    func embeddedSubtitles(client: SiloClient, sessionID: String, fileID: String, transcoded: Bool,
                           reportedID: String?, reportedIndex: Int?) -> SiloEmbeddedSubtitles {
        let entries = inventory ?? []
        let candidates = entries.compactMap { $0.embeddedTrack(fileID: fileID) }
        let counts = Dictionary(grouping: entries.compactMap(\.trackID), by: \.self)
        let choices = candidates.filter { counts[$0.id]?.count == 1 }
        let acknowledged = choices.first { $0.id == trackID }
        let rendersSidecar = mode == "render" && acknowledged?.isBitmap == false
        let burnedID: String?
        if mode == "burn_in", transcoded, let acknowledged,
           reportedID == nil || reportedID == acknowledged.id,
           reportedIndex == nil || reportedIndex == acknowledged.index {
            burnedID = acknowledged.id
        } else {
            burnedID = nil
        }
        let selected = rendersSidecar || burnedID != nil ? acknowledged : nil
        let sidecar = rendersSidecar
            ? entries.first { $0.trackID == selected?.id }?.sidecar(client: client, sessionID: sessionID, fileID: fileID)
            : nil
        return SiloEmbeddedSubtitles(choices: choices, selected: selected, sidecar: sidecar,
                                     missingSidecar: rendersSidecar && sidecar == nil, burnedSubtitleID: burnedID)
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
