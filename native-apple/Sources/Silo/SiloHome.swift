import Foundation

enum SiloHomeDismissal: String, Sendable {
    case continueWatching = "continue_watching"
    case nextUp = "next_up"

    var actionTitle: String {
        switch self {
        case .continueWatching: String(localized: "Hide from Continue Watching")
        case .nextUp: String(localized: "Hide from Next Up")
        }
    }
}

@MainActor
final class SiloHomeActivityOpening: Hashable {
    nonisolated let id = UUID()
    let title: SiloTitle
    let profile: SiloClient.ProfileIdentity
    private let permitsAccess: @MainActor () -> Bool
    private var pendingPlayback: Bool

    init(title: SiloTitle, profile: SiloClient.ProfileIdentity, playsOnArrival: Bool,
         permitsAccess: @escaping @MainActor () -> Bool) {
        self.title = title
        self.profile = profile
        self.permitsAccess = permitsAccess
        pendingPlayback = playsOnArrival
    }

    nonisolated static func == (lhs: SiloHomeActivityOpening, rhs: SiloHomeActivityOpening) -> Bool { lhs.id == rhs.id }

    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func permits(_ profile: SiloClient.ProfileIdentity) -> Bool {
        self.profile == profile && permitsAccess()
    }

    func matches(_ authorized: SiloTitle, profile: SiloClient.ProfileIdentity) -> Bool {
        guard permits(profile), authorized.id == title.id, authorized.kind == title.kind,
              [.movie, .episode].contains(title.kind) else { return false }
        let series = title.seriesID ?? SiloClient.siloSeriesID(forEpisode: title.id)
        if let series, let authorizedSeries = authorized.seriesID, series != authorizedSeries { return false }
        return true
    }

    func takePlayback(for authorized: SiloTitle, profile: SiloClient.ProfileIdentity) -> Bool {
        guard pendingPlayback, matches(authorized, profile: profile) else { return false }
        pendingPlayback = false
        return true
    }

    func cancelPlayback() { pendingPlayback = false }
}

struct SiloHomeRows: Sendable {
    struct Section: Identifiable, Decodable, Sendable {
        let id: String
        let type: String
        let name: String?

        enum CodingKeys: String, CodingKey {
            case id
            case type = "section_type"
            case name = "title"
        }

        var title: String {
            if let name, !name.isEmpty { return name }
            return type.replacingOccurrences(of: "_", with: " ").capitalized
        }
        var rowID: String { SiloHomeRows.curatedRowID(id) }
    }

    var resume: [SiloTitle]
    var nextUp: [SiloTitle]
    var curated: [Section] = []

    static func scope(baseURL: URL, accountID: String, profileID: String) -> String {
        "silo:" + [baseURL.absoluteString, accountID, profileID].map { "\($0.utf8.count):\($0)" }.joined()
    }

    static let curatedPrefix = "silo:curated:"
    static let collectionsRowID = "silo:collections"

    static func curatedRowID(_ id: String) -> String { curatedPrefix + id }
}

extension SiloClient {
    func homeRows(forProfile expected: ProfileIdentity? = nil) async throws -> SiloHomeRows {
        guard let profile = expected ?? activeProfile else { throw SiloClientError.profileRequired }
        guard activeProfile == profile else { throw CancellationError() }
        let layout: SiloHomeLayout
        do {
            layout = try await decoded(["home", "layout"], forProfile: profile)
        } catch SiloClientError.http(404) {
            return try await SiloHomeRows(resume: resumePoints(for: profile), nextUp: [])
        }
        var watch: [SiloTitle] = []
        var next: [SiloTitle] = []
        let builtIn = Set(["continue_watching", "next_up"])
        for section in layout.sections where builtIn.contains(section.type) {
            for item in try await homeItems(sectionID: section.id, profile: profile) {
                if section.type == "continue_watching" && item.source != "next_up" {
                    if [.movie, .episode].contains(item.kind) { watch.append(item) }
                } else if item.kind == .episode && (item.positionSeconds ?? 0) <= 0 {
                    next.append(item)
                }
            }
        }
        if !layout.sections.contains(where: { $0.type == "continue_watching" }) {
            watch = try await resumePoints(for: profile)
        }
        return SiloHomeRows(resume: unique(watch), nextUp: unique(next),
                            curated: layout.sections.filter { !builtIn.contains($0.type) })
    }

