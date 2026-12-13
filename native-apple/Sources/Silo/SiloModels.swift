import Foundation

extension KeyedDecodingContainer {
    func identifier(forKey key: Key) throws -> String {
        if let text = try? decode(String.self, forKey: key), !text.isEmpty { return text }
        if let integer = try? decode(Int.self, forKey: key) { return String(integer) }
        throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Missing Silo identifier.")
    }
}

struct SiloAccount: Decodable, Sendable {
    let id: String
    let username: String
    let passwordChangeRequired: Bool

    enum CodingKeys: String, CodingKey {
        case id, username
        case passwordChangeRequired = "password_change_required"
    }

    init(id: String, username: String, passwordChangeRequired: Bool) {
        self.id = id
        self.username = username
        self.passwordChangeRequired = passwordChangeRequired
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.identifier(forKey: .id)
        username = try values.decode(String.self, forKey: .username)
        passwordChangeRequired = try values.decodeIfPresent(Bool.self, forKey: .passwordChangeRequired) ?? false
    }
}

struct SiloProfile: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let hasPIN: Bool
    let isPrimary: Bool
    let isChild: Bool

    enum CodingKeys: String, CodingKey {
        case id, name
        case hasPIN = "has_pin"
        case isPrimary = "is_primary"
        case isChild = "is_child"
    }

    init(id: String, name: String, hasPIN: Bool, isPrimary: Bool, isChild: Bool) {
        self.id = id
        self.name = name
        self.hasPIN = hasPIN
        self.isPrimary = isPrimary
        self.isChild = isChild
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.identifier(forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        hasPIN = try values.decodeIfPresent(Bool.self, forKey: .hasPIN) ?? false
        isPrimary = try values.decodeIfPresent(Bool.self, forKey: .isPrimary) ?? false
        isChild = try values.decodeIfPresent(Bool.self, forKey: .isChild) ?? false
    }
}

struct SiloLibrary: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let type: String
    var sortOrder: Int? = nil
    var posterURL: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case sortOrder = "sort_order"
        case posterURL = "poster_url"
    }

    init(id: String, name: String, type: String) {
        self.id = id
        self.name = name
        self.type = type
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.identifier(forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        type = try values.decode(String.self, forKey: .type).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        sortOrder = try values.decodeIfPresent(Int.self, forKey: .sortOrder)
        posterURL = try values.decodeIfPresent(String.self, forKey: .posterURL)
    }

    var catalogType: String? {
        switch type {
        case "movies": "movie"
        case "series": "series"
        case "mixed": "video"
        default: nil
        }
    }

    var symbol: String {
        switch type {
        case "movies": "film"
        case "series": "tv"
        default: "rectangle.stack"
        }
    }
}

struct SiloSeriesAudioPreference: Codable, Equatable, Sendable {
    struct Signature: Codable, Equatable, Sendable {
        let language: String?
        let codec: String?
        let channels: Int?
        let layout: String?
        let title: String?
        let embeddedTitle: String?
        let isDefault: Bool?

        private enum CodingKeys: String, CodingKey {
            case language, codec, channels, layout, title
            case embeddedTitle = "embedded_title", isDefault = "default"
        }
    }

    let index: Int
    let language: String
    let signature: Signature

    private enum CodingKeys: String, CodingKey {
        case index = "audio_track_index", language = "audio_language", signature = "track_signature"
    }
}

struct SiloAudioTrack: Equatable, Identifiable, Sendable {
    let id: String
    let index: Int
    let title: String
    let seriesPreference: SiloSeriesAudioPreference?

    struct Metadata: Decodable, Sendable {
        let title: String?
        let embeddedTitle: String?
        let language: String?
        let codec: String?
        let channels: Int?
        let layout: String?
        let isDefault: Bool?

        enum CodingKeys: String, CodingKey {
            case title, language, codec, channels, layout
            case embeddedTitle = "embedded_title", isDefault = "default"
        }

