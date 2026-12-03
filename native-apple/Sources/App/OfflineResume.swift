#if os(iOS)
import Foundation

struct OfflineResumeBookmark: Equatable {
    let ticks: Int64
    let completed: Bool
    let updatedAt: Date?
}

enum OfflineResumePolicy {
    static func imported(remote: OfflineResumeBookmark, local: OfflineResumeBookmark) -> OfflineResumeBookmark? {
        // LastPlayedDate describes playback, so an undated response cannot replace a local bookmark.
        guard let remoteDate = remote.updatedAt, remote.completed || remote.ticks > 0 else { return nil }
        if let localDate = local.updatedAt {
            guard localDate < remoteDate else { return nil }
        } else {
            // Older app versions saved a position without its timestamp.
            guard local.ticks <= 0, !local.completed else { return nil }
        }
        return OfflineResumeBookmark(
            ticks: remote.completed ? 0 : remote.ticks,
            completed: remote.completed,
            updatedAt: remoteDate
        )
    }
}

struct OfflineResumeResponse: Decodable {
    private struct UserData: Decodable {
        let ticks: Int64?
        let played: Bool?
        let lastPlayedDate: String?

        enum CodingKeys: String, CodingKey {
            case ticks = "PlaybackPositionTicks"
            case played = "Played"
            case lastPlayedDate = "LastPlayedDate"
        }
    }

    private let userData: UserData?

    private enum CodingKeys: String, CodingKey {
        case userData = "UserData"
    }

    var bookmark: OfflineResumeBookmark? {
        guard let userData else { return nil }
        let date = userData.lastPlayedDate.flatMap { timestamp in
            try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
        }
        return OfflineResumeBookmark(ticks: max(0, userData.ticks ?? 0), completed: userData.played == true, updatedAt: date)
    }
}

struct OfflineResumeReader {
    let server: MediaServer

    func bookmark(for itemID: String) async throws -> OfflineResumeBookmark? {
        let request = try server.request(path: ["Users", server.session.userID, "Items", itemID], query: [
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "EnableImages", value: "false")
        ])
        let data = try await server.send(request)
        return try JSONDecoder().decode(OfflineResumeResponse.self, from: data).bookmark
    }
}
#endif
