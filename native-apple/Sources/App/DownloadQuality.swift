import Foundation

enum OfflineDownloadQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case original, high1080p, medium720p, low480p, mobile360p

    static let smartDefaultKey = "defaultDownloadQuality"

    static func smartDefault(_ stored: String?) -> Self {
        stored.flatMap(Self.init(rawValue:)) ?? .original
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "Original"
        case .high1080p: "High (1080p)"
        case .medium720p: "Medium (720p)"
        case .low480p: "Low (480p)"
        case .mobile360p: "Mobile (360p)"
        }
    }

    var conversion: (width: Int, videoBitRate: Int, audioBitRate: Int)? {
        switch self {
        case .original: nil
        case .high1080p: (1920, 4_000_000, 192_000)
        case .medium720p: (1280, 2_000_000, 128_000)
        case .low480p: (854, 1_000_000, 96_000)
        case .mobile360p: (640, 500_000, 64_000)
        }
    }

    static func canTranscode(kind: ServerKind?, type: String) -> Bool {
        (kind == .jellyfin || kind == .emby) && ["Movie", "Episode", "MusicVideo", "Video"].contains(type)
    }
}