        func track(fileID: String, index: Int) -> SiloAudioTrack {
            let labels = [title, embeddedTitle].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            let name = labels.first { !$0.isEmpty }
                ?? language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
                ?? String(localized: "Audio Track \(index + 1)")
            return SiloAudioTrack(id: "file:\(fileID):audio:\(index)", index: index, title: name,
                                  seriesPreference: preference(index: index))
        }

        private func preference(index: Int) -> SiloSeriesAudioPreference? {
            let language = nonempty(self.language)
            let title = nonempty(self.title)
            let embeddedTitle = nonempty(self.embeddedTitle)
            guard language != nil || title != nil || embeddedTitle != nil else { return nil }
            let signature = SiloSeriesAudioPreference.Signature(language: language, codec: nonempty(codec),
                                                                channels: channels, layout: nonempty(layout),
                                                                title: title, embeddedTitle: embeddedTitle,
                                                                isDefault: isDefault ?? false)
            return SiloSeriesAudioPreference(index: index, language: language ?? "", signature: signature)
        }

        private func nonempty(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
    }
}

struct SiloPreplaySubtitle: Sendable {
    let index: Int
    let containerIndex: Int?
    let title: String
    let source: String

    struct Metadata: Decodable, Sendable {
        let embeddedTitle: String?
        let language: String?
        let codec: String?
        let external: Bool?
        let index: Int?

        enum CodingKeys: String, CodingKey {
            case language, codec, external, index
            case embeddedTitle = "embedded_title"
        }

        func choice(at index: Int) -> SiloPreplaySubtitle? {
            guard let codec = codec?.lowercased(),
                  TextSubtitleFormat(sidecarExtension: codec) != nil
                    || ["mov_text", "tx3g", "hdmv_pgs_subtitle", "pgssub", "pgs", "sup"].contains(codec) else { return nil }
            let supplied = embeddedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = supplied.flatMap { $0.isEmpty ? nil : $0 }
                ?? language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
                ?? String(localized: "Track \(index + 1)")
            return SiloPreplaySubtitle(index: index, containerIndex: self.index, title: name,
                                       source: external == true ? "external" : "embedded")
        }
    }
}

struct SiloFileVersion: Decodable, Sendable {
    let id: String
    let resolution: String?
    private let fileName: String?
    private let edition: String?
    private let videoCodec: String?
    private let hdr: Bool
    private let audioTracks: [SiloAudioTrack.Metadata]?
    private let subtitleTracks: [SiloPreplaySubtitle.Metadata]?
    let playbackChapters: [PlaybackChapter]?

    private struct ChapterRow: Decodable {
        let title: String?
        let start: Double?

        enum CodingKeys: String, CodingKey {
            case title
            case start = "start_seconds"
        }

        init(from decoder: Decoder) throws {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            title = (try? values?.decode(String.self, forKey: .title))?.trimmingCharacters(in: .whitespacesAndNewlines)
            start = (try? values?.decode(Double.self, forKey: .start)).flatMap { $0.isFinite ? max(0, $0) : nil }
        }
    }

    var displayName: String? {
        if let name = fileName.map({ ($0 as NSString).lastPathComponent }), !name.isEmpty {
            return (name as NSString).deletingPathExtension
        }
        let name = [edition, resolution, videoCodec?.uppercased(), hdr ? "HDR" : nil]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return name.isEmpty ? nil : name
    }

    var indexedAudioTracks: [SiloAudioTrack]? {
        audioTracks?.enumerated().map { $0.element.track(fileID: id, index: $0.offset) }
    }

    var indexedSubtitleTracks: [SiloPreplaySubtitle] {
        let tracks = subtitleTracks ?? []
        // Match the server's combined index. An unsupported track still occupies a slot.
        let ordered = tracks.filter { $0.external == true } + tracks.filter { $0.external != true }
        return ordered.enumerated().compactMap { $0.element.choice(at: $0.offset) }
    }

