import Foundation

struct PlaybackChapter: Identifiable, Equatable, Codable, Sendable {
    let title: String
    let start: Double
    var id: Double { start }
}

struct PlaybackChapterArtwork: Hashable, Sendable {
    let index: Int
    let start: Double
    let tag: String
}

enum PlaybackPreviewImage: Hashable {
    case sprite(width: Int, index: Int)
    case frame(width: Int, ticks: Int64, tag: String)
}

struct PlaybackPreview {
    let image: PlaybackPreviewImage
    let sourceRect: CGRect?
}

struct PlaybackNavigationMetadata {
    enum VideoNextStep: Equatable {
        case seek(Double)
        case nextOccurrence
    }

    enum VideoPreviousStep: Equatable {
        case seek(Double)
        case previousOccurrence
    }

    let chapters: [PlaybackChapter]
    let verifiedChapterSourceID: String?
    let canonicalChapterSourceID: String?
    let chapterArtwork: [PlaybackChapterArtwork]
    let previewManifest: PlaybackPreviewManifest?
    let embyMarkers: [PlaybackServer.Segment]

    init(chapters: [PlaybackChapter] = [], previewManifest: PlaybackPreviewManifest? = nil, runtime: Double? = nil,
         embyMarkers: [PlaybackServer.Segment] = [], verifiedChapterSourceID: String? = nil,
         chapterArtwork: [PlaybackChapterArtwork] = [], canonicalChapterSourceID: String? = nil) {
        var starts = Set<Double>()
        self.chapters = chapters.filter { chapter in
            chapter.start.isFinite && chapter.start >= 0 && (runtime.map { chapter.start < $0 } ?? true)
                && starts.insert(chapter.start).inserted
        }.sorted { $0.start < $1.start }
        self.verifiedChapterSourceID = verifiedChapterSourceID
        self.canonicalChapterSourceID = canonicalChapterSourceID
        self.chapterArtwork = chapterArtwork
        self.previewManifest = previewManifest
        self.embyMarkers = embyMarkers
    }

    func nextChapter(after position: Double) -> PlaybackChapter? {
        chapters.first { $0.start > position }
    }

    func videoNextStep(at position: Double, hasNext: Bool, terminalDuration: Double?) -> VideoNextStep? {
        if let chapter = nextChapter(after: position) { return .seek(chapter.start) }
        if hasNext { return .nextOccurrence }
        guard let terminalDuration, terminalDuration.isFinite, terminalDuration > 0 else { return nil }
        return .seek(terminalDuration)
    }

    func previousChapter(at position: Double) -> PlaybackChapter? {
        chapters.last { $0.start <= position - 3 }
    }

    func videoPreviousStep(at position: Double, hasPrevious: Bool) -> VideoPreviousStep {
        if let chapter = previousChapter(at: position) { return .seek(chapter.start) }
        // The reference's restart rule compares elapsed whole seconds with three.
        if position >= 4 || !hasPrevious { return .seek(0) }
        return .previousOccurrence
    }

    func audioChapter(at position: Double) -> PlaybackChapter? {
        audioChapterIndex(at: position).map { chapters[$0] }
    }

    func previousAudioChapter(at position: Double) -> PlaybackChapter? {
        guard let current = audioChapterIndex(at: position) else { return nil }
        if current == 0 || position - chapters[current].start > 3 { return chapters[current] }
        return chapters[current - 1]
    }

    func nextAudioChapter(after position: Double) -> PlaybackChapter? {
        guard let current = audioChapterIndex(at: position), current + 1 < chapters.endIndex else { return nil }
        return chapters[current + 1]
    }

    private func audioChapterIndex(at position: Double) -> Int? {
        guard position.isFinite, !chapters.isEmpty else { return nil }
        return chapters.lastIndex { $0.start <= position } ?? chapters.startIndex
    }

