import Foundation

struct MediaItem: Decodable, Identifiable, Hashable, Sendable {
    struct UserData: Decodable, Hashable, Sendable {
        var positionTicks: Int64?
        var isFavorite: Bool?
        var played: Bool?
        var rating: Double?
        var likes: Bool?
        var lastPlayedDate: String?
        var unplayedItemCount: Int?
        var playCount: Int?
        var playedPercentage: Double?

        var lastPlayed: Date? {
            guard let lastPlayedDate else { return nil }
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: lastPlayedDate.contains(".")).parse(lastPlayedDate)
        }

        enum CodingKeys: String, CodingKey {
            case positionTicks = "PlaybackPositionTicks", isFavorite = "IsFavorite", played = "Played", rating = "Rating"
            case likes = "Likes", lastPlayedDate = "LastPlayedDate"
            case unplayedItemCount = "UnplayedItemCount"
            case playCount = "PlayCount", playedPercentage = "PlayedPercentage"
        }
    }

    struct Person: Decodable, Hashable, Identifiable, Sendable {
        let id: String
        let name: String
        let role: String?
        let type: String?
        let primaryImageTag: String?

        var catalogItem: MediaItem {
            MediaItem(id: id, name: name, type: "Person", artists: (role ?? type).map { [$0] },
                      imageTags: primaryImageTag.map { ["Primary": $0] })
        }

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", role = "Role", type = "Type", primaryImageTag = "PrimaryImageTag"
        }
    }

    struct Source: Decodable, Hashable, Identifiable, Sendable {
        let id: String
        let name: String?
        let container: String?
        var runtimeTicks: Int64?
        var subtitleStreams: PlaybackSubtitleTrack.MediaStreams?
        var mediaInformation: PlaybackInformation.Source?
        var chapters: [MediaChapterEntry]?
        var downloadItemID: String?
        var plexPreplayCaptions: PlexPreplayCaptions? = nil
        var plexPreplayAudio: PlexPreplayAudio? = nil
        var plexDirectEpisodeFile: PlexDirectEpisodeFile? = nil
        var plexSplitEpisode: PlexSplitEpisode? = nil

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", container = "Container", runtimeTicks = "RunTimeTicks"
            case downloadItemID = "ItemId"
            case subtitleStreams = "MediaStreams", chapters = "Chapters"
        }
    }

    struct Studio: Decodable, Hashable, Sendable {
        let name: String
        var id: String?

        enum CodingKeys: String, CodingKey { case name = "Name", id = "Id" }
    }

    struct CriticScore: Decodable, Hashable, Sendable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            value = (try? field.decode(Double.self)) ?? (try? field.decode(String.self)).flatMap(Double.init)
        }
    }

    struct RemoteTrailer: Decodable, Hashable, Sendable {
        let name: String?
        let address: String?

        enum CodingKeys: String, CodingKey { case name = "Name", address = "Url" }
    }

    struct ExtraKind: Decodable, Hashable, Sendable {
        let isTrailer: Bool

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            isTrailer = (try? value.decode(String.self))?.caseInsensitiveCompare("Trailer") == .orderedSame
        }
    }

    let id: String
    let name: String
    let type: String
    var collectionType: String?
    var parentCollectionType: String?
    var overview: String?
    var taglines: [String]?
    var productionYear: Int?
    var officialRating: String?
    var communityRating: Double?
    var criticScore: CriticScore?
    var runtimeTicks: Int64?
    var indexNumber: Int?
    var parentIndexNumber: Int?
    var seriesName: String?
    var seriesID: String?
    var seriesPrimaryImageTag: String?
    var seasonID: String?
    var seasonContextID: String?
    var seasonContextNumber: Int?
    var premiereDate: String?
    var locationType: String?
    var isVirtualItem: Bool?
    var isMissing: Bool?
    var isPlaceholder: Bool?
    var album: String?
    var albumID: String?
    var albumArtworkTag: String?
    var artists: [String]?
    var genres: [String]?
    var tags: [String]?
    var studios: [Studio]?
    var chapters: [MediaChapterEntry]?
    var people: [Person]?
    var childCount: Int?
    var recursiveItemCount: Int?
    var imageTags: [String: String]?
    var backdropImageTags: [String]?
    var parentBackdropItemID: String?
    var parentBackdropImageTags: [String]?
    var userData: UserData?
    var isFolder: Bool?
    var mediaType: String?
    var status: String?
    var mediaSources: [Source]?
    var mediaStreams: PlaybackInformation.MediaStreams?
    var preferredMediaSourceID: String?
    var preferredTrackSelection: PlaybackTrackSelection?
    var jellyfinMobileMovieAudio: JellyfinMobileMovieAudio?
    var jellyfinSeriesAudioStartup: JellyfinSeriesAudioChoices.Startup?
    var playlistEntryID: String?
    var parentID: String?
    var guid: String?
    var remoteTrailers: [RemoteTrailer]?
    var extraKind: ExtraKind?
    var providerIDs: [String: String]?
    var sortName: String?
    var originalTitle: String?
    var dateCreated: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", type = "Type", collectionType = "CollectionType", overview = "Overview"
        case parentCollectionType = "ParentCollectionType", taglines = "Taglines"
        case productionYear = "ProductionYear", officialRating = "OfficialRating", communityRating = "CommunityRating"
        case criticScore = "CriticRating", mediaStreams = "MediaStreams"
        case runtimeTicks = "RunTimeTicks", indexNumber = "IndexNumber", parentIndexNumber = "ParentIndexNumber"
        case seriesName = "SeriesName", seriesID = "SeriesId", album = "Album", artists = "Artists", genres = "Genres"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag"
        case albumID = "AlbumId", albumArtworkTag = "AlbumPrimaryImageTag"
        case seasonID = "SeasonId", premiereDate = "PremiereDate", locationType = "LocationType"
        case playlistEntryID = "PlaylistItemId", parentID = "ParentId"
        case guid = "Guid"
        case remoteTrailers = "RemoteTrailers", providerIDs = "ProviderIds", extraKind = "ExtraType"
        case sortName = "SortName", originalTitle = "OriginalTitle", dateCreated = "DateCreated"
        case isVirtualItem = "IsVirtualItem", isMissing = "IsMissing", isPlaceholder = "IsPlaceholder"
        case tags = "Tags", studios = "Studios", chapters = "Chapters"
        case people = "People", childCount = "ChildCount", recursiveItemCount = "RecursiveItemCount"
        case imageTags = "ImageTags", backdropImageTags = "BackdropImageTags"
        case parentBackdropItemID = "ParentBackdropItemId", parentBackdropImageTags = "ParentBackdropImageTags"
        case userData = "UserData", isFolder = "IsFolder", mediaType = "MediaType", status = "Status", mediaSources = "MediaSources"
    }

    var isTrailer: Bool { type.caseInsensitiveCompare("Trailer") == .orderedSame || extraKind?.isTrailer == true }
    var criticRating: Double? { criticScore?.value }

    var taggedBackdrop: (ownerID: String, tag: String)? {
        if let tag = backdropImageTags?.first, !tag.isEmpty { return (id, tag) }
        if let ownerID = parentBackdropItemID, !ownerID.isEmpty,
           let tag = parentBackdropImageTags?.first, !tag.isEmpty { return (ownerID, tag) }
        return nil
    }

    var isPlayable: Bool {
        switch type {
        case "Movie", "Episode", "Audio", "AudioBook", "Audiobook", "Video", "MusicVideo", "Trailer", "TvChannel": true
        default: !hasChildren && (mediaType == "Video" || mediaType == "Audio")
        }
    }

    var isAudiobook: Bool {
        if type.lowercased() == "audiobook" { return true }
        guard isAudioItem else { return false }
        let bookLibraries = ["books", "audiobooks"]
        return bookLibraries.contains(parentCollectionType?.lowercased() ?? "")
            || bookLibraries.contains(collectionType?.lowercased() ?? "")
    }

    var shouldSaveAudiobookChapters: Bool {
        isAudiobook || (isAudioItem && (runtimeTicks ?? 0) > 30 * 60 * 10_000_000)
    }

    private var isAudioItem: Bool { type.lowercased() == "audio" || mediaType?.lowercased() == "audio" }

    var hasChildren: Bool {
        switch type {
        case "Series", "Season", "CollectionFolder", "Folder", "PhotoAlbum", "BoxSet", "Playlist", "MusicAlbum", "MusicArtist", "Person": true
        default: isFolder == true
        }
    }

    var progress: Double {
        guard let position = userData?.positionTicks, let runtimeTicks, runtimeTicks > 0 else { return 0 }
        return min(max(Double(position) / Double(runtimeTicks), 0), 1)
    }

    var metadata: String {
        var parts: [String] = []
        if let seriesName { parts.append(seriesName) }
        if let parentIndexNumber, let indexNumber { parts.append("S\(parentIndexNumber) E\(indexNumber)") }
        if let artists, !artists.isEmpty { parts.append(artists.joined(separator: ", ")) }
        if let productionYear { parts.append(String(productionYear)) }
        return parts.joined(separator: " • ")
    }

    var artworkSymbol: String {
        switch collectionType ?? type {
        case "movies", "Movie", "Video", "Trailer": "film"
        case "tvshows", "Series", "Season", "Episode", "TvChannel": "tv"
        case "music", "MusicAlbum", "MusicArtist", "Audio", "MusicVideo": "music.note"
        case "books", "Book", "AudioBook", "Audiobook": "book"
        case "Playlist", "playlists": "music.note.list"
        case "BoxSet", "boxsets": "rectangle.stack"
        case "Person": "person.crop.circle"
        case "Photo": "photo"
        default: "folder"
        }
    }
}

