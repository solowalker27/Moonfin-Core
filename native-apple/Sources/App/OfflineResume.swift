#if os(iOS)
import Foundation
import Network

struct OfflineResumeBookmark: Equatable {
    let ticks: Int64
    let completed: Bool
    let updatedAt: Date?
}

struct OfflineProgressUpdate: Equatable {
    let itemID: String
    let mediaSourceID: String?
    let runtimeTicks: Int64?
    let ticks: Int64
    let completed: Bool
}

enum OfflineResumePolicy {
    static func preferredServerProgress(remote: OfflineResumeBookmark?, local: OfflineResumeBookmark) -> OfflineResumeBookmark? {
        guard let remote else { return nil }
        if remote.completed { return OfflineResumeBookmark(ticks: 0, completed: true, updatedAt: remote.updatedAt) }
        return !local.completed && remote.ticks >= local.ticks ? remote : nil
    }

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

    let itemID: String?
    private let userData: UserData?

    private enum CodingKeys: String, CodingKey {
        case itemID = "Id"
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
        let data = try await server.send(bookmarkRequest(itemID))
        return try JSONDecoder().decode(OfflineResumeResponse.self, from: data).bookmark
    }

    func verifiedWatchedDate(for itemID: String) async throws -> Date? {
        var request = try bookmarkRequest(itemID)
        request.timeoutInterval = 30
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.url == request.url, response.statusCode == 200 else { throw MediaServerError.invalidResponse }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                         limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
        let item = try JSONDecoder().decode(OfflineResumeResponse.self, from: data)
        guard let actual = item.itemID, JellyfinActiveRecording.sameID(actual, itemID),
              let bookmark = item.bookmark, bookmark.completed else { return nil }
        return bookmark.updatedAt
    }

    private func bookmarkRequest(_ itemID: String) throws -> URLRequest {
        try server.request(path: ["Users", server.session.userID, "Items", itemID], query: [
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "EnableImages", value: "false")
        ])
    }

    func upload(_ update: OfflineProgressUpdate) async throws {
        _ = try await server.send(uploadRequest(update))
    }

    func uploadRequest(_ update: OfflineProgressUpdate) throws -> URLRequest {
        if update.completed { return try server.request(for: .played(update.itemID, enabled: true)) }
        var payload: [String: Any] = [
            "ItemId": update.itemID,
            "MediaSourceId": update.mediaSourceID ?? update.itemID,
            "PositionTicks": update.ticks
        ]
        payload["RunTimeTicks"] = update.runtimeTicks
        return try server.request(path: ["Sessions", "Playing", "Stopped"], method: "POST",
                                  body: JSONSerialization.data(withJSONObject: payload))
    }
}

enum OfflineDownloadConnection {
    static func isConnected(_ status: NWPath.Status, requiredInterface: NWInterface.InterfaceType? = nil,
                            usesInterface: (NWInterface.InterfaceType) -> Bool) -> Bool {
        status == .satisfied && (requiredInterface.map(usesInterface) ?? true)
    }

    static func changes(requiredInterface: NWInterface.InterfaceType? = nil) -> AsyncStream<Bool> {
        let monitor = requiredInterface.map { NWPathMonitor(requiredInterfaceType: $0) } ?? NWPathMonitor()
        let (stream, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            continuation.yield(isConnected(path.status, requiredInterface: requiredInterface, usesInterface: path.usesInterfaceType))
        }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "org.moonfin.native.download-connectivity"))
        return stream
    }
}
#endif