    func preview(at position: Double) -> PlaybackPreview? {
        guard position.isFinite, position >= 0 else { return nil }
        switch previewManifest {
        case .grid(let grid):
            guard let index = Int(exactly: (position * 1_000 / Double(grid.interval)).rounded(.down)) else { return nil }
            let thumbnail = grid.thumbnailCount.map { min(index, $0 - 1) } ?? index
            let perSheet = grid.columns * grid.rows
            let offset = thumbnail % perSheet
            return PlaybackPreview(
                image: .sprite(width: grid.width, index: thumbnail / perSheet),
                sourceRect: CGRect(x: offset % grid.columns * grid.width, y: offset / grid.columns * grid.height,
                                   width: grid.width, height: grid.height)
            )
        case .frames(let width, let frames):
            guard let ticks = Int64(exactly: (position * 10_000_000).rounded(.down)) else { return nil }
            var lower = 0
            var upper = frames.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if frames[middle].ticks <= ticks {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            guard !frames.isEmpty else { return nil }
            let frame = frames[max(0, lower - 1)]
            return PlaybackPreview(image: .frame(width: width, ticks: frame.ticks, tag: frame.tag), sourceRect: nil)
        case nil:
            return nil
        }
    }

    static func decodeItem(
        _ data: Data, sourceID: String?, runtime: Double?, includePreviews: Bool = true,
        embyMarkerItemID: String? = nil, jellyfinArtworkItemID: String? = nil
    ) throws -> Self {
        let item = try JSONDecoder().decode(NavigationItem.self, from: data)
        let source = sourceID.flatMap { id in
            item.sources.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
        }
        func chapters(from entries: [MediaChapterEntry]) -> [PlaybackChapter] {
            entries.enumerated().compactMap { index, entry in
                guard let ticks = entry.ticks, ticks >= 0 else { return nil }
                let start = Double(ticks) / 10_000_000
                guard runtime.map({ start < $0 }) ?? true else { return nil }
                return PlaybackChapter(title: entry.title(index: index), start: start)
            }
        }
        let defaultChapters = chapters(from: item.chapters)
        let selectedChapters = chapters(from: source?.chapters ?? [])
        let manifest: PlaybackPreviewManifest?
        if includePreviews {
            let resolutions: [String: OptionalValue<PlaybackPreviewGrid>]?
            if let sourceID {
                resolutions = item.trickplay.first { $0.key.caseInsensitiveCompare(sourceID) == .orderedSame }?.value
            } else if item.trickplay.count == 1 {
                resolutions = item.trickplay.values.first
            } else {
                resolutions = nil
            }
            let grids = resolutions?.values.compactMap(\.value).filter(\.isValid) ?? []
            // Keep enough resolution for the compact preview without fetching unnecessarily large sheets.
            let nearest = grids.min {
                let left = abs($0.width - 320)
                let right = abs($1.width - 320)
                return left == right ? $0.width < $1.width : left < right
            }
            manifest = nearest.map(PlaybackPreviewManifest.grid)
        } else {
            manifest = nil
        }
        let markers = if let embyMarkerItemID, item.id == embyMarkerItemID {
            item.embyMarkers(sourceID: sourceID, runtime: runtime)
        } else {
            [PlaybackServer.Segment]()
        }
        // Jellyfin can return root-level chapters for its canonical item source.
        // With multiple editions, only explicit source metadata can identify any other version.
        let verifiedSource: String?
        if !selectedChapters.isEmpty {
            verifiedSource = source?.id
        } else if !defaultChapters.isEmpty, let sourceID,
                  item.id?.caseInsensitiveCompare(sourceID) == .orderedSame || (item.sources.count == 1 && source != nil) {
            verifiedSource = sourceID
        } else {
            verifiedSource = nil
        }
        let canonicalSource = source.flatMap { selected in
            item.id?.caseInsensitiveCompare(selected.id) == .orderedSame
                && item.sources.count == 1 ? selected.id : nil
        }
        let chapters = selectedChapters.isEmpty ? defaultChapters : selectedChapters
        let artwork: [PlaybackChapterArtwork]
        if let expected = jellyfinArtworkItemID, item.id?.caseInsensitiveCompare(expected) == .orderedSame,
           source?.id.caseInsensitiveCompare(expected) == .orderedSame,
           item.sources.filter({ $0.id.caseInsensitiveCompare(expected) == .orderedSame }).count == 1 {
            // The indexed image is item-wide. Only canonical, matching chapter metadata authorizes a request.
            let titles = Dictionary(chapters.map { ($0.start, $0.title) }, uniquingKeysWith: { first, _ in first })
            var starts = Set<Double>()
            artwork = item.chapters.enumerated().compactMap { index, entry in
                guard let ticks = entry.ticks, ticks >= 0 else { return nil }
                let start = Double(ticks) / 10_000_000
                guard starts.insert(start).inserted, titles[start] == entry.title(index: index),
                      let tag = entry.imageTag, !tag.isEmpty else { return nil }
                return PlaybackChapterArtwork(index: index, start: start, tag: tag)
            }
        } else {
            artwork = []
        }
        return Self(chapters: chapters, previewManifest: manifest, runtime: runtime, embyMarkers: markers,
                    verifiedChapterSourceID: verifiedSource, chapterArtwork: artwork,
                    canonicalChapterSourceID: canonicalSource)
    }
}

enum PlaybackPreviewManifest {
    case grid(PlaybackPreviewGrid)
    case frames(width: Int, frames: [PlaybackPreviewFrame])

