#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class GlobalSmartReadyTopUpTests: XCTestCase {
    private let activation = Date(timeIntervalSince1970: 1_800_000_000)

    // test/offline/auto_download_service_test.dart:793–830 and
    // lib/data/services/auto_download_service.dart:343–353,514–531.
    func testLegacyAppliedCountAndRaisingLoweringRemainSeparateFromTheWatchMarker() throws {
        let mark = activation.addingTimeInterval(20)
        let legacy = try JSONSerialization.data(withJSONObject: [
            "enabledAt": activation.timeIntervalSinceReferenceDate,
            "processedThrough": mark.timeIntervalSinceReferenceDate,
            "keepReady": 3, "processedAtBoundary": ["previously-handled"],
        ])
        var settings = try JSONDecoder().decode(GlobalSmartDownloadSettings.self, from: legacy)
        XCTAssertEqual(settings.appliedKeepReady, 1)
        XCTAssertTrue(settings.isRaisingKeepReady)

        settings.markKeepReadyApplied()
        XCTAssertEqual(settings.appliedKeepReady, 3)
        XCTAssertEqual(settings.processedThrough, mark)
        settings.configure(enabled: true, keepReady: 1, now: activation.addingTimeInterval(40))
        XCTAssertFalse(settings.isRaisingKeepReady)
        XCTAssertEqual(settings.appliedKeepReady, 3)
        settings.markKeepReadyApplied()
        settings.configure(enabled: true, keepReady: 2, now: activation.addingTimeInterval(80))
        XCTAssertTrue(settings.isRaisingKeepReady)
        XCTAssertEqual(settings.enabledAt, activation)
        XCTAssertEqual(settings.processedThrough, mark)
        XCTAssertTrue(settings.accepts(watch("tie-unseen", series: "one", seconds: 20)))

        settings.configure(enabled: false, keepReady: 2, now: activation.addingTimeInterval(90))
        XCTAssertEqual(settings.appliedKeepReady, 0)
        settings.configure(enabled: true, keepReady: 2, now: activation.addingTimeInterval(100))
        XCTAssertEqual(settings.appliedKeepReady, 2)
        XCTAssertFalse(settings.isRaisingKeepReady)
    }

    // An earlier page's already-handled watch can make this owned series
    // eligible for a top-up without becoming a fresh watch again.
    func testRaiseReadsBackToEnableAndOnlyTopsUpWatchedSeriesWithAnOwnedSavedFile() async throws {
        let owner = session("owner")
        let foreign = session("foreign")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        let library = DownloadLibrary(folder: folder, background: background, maximumConcurrent: { 8 })
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: activation))
        try store("a2", series: "series-a", in: library, owner: owner, folder: folder)
        try store("b2", series: "series-b", in: library, owner: owner, folder: folder)
        try store("old2", series: "old-series", in: library, owner: owner, folder: folder)
        try store("foreign2", series: "foreign-series", in: library, owner: foreign, folder: folder)
        await until { library.items(for: owner.accountID).count == 3 && library.items(for: foreign.accountID).count == 1 }

        let a = watch("a1", series: "series-a", seconds: 10)
        let b = watch("b1", series: "series-b", seconds: 20)
        let noFile = watch("none1", series: "no-file-series", seconds: 24)
        let withoutOwnedFile = watch("foreign1", series: "foreign-series", seconds: 25)
        let old = watch("old1", series: "old-series", seconds: -1)
        let boundary = watch("old1-boundary", series: "old-series", seconds: 0)
        var offsets: [Int] = []
        var openedSeries: [String] = []
        let history: GlobalSmartWatchHistory.Fetch = { offset, limit in
            offsets.append(offset)
            if offset == 0 { return .init(watches: [withoutOwnedFile, noFile, b], receivedCount: limit) }
            return .init(watches: [a, boundary, old], receivedCount: 3)
        }
        let lists = try [
            "series-a": [episode("a1", 1), episode("a2", 2), episode("a3", 3), episode("a4", 4)],
            "series-b": [episode("b1", 1), episode("b2", 2), episode("b3", 3), episode("b4", 4)],
            "no-file-series": [episode("none1", 1)],
            "foreign-series": [episode("foreign1", 1)],
            "old-series": [episode("old1", 1), episode("old2", 2), episode("old3", 3)],
        ]
        let load: (String) async throws -> [SmartDownloadEpisode] = { id in
            openedSeries.append(id)
            return try XCTUnwrap(lists[id])
        }

        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history, episodes: load)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, withoutOwnedFile.playedAt)
        XCTAssertTrue(background.started.isEmpty)
        openedSeries.removeAll()
        offsets.removeAll()

        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 3, accountID: owner.accountID))
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history, episodes: load)
        XCTAssertEqual(offsets, [0, 100])
        XCTAssertEqual(openedSeries, ["series-b", "series-a"])
        XCTAssertEqual(background.started.map { $0.url?.path }, [
            "/Items/b3/Download", "/Items/b4/Download", "/Items/a3/Download", "/Items/a4/Download",
        ])
        let settings = library.globalSmartSettings(for: owner.accountID)
        XCTAssertEqual(settings.processedThrough, withoutOwnedFile.playedAt)
        XCTAssertEqual(settings.appliedKeepReady, 3)
        XCTAssertEqual(library.items(for: owner.accountID).count, 3)
        XCTAssertEqual(library.items(for: foreign.accountID).map(\.itemID), ["foreign2"])
        XCTAssertTrue(library.smartSubscriptions(for: owner.accountID).isEmpty)

        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history, episodes: load)
        XCTAssertEqual(background.started.count, 4)
        XCTAssertEqual(openedSeries, ["series-b", "series-a"])
    }

    func testUnfittingRaiseRetriesAndADecreaseNeverRemovesCompletedOrAdmittedEpisodes() async throws {
        let owner = session("owner")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        var cap = 1
        let library = DownloadLibrary(folder: folder, background: background, storageLimit: { cap }, maximumConcurrent: { 5 })
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: activation))
        try store("two", series: "series", in: library, owner: owner, folder: folder)
        await until { library.items(for: owner.accountID).count == 1 }
        let mark = watch("one", series: "series", seconds: 20)
        let history: GlobalSmartWatchHistory.Fetch = { _, _ in .init(watches: [mark], receivedCount: 1) }
        let show = try [episode("one", 1), episode("two", 2), episode("heavy", 3, bytes: 2_100_000),
                        episode("light", 4, bytes: 500)]
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 3, accountID: owner.accountID))
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertTrue(background.started.isEmpty)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).appliedKeepReady, 1)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, mark.playedAt)

        cap = 8
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertEqual(background.started.map { $0.url?.path }, ["/Items/heavy/Download", "/Items/light/Download"])
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).appliedKeepReady, 3)
        try store("already-offline", series: "series", in: library, owner: owner, folder: folder)
        await until { library.items(for: owner.accountID).count == 2 }

        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID))
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).appliedKeepReady, 1)
        XCTAssertEqual(Set(library.items(for: owner.accountID).compactMap(\.itemID)), ["two", "already-offline"])
        XCTAssertEqual(Set(library.transferIDs(for: owner.accountID)),
                       ["\(owner.accountID)|heavy", "\(owner.accountID)|light"])
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, mark.playedAt)

        // The user can cancel the two admitted transfers. A later explicit
        // raise is a new top-up even though the watch itself remains handled.
        library.cancel("\(owner.accountID)|heavy", for: owner.accountID)
        library.cancel("\(owner.accountID)|light", for: owner.accountID)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 2, accountID: owner.accountID))
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertEqual(background.started.map { $0.url?.path }, [
            "/Items/heavy/Download", "/Items/light/Download", "/Items/heavy/Download",
        ])
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).appliedKeepReady, 2)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, mark.playedAt)
    }

    func testExistingExplicitSeriesRuleKeepsControlWhenTheGlobalReadyCountIncreases() async throws {
        let owner = session("owner")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        let library = DownloadLibrary(folder: folder, background: background)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: activation))
        XCTAssertTrue(library.configureSmartDownloads(seriesID: "series", title: "Explicit", accountID: owner.accountID,
                                                       keepReady: 1, removeWatched: false, clearSkipped: false))
        try store("second", series: "series", in: library, owner: owner, folder: folder)
        await until { library.items(for: owner.accountID).count == 1 }
        let mark = watch("first", series: "series", seconds: 5)
        let history: GlobalSmartWatchHistory.Fetch = { _, _ in .init(watches: [mark], receivedCount: 1) }
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { id in
            XCTFail("The explicit rule owns series \(id)")
            return []
        }
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 3, accountID: owner.accountID))
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: history) { id in
            XCTFail("The raise cannot take ownership of series \(id)")
            return []
        }
        XCTAssertEqual(library.smartSubscription(seriesID: "series", accountID: owner.accountID)?.keepReady, 1)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).appliedKeepReady, 3)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, mark.playedAt)
        XCTAssertTrue(background.started.isEmpty)
    }

    // Flutter auto_download_background_binding.dart schedules Global Smart
    // independently of the Follow setting. Background work requires Original.
    func testOriginalGlobalSmartAloneCanScheduleTheAuthorizedAccount() {
        let owner = session("owner")
        let foreign = session("foreign")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        func eligible(_ account: ServerSession, follow: Bool = false, quality: OfflineDownloadQuality = .original) -> Bool {
            library.hasBackgroundAutomaticDownloadWork(for: account.accountID, followEnabled: follow, smartQuality: quality)
        }

        XCTAssertFalse(eligible(owner))
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: activation))
        XCTAssertTrue(eligible(owner))
        XCTAssertFalse(eligible(foreign))
        XCTAssertFalse(eligible(owner, quality: .mobile360p))
        XCTAssertTrue(library.followNewEpisodes(seriesID: "series", title: "Followed", accountID: owner.accountID, quality: .original))
        XCTAssertTrue(eligible(owner, follow: true, quality: .mobile360p))
        XCTAssertFalse(eligible(owner, quality: .mobile360p))
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: false, keepReady: 1, accountID: owner.accountID))
        XCTAssertFalse(eligible(owner))
    }

    func testBackgroundGlobalSmartHandsOffOnlyAvailableSlotsAndRetriesUnadmittedWatch() async throws {
        let owner = session("owner")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        let library = DownloadLibrary(folder: folder, background: background, maximumConcurrent: { 1 },
                                      followDownloadsEnabled: { false })
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 2, accountID: owner.accountID, now: activation))
        let mark = watch("one", series: "series", seconds: 10)
        let show = try [episode("one", 1), episode("two", 2), episode("three", 3)]
        var reads = 0
        let history: GlobalSmartWatchHistory.Fetch = { _, _ in
            reads += 1
            return .init(watches: [mark], receivedCount: 1)
        }

        await library.refreshGlobalSmartDownloads(session: owner, mode: .background, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertEqual(background.started.map { $0.url?.path }, ["/Items/two/Download"])
        XCTAssertEqual(library.transferIDs(for: owner.accountID), ["\(owner.accountID)|two"])
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, activation)

        await library.refreshGlobalSmartDownloads(session: owner, mode: .background, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertEqual(reads, 1, "A full wake should leave the watch for the next run.")
        XCTAssertEqual(background.started.count, 1)
        let saved = folder.appending(path: "completion.mp4")
        try Data(repeating: 0x12, count: 120).write(to: saved)
        background.complete(try XCTUnwrap(background.attempts.first), from: saved)
        XCTAssertEqual(library.items(for: owner.accountID).map(\.itemID), ["two"])

        await library.refreshGlobalSmartDownloads(session: owner, mode: .background, isAuthorized: { true }, history: history) { _ in show }
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(background.started.map { $0.url?.path }, ["/Items/two/Download", "/Items/three/Download"])
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, mark.playedAt)
    }

    func testBackgroundGlobalSmartSkipsTranscodingAndDiscardsAResponseAfterQualityChanges() async throws {
        let owner = session("owner")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = CapturingBackground()
        var quality = OfflineDownloadQuality.mobile360p
        let library = DownloadLibrary(folder: folder, background: background, smartDownloadQuality: { quality })
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: activation))
        let mark = watch("one", series: "series", seconds: 10)
        let show = try [episode("one", 1), episode("two", 2)]
        var reads = 0
        let history: GlobalSmartWatchHistory.Fetch = { _, _ in
            reads += 1
            return .init(watches: [mark], receivedCount: 1)
        }

        await library.refreshGlobalSmartDownloads(session: owner, mode: .background, isAuthorized: { true }, history: history) { _ in [] }
        XCTAssertEqual(reads, 0)

        quality = .original
        await library.refreshGlobalSmartDownloads(session: owner, mode: .background, isAuthorized: { true }, history: history) { _ in
            quality = .mobile360p
            return show
        }
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(background.started.isEmpty)
        XCTAssertTrue(library.transferIDs(for: owner.accountID).isEmpty)
        XCTAssertEqual(library.globalSmartSettings(for: owner.accountID).processedThrough, activation)
    }

    func testBackgroundGlobalSmartDoesNotFetchWithoutNativeHandoffOrAuthorization() async {
        let owner = session("owner")
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let noBackgroundTransport = DownloadLibrary(folder: folder)
        let background = CapturingBackground()
        let unauthorized = DownloadLibrary(folder: folder.appending(path: "unauthorized"), background: background)
        for (library, isAuthorized) in [(noBackgroundTransport, true), (unauthorized, false)] {
            XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: activation))
            await library.refreshGlobalSmartDownloads(session: owner, mode: .background, isAuthorized: { isAuthorized }, history: { _, _ in
                XCTFail("A wake must not read watch activity without an authorized native handoff.")
                return .init(watches: [], receivedCount: 0)
            }) { _ in [] }
        }
        XCTAssertTrue(background.started.isEmpty)
    }

    private func watch(_ id: String, series: String, seconds: TimeInterval) -> GlobalSmartWatch {
        .init(itemID: id, seriesID: series, seriesTitle: series, playedAt: activation.addingTimeInterval(seconds))
    }

    private func episode(_ id: String, _ number: Int, bytes: Int = 500) throws -> SmartDownloadEpisode {
        let row: [String: Any] = ["Id": id, "Name": id, "ParentIndexNumber": 1, "IndexNumber": number,
                                  "MediaSources": [["Id": id, "Size": bytes]]]
        return try JSONDecoder().decode(SmartDownloadEpisode.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func store(_ id: String, series: String, in library: DownloadLibrary, owner: ServerSession, folder: URL) throws {
        let url = folder.appending(path: "source-\(id).mp4")
        try Data(repeating: 0x11, count: 300).write(to: url)
        library.download(itemID: id, title: id, accountID: owner.accountID, request: URLRequest(url: url),
                         runtimeTicks: nil, mediaType: "Episode", seriesID: series)
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func session(_ id: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "http://127.0.0.1:48124")!, serverName: "Fixture", kind: .jellyfin,
                      userID: id, userName: id, token: "synthetic-token", deviceID: "fixture-device")
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<250 where !condition() { await Task.yield() }
        XCTAssertTrue(condition())
    }

    private final class CapturingBackground: BackgroundDownloadTransport {
        var started: [URLRequest] = []
        var attempts: [UUID] = []
        private var receive: ((BackgroundDownloadEvent) -> Void)?

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {
            self.receive = receive
            receive(.recovered([]))
        }
        func start(_ request: URLRequest, id: UUID) {
            started.append(request)
            attempts.append(id)
        }
        func complete(_ id: UUID, from file: URL) { receive?(.completed(id, file, suggestedName: "episode.mp4")) }
        func cancel(_ id: UUID) {}
    }
}
#endif
