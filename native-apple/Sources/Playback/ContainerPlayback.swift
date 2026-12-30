import Foundation

enum JellyfinCollectionPlaylistSort: String, CaseIterable {
    case automatic, server, title, releaseAscending, releaseDescending
}

struct ContainerPlaybackPlan {
    struct MusicBrowsingScope: Equatable {
        let owner: ServerSession
        let profileRevision: UUID
    }

    enum Kind: Equatable {
        case episodic, album, artist, song, playlist, collection

        init?(_ item: MediaItem, serverKind: ServerKind? = nil) {
            switch item.type {
            #if os(tvOS)
            case "BoxSet" where serverKind == .jellyfin: self = .collection
            #endif
            case "Series", "Season": self = .episodic
            case "MusicAlbum": self = .album
            case "Playlist": self = .playlist
            default: return nil
            }
        }
    }

    let kind: Kind
    let first: MediaItem
    let preceding: [MediaItem]
    let upcoming: [MediaItem]
    let resumeTicks: Int64
    let musicBrowsingScope: MusicBrowsingScope?

    init(kind: Kind, first: MediaItem, preceding: [MediaItem] = [], upcoming: [MediaItem], resumeTicks: Int64,
         musicBrowsingScope: MusicBrowsingScope? = nil) {
        self.kind = kind
        self.first = first
        self.preceding = preceding
        self.upcoming = upcoming
        self.resumeTicks = resumeTicks
        self.musicBrowsingScope = musicBrowsingScope
    }
}

enum ContainerPlaybackPlanner {
    static func isPlayableCollectionVideo(_ item: MediaItem) -> Bool {
        (item.type == "Movie" || item.type == "Video") && !item.hasChildren && EpisodeQueuePlanner.hasAvailableMedia(item)
    }

    static func isPlayablePlaylistEntry(_ item: MediaItem, now: Date = .now) -> Bool {
        item.isPlayable && (item.type != "Episode" || EpisodeQueuePlanner.isEligible(item, now: now))
    }

    static func matchesPlaylistRows(_ fresh: [MediaItem], displayed: [MediaItem]) -> Bool {
        // Jellyfin can repeat both a media ID and its playlist entry ID. Compare every ordinal in the snapshot.
        fresh.count == displayed.count && zip(fresh, displayed).allSatisfy { fresh, shown in
            fresh.id.caseInsensitiveCompare(shown.id) == .orderedSame && fresh.type == shown.type
                && fresh.playlistEntryID == shown.playlistEntryID
        }
    }

    static func playlistRow(in entries: [MediaItem], at index: Int, now: Date = .now,
                            musicBrowsingScope: ContainerPlaybackPlan.MusicBrowsingScope? = nil) -> ContainerPlaybackPlan? {
        guard entries.indices.contains(index), isPlayablePlaylistEntry(entries[index], now: now) else { return nil }
        return ContainerPlaybackPlan(kind: .playlist, first: entries[index],
                                     preceding: entries.prefix(index).filter { isPlayablePlaylistEntry($0, now: now) },
                                     upcoming: entries.dropFirst(index + 1).filter { isPlayablePlaylistEntry($0, now: now) },
                                     resumeTicks: 0, musicBrowsingScope: musicBrowsingScope)
    }

    static func artist(in orderedTracks: [MediaItem], scope: ContainerPlaybackPlan.MusicBrowsingScope) -> ContainerPlaybackPlan? {
        guard let first = orderedTracks.first else { return nil }
        return ContainerPlaybackPlan(kind: .artist, first: first, upcoming: Array(orderedTracks.dropFirst()),
                                     resumeTicks: 0, musicBrowsingScope: scope)
    }

    static func plan(
        for container: MediaItem, entries: [MediaItem], resume: Bool,
        startingAt itemID: String? = nil, startsAtFirstEntry: Bool = false, now: Date = .now,
        serverKind: ServerKind? = nil
    ) -> ContainerPlaybackPlan? {
        guard let kind = ContainerPlaybackPlan.Kind(container, serverKind: serverKind) else { return nil }
        return plan(for: container, kind: kind, entries: entries, resume: resume, startingAt: itemID,
                    startsAtFirstEntry: startsAtFirstEntry, now: now)
    }

    static func genreMovieCollectionPlan(for container: MediaItem, entries: [MediaItem], resume: Bool,
                                         startsAtFirstEntry: Bool) -> ContainerPlaybackPlan? {
        guard container.type == "BoxSet" else { return nil }
        let playable = entries.compactMap { item -> MediaItem? in
            guard item.type == "Movie", isPlayableCollectionVideo(item),
                  let sources = item.mediaSources, sources.contains(where: { !$0.id.isEmpty }) else { return nil }
            var verified = item
            if sources.count == 1 { verified.preferredMediaSourceID = sources[0].id }
            return verified
        }
        return plan(for: container, kind: .collection, entries: playable, resume: resume, startingAt: nil,
                    startsAtFirstEntry: startsAtFirstEntry, now: .now)
    }