extension MediaItem.Source {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        container = try fields.decodeIfPresent(String.self, forKey: .container)
        runtimeTicks = try fields.decodeIfPresent(Int64.self, forKey: .runtimeTicks)
        subtitleStreams = try fields.decodeIfPresent(PlaybackSubtitleTrack.MediaStreams.self, forKey: .subtitleStreams)
        mediaInformation = try? PlaybackInformation.Source(from: decoder)
        chapters = try? fields.decode([MediaChapterEntry].self, forKey: .chapters)
        downloadItemID = (try? fields.decode(String.self, forKey: .downloadItemID))
            .flatMap { $0.isEmpty ? nil : $0 } ?? (try? fields.decode(Int64.self, forKey: .downloadItemID)).map(String.init)
    }
}

extension MediaItem.UserData {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        positionTicks = try values.decodeIfPresent(Int64.self, forKey: .positionTicks)
        isFavorite = try values.decodeIfPresent(Bool.self, forKey: .isFavorite)
        played = try values.decodeIfPresent(Bool.self, forKey: .played)
        rating = try values.decodeIfPresent(Double.self, forKey: .rating)
        likes = try? values.decode(Bool.self, forKey: .likes)
        lastPlayedDate = try values.decodeIfPresent(String.self, forKey: .lastPlayedDate)
        unplayedItemCount = (try? values.decode(Int.self, forKey: .unplayedItemCount))
            ?? (try? values.decode(String.self, forKey: .unplayedItemCount)).flatMap(Int.init)
        playCount = try? values.decode(Int.self, forKey: .playCount)
        playedPercentage = try? values.decode(Double.self, forKey: .playedPercentage)
    }
}

struct MediaPage: Decodable, Sendable {
    let items: [MediaItem]
    let total: Int?

    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
}
