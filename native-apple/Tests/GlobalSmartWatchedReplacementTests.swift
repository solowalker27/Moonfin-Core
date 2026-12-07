#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class GlobalSmartWatchedReplacementTests: XCTestCase {
    private let enabled = Date(timeIntervalSince1970: 1_800_000_000)
    private let seriesID = "series"

    // Flutter's planSmartDownload removes only its own unkept completed file
    // after a watch strictly later than both activation and download completion.
    func testReplacementDeletesOnlyEligibleOwnedFilesAndPreservesOtherCopies() async throws {
        let owner = session("viewer")
        let foreign = session("other")
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = record("old", owner)
        let playable = record("playing", owner)
        var kept = record("kept", owner)
        kept.kept = true
        var unreported = record("pending-sync", owner)
        unreported.bookmarkPendingSync = true
        let manual = record("manual", owner, permission: nil)
        let smart = record("explicit", owner, permission: .smart)
        let followed = record("followed", owner, permission: .followedSeries)
        let equalDownload = record("download-boundary", owner, downloadedAt: enabled.addingTimeInterval(20))
        let equalActivation = record("enable-boundary", owner, downloadedAt: enabled.addingTimeInterval(-30))
        var undated = record("undated", owner)
        undated.downloadedAt = nil
        let special = record("special", owner)
        var wrongSeries = record("wrong-series", owner)
        wrongSeries.seriesID = "other-series"
        let foreignDuplicate = record("old", foreign)
        let protected = [playable, kept, unreported, manual, smart, followed, equalDownload, equalActivation, undated,
                         special, wrongSeries, foreignDuplicate]
        try seed([old] + protected, in: folder)
        let download = Background()
        let library = DownloadLibrary(folder: folder, background: download, maximumConcurrent: { 8 })
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: enabled))
        library.setSmartDownloadPlayback(itemID: playable.itemID, accountID: owner.accountID)
        let rows = [old, playable, kept, unreported, manual, smart, followed, equalDownload, equalActivation, undated,
                    special, wrongSeries]
        let boundaryTimes: [String: TimeInterval] = ["enable-boundary": 0, "download-boundary": 20]
        let watched: [GlobalSmartWatch] = try rows.enumerated().map { index, file in
            let id = try XCTUnwrap(file.itemID)
            return watch(id, seconds: boundaryTimes[id] ?? 20 + Double(index))
        }
        let episodes = try zip(rows, watched).enumerated().map { index, pair in
            try episode(pair.1.itemID, number: index + 1, season: pair.1.itemID == "special" ? 0 : 1,
                        lastPlayed: pair.1.playedAt)
        }
        let show = try episodes + [episode("future", number: rows.count + 1)]
        await run(library, owner, watches: watched, show: show)

        XCTAssertFalse(FileManager.default.fileExists(atPath: library.file(for: old).path))
        XCTAssertTrue(protected.allSatisfy { FileManager.default.fileExists(atPath: library.file(for: $0).path) })
        XCTAssertEqual(Set(library.items(for: owner.accountID).map(\.id)),
                       Set(protected.filter { $0.accountID == owner.accountID }.map(\.id)))
        XCTAssertEqual(library.items(for: foreign.accountID).map(\.id), [foreignDuplicate.id])
        XCTAssertEqual(download.itemIDs, ["future"])
    }

    // Flutter deletes eligible old files before storage planning, including
    // when Ready is already met by a manual download. Native reservations can
    // hold that replacement, but a refusal must not lose the one-for-one slot.
    func testReleasesWatchedSpaceBeforeReservingAndRetriesOneReplacementAfterRelaunch() async throws {
        let owner = session("viewer")
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = record("old", owner)
        let retained = record("retained", owner, permission: nil)
        try seed([old, retained], in: folder, sizes: [old.id: 600_000, retained.id: 100_000])
        let background = Background()
        let library = DownloadLibrary(folder: folder, background: background, storageLimit: { 1 }, maximumConcurrent: { 5 })
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: enabled))
        let reservation = try MediaServer(session: owner).downloadRequest(for: "existing", quality: .original)
        library.download(itemID: "existing", title: "Existing active transfer", accountID: owner.accountID,
                         request: reservation, runtimeTicks: nil, mediaType: "Movie", useBackgroundTransfer: true,
                         estimatedBytes: 250_000)
        let finished = watch("old", seconds: 20)
        let show = try [episode("old", number: 1, lastPlayed: finished.playedAt), episode("retained", number: 2),
                        episode("replacement", number: 3, bytes: 750_000), episode("later", number: 4, bytes: 20)]
        await run(library, owner, watches: [finished], show: show)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.file(for: old).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.file(for: retained).path))
        XCTAssertEqual(background.itemIDs, ["existing"], "The real reservation must prevent the replacement from fitting")

        library.cancel("\(owner.accountID)|existing", for: owner.accountID)
        await run(library, owner, watches: [finished], show: show)
        XCTAssertEqual(background.itemIDs, ["existing", "replacement"])
        guard let attempt = background.attempts.last(where: { $0.itemID == "replacement" }) else { return }
        background.receive?(.failed(attempt.id, URLError(.networkConnectionLost)))

        let restarted = Background()
        let restored = DownloadLibrary(folder: folder, background: restarted, storageLimit: { 1 }, maximumConcurrent: { 5 })
        var didFetchWhileClosed = false
        await restored.refreshGlobalSmartDownloads(session: owner, isAuthorized: { false }, history: { _, _ in
            didFetchWhileClosed = true
            return .init(watches: [], receivedCount: 0)
        }, episodes: { _ in show })
        XCTAssertFalse(didFetchWhileClosed)
        XCTAssertTrue(restarted.itemIDs.isEmpty)
        await run(restored, owner, watches: [], show: show)
        XCTAssertEqual(restarted.itemIDs, ["replacement"])
        guard let retry = restarted.attempts.last else { return }
        try complete(retry.id, through: restarted, in: folder)
        await run(restored, owner, watches: [finished], show: show)
        XCTAssertEqual(restarted.itemIDs, ["replacement"], "Completing the replacement settles the old watch exactly once")
        XCTAssertEqual(Set(restored.items(for: owner.accountID).compactMap(\.itemID)), ["retained", "replacement"])
    }

    // Flutter's one-for-one minimum applies to all watched auto-owned files
    // since the previous top-up, even when the unwatched Ready quota is met.
    func testReplacesMultipleFreshWatchesEvenWithReadyAlreadySatisfied() async throws {
        let owner = session("viewer")
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = record("first", owner)
        let second = record("second", owner)
        let third = record("third", owner, permission: nil)
        try seed([first, second, third], in: folder)
        let transport = Background()
        let library = DownloadLibrary(folder: folder, background: transport)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: enabled))
        let watches = [watch("second", seconds: 24), watch("first", seconds: 20)]
        let show = try [episode("first", number: 1, lastPlayed: watches[1].playedAt),
                        episode("second", number: 2, lastPlayed: watches[0].playedAt),
                        episode("third", number: 3), episode("fourth", number: 4), episode("fifth", number: 5),
                        episode("sixth", number: 6)]
        await run(library, owner, watches: watches, show: show)
        XCTAssertEqual(transport.itemIDs, ["fourth", "fifth"])
        XCTAssertEqual(library.items(for: owner.accountID).compactMap(\.itemID), ["third"])
        for attempt in transport.attempts { try complete(attempt.id, through: transport, in: folder) }
        await run(library, owner, watches: watches, show: show)
        XCTAssertEqual(transport.itemIDs, ["fourth", "fifth"])
        XCTAssertEqual(Set(library.items(for: owner.accountID).compactMap(\.itemID)), ["third", "fourth", "fifth"])
    }

    func testAnExplicitlyCanceledReplacementDoesNotReturnAfterReopening() async throws {
        let owner = session("viewer")
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = record("old", owner)
        let held = record("held", owner, permission: nil)
        try seed([old, held], in: folder)
        let transport = Background()
        let library = DownloadLibrary(folder: folder, background: transport)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: enabled))
        let finished = watch("old", seconds: 20)
        let show = try [episode("old", number: 1, lastPlayed: finished.playedAt), episode("held", number: 2),
                        episode("replacement", number: 3)]
        await run(library, owner, watches: [finished], show: show)
        XCTAssertEqual(transport.itemIDs, ["replacement"])
        library.cancel("\(owner.accountID)|replacement", for: owner.accountID)

        let reopened = Background()
        let restored = DownloadLibrary(folder: folder, background: reopened)
        await run(restored, owner, watches: [finished], show: show)
        XCTAssertTrue(reopened.itemIDs.isEmpty)
        XCTAssertEqual(restored.items(for: owner.accountID).map(\.id), [held.id])
    }

    func testProfileClosureAfterFetchingSeriesAndNewKeepBeforeRemovalProtectTheFile() async throws {
        let owner = session("viewer")
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = record("old", owner)
        try seed([old], in: folder)
        let transport = Background()
        let library = DownloadLibrary(folder: folder, background: transport)
        XCTAssertTrue(library.configureGlobalSmartDownloads(enabled: true, keepReady: 1, accountID: owner.accountID, now: enabled))
        let finished = watch("old", seconds: 20)
        let show = try [episode("old", number: 1, lastPlayed: finished.playedAt), episode("future", number: 2)]
        let history: GlobalSmartWatchHistory.Fetch = { _, _ in .init(watches: [finished], receivedCount: 1) }
        var authorized = true
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { authorized }, history: history) { _ in
            authorized = false
            return show
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.file(for: old).path))
        XCTAssertTrue(transport.itemIDs.isEmpty)

        var checks = 0
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: {
            checks += 1
            if checks == 7 { library.setKept(true, for: old) }
            return true
        }, history: history, episodes: { _ in show })
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.file(for: old).path))
        XCTAssertTrue(library.items(for: owner.accountID).first?.kept == true)
    }

    private func run(_ library: DownloadLibrary, _ owner: ServerSession, watches: [GlobalSmartWatch], show: [SmartDownloadEpisode]) async {
        await library.refreshGlobalSmartDownloads(session: owner, isAuthorized: { true }, history: { _, _ in
            .init(watches: watches, receivedCount: watches.count)
        }, episodes: { id in
            XCTAssertEqual(id, self.seriesID)
            return show
        })
    }

    private func session(_ user: String) -> ServerSession {
        .init(baseURL: URL(string: "http://127.0.0.1:48247")!, serverName: "Synthetic replacement fixture", kind: .jellyfin,
              userID: user, userName: user, token: "fixture-token", deviceID: "fixture-device")
    }

    private func record(_ item: String, _ owner: ServerSession, permission: AutomaticDownloadKind? = .globalSmart,
                        downloadedAt: Date? = nil) -> DownloadedMedia {
        .init(id: "\(owner.accountID)|\(item)", title: item, fileName: "\(UUID().uuidString).mp4", accountID: owner.accountID,
              itemID: item, mediaType: "Episode", seriesID: seriesID, automaticallyDownloaded: permission != nil,
              downloadedAt: downloadedAt ?? enabled.addingTimeInterval(10), automaticKind: permission)
    }

    private func watch(_ id: String, seconds: TimeInterval) -> GlobalSmartWatch {
        .init(itemID: id, seriesID: seriesID, seriesTitle: "Synthetic series", playedAt: enabled.addingTimeInterval(seconds))
    }

    private func episode(_ id: String, number: Int, season: Int = 1, bytes: Int = 500,
                         lastPlayed: Date? = nil) throws -> SmartDownloadEpisode {
        var row: [String: Any] = ["Id": id, "Name": id, "ParentIndexNumber": season, "IndexNumber": number,
                                  "MediaSources": [["Id": id, "Size": bytes]]]
        if let lastPlayed {
            row["UserData"] = ["Played": true, "LastPlayedDate": lastPlayed.ISO8601Format()]
        }
        return try JSONDecoder().decode(SmartDownloadEpisode.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func seed(_ records: [DownloadedMedia], in folder: URL, sizes: [String: Int] = [:]) throws {
        for record in records {
            try Data(repeating: 1, count: sizes[record.id, default: 300]).write(to: folder.appending(path: record.fileName))
        }
        try JSONEncoder().encode(records).write(to: folder.appending(path: "index.json"))
    }

    private func complete(_ id: UUID, through background: Background, in folder: URL) throws {
        let source = folder.appending(path: "transfer-\(id.uuidString).mp4")
        try Data([0, 0, 0, 8] + Array("ftyp".utf8)).write(to: source)
        background.receive?(.completed(id, source, suggestedName: "transfer.mp4"))
    }

    private final class Background: BackgroundDownloadTransport {
        var attempts: [(id: UUID, itemID: String)] = []
        var itemIDs: [String] { attempts.map(\.itemID) }
        var receive: ((BackgroundDownloadEvent) -> Void)?

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {
            self.receive = receive
            receive(.recovered([]))
        }

        func start(_ request: URLRequest, id: UUID) {
            guard let item = request.url?.pathComponents.dropLast().last else { return }
            attempts.append((id, item))
        }

        func cancel(_ id: UUID) {}
    }
}
#endif