    static func decodeEmbyFrames(_ data: Data, width: Int) throws -> Self? {
        let response = try JSONDecoder().decode(PlaybackFrameResponse.self, from: data)
        guard response.aspectRatio.isFinite, response.aspectRatio > 0 else { return nil }
        var byPosition = [Int64: PlaybackPreviewFrame]()
        for entry in response.thumbnails.compactMap(\.value) {
            let tag = entry.tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entry.ticks >= 0, !tag.isEmpty else { continue }
            byPosition[entry.ticks] = PlaybackPreviewFrame(ticks: entry.ticks, tag: tag)
        }
        guard !byPosition.isEmpty else { return nil }
        return .frames(width: width, frames: byPosition.values.sorted { $0.ticks < $1.ticks })
    }
}

struct PlaybackPreviewGrid: Decodable {
    let width: Int
    let height: Int
    let columns: Int
    let rows: Int
    let interval: Int
    let thumbnailCount: Int?

    enum CodingKeys: String, CodingKey {
        case width = "Width", height = "Height", columns = "TileWidth", rows = "TileHeight"
        case interval = "Interval", thumbnailCount = "ThumbnailCount"
    }

    var isValid: Bool {
        (1...8192).contains(width) && (1...8192).contains(height)
            && (1...(8192 / width)).contains(columns) && (1...(8192 / height)).contains(rows)
            && interval > 0 && (thumbnailCount.map { $0 > 0 } ?? true)
    }
}

struct PlaybackPreviewFrame: Decodable {
    let ticks: Int64
    let tag: String

    enum CodingKeys: String, CodingKey {
        case ticks = "PositionTicks", tag = "ImageTag"
    }
}

private struct PlaybackFrameResponse: Decodable {
    let aspectRatio: Double
    let thumbnails: [OptionalValue<PlaybackPreviewFrame>]

    enum CodingKeys: String, CodingKey {
        case aspectRatio = "AspectRatio", thumbnails = "Thumbnails"
    }
}

private struct NavigationItem: Decodable {
    let id: String?
    let runtimeTicks: Int64?
    let chapters: [MediaChapterEntry]
    let sources: [Source]
    let trickplay: [String: [String: OptionalValue<PlaybackPreviewGrid>]]

    enum CodingKeys: String, CodingKey {
        case id = "Id", runtimeTicks = "RunTimeTicks"
        case chapters = "Chapters", sources = "MediaSources", trickplay = "Trickplay"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try? values.decode(String.self, forKey: .id)
        runtimeTicks = try? values.decode(Int64.self, forKey: .runtimeTicks)
        chapters = (try? values.decode([MediaChapterEntry].self, forKey: .chapters)) ?? []
        sources = (try? values.decode([OptionalValue<Source>].self, forKey: .sources))?.compactMap(\.value) ?? []
        trickplay = (try? values.decode([String: [String: OptionalValue<PlaybackPreviewGrid>]].self, forKey: .trickplay)) ?? [:]
    }

    func embyMarkers(sourceID: String?, runtime: Double?) -> [PlaybackServer.Segment] {
        let activeRuntime = runtime.flatMap { Int64(exactly: ($0 * 10_000_000).rounded()) }
        let matches = sources.filter { source in
            sourceID.map { source.id.caseInsensitiveCompare($0) == .orderedSame } ?? (sources.count == 1)
        }
        guard sources.isEmpty || matches.count == 1 else { return [] }
        if let source = matches.first,
           source.chapters.contains(where: { $0.marker == .introStart || $0.marker == .creditsStart }) {
            return PlaybackProviderMarkers.emby(source.chapters, runtimeTicks: activeRuntime ?? source.runtimeTicks)
        }
        // With several versions, item-level chapters describe the default version.
        guard sources.count <= 1 || matches.first?.id == sources.first?.id else { return [] }
        return PlaybackProviderMarkers.emby(chapters, runtimeTicks: activeRuntime ?? runtimeTicks)
    }

    struct Source: Decodable {
        let id: String
        let runtimeTicks: Int64?
        let chapters: [MediaChapterEntry]

        enum CodingKeys: String, CodingKey {
            case id = "Id", runtimeTicks = "RunTimeTicks", chapters = "Chapters"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            runtimeTicks = try? values.decode(Int64.self, forKey: .runtimeTicks)
            chapters = (try? values.decode([MediaChapterEntry].self, forKey: .chapters)) ?? []
        }
    }
}

private struct OptionalValue<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) {
        value = try? Value(from: decoder)
    }
}