    enum CodingKeys: String, CodingKey {
        case id = "file_id"
        case audioTracks = "audio_tracks"
        case subtitleTracks = "subtitle_tracks"
        case chapters
        case fileName = "file_name"
        case edition = "edition_raw"
        case editionKey = "edition_key"
        case videoCodec = "codec_video"
        case resolution, hdr
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.identifier(forKey: .id)
        resolution = try values.decodeIfPresent(String.self, forKey: .resolution)
        fileName = try? values.decode(String.self, forKey: .fileName)
        edition = (try? values.decode(String.self, forKey: .edition)) ?? (try? values.decode(String.self, forKey: .editionKey))
        videoCodec = try? values.decode(String.self, forKey: .videoCodec)
        hdr = (try? values.decode(Bool.self, forKey: .hdr)) ?? false
        audioTracks = try? values.decode([SiloAudioTrack.Metadata].self, forKey: .audioTracks)
        subtitleTracks = try? values.decode([SiloPreplaySubtitle.Metadata].self, forKey: .subtitleTracks)
        playbackChapters = (try? values.decode([ChapterRow].self, forKey: .chapters)).map(Self.chapters)
    }

    private static func chapters(_ rows: [ChapterRow]) -> [PlaybackChapter] {
        var entries: [(index: Int, start: Double, title: String?)] = []
        for (index, row) in rows.enumerated() {
            guard let start = row.start else { continue }
            entries.append((index, start, row.title))
        }
        entries.sort { left, right in
            if left.start == right.start { return left.index < right.index }
            return left.start < right.start
        }
        return entries.enumerated().map { index, entry in
            let fallback = String(localized: "Chapter \(index + 1)")
            let title = entry.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return PlaybackChapter(title: title, start: entry.start)
        }
    }
}

struct SiloTitle: Decodable, Identifiable, Sendable {
    enum Kind: String, Sendable {
        case movie, series, season, episode, unknown

        var symbol: String {
            switch self {
            case .series, .season: "tv"
            case .episode: "play.rectangle"
            default: "film"
            }
        }
    }

    let id: String
    let kind: Kind
    let title: String
    let catalogSortTitle: String
    let overview: String?
    let year: Int?
    let genres: [String]?
    let rating: String?
    let seriesTitle: String?
    let seriesID: String?
    let playContentID: String?
    let progressUpdatedAt: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let catalogPremiereDate: Date?
    let poster: String?
    let backdrop: String?
    let versions: [SiloFileVersion]?
    let localExtras: [SiloLocalExtra]
    let credits: [SiloPersonCredit]
    var positionSeconds: Double?
    var isFavorite: Bool
    var isPlayed: Bool
    var viewerRating: Int?
    let source: String?

    enum CodingKeys: String, CodingKey {
        case id = "content_id"
        case sortTitle = "sort_title"
        case kind = "type"
        case title, overview, year, genres, versions, files, extras, cast, crew
        case rating = "content_rating"
        case seriesTitle = "series_title"
        case seriesID = "series_id"
        case playContentID = "play_content_id"
        case progressUpdatedAt = "progress_updated_at"
        case seasonNumber = "season_number"
        case episodeNumber = "episode_number"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case airDate = "air_date"
        case poster = "poster_url"
        case backdrop = "backdrop_url"
        case still = "still_url"
        case userState = "user_state"
        case userData = "user_data"
        case viewerRating = "user_rating"
        case positionSeconds = "position_seconds"
        case source = "item_source"
    }

    private struct UserState: Decodable {
        let position: Double?
        let resumePosition: Double?
        let played: Bool?
        let isFavorite: Bool?

