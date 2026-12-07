#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class GlobalSmartDownloadTests: XCTestCase {
    private let cutoff = Date(timeIntervalSince1970: 1_800_000_000)

    // lib/preference/user_preferences.dart:4397–4429 and
    // test/offline/auto_download_service_test.dart:641–723.
    func testOffByDefaultAndEachEnableSetsAnIndependentPersistedCutoff() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        let owner = session("viewer").accountID
        let other = session("other").accountID
        let future = cutoff.addingTimeInterval(600)

        XCTAssertFalse(library.globalSmartSettings(for: owner).isEnabled)
        XCTAssertEqual(library.globalSmartSettings(for: owner).keepReady, 1)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 10, accountID: owner, now: cutoff))
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 3, accountID: owner, now: future))
        let relaunched = DownloadLibrary(folder: folder)
        let settings = relaunched.globalSmartSettings(for: owner)
        XCTAssertEqual(settings.enabledAt, cutoff, "Changing Ready must not make an old watch newly eligible")
        XCTAssertEqual(settings.keepReady, 3)
        XCTAssertFalse(relaunched.globalSmartSettings(for: other).isEnabled)
        XCTAssertNil(relaunched.globalSmartSettings(for: other).enabledAt)
        XCTAssertFalse(settings.accepts(watch("exact-cutoff", at: 0)))
        XCTAssertFalse(settings.accepts(watch("older", at: -1)))
        XCTAssertTrue(settings.accepts(watch("fresh", at: 1)))

        XCTAssertTrue(relaunched.configureGlobalSmartDownloads(enabled: false, keepReady: 3, accountID: owner, now: future))
        XCTAssertTrue(relaunched.configureGlobalSmartDownloads(enabled: true, keepReady: 3, accountID: owner, now: future))
        XCTAssertEqual(relaunched.globalSmartSettings(for: owner).enabledAt, future)
        XCTAssertFalse(relaunched.globalSmartSettings(for: owner).accepts(watch("during-pause", at: 599)))
        XCTAssertFalse(relaunched.globalSmartSettings(for: owner).accepts(watch("equal-to-resume", at: 600)))
        XCTAssertTrue(relaunched.globalSmartSettings(for: owner).accepts(watch("after-resume", at: 601)))
    }

    // lib/data/services/auto_download_service.dart:498–521 keeps an older failed
    // series eligible even when a newer series has already been handled.
    func testWatermarkStopsBeforeAnUnresolvedSeriesAndKeepsSameTimeWatchIDs() throws {
        var settings = GlobalSmartDownloadSettings()
        settings.configure(enabled: true, keepReady: 1, now: cutoff)
        let later = watch("later", series: "later-series", at: 3)
        let blocked = watch("blocked", series: "blocked-series", at: 2)
        let handled = watch("handled", series: "handled-series", at: 1)
        let sameTime = watch("same-time", series: "tie-series", at: 1)
        settings.acknowledge([later, blocked, handled], handledSeries: [later.seriesID, handled.seriesID])

        let restored = try JSONDecoder().decode(GlobalSmartDownloadSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.processedThrough, handled.playedAt)
        XCTAssertFalse(restored.accepts(handled))
        XCTAssertTrue(restored.accepts(sameTime))
        XCTAssertTrue(restored.accepts(blocked), "Storage holds and provider failures must remain eligible")
        XCTAssertTrue(restored.accepts(later))
    }

    // test/offline/recently_played_pages_test.dart reads each page in full and
    // advances by the provider's raw count, including invalid/undecodable entries.
    func testHistoryContinuesAcrossPagesToTheCutoffWithAnExactRequestBound() async throws {
        var offsets: [Int] = []
        let watches = try await GlobalSmartWatchHistory.read(after: cutoff, pageSize: 3) { offset, limit in
            offsets.append(offset)
            XCTAssertEqual(limit, 3)
            if offset == 0 {
                return .init(watches: [self.watch("six", at: 6), self.watch("five", at: 5)], receivedCount: 3)
            }
            if offset == 3 {
                return .init(watches: [self.watch("three", at: 3), self.watch("boundary", at: 0),
                                       self.watch("older", at: -1)], receivedCount: 3)
            }
            XCTFail("The next page cannot contain an eligible new watch")
            return .init(watches: [], receivedCount: 0)
        }
        XCTAssertEqual(offsets, [0, 3])
        XCTAssertEqual(watches.map(\.itemID), ["six", "five", "three", "boundary", "older"])
        offsets.removeAll()
        _ = try await GlobalSmartWatchHistory.read(after: cutoff, pageSize: 1) { offset, _ in
            offsets.append(offset)
            return .init(watches: [self.watch("new-\(offset)", at: Double(100 - offset))], receivedCount: 1)
        }
        XCTAssertEqual(offsets, Array(0..<10))
    }

    func testHistoryRequestUsesAuthorizedProviderOwnerAndOnlyCompletedEpisodes() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let owner = ServerSession(baseURL: URL(string: "https://fixture.example/media")!, serverName: "Fixture",
                                      kind: kind, userID: "active", userName: "Viewer", token: "private-fixture-token",
                                      deviceID: "fixture-device")
            let client = GlobalSmartDownloadClient(server: MediaServer(session: owner))
            let request = try client.historyRequest(offset: 100, limit: 100)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Users/active/Items")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }),
                           ["Recursive": "true", "IncludeItemTypes": "Episode", "Filters": "IsPlayed",
                            "SortBy": "DatePlayed", "SortOrder": "Descending", "StartIndex": "100",
                            "Limit": "100", "Fields": "UserData,SeriesId,SeriesName"])
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), owner.authorization)
            XCTAssertFalse(url.absoluteString.contains(owner.token))
            XCTAssertThrowsError(try client.historyRequest(offset: -1, limit: 100))
        }
    }

    func testHistoryPreservesTheRawPageCountWhileDroppingUnusableProviderRows() throws {
        let json = #"""
            {"Items":[
                {"Id":"played","Type":"Episode","Name":"Fixture Episode","SeriesId":"series","SeriesName":"Fixture",
                 "UserData":{"Played":true,"LastPlayedDate":"2026-12-07T02:00:00.000001Z"}},
                {"Id":"missing-type","Name":"Invalid"},
                false,
                {"Id":"paused","Type":"Episode","Name":"Partial","SeriesId":"other",
                 "UserData":{"Played":false,"LastPlayedDate":"2026-12-07T02:00:00Z"}}
            ],"TotalRecordCount":15}
            """#
        let page = try GlobalSmartDownloadClient.decodeHistory(Data(json.utf8))
        XCTAssertEqual(page.receivedCount, 4)
        XCTAssertEqual(page.watches.map(\.itemID), ["played"])
        XCTAssertEqual(page.watches.first?.seriesTitle, "Fixture")
    }

    func testAuthorizedFreshCompletionQueuesNextEpisodeOnceWithoutSubscribingOrTouchingOtherOwners() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        let library = DownloadLibrary(folder: folder, background: background)
        let active = session("viewer")
        let foreign = session("other")
        let account = active.accountID
        let other = foreign.accountID
        let old = watch("historical", series: "historical-series", at: -1)
        let played = watch("first", series: "fresh-series", at: 2)
        let playing = watch("active", series: "playing-series", at: 3)
        let series = try [episode("first", number: 1, played: true), episode("second", number: 2),
                          episode("third", number: 3)]
        var readOffsets: [Int] = []
        var requestedSeries: [String] = []
        var isAuthorized = true
        let history: (Int, Int) async throws -> GlobalSmartWatchHistory.Page = { offset, _ in
            readOffsets.append(offset)
            return .init(watches: [playing, played, old], receivedCount: 3)
        }
        let episodes: (String) async throws -> [SmartDownloadEpisode] = { requested in
            requestedSeries.append(requested)
            return series
        }

        await library.refreshGlobalSmartDownloads(session: active, isAuthorized: { isAuthorized },
                                                  history: history, episodes: episodes)
        XCTAssertTrue(readOffsets.isEmpty)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: account, now: cutoff))
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 2, accountID: other, now: cutoff))
        library.setSmartDownloadPlayback(itemID: playing.itemID, accountID: account)

        await library.refreshGlobalSmartDownloads(session: foreign, isAuthorized: { false },
                                                  history: history, episodes: episodes)
        XCTAssertTrue(readOffsets.isEmpty)

        await library.refreshGlobalSmartDownloads(session: active, isAuthorized: { isAuthorized },
                                                  history: history) { requested in
            requestedSeries.append(requested)
            isAuthorized = false
            return series
        }
        XCTAssertTrue(background.started.isEmpty)
        XCTAssertTrue(library.globalSmartSettings(for: account).accepts(played))

        isAuthorized = true
        await library.refreshGlobalSmartDownloads(session: active, isAuthorized: { isAuthorized },
                                                  history: history, episodes: episodes)
        await library.refreshGlobalSmartDownloads(session: active, isAuthorized: { isAuthorized },
                                                  history: history, episodes: episodes)
        XCTAssertEqual(requestedSeries, ["fresh-series", "fresh-series"])
        XCTAssertEqual(background.started.map { $0.url?.path }, ["/Items/second/Download"])
        XCTAssertEqual(library.transferIDs(for: account), ["\(account)|second"])
        XCTAssertTrue(library.transferIDs(for: other).isEmpty)
        XCTAssertTrue(library.smartSubscriptions(for: account).isEmpty, "A watch cannot create a native per-series subscription")
        XCTAssertTrue(library.autoDownloadSubscriptions(for: account).isEmpty)
        XCTAssertFalse(library.globalSmartSettings(for: account).accepts(played))
        XCTAssertTrue(library.globalSmartSettings(for: other).accepts(played))
        XCTAssertTrue(library.globalSmartSettings(for: account).accepts(playing),
                      "An in-session watched flag must be considered only once playback stops")
        let scans = readOffsets.count
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: false, keepReady: 1, accountID: account, now: cutoff))
        await library.refreshGlobalSmartDownloads(session: active, isAuthorized: { isAuthorized },
                                                  history: history, episodes: episodes)
        XCTAssertEqual(readOffsets.count, scans)
        XCTAssertEqual(library.transferIDs(for: account), ["\(account)|second"],
                       "Pause must preserve the transfer already admitted to the queue")
    }

    func testStorageBlockedNextEpisodeStaysEligibleWithoutRemovingManualFilesOrFollowingRecords() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        var cap = 1
        let library = DownloadLibrary(folder: folder, background: background, storageLimit: { cap })
        let owner = session("viewer")
        let account = owner.accountID
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 2, accountID: account, now: cutoff))
        XCTAssertTrue(library.followNewEpisodes(seriesID: "fresh-series", title: "Fixture Series",
                                                accountID: account, quality: .original, now: cutoff))
        let file = folder.appending(path: "manual-fixture.mp4")
        try Data(repeating: 0x11, count: 256).write(to: file)
        library.download(itemID: "first", title: "Retailored manual fixture", accountID: account,
                         request: URLRequest(url: file), runtimeTicks: nil, mediaType: "Episode", seriesID: "fresh-series")
        for _ in 0..<150 where library.items(for: account).isEmpty { await Task.yield() }
        XCTAssertEqual(library.items(for: account).map(\.itemID), ["first"])
        let played = watch("first", series: "fresh-series", at: 60)
        let episodes = try [episode("first", number: 1, played: true),
                            episode("large", number: 2, bytes: 2_100_000),
                            episode("tiny", number: 3, bytes: 9)]
        let history: (Int, Int) async throws -> GlobalSmartWatchHistory.Page = { _, _ in
            .init(watches: [played], receivedCount: 1)
        }
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in episodes }
        XCTAssertTrue(background.started.isEmpty)
        XCTAssertTrue(library.globalSmartSettings(for: account).accepts(played))
        XCTAssertEqual(library.items(for: account).map(\.itemID), ["first"])
        XCTAssertEqual(library.autoDownloadSubscriptions(for: account).map(\.seriesID), ["fresh-series"])

        cap = 6
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in episodes }
        XCTAssertEqual(background.started.map { $0.url?.path }, ["/Items/large/Download", "/Items/tiny/Download"])
        XCTAssertFalse(library.globalSmartSettings(for: account).accepts(played))
        XCTAssertEqual(library.items(for: account).map(\.itemID), ["first"])
    }

    private func watch(_ id: String, series: String = "series", at offset: TimeInterval) -> GlobalSmartWatch {
        .init(itemID: id, seriesID: series, seriesTitle: "Fixture Series", playedAt: cutoff.addingTimeInterval(offset))
    }

    private func episode(_ id: String, number: Int, played: Bool = false, bytes: Int = 500) throws -> SmartDownloadEpisode {
        let value: [String: Any] = ["Id": id, "Name": id, "IndexNumber": number,
            "ParentIndexNumber": 1, "UserData": ["Played": played],
            "MediaSources": [["Id": "source-\(id)", "Size": bytes]]]
        return try JSONDecoder().decode(SmartDownloadEpisode.self, from: JSONSerialization.data(withJSONObject: value))
    }

    private func session(_ id: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "http://127.0.0.1:48123")!, serverName: "Fixture", kind: .jellyfin,
                      userID: id, userName: id, token: "synthetic-token", deviceID: "fixture-device")
    }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private final class CapturingBackground: BackgroundDownloadTransport {
        var started: [URLRequest] = []
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { receive(.recovered([])) }
        func start(_ request: URLRequest, id: UUID) { started.append(request) }
        func cancel(_ id: UUID) {}
    }
}
#endif