    private static func plan(for container: MediaItem, kind: ContainerPlaybackPlan.Kind, entries: [MediaItem],
                             resume: Bool, startingAt itemID: String?, startsAtFirstEntry: Bool,
                             now: Date) -> ContainerPlaybackPlan? {
        let playable: [MediaItem]
        switch kind {
        case .episodic:
            let episodes = entries.filter { EpisodeQueuePlanner.isEligible($0, now: now) }
            let regularEpisodes = episodes.filter { $0.parentIndexNumber != 0 }
            playable = EpisodeQueuePlanner.ordered(
                container.type == "Series" && !regularEpisodes.isEmpty ? regularEpisodes : episodes
            )
        case .album:
            playable = entries.filter { $0.type == "Audio" }.sorted {
                ($0.parentIndexNumber ?? 1, $0.indexNumber ?? Int.max) <
                ($1.parentIndexNumber ?? 1, $1.indexNumber ?? Int.max)
            }
        case .artist, .song:
            return nil
        case .playlist, .collection:
            playable = entries.filter { isPlayablePlaylistEntry($0, now: now) }
        }
        guard !playable.isEmpty else { return nil }

        let index: Int
        if let itemID {
            guard let selected = playable.firstIndex(where: { $0.id == itemID }) else { return nil }
            index = selected
        } else if startsAtFirstEntry {
            index = 0
        } else if resume, let inProgress = playable.firstIndex(where: {
            $0.userData?.played != true && ($0.userData?.positionTicks ?? 0) > 0
        }) {
            index = inProgress
        } else {
            index = kind == .album ? 0 : playable.firstIndex { $0.userData?.played != true } ?? 0
        }

        var first = playable[index]
        if container.type == "Season", let number = container.indexNumber, number > 0, first.parentIndexNumber == 0 {
            first.seasonContextID = container.id
            first.seasonContextNumber = number
        }
        let resumeTicks = resume && kind != .album && first.userData?.played != true
            ? max(0, first.userData?.positionTicks ?? 0)
            : 0
        return ContainerPlaybackPlan(
            kind: kind, first: first, upcoming: Array(playable.dropFirst(index + 1)), resumeTicks: resumeTicks
        )
    }
}

extension MediaServer {
    func audiobookSiblingContinuation(after leaf: MediaItem) async throws -> (files: [MediaItem], listingIsComplete: Bool)? {
        guard session.kind == .jellyfin, !session.userID.isEmpty, !session.token.isEmpty,
              ["audio", "audiobook"].contains(leaf.type.lowercased()), leaf.isAudiobook, leaf.isPlayable, !leaf.hasChildren,
              let parentID = leaf.parentID, !parentID.isEmpty else { return nil }
        let parent = try await item(parentID)
        guard parent.id.caseInsensitiveCompare(parentID) == .orderedSame, parent.hasChildren,
              parent.type == "Folder" || parent.isAudiobook else { return nil }
        let request = try request(path: ["Users", session.userID, "Items"], query: [
            URLQueryItem(name: "ParentId", value: parentID),
            URLQueryItem(name: "Recursive", value: "false"),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio,AudioBook"),
            URLQueryItem(name: "SortBy", value: "ParentIndexNumber,IndexNumber,SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "Fields", value: "ParentId,SortName,MediaSources,UserData")
        ])
        let page = try JSONDecoder().decode(MediaPage.self, from: await send(request))
        var used = Set<String>()
        let files = page.items.filter { item in
            (item.type == "Audio" || item.type == "AudioBook") && !item.hasChildren && !item.id.isEmpty
                && item.parentID?.caseInsensitiveCompare(parentID) == .orderedSame && used.insert(item.id.lowercased()).inserted
        }
        guard let start = files.firstIndex(where: { $0.id.caseInsensitiveCompare(leaf.id) == .orderedSame }) else { return nil }
        let album = files[start].album ?? leaf.album ?? ""
        let upcoming = files.dropFirst(start + 1).compactMap { item -> MediaItem? in
            guard album.caseInsensitiveCompare(item.album ?? "") == .orderedSame else { return nil }
            var part = item
            if !part.isAudiobook { part.parentCollectionType = "books" }
            return part
        }
        return (upcoming, page.total == page.items.count)
    }
}