    func dismissHomeTitle(_ title: SiloTitle, from row: SiloHomeDismissal, forProfile profile: ProfileIdentity) async throws {
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()
        let fields: [String: String]
        switch row {
        case .continueWatching:
            guard [.movie, .episode].contains(title.kind), title.source != "next_up" else {
                throw SiloClientError.homeDismissalUnavailable
            }
            let timestamp: String
            if let stamp = title.progressUpdatedAt, !stamp.isEmpty {
                timestamp = stamp
            } else {
                timestamp = try await progressTimestampForDismissal(title, forProfile: profile)
            }
            guard Self.isHomeProgressTimestamp(timestamp) else { throw SiloClientError.homeDismissalUnavailable }
            fields = ["progress_updated_at": timestamp]
        case .nextUp:
            guard title.kind == .episode else { throw SiloClientError.homeDismissalUnavailable }
            let inferred = Self.siloSeriesID(forEpisode: title.id)
            guard let series = title.seriesID ?? inferred, !series.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  inferred == nil || inferred == series else { throw SiloClientError.homeDismissalUnavailable }
            fields = ["series_id": series]
        }
        let body = try JSONEncoder().encode(fields)
        try await send(["home", "dismissals", row.rawValue, title.id], method: "PUT", body: body, forProfile: profile)
    }

    private func progressTimestampForDismissal(_ title: SiloTitle, forProfile profile: ProfileIdentity) async throws -> String {
        let layout: SiloHomeLayout = try await decoded(["home", "layout"], forProfile: profile)
        for section in layout.sections where section.type == SiloHomeDismissal.continueWatching.rawValue {
            let cards = try await homeItems(sectionID: section.id, profile: profile)
            if let stamp = cards.first(where: { $0.id == title.id && $0.kind == title.kind && $0.source != "next_up" })?.progressUpdatedAt {
                return stamp
            }
        }
        throw SiloClientError.homeDismissalUnavailable
    }

    private static func isHomeProgressTimestamp(_ timestamp: String) -> Bool {
        let dateTime = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$"#
        guard let match = timestamp.range(of: dateTime, options: .regularExpression), match == timestamp.startIndex..<timestamp.endIndex else {
            return false
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = timestamp.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        formatter.isLenient = false
        return formatter.date(from: timestamp) != nil
    }

    static func siloSeriesID(forEpisode episodeID: String) -> String? {
        SiloEpisodeIdentity(episodeID)?.seriesID
    }

    func curatedHomeItems(sectionID: String) async throws -> [SiloTitle] {
        guard let profile = activeProfile else { throw SiloClientError.profileRequired }
        do {
            let items = try await homeItems(sectionID: sectionID, profile: profile)
            return unique(items.filter { $0.kind != .unknown })
        } catch SiloClientError.http(404) {
            return []
        }
    }

    private func homeItems(sectionID: String, profile: ProfileIdentity) async throws -> [SiloTitle] {
        let response: SiloItems<OptionalHomeEntry<SiloTitle>> = try await decoded(["home", "sections", sectionID, "items"],
            query: [URLQueryItem(name: "image_size", value: "medium")], forProfile: profile)
        return response.items.compactMap(\.value)
    }

    private func resumePoints(for profile: ProfileIdentity) async throws -> [SiloTitle] {
        let query = [URLQueryItem(name: "status", value: "in_progress"), URLQueryItem(name: "limit", value: "20")]
        let progress: SiloItems<SiloResumePoint> = try await decoded(["progress"], query: query, forProfile: profile)
        var items: [SiloTitle] = []
        for point in progress.items where point.position > 0 && point.completed != true {
            do {
                var item: SiloTitle = try await decoded(["catalog", "items", point.id],
                    query: [URLQueryItem(name: "image_size", value: "medium")], forProfile: profile)
                guard [.movie, .episode].contains(item.kind) else { continue }
                item.positionSeconds = point.position
                items.append(item)
            } catch SiloClientError.http(404) {
                continue
            }
        }
        return items
    }

    private func unique(_ items: [SiloTitle]) -> [SiloTitle] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }
    }
}

private struct SiloHomeLayout: Decodable {
    let sections: [SiloHomeRows.Section]

    enum CodingKeys: String, CodingKey { case sections }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try values.decode([OptionalHomeEntry<SiloHomeRows.Section>].self, forKey: .sections)
        var seen = Set<String>()
        sections = entries.compactMap(\.value).filter { section in
            !["", ".", ".."].contains(section.id) && !section.type.isEmpty && seen.insert(section.id).inserted
        }
    }
}

private struct OptionalHomeEntry<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

private struct SiloResumePoint: Decodable {
    let id: String
    let position: Double
    let completed: Bool?
    enum CodingKeys: String, CodingKey {
        case id = "media_item_id"
        case position = "position_seconds"
        case completed
    }
}
