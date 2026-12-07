import Foundation

enum PlaybackProviderMarkers {
    typealias Segment = PlaybackServer.Segment

    static func plex(_ data: Data, itemID: String, runtime: Double?) throws -> [Segment] {
        let response = try JSONDecoder().decode(PlexResponse.self, from: data)
        let matching = response.container.metadata.filter { $0.id == itemID }
        guard matching.count == 1, let item = matching.first else { return [] }
        let limit = runtime.flatMap { Int64(exactly: ($0 * 10_000_000).rounded()) }
        return item.markers.compactMap { marker in
            let type: String
            switch marker.type {
            case "intro": type = "Intro"
            case "credits": type = "Outro"
            default: return nil
            }
            guard let start = marker.start, let end = marker.end else { return nil }
            let startTicks = start.multipliedReportingOverflow(by: 10_000)
            let endTicks = end.multipliedReportingOverflow(by: 10_000)
            guard !startTicks.overflow, !endTicks.overflow else { return nil }
            return prompt(type, from: startTicks.partialValue, to: endTicks.partialValue, runtimeTicks: limit)
        }
    }

    static func emby(_ chapters: [MediaChapterEntry], runtimeTicks: Int64?) -> [Segment] {
        let valid = chapters.compactMap { chapter -> (ticks: Int64, marker: MediaChapterEntry.Marker?)? in
            guard let ticks = chapter.ticks, ticks >= 0, runtimeTicks.map({ ticks < $0 }) ?? true else { return nil }
            return (ticks, chapter.marker)
        }
        var segments: [Segment] = []
        if let start = valid.first(where: { $0.marker == .introStart })?.ticks,
           let end = valid.first(where: { $0.marker == .introEnd })?.ticks
                ?? valid.map(\.ticks).filter({ $0 > start }).min(),
           let intro = prompt("Intro", from: start, to: end, runtimeTicks: runtimeTicks) {
            segments.append(intro)
        }
        if let start = valid.first(where: { $0.marker == .creditsStart })?.ticks,
           let runtimeTicks, let credits = prompt("Outro", from: start, to: runtimeTicks, runtimeTicks: runtimeTicks) {
            segments.append(credits)
        }
        return segments
    }

    private static func prompt(_ type: String, from startTicks: Int64, to endTicks: Int64, runtimeTicks: Int64?) -> Segment? {
        guard startTicks >= 0, endTicks > startTicks, endTicks - startTicks >= 30_000_000,
              runtimeTicks.map({ endTicks <= $0 }) ?? true else { return nil }
        return Segment(type: type, startTicks: startTicks, endTicks: endTicks)
    }

    private struct PlexResponse: Decodable {
        let container: Container
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }

        struct Container: Decodable {
            let metadata: [Item]
            enum CodingKeys: String, CodingKey { case metadata = "Metadata" }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                metadata = (try? values.decode([Item].self, forKey: .metadata)) ?? []
            }
        }

        struct Item: Decodable {
            let id: String?
            let markers: [Marker]
            enum CodingKeys: String, CodingKey { case id = "ratingKey", markers = "Marker" }

            init(from decoder: Decoder) {
                let values = try? decoder.container(keyedBy: CodingKeys.self)
                id = (try? values?.decode(String.self, forKey: .id))
                    ?? (try? values?.decode(Int.self, forKey: .id)).map(String.init)
                markers = (try? values?.decode([Marker].self, forKey: .markers)) ?? []
            }
        }

        struct Marker: Decodable {
            let type: String?
            let start: Int64?
            let end: Int64?
            enum CodingKeys: String, CodingKey { case type, start = "startTimeOffset", end = "endTimeOffset" }

            init(from decoder: Decoder) {
                let values = try? decoder.container(keyedBy: CodingKeys.self)
                type = try? values?.decode(String.self, forKey: .type)
                start = try? values?.decode(Int64.self, forKey: .start)
                end = try? values?.decode(Int64.self, forKey: .end)
            }
        }
    }
}
