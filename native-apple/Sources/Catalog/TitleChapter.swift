import Foundation

struct MediaChapterEntry: Decodable, Hashable, Sendable {
    enum Marker: Int, Hashable, Sendable {
        case chapter, introStart, introEnd, creditsStart

        init?(name: String) {
            switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "chapter": self = .chapter
            case "introstart": self = .introStart
            case "introend": self = .introEnd
            case "creditsstart": self = .creditsStart
            default: return nil
            }
        }
    }

    let name: String?
    let ticks: Int64?
    let imageTag: String?
    let marker: Marker?

    init(name: String?, ticks: Int64?, imageTag: String?) {
        self.name = name
        self.ticks = ticks
        self.imageTag = imageTag
        marker = nil
    }

    init(from decoder: Decoder) {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        name = try? values?.decode(String.self, forKey: .name)
        ticks = try? values?.decode(Int64.self, forKey: .ticks)
        imageTag = try? values?.decode(String.self, forKey: .imageTag)
        if let ordinal = try? values?.decode(Int.self, forKey: .markerType) {
            marker = Marker(rawValue: ordinal)
        } else {
            marker = (try? values?.decode(String.self, forKey: .markerType)).flatMap(Marker.init(name:))
        }
    }

    func title(index: Int) -> String {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "Chapter \(index + 1)") : name
    }

    private enum CodingKeys: String, CodingKey {
        case name = "Name", ticks = "StartPositionTicks", imageTag = "ImageTag", markerType = "MarkerType"
    }
}

struct TitleChapter: Identifiable, Equatable {
    let title: String
    let startTicks: Int64
    let imageIndex: Int
    let imageTag: String?
    let sourceID: String?

    var id: Int64 { startTicks }

    static func list(from title: MediaItem, sourceID: String?) -> [TitleChapter] {
        let source: MediaItem.Source?
        if let sourceID {
            guard let match = title.mediaSources?.first(where: {
                $0.id.caseInsensitiveCompare(sourceID) == .orderedSame
            }) else { return [] }
            source = match
        } else {
            source = title.mediaSources?.first
        }
        let runtime = source?.runtimeTicks ?? title.runtimeTicks
        let entries = source?.chapters?.isEmpty == false ? source?.chapters : title.chapters
        var usedStarts = Set<Int64>()
        return (entries ?? []).enumerated().compactMap { index, entry -> TitleChapter? in
            guard let ticks = entry.ticks, ticks >= 0, runtime.map({ ticks < $0 }) ?? true,
                  usedStarts.insert(ticks).inserted else { return nil }
            return TitleChapter(title: entry.title(index: index), startTicks: ticks, imageIndex: index,
                                imageTag: entry.imageTag, sourceID: source?.id)
        }.sorted { $0.startTicks < $1.startTicks }
    }

    func playbackItem(_ item: MediaItem) -> MediaItem {
        guard let sourceID else { return item }
        var selected = item
        selected.preferredMediaSourceID = sourceID
        if selected.preferredTrackSelection?.sourceID?.caseInsensitiveCompare(sourceID) != .orderedSame {
            selected.preferredTrackSelection = nil
        }
        return selected
    }

    func artworkURL(itemID: String, server: MediaServer) -> URL? {
        guard let imageTag, !imageTag.isEmpty else { return nil }
        let session = server.session
        if session.kind == .plex {
            return try? PlexCatalog.url(base: session.baseURL, path: imageTag, token: session.token)
        }
        return try? server.request(path: ["Items", itemID, "Images", "Chapter", String(imageIndex)], query: [
            URLQueryItem(name: "maxWidth", value: "440"),
            URLQueryItem(name: "tag", value: imageTag),
            URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token)
        ]).url
    }
}
