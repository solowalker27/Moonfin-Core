import Foundation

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

    let resume: [SiloTitle]
    let nextUp: [SiloTitle]
    var curated: [Section] = []

    static func scope(baseURL: URL, accountID: String, profileID: String) -> String {
        "silo:" + [baseURL.absoluteString, accountID, profileID].map { "\($0.utf8.count):\($0)" }.joined()
    }

    static let curatedPrefix = "silo:curated:"
    static let collectionsRowID = "silo:collections"

    static func curatedRowID(_ id: String) -> String { curatedPrefix + id }
}

extension SiloClient {
    func homeRows() async throws -> SiloHomeRows {
        guard let profile = activeProfile else { throw SiloClientError.profileRequired }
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
