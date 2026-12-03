import Foundation

struct SiloHomeRows: Sendable {
    let resume: [SiloTitle]
    let nextUp: [SiloTitle]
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
        for section in layout.sections {
            guard ["continue_watching", "next_up"].contains(section.type) else { continue }
            let response: SiloItems<SiloTitle> = try await decoded(["home", "sections", section.id, "items"],
                query: [URLQueryItem(name: "image_size", value: "medium")], forProfile: profile)
            for item in response.items {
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
        return SiloHomeRows(resume: unique(watch), nextUp: unique(next))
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
    struct Section: Decodable {
        let id: String
        let type: String
        enum CodingKeys: String, CodingKey {
            case id
            case type = "section_type"
        }
    }

    let sections: [Section]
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
