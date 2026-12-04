import Foundation

struct SiloLocalExtra: Identifiable, Decodable, Sendable {
    enum Kind: String, Sendable {
        case trailer, teaser, featurette, clip, bloopers, other
        case behindTheScenes = "behind_the_scenes"
        case deletedScene = "deleted_scene"

        var isTrailer: Bool { self == .trailer || self == .teaser }

        var name: String {
            switch self {
            case .trailer: String(localized: "Trailer")
            case .teaser: String(localized: "Teaser")
            case .featurette: String(localized: "Featurette")
            case .clip: String(localized: "Clip")
            case .bloopers: String(localized: "Bloopers")
            case .behindTheScenes: String(localized: "Behind the Scenes")
            case .deletedScene: String(localized: "Deleted Scene")
            case .other: String(localized: "Extra")
            }
        }
    }

    let id: String
    let fileID: String
    let kind: Kind
    let title: String
    let duration: Double?

    private enum CodingKeys: String, CodingKey {
        case id = "content_id"
        case fileID = "file_id"
        case duration = "duration_seconds"
        case title, kind
    }

    init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        id = (try? fields?.identifier(forKey: .id)) ?? ""
        fileID = (try? fields?.identifier(forKey: .fileID)) ?? ""
        let rawKind = try? fields?.decode(String.self, forKey: .kind)
        kind = rawKind.flatMap(Kind.init(rawValue:)) ?? .other
        let name = (try? fields?.decode(String.self, forKey: .title))?.trimmingCharacters(in: .whitespacesAndNewlines)
        title = name.flatMap { $0.isEmpty ? nil : $0 } ?? kind.name
        duration = (try? fields?.decode(Double.self, forKey: .duration)).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    static func playable(_ entries: [Self], parentID: String, versions: [SiloFileVersion]) -> [Self] {
        let counts = Dictionary(grouping: entries, by: \.id)
        let parentFiles = Set(versions.map(\.id))
        return entries.filter { extra in
            !extra.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !extra.fileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                extra.id != parentID && counts[extra.id]?.count == 1 && !parentFiles.contains(extra.fileID)
        }
    }
}
