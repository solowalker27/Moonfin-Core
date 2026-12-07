#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AutoDownloadSubscriptionsTests: XCTestCase {
    private let followedAt = Date(timeIntervalSince1970: 1_800_000_000)
    private var lastWeek: String { followedAt.addingTimeInterval(-7 * 86400).ISO8601Format() }
    private var checkTime: Date { followedAt.addingTimeInterval(3600) }

    // lib/data/services/auto_download_planner.dart:78–105,148–169
    // and lib/util/episode_playability.dart:14–85.
    func testOnlyEligibleUnwatchedArrivalsAtOrAfterTheStableCutoffAreQueuedInAiredOrder() throws {
        let cutoff = followedAt.ISO8601Format()
        let after = followedAt.addingTimeInterval(600).ISO8601Format()
        let future = checkTime.addingTimeInterval(3600).ISO8601Format()
        let records = [
            try episode("undated", number: 1),
            try episode("old", number: 2, fields: ["DateCreated": lastWeek]),
            try episode("added-before-airing", number: 3, fields: ["DateCreated": lastWeek, "PremiereDate": after]),
            try episode("played", number: 4, fields: ["DateCreated": after, "UserData": ["Played": true]]),
            try episode("future", number: 5, fields: ["DateCreated": after, "PremiereDate": future]),
            try episode("no-media", number: 6, fields: ["DateCreated": after, "MediaSources": []]),
            try episode("null-media", number: 7, fields: ["DateCreated": after, "MediaSources": NSNull()]),
            try episode("zero-runtime", number: 8, fields: ["DateCreated": after, "RunTimeTicks": 0]),
            try episode("source-zero-runtime", number: 9, fields: ["DateCreated": after, "MediaSources": [["RunTimeTicks": 0]]]),
            try episode("virtual", number: 10, fields: ["DateCreated": after, "IsVirtualItem": true]),
            try episode("placeholder", number: 11, fields: ["DateCreated": after, "IsPlaceholder": true]),
            try episode("missing", number: 12, fields: ["DateCreated": after, "IsMissing": true]),
            try episode("special", season: 0, number: 13, fields: ["DateCreated": after]),
            try episode("reimported", number: 14, fields: ["DateCreated": cutoff, "PremiereDate": lastWeek]),
            try episode("premiere-fallback", number: 15, fields: ["PremiereDate": after]),
            try episode("unnumbered", number: nil, fields: ["DateCreated": after])
        ]
        let allowed = AutoDownloadPlanner.plan(episodes: Array(records.reversed()), followedAt: followedAt, now: checkTime,
                                               downloadedIDs: [], inFlightIDs: [], keepUnwatched: 0)
        XCTAssertEqual(allowed.map(\.id), ["reimported", "premiere-fallback", "unnumbered"])
    }

    func testDefaultThreeUnwatchedSlotsCountManualBacklogAndOngoingSmartDownloads() throws {
        let after = followedAt.ISO8601Format()
        let episodes = [
            try episode("saved-backlog", number: 1, fields: ["DateCreated": lastWeek]),
            try episode("already-in-smart-queue", number: 2, fields: ["DateCreated": after]),
            try episode("first-new", number: 3, fields: ["DateCreated": after]),
            try episode("second-new", number: 4, fields: ["DateCreated": after])
        ]
        XCTAssertEqual(AutoDownloadPlanner.defaultKeepUnwatched, 3)
        let allowed = AutoDownloadPlanner.plan(episodes: episodes, followedAt: followedAt, now: checkTime,
                                               downloadedIDs: ["saved-backlog"], inFlightIDs: ["already-in-smart-queue"],
                                               keepUnwatched: AutoDownloadPlanner.defaultKeepUnwatched)
        XCTAssertEqual(allowed.map(\.id), ["first-new"])
    }

    // test/offline/auto_download_service_test.dart:101–160.
    func testFollowedSeriesSurvivesRelaunchWithItsOwnQualityAndTheOriginalCutoffPerProfile() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let initial = DownloadLibrary(folder: folder)
        XCTAssertTrue(initial.followNewEpisodes(seriesID: "same", title: "Own Series", accountID: "own",
                                                quality: .mobile360p, now: followedAt))
        XCTAssertTrue(initial.followNewEpisodes(seriesID: "same", title: "Other Series", accountID: "other",
                                                quality: .high1080p, now: followedAt.addingTimeInterval(60)))
        XCTAssertTrue(initial.configureSmartDownloads(seriesID: "same", title: "Own Series", accountID: "own",
                                                       keepReady: 2, removeWatched: false, clearSkipped: false))
        XCTAssertTrue(initial.followNewEpisodes(seriesID: "same", title: "Own Series", accountID: "own",
                                                quality: .original, now: checkTime))

        let reopened = DownloadLibrary(folder: folder)
        let own = try XCTUnwrap(reopened.autoDownloadSubscription(seriesID: "same", accountID: "own"))
        XCTAssertEqual(own.quality, .mobile360p)
        XCTAssertEqual(own.createdAt, followedAt)
        XCTAssertEqual(reopened.autoDownloadSubscriptions(for: "other").map(\.title), ["Other Series"])
        XCTAssertEqual(reopened.autoDownloadSubscription(seriesID: "same", accountID: "other")?.quality, .high1080p)
        XCTAssertTrue(reopened.autoDownloadSubscriptions(for: "locked").isEmpty)
        XCTAssertTrue(reopened.stopFollowingNewEpisodes(seriesID: "same", accountID: "own"))
        XCTAssertNil(reopened.autoDownloadSubscription(seriesID: "same", accountID: "own"))
        XCTAssertNotNil(reopened.smartSubscription(seriesID: "same", accountID: "own"))
        XCTAssertNotNil(reopened.autoDownloadSubscription(seriesID: "same", accountID: "other"))
    }

    func testStoppingOneModePreservesTheOtherModesTransfersAndFilesForTheSameSeries() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let own = makeServer(userID: "own")
        let other = makeServer(userID: "other")
        let account = own.session.accountID
        let series = "same"
        let followedFile = DownloadedMedia(id: "\(account)|followed-saved", title: "Saved", fileName: "saved.mp4",
                                            accountID: account, itemID: "followed-saved", mediaType: "Episode", seriesID: series,
                                            automaticallyDownloaded: true, automaticKind: .followedSeries)
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent(followedFile.fileName))
        try JSONEncoder().encode([followedFile]).write(to: folder.appendingPathComponent("index.json"))
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport, maximumConcurrent: { 4 })
        XCTAssertTrue(library.configureSmartDownloads(seriesID: series, title: "Series", accountID: account,
                                                       keepReady: 2, removeWatched: true, clearSkipped: false))
        XCTAssertTrue(library.followNewEpisodes(seriesID: series, title: "Series", accountID: account, quality: .original))
        try enqueue("smart", on: own, into: library, kind: .smart)
        try enqueue("smart", on: own, into: library, kind: .followedSeries)
        try enqueue("followed", on: own, into: library, kind: .followedSeries)
        try enqueue("manual", on: own, into: library, kind: nil)
        try enqueue("foreign-smart", on: other, into: library, kind: .smart)
        XCTAssertEqual(transport.started.count, 4)

        XCTAssertTrue(library.stopSmartDownloads(seriesID: series, accountID: account))
        XCTAssertEqual(transport.cancelled, Array(transport.started.prefix(1)))
        XCTAssertEqual(Set(library.transferIDs(for: account)), ["\(account)|followed", "\(account)|manual"])
        XCTAssertEqual(library.transferIDs(for: other.session.accountID), ["\(other.session.accountID)|foreign-smart"])
        XCTAssertTrue(library.stopFollowingNewEpisodes(seriesID: series, accountID: account))
        XCTAssertEqual(transport.cancelled.count, 1)
        XCTAssertEqual(Set(library.transferIDs(for: account)), ["\(account)|followed", "\(account)|manual"])
        XCTAssertEqual(library.items(for: account).map(\.id), [followedFile.id])
        XCTAssertEqual(library.items(for: account).first?.automaticKind, .followedSeries)
    }

    func testAuthenticatedSmartCleanupKeepsFollowedEpisodesAndStillRemovesWatchedLegacySmartFiles() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                                   password: "", deviceID: "auto-download-fixture")
        let account = session.accountID
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shelf = "follow-series"
        let savedAt = Date.now.addingTimeInterval(-120)
        let followed = DownloadedMedia(id: "\(account)|follow-backlog", title: "Followed", fileName: "followed.mp4",
                                        accountID: account, itemID: "follow-backlog", mediaType: "Episode", seriesID: shelf,
                                        automaticallyDownloaded: true, downloadedAt: savedAt, automaticKind: .followedSeries)
        let legacy = DownloadedMedia(id: "\(account)|follow-undated", title: "Legacy Smart", fileName: "smart.mp4",
                                      accountID: account, itemID: "follow-undated", mediaType: "Episode", seriesID: shelf,
                                      automaticallyDownloaded: true, downloadedAt: savedAt)
        for file in [followed, legacy] {
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent(file.fileName))
        }
        try JSONEncoder().encode([followed, legacy]).write(to: folder.appendingPathComponent("index.json"))
        let library = DownloadLibrary(folder: folder, background: Transport())
        XCTAssertTrue(library.configureSmartDownloads(seriesID: shelf, title: "Series", accountID: account,
                                                       keepReady: 1, removeWatched: true, clearSkipped: false))
        XCTAssertTrue(library.followNewEpisodes(seriesID: shelf, title: "Series", accountID: account, quality: .mobile360p))
        let before = try await fixtureCheckCount(at: url)
        await library.refreshFollowedEpisodes(session: session, canContinue: { false })
        let afterClosedProfile = try await fixtureCheckCount(at: url)
        XCTAssertEqual(afterClosedProfile, before)
        XCTAssertNotNil(library.autoDownloadSubscription(seriesID: shelf, accountID: account))
        await library.refreshSmartDownloads(session: session, recentlyFinishedItemID: "follow-backlog")
        XCTAssertEqual(Set(library.items(for: account).map(\.id)), [followed.id, legacy.id])
        await library.refreshSmartDownloads(session: session, recentlyFinishedItemID: "follow-undated")
        XCTAssertEqual(library.items(for: account).map(\.id), [followed.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.file(for: followed).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.file(for: legacy).path))
    }

    func testStopWhileAnEpisodeResponseArrivesPreventsNewTransfers() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                                   password: "", deviceID: "auto-download-stop-fixture")
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let account = session.accountID
        let series = "follow-series"
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport)
        let followedBeforeFixtureBacklog = Date.now.addingTimeInterval(-14 * 86400)
        XCTAssertTrue(library.followNewEpisodes(seriesID: series, title: "Followed", accountID: account, quality: .original,
                                                now: followedBeforeFixtureBacklog))
        let before = try await fixtureCheckCount(at: url)
        var authorizationChecks = 0
        await library.refreshFollowedEpisodes(session: session) {
            authorizationChecks += 1
            if authorizationChecks == 3 {
                XCTAssertTrue(library.stopFollowingNewEpisodes(seriesID: series, accountID: account))
            }
            return true
        }
        let after = try await fixtureCheckCount(at: url)
        XCTAssertEqual(after, before + 1)
        XCTAssertEqual(authorizationChecks, 3)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: series, accountID: account))
        XCTAssertTrue(transport.started.isEmpty)
    }

    private func fixtureCheckCount(at url: URL) async throws -> Int {
        struct State: Decodable { let checks: Int }
        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(State.self, from: payload).checks
    }

    private func episode(_ id: String, season: Int = 1, number: Int?, fields: [String: Any] = [:]) throws -> AutoDownloadEpisode {
        var details: [String: Any] = ["Id": id, "Name": id, "ParentIndexNumber": season]
        details["IndexNumber"] = number
        for (key, value) in fields { details[key] = value }
        return try JSONDecoder().decode(AutoDownloadEpisode.self, from: JSONSerialization.data(withJSONObject: details))
    }

    private func makeFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func makeServer(userID: String) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test")!, serverName: "Fixture",
                                           kind: .jellyfin, userID: userID, userName: userID, token: "stub", deviceID: "phone"))
    }

    private func enqueue(_ id: String, on server: MediaServer, into library: DownloadLibrary,
                         kind: AutomaticDownloadKind?) throws {
        library.download(itemID: id, title: id, accountID: server.session.accountID,
                         request: try server.downloadRequest(for: id), runtimeTicks: nil, mediaType: "Episode",
                         seriesID: "same", automatic: kind != nil, automaticKind: kind)
    }

    private final class Transport: BackgroundDownloadTransport {
        private(set) var started: [UUID] = []
        private(set) var cancelled: [UUID] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) { cancelled.append(id) }
    }
}
#endif
