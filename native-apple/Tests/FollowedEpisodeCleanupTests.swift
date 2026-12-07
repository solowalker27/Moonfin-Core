#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FollowedEpisodeCleanupTests: XCTestCase {
    private let manager = FileManager.default
    private let scope = "follow-series"

    // lib/data/services/auto_download_planner.dart:63–79,130–142 and
    // test/offline/auto_download_planner_test.dart:203–260.
    func testRemovalChoicesUseExactDelaysAndNeverAsTheFallback() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertEqual(AutoDownloadRemovalDelay.allCases.map(\.rawValue), [-1, 0, 24, 168])
        XCTAssertEqual(AutoDownloadRemovalDelay.setting(nil), .never)
        XCTAssertEqual(AutoDownloadRemovalDelay.setting(48), .never)
        XCTAssertFalse(AutoDownloadRemovalDelay.never.allowsRemoval(played: true, lastPlayedAt: nil, now: now))
        XCTAssertTrue(AutoDownloadRemovalDelay.immediately.allowsRemoval(played: true, lastPlayedAt: nil, now: now))
        XCTAssertFalse(AutoDownloadRemovalDelay.immediately.allowsRemoval(played: false, lastPlayedAt: nil, now: now))
        for (delay, hours) in [(AutoDownloadRemovalDelay.afterDay, 24), (.afterWeek, 168)] {
            let boundary = now.addingTimeInterval(-Double(hours * 3600))
            XCTAssertTrue(delay.allowsRemoval(played: true, lastPlayedAt: boundary, now: now))
            XCTAssertFalse(delay.allowsRemoval(played: true, lastPlayedAt: boundary.addingTimeInterval(1), now: now))
            XCTAssertFalse(delay.allowsRemoval(played: true, lastPlayedAt: nil, now: now))
            XCTAssertFalse(delay.allowsRemoval(played: true, lastPlayedAt: now.addingTimeInterval(60), now: now))
        }
    }

    func testAuthenticatedChecksRemoveOnlyMatureOwnedFilesAndProtectFilesInUseOrKept() async throws {
        let session = try await signIn()
        let owner = session.accountID
        let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let old = record("cleanup-week", owner)
        let day = record("cleanup-day", owner)
        let recent = record("cleanup-recent", owner)
        let undated = record("cleanup-undated", owner)
        var kept = record("cleanup-kept", owner)
        kept.kept = true
        var pendingSync = record("cleanup-pending", owner)
        pendingSync.bookmarkPendingSync = true
        let playing = record("cleanup-playing", owner)
        let unplayed = record("cleanup-unplayed", owner)
        let manual = record("cleanup-manual", owner, kind: nil, automatic: false)
        let smart = record("cleanup-smart", owner, kind: .smart)
        let legacy = record("cleanup-legacy", owner, kind: nil)
        let foreign = record("cleanup-week", "foreign")
        var wrongSeries = record("cleanup-wrong-series", owner)
        wrongSeries.seriesID = "different"
        let files = [old, day, recent, undated, kept, pendingSync, playing, unplayed, manual, smart, legacy, foreign, wrongSeries]
        try seed(files, at: folder)
        var delay = AutoDownloadRemovalDelay.never
        let library = DownloadLibrary(folder: folder, followRemovalDelay: { delay })
        XCTAssertTrue(library.followNewEpisodes(seriesID: scope, title: "Followed", accountID: owner, quality: .original))
        XCTAssertTrue(library.followNewEpisodes(seriesID: scope, title: "Foreign", accountID: "foreign", quality: .original))
        library.setSmartDownloadPlayback(itemID: playing.itemID, accountID: owner)

        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(survivors(files, at: folder), Set(files.map(\.id)))

        delay = .afterWeek
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(survivors(files, at: folder), Set(files.filter { $0.id != old.id }.map(\.id)))

        delay = .afterDay
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertFalse(manager.fileExists(atPath: library.file(for: day).path))
        XCTAssertTrue(manager.fileExists(atPath: library.file(for: recent).path))
        XCTAssertTrue(manager.fileExists(atPath: library.file(for: undated).path))

        delay = .immediately
        await library.refreshFollowedEpisodes(session: session) { true }
        let protected = [kept, pendingSync, playing, unplayed, manual, smart, legacy, foreign, wrongSeries]
        XCTAssertEqual(survivors(files, at: folder), Set(protected.map(\.id)))
        let reopened = DownloadLibrary(folder: folder)
        XCTAssertEqual(Set(reopened.items(for: owner).map(\.id)), Set(protected.filter { $0.accountID == owner }.map(\.id)))
        XCTAssertEqual(reopened.items(for: "foreign").map(\.id), [foreign.id])
    }

    func testClosingTheProfileOrKeepingAPlannedFileBeforeDeletionPreventsRemoval() async throws {
        let session = try await signIn()
        let owner = session.accountID
        let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let first = record("cleanup-week", owner)
        let second = record("cleanup-day", owner)
        try seed([first, second], at: folder)
        let library = DownloadLibrary(folder: folder, followRemovalDelay: { .immediately })
        XCTAssertTrue(library.followNewEpisodes(seriesID: scope, title: "Followed", accountID: owner, quality: .original))

        var authorizationChecks = 0
        await library.refreshFollowedEpisodes(session: session) {
            authorizationChecks += 1
            return authorizationChecks < 3
        }
        XCTAssertEqual(survivors([first, second], at: folder), [first.id, second.id])

        authorizationChecks = 0
        await library.refreshFollowedEpisodes(session: session) {
            authorizationChecks += 1
            if authorizationChecks == 4 { library.setKept(true, for: first) }
            return true
        }
        XCTAssertEqual(survivors([first, second], at: folder), [first.id])
        XCTAssertEqual(library.items(for: owner).first?.kept, true)
    }

    func testOriginalBackgroundCleanupWhileNativeTransferSlotsAreFullDoesNotQueueAnExtraDownload() async throws {
        let session = try await signIn()
        let owner = session.accountID
        let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let removable = record("cleanup-week", owner)
        try seed([removable], at: folder)
        let transport = TransferRecorder()
        let library = DownloadLibrary(folder: folder, background: transport, maximumConcurrent: { 1 },
                                      followRemovalDelay: { .immediately })
        XCTAssertTrue(library.followNewEpisodes(seriesID: scope, title: "Followed", accountID: owner, quality: .original))
        let occupied = try MediaServer(session: session).downloadRequest(for: "occupied")
        library.download(itemID: "occupied", title: "Existing native transfer", accountID: owner, request: occupied,
                         runtimeTicks: nil, mediaType: "Movie")
        XCTAssertEqual(transport.startCount, 1)

        await library.refreshFollowedEpisodes(session: session, mode: .background) { true }
        XCTAssertFalse(manager.fileExists(atPath: library.file(for: removable).path))
        XCTAssertEqual(library.transferIDs(for: owner), ["\(owner)|occupied"])
        XCTAssertEqual(transport.startCount, 1)
    }

    private final class TransferRecorder: BackgroundDownloadTransport {
        private(set) var startCount = 0

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { startCount += 1 }
        func cancel(_ id: UUID) {}
    }

    private func signIn() async throws -> ServerSession {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FOLLOWED_CLEANUP_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable followed-episode cleanup fixture.")
        }
        return try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                            password: "", deviceID: "follow-cleanup-tests")
    }

    private func record(_ item: String, _ owner: String, kind: AutomaticDownloadKind? = .followedSeries,
                        automatic: Bool = true) -> DownloadedMedia {
        let filename = "\(UUID().uuidString).mp4"
        return DownloadedMedia(id: "\(owner)|\(item)", title: item, fileName: filename, accountID: owner, itemID: item,
                               mediaType: "Episode", seriesID: scope, automaticallyDownloaded: automatic,
                               downloadedAt: .now.addingTimeInterval(-14 * 86400), automaticKind: kind)
    }

    private func seed(_ files: [DownloadedMedia], at folder: URL) throws {
        for file in files {
            try Data([1, 2, 3]).write(to: folder.appending(path: file.fileName))
        }
        try JSONEncoder().encode(files).write(to: folder.appending(path: "index.json"))
    }

    private func survivors(_ files: [DownloadedMedia], at folder: URL) -> Set<String> {
        Set(files.filter { manager.fileExists(atPath: folder.appending(path: $0.fileName).path) }.map(\.id))
    }
}
#endif
