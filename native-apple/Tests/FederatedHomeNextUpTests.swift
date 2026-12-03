import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FederatedHomeNextUpTests: XCTestCase {
    func testRanksAcrossEachAccountsOwnHistoryAndUsesBoundedSeriesFallback() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let alphaNext = Self.episode("same", name: "Alpha Episode", created: "2026-12-01T12:00:00Z")
        let betaNext = Self.episode("same", name: "Beta Episode", created: "2026-12-02T12:00:00Z")
        let alphaHistory = Self.episode("previous", name: "Previous", played: "2026-12-04T12:00:00Z")
        let betaSeries = MediaItem(id: "series", name: "Beta Series", type: "Series",
                                   userData: .init(lastPlayedDate: "2026-12-03T12:00:00Z"))
        let log = RequestLog()
        let nextUp = FederatedHomeNextUp(load: { source, endpoint in
            switch endpoint {
            case .nextUp(_, let limit, let exclude, let cutoff):
                await log.nextUp(source, limit: limit, exclude: exclude, cutoff: cutoff)
                return MediaPage(items: [source == alpha ? alphaNext : betaNext], total: nil)
            case .recentlyPlayedEpisodes:
                return MediaPage(items: source == alpha ? [alphaHistory] : [], total: nil)
            case .seriesPlaybackHistory(let ids):
                await log.fallback(source, ids: ids)
                return MediaPage(items: source == beta ? [betaSeries] : [], total: nil)
            default:
                throw MediaServerError.invalidURL
            }
        })
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let activity = FederatedHomeActivity(load: { source, limit in
            try await nextUp.episodes(for: source, limit: limit, now: now)
        })
        let snapshot = try await activity.snapshot(sources: [beta, alpha])
        let hits = snapshot.visible(to: [alpha, beta])
        XCTAssertEqual(hits.map(\.item.name), ["Alpha Episode", "Beta Episode"])
        XCTAssertEqual(hits.map(\.item.userData?.lastPlayed), [Self.date("2026-12-04T12:00:00Z"), Self.date("2026-12-03T12:00:00Z")])
        XCTAssertEqual(snapshot.visible(to: [beta]).map(\.item.name), ["Beta Episode"])
        XCTAssertEqual(snapshot.visible(to: [alpha, beta], excluding: [hits[0].id]).map(\.item.name), ["Beta Episode"])
        let fallbacks = await log.fallbacks
        XCTAssertEqual(fallbacks, [beta.accountID: ["series"]])
        let calls = await log.calls
        XCTAssertEqual(calls, [alpha.accountID: .init(limit: 45, exclude: true, cutoff: now - 365 * 24 * 60 * 60),
                               beta.accountID: .init(limit: 45, exclude: true, cutoff: now - 365 * 24 * 60 * 60)])
    }

    func testNewEpisodeDateWinsAndHistoryFailuresRetainProviderOrdering() async throws {
        let account = session("alpha")
        let newEpisode = Self.episode("new", name: "New", created: "2026-12-07T12:00:00Z", played: "2026-12-06T12:00:00Z")
        let previous = Self.episode("previous", name: "Previous", played: "2026-12-03T12:00:00Z")
        let working = FederatedHomeNextUp(load: { _, endpoint in
            switch endpoint {
            case .nextUp: return .init(items: [newEpisode], total: nil)
            case .recentlyPlayedEpisodes: return .init(items: [previous], total: nil)
            default: throw MediaServerError.invalidURL
            }
        })
        let ranked = try await working.episodes(for: account, limit: 45)
        XCTAssertEqual(ranked.first?.userData?.lastPlayed, Self.date("2026-12-07T12:00:00Z"))

        let failing = FederatedHomeNextUp(load: { _, endpoint in
            if case .nextUp = endpoint { return .init(items: [newEpisode], total: nil) }
            throw MediaServerError.http(503)
        })
        let original = try await failing.episodes(for: account, limit: 45)
        XCTAssertEqual(original, [newEpisode])
    }

    func testExactAuthenticatedHistoryAndNextUpQueryShapes() throws {
        let cutoff = Date(timeIntervalSince1970: 1_800_000_000)
        let jellyfin = MediaServer(session: session("jellyfin"))
        let next = try jellyfin.request(for: .nextUp(startIndex: nil, limit: 45, excludesResumable: true, cutoff: cutoff))
        XCTAssertEqual(next.url?.path, "/jellyfin/Shows/NextUp")
        XCTAssertEqual(try query(next)["Limit"], "45")
        XCTAssertEqual(try query(next)["EnableResumable"], "false")
        XCTAssertEqual(try query(next)["NextUpDateCutoff"], cutoff.ISO8601Format())
        let history = try jellyfin.request(for: .recentlyPlayedEpisodes)
        XCTAssertEqual(history.url?.path, "/jellyfin/Users/viewer/Items")
        XCTAssertEqual(try query(history), ["IncludeItemTypes": "Episode", "Filters": "IsPlayed", "Recursive": "true",
                                             "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": "100", "Fields": "UserData,SeriesId"])
        let fallback = try jellyfin.request(for: .seriesPlaybackHistory(["one", "two"]))
        XCTAssertEqual(try query(fallback), ["Ids": "one,two", "Limit": "2", "Fields": "UserData"])

        let emby = MediaServer(session: session("emby", kind: .emby))
        let legacy = try emby.request(for: .nextUp(startIndex: nil, limit: 45, excludesResumable: true, cutoff: cutoff))
        XCTAssertEqual(try query(legacy)["LegacyNextUp"], "true")
        XCTAssertEqual(try query(legacy)["EnableResumable"], "false")
        XCTAssertNil(try query(legacy)["NextUpDateCutoff"])

        let plex = MediaServer(session: session("plex", kind: .plex))
        let plexHistory = try plex.request(for: .recentlyPlayedEpisodes)
        XCTAssertEqual(plexHistory.url?.path, "/plex/library/all")
        XCTAssertEqual(try query(plexHistory)["type"], "4")
        XCTAssertEqual(try query(plexHistory)["sort"], "lastViewedAt:desc")
        XCTAssertEqual(try query(plexHistory)["unwatched"], "0")
        XCTAssertEqual(try plex.request(for: .seriesPlaybackHistory(["12", "34"])).url?.path, "/plex/library/metadata/12,34")
    }

    private func session(_ server: String, kind: ServerKind = .jellyfin) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/\(server)")!, serverName: server, kind: kind,
                      userID: "viewer", userName: "Viewer", token: "\(server)-token", deviceID: "phone")
    }

    private nonisolated static func episode(_ id: String, name: String, created: String? = nil, played: String? = nil) -> MediaItem {
        MediaItem(id: id, name: name, type: "Episode", seriesID: "series",
                  userData: .init(lastPlayedDate: played), dateCreated: created)
    }

    private static func date(_ input: String) -> Date? { try? Date.ISO8601FormatStyle().parse(input) }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }

    private actor RequestLog {
        struct Call: Equatable, Sendable {
            let limit: Int
            let exclude: Bool
            let cutoff: Date?
        }
        private(set) var calls: [String: Call] = [:]
        private(set) var fallbacks: [String: [String]] = [:]

        func nextUp(_ session: ServerSession, limit: Int, exclude: Bool, cutoff: Date?) {
            calls[session.accountID] = Call(limit: limit, exclude: exclude, cutoff: cutoff)
        }

        func fallback(_ session: ServerSession, ids: [String]) { fallbacks[session.accountID] = ids }
    }
}