        enum CodingKeys: String, CodingKey {
            case position = "position_seconds"
            case resumePosition = "resume_position_seconds"
            case played
            case isFavorite = "is_favorite"
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.identifier(forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        let sortTitle = try? values.decode(String.self, forKey: .sortTitle)
        catalogSortTitle = Self.sortTitle(title, supplied: sortTitle)
        overview = try values.decodeIfPresent(String.self, forKey: .overview)
        year = try values.decodeIfPresent(Int.self, forKey: .year)
        genres = try values.decodeIfPresent([String].self, forKey: .genres)
        rating = try values.decodeIfPresent(String.self, forKey: .rating)
        seriesTitle = try values.decodeIfPresent(String.self, forKey: .seriesTitle)
        seriesID = try? values.identifier(forKey: .seriesID)
        playContentID = try? values.identifier(forKey: .playContentID)
        progressUpdatedAt = try? values.decode(String.self, forKey: .progressUpdatedAt)
        seasonNumber = try values.decodeIfPresent(Int.self, forKey: .seasonNumber)
        episodeNumber = try values.decodeIfPresent(Int.self, forKey: .episodeNumber)
        let date = (try? values.decode(String.self, forKey: .releaseDate))
            ?? (try? values.decode(String.self, forKey: .firstAirDate))
            ?? (try? values.decode(String.self, forKey: .airDate))
        let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateSeparator(.dash)
        catalogPremiereDate = date.flatMap { try? day.parse(String($0.prefix(10))) }
        let still = try values.decodeIfPresent(String.self, forKey: .still)
        poster = try values.decodeIfPresent(String.self, forKey: .poster) ?? still
        backdrop = try values.decodeIfPresent(String.self, forKey: .backdrop) ?? still
        versions = try values.decodeIfPresent([SiloFileVersion].self, forKey: .versions)
            ?? values.decodeIfPresent([SiloFileVersion].self, forKey: .files)
        let extras = (try? values.decode([SiloLocalExtra].self, forKey: .extras)) ?? []
        localExtras = SiloLocalExtra.playable(extras, parentID: id, versions: versions ?? [])
        let cast = (try? values.decode([SiloPersonCredit.Record].self, forKey: .cast)) ?? []
        let crew = (try? values.decode([SiloPersonCredit.Record].self, forKey: .crew)) ?? []
        credits = SiloPersonCredit.from(cast: cast, crew: crew)
        let state = try values.decodeIfPresent(UserState.self, forKey: .userState)
        let viewer = try values.decodeIfPresent(UserState.self, forKey: .userData)
        isFavorite = state?.isFavorite == true
        isPlayed = state?.played == true || viewer?.played == true
        viewerRating = try values.decodeIfPresent(Int.self, forKey: .viewerRating).flatMap { (1...5).contains($0) ? $0 : nil }
        let position = try values.decodeIfPresent(Double.self, forKey: .positionSeconds)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        positionSeconds = isPlayed ? nil : viewer?.position ?? state?.position ?? state?.resumePosition ?? position
        let type = try values.decodeIfPresent(String.self, forKey: .kind) ?? String(id.prefix(while: { $0 != "-" }))
        kind = Kind(rawValue: type) ?? .unknown
    }

    private static func sortTitle(_ title: String, supplied: String?) -> String {
        if let supplied, !supplied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return supplied }
        let words = title.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard words.count == 2 else { return title }
        let article = words[0].lowercased()
        guard ["the", "a", "an"].contains(article) else { return title }
        let remainder = words[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? title : "\(remainder), \(article.capitalized)"
    }
}

struct SiloCatalogPage: Decodable, Sendable {
    private struct Cursor: Decodable {
        let hasMore: Bool
        let nextCursor: String?

        enum CodingKeys: String, CodingKey {
            case hasMore = "has_more"
            case nextCursor = "next_cursor"
        }
    }

    let items: [SiloTitle]
    private let page: Cursor?
    private let window: String?

    enum CodingKeys: String, CodingKey {
        case items, page
        case window = "window_cursor"
    }

    var windowCursor: String? {
        guard let window, !window.isEmpty else { return nil }
        return window
    }
    var nextCursor: String? {
        guard page?.hasMore == true, let cursor = page?.nextCursor, !cursor.isEmpty else { return nil }
        return cursor
    }

    init(items: [SiloTitle]) {
        self.items = items
        page = nil
        window = nil
    }
}

struct SiloLibraryLetterIndex: Decodable, Sendable {
    private struct Letter: Decodable, Sendable {
        let letter: String
        let position: Int
    }

    private let total: Int
    private let letters: [Letter]

    func position(of letter: String) -> Int? {
        let bucket = letter.uppercased()
        guard LibraryAlphabet.letters.contains(bucket) else { return nil }
        return letters.first {
            $0.letter.uppercased() == bucket && $0.position >= 0 && $0.position < total
        }?.position
    }
}

struct SiloItems<Element: Decodable>: Decodable {
    let items: [Element]
}
