#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class SmartDownloadStorageTests: XCTestCase {
    // lib/data/services/auto_download_planner.dart:108–124.
    func testStorageAllowsOnlyTheChronologicalPrefix() {
        XCTAssertEqual(SmartDownloadPlanner.storagePrefixCount(estimates: [300, 700, 20], headroom: 900), 1)
        XCTAssertEqual(SmartDownloadPlanner.storagePrefixCount(estimates: [300, 700, 20], headroom: 299), 0)
        XCTAssertEqual(SmartDownloadPlanner.storagePrefixCount(estimates: [300, 700, 20], headroom: 1020), 3)
        XCTAssertEqual(SmartDownloadPlanner.storagePrefixCount(estimates: [nil, 1, 0], headroom: 0), 1)
        XCTAssertEqual(SmartDownloadPlanner.storagePrefixCount(estimates: [300, Int64.max], headroom: nil), 2)
    }

    func testPlannerBudgetCombinesTheCapWithCapacityAndCountsActiveReservationsOnce() {
        let reserve = DownloadStoragePolicy.volumeReserve
        let cap = DownloadStoragePolicy(limitMB: 1)
        let unlimited = DownloadStoragePolicy(limitMB: 0)
        XCTAssertEqual(cap.headroom(completedBytes: 100_000, reservations: [300_000],
                                    availableVolumeBytes: reserve + 800_000), 500_000)
        XCTAssertEqual(cap.headroom(completedBytes: 100_000, reservations: [300_000],
                                    availableVolumeBytes: nil), 648_576)
        XCTAssertEqual(unlimited.headroom(completedBytes: Int64.max, reservations: [300_000],
                                          availableVolumeBytes: reserve + 800_000), 500_000)
        XCTAssertEqual(cap.headroom(completedBytes: Int64.max, reservations: [Int64.max],
                                    availableVolumeBytes: reserve - 1), 0)
        XCTAssertNil(unlimited.headroom(completedBytes: 0, reservations: [], availableVolumeBytes: nil))
    }

    // test/offline/smart_download_planner_test.dart:206–224 and
    // test/offline/auto_download_service_test.dart:277–322.
    func testAuthenticatedSmartQueueHoldsLaterEpisodesUntilTheFirstFitsAndNeverDropsAManualFile() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SMART_BUDGET_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Smart Downloads storage fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                                   password: "", deviceID: "smart-storage-tests")
        let account = session.accountID
        let other = MediaServer(session: ServerSession(baseURL: url, serverName: "Other fixture profile", kind: .jellyfin,
                                                       userID: "other", userName: "Other", token: "stub", deviceID: "phone"))
        let otherAccount = other.session.accountID
        let series = "budget-series"
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let date = Date.now.addingTimeInterval(-120)
        let owned = DownloadedMedia(id: "\(account)|budget-watched", title: "Watched",
                                     fileName: "watched.mp4", accountID: account, itemID: "budget-watched",
                                     mediaType: "Episode", seriesID: series, automaticallyDownloaded: true, downloadedAt: date)
        let manual = DownloadedMedia(id: "\(account)|budget-manual", title: "Manual",
                                      fileName: "manual.mp4", accountID: account, itemID: "budget-manual",
                                      mediaType: "Episode", seriesID: series, automaticallyDownloaded: false, downloadedAt: date)
        let watchedFile = folder.appendingPathComponent(owned.fileName)
        let manualFile = folder.appendingPathComponent(manual.fileName)
        try Data(repeating: 0, count: 100).write(to: watchedFile)
        try Data(repeating: 0, count: 200).write(to: manualFile)
        try JSONEncoder().encode([owned, manual]).write(to: folder.appendingPathComponent("index.json"))
        let reserve = DownloadStoragePolicy.volumeReserve
        var available = reserve + 1500
        let transport = Transport()
        var slots = 1
        let library = DownloadLibrary(folder: folder, background: transport, maximumConcurrent: { slots },
                                      availableVolumeBytes: { _ in
            let occupied = FileManager.default.fileExists(atPath: watchedFile.path) ? Int64(100) : 0
            return available - occupied
        })
        for id in [account, otherAccount] {
            XCTAssertTrue(library.configureSmartDownloads(seriesID: series, title: "Budget", accountID: id, keepReady: 2,
                                                           removeWatched: true, clearSkipped: false))
        }
        library.download(itemID: "reserved", title: "Reserved", accountID: otherAccount,
                         request: try other.downloadRequest(for: "reserved"), runtimeTicks: nil, mediaType: "Movie",
                         estimatedBytes: 750)
        XCTAssertEqual(transport.startedItems, ["reserved"])
        await library.refreshSmartDownloads(session: session, recentlyFinishedItemID: "budget-watched")
        let held = try XCTUnwrap(library.smartStorageHold(seriesID: series, accountID: account))
        XCTAssertEqual(held.count, 2)
        XCTAssertEqual(held.firstEpisodeTitle, "Heavy Budget Episode")
        XCTAssertNil(library.smartStorageHold(seriesID: series, accountID: otherAccount))
        XCTAssertNil(library.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: watchedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: manualFile.path))
        XCTAssertEqual(library.items(for: account).map(\.id), [manual.id])
        await library.refreshSmartDownloads(session: session)
        XCTAssertEqual(library.smartStorageHold(seriesID: series, accountID: account), held)
        XCTAssertEqual(transport.startedItems, ["reserved"])

        // The device now has room for the two candidates, but a transfer from
        // the other profile has already reserved some of that capacity.
        available = reserve + 1_600_000_250
        await library.refreshSmartDownloads(session: session)
        XCTAssertEqual(library.smartStorageHold(seriesID: series, accountID: account), held)
        XCTAssertEqual(transport.startedItems, ["reserved"])
        available += 750
        await library.refreshSmartDownloads(session: session)
        let heavy = "\(account)|budget-heavy"
        let small = "\(account)|budget-small"
        XCTAssertTrue(library.isQueued(heavy, accountID: account))
        XCTAssertTrue(library.isQueued(small, accountID: account))
        XCTAssertNil(library.smartStorageHold(seriesID: series, accountID: account))

        // A reading can change after planning while both episodes await a
        // slot. A final refusal for the first must hold the later one too.
        available = reserve + 1500
        library.cancel("\(otherAccount)|reserved", for: otherAccount)
        XCTAssertEqual(transport.startedItems, ["reserved"])
        XCTAssertTrue(library.transferIDs(for: account).isEmpty)
        XCTAssertEqual(library.smartStorageHold(seriesID: series, accountID: account), held)

        available = reserve + 1_600_000_250
        slots = 2
        await library.refreshSmartDownloads(session: session)
        XCTAssertEqual(transport.startedItems, ["reserved", "budget-heavy", "budget-small"])
        XCTAssertNil(library.smartStorageHold(seriesID: series, accountID: account))
        await library.refreshSmartDownloads(session: session)
        XCTAssertEqual(transport.startedItems, ["reserved", "budget-heavy", "budget-small"])
        XCTAssertTrue(library.failed(for: account).isEmpty)
    }

    private final class Transport: BackgroundDownloadTransport {
        private(set) var startedItems: [String] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) {
            if let item = request.url?.deletingLastPathComponent().lastPathComponent { startedItems.append(item) }
        }
        func cancel(_ id: UUID) {}
    }
}
#endif
