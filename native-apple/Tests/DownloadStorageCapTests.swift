#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadStorageCapTests: XCTestCase {
    // lib/ui/screens/settings/download_settings_screen.dart and download_service.dart
    func testPresetCapacityAndOverflowSafeAdmissionIncludingUnknownEstimates() {
        XCTAssertEqual(DownloadStoragePolicy.options(including: 0), [0, 1024, 2048, 5120, 10240, 20480, 51200, 102400])
        XCTAssertTrue(DownloadStoragePolicy.options(including: 3072).contains(3072))
        let oneMiB = DownloadStoragePolicy(limitMB: 1)
        XCTAssertTrue(oneMiB.admits(completedBytes: 100_000, reservations: [300_000], estimatedBytes: 648_576))
        XCTAssertFalse(oneMiB.admits(completedBytes: 100_000, reservations: [300_000], estimatedBytes: 648_577))
        XCTAssertTrue(oneMiB.admits(completedBytes: 1_048_576, reservations: [0], estimatedBytes: 0))
        XCTAssertFalse(oneMiB.admits(completedBytes: 1_048_577, reservations: [], estimatedBytes: 0))
        XCTAssertFalse(oneMiB.admits(completedBytes: 0, reservations: [Int64.max, 9], estimatedBytes: 0))
        XCTAssertTrue(DownloadStoragePolicy(limitMB: 0).admits(completedBytes: Int64.max,
                                                               reservations: [Int64.max], estimatedBytes: Int64.max))
        XCTAssertFalse(DownloadStoragePolicy(limitMB: Int.max).admits(completedBytes: Int64.max,
                                                                     reservations: [1], estimatedBytes: 0))
    }

    func testEstimatesUseChosenSourceAndFlutterTranscodeAllowance() throws {
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(#"""
        {"Id":"film","Name":"Film","Type":"Movie","RunTimeTicks":100000000,"MediaSources":[
          {"Id":"standard","Size":12345,"RunTimeTicks":100000000},
          {"Id":"extended","Size":98765,"RunTimeTicks":200000000}
        ]}
        """#.utf8))
        let sources = try XCTUnwrap(item.mediaSources)
        XCTAssertEqual(DownloadStoragePolicy.estimate(runtimeTicks: item.runtimeTicks, sources: sources,
                                                      sourceID: "extended", quality: .original), 98_765)
        XCTAssertEqual(DownloadStoragePolicy.estimate(runtimeTicks: item.runtimeTicks, sources: sources,
                                                      sourceID: "legacy-missing", quality: .original), 12_345)
        XCTAssertEqual(DownloadStoragePolicy.estimate(runtimeTicks: item.runtimeTicks, sources: sources,
                                                      sourceID: "extended", quality: .low480p), 1_411_100)
        XCTAssertEqual(DownloadStoragePolicy.estimate(runtimeTicks: nil, sources: sources,
                                                      sourceID: "extended", quality: .low480p), 2_822_200)
        XCTAssertEqual(DownloadStoragePolicy.estimate(runtimeTicks: nil, sources: [], sourceID: nil, quality: .original), 0)
        XCTAssertGreaterThan(DownloadStoragePolicy.estimate(runtimeTicks: Int64.max, sources: [],
                                                             sourceID: nil, quality: .high1080p), 0)
    }

    func testAppWideCompletedAndRecoveredReservationsRejectOverBudgetWithoutDeletingFiles() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let foreignServer = makeServer(userID: "other")
        let foreignAccount = foreignServer.session.accountID
        let foreignFile = DownloadedMedia(id: "\(foreignAccount)|saved", title: "Other profile",
                                         fileName: "other.mp4", accountID: foreignAccount)
        try Data(repeating: 7, count: 200_000).write(to: folder.appendingPathComponent(foreignFile.fileName))
        try JSONEncoder().encode([foreignFile]).write(to: folder.appendingPathComponent("index.json"))
        let server = makeServer()
        let account = server.session.accountID
        let transport = Transport()
        let first = DownloadLibrary(folder: folder, background: transport, storageLimit: { 1 })
        try start("manual", in: first, server: foreignServer, estimate: 500_000)
        try start("legacy", in: first, server: server, estimate: nil)
        XCTAssertEqual(transport.started.count, 2)

        let reconnected = Transport()
        let restored = DownloadLibrary(folder: folder, background: reconnected, storageLimit: { 1 }, maximumConcurrent: { 3 })
        reconnected.emit(.recovered(Set(transport.started.map(\.id))))
        XCTAssertEqual(restored.transferIDs(for: account), ["\(account)|legacy"])
        XCTAssertEqual(restored.transferIDs(for: foreignAccount), ["\(foreignAccount)|manual"])
        XCTAssertTrue(reconnected.started.isEmpty)
        XCTAssertTrue(restored.items(for: account).isEmpty)
        XCTAssertEqual(restored.items(for: foreignAccount).map(\.id), [foreignFile.id])

        try start("over-budget", in: restored, server: server, estimate: 350_000, automatic: true)
        XCTAssertTrue(reconnected.started.isEmpty)
        XCTAssertNil(restored.error)
        XCTAssertNotNil(restored.smartError(seriesID: "show", accountID: account))
        XCTAssertNil(restored.smartError(seriesID: "show", accountID: foreignAccount))
        XCTAssertEqual(restored.transferIDs(for: account), ["\(account)|legacy"])
        XCTAssertEqual(restored.transferIDs(for: foreignAccount), ["\(foreignAccount)|manual"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(foreignFile.fileName).path))

        restored.cancel("\(foreignAccount)|manual")
        try start("now-fits", in: restored, server: server, estimate: 350_000, automatic: true)
        XCTAssertEqual(reconnected.started.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(foreignFile.fileName).path))
    }

    func testSmartEpisodeSizeIsOptionalAndUsesTheOriginalSource() throws {
        let episode = try JSONDecoder().decode(SmartDownloadEpisode.self, from: Data(#"""
        {"Id":"episode","Name":"Episode","MediaSources":[{"Size":780000},{"Size":200000}]}
        """#.utf8))
        let oldEpisode = try JSONDecoder().decode(SmartDownloadEpisode.self, from: Data(#"""
        {"Id":"old","Name":"Old episode"}
        """#.utf8))
        XCTAssertEqual(episode.estimatedBytes, 780_000)
        XCTAssertNil(oldEpisode.estimatedBytes)
    }

    func testSettingChangeDoesNotCancelTransfersButAppliesAtNextAdmission() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = makeServer()
        let account = server.session.accountID
        let transport = Transport()
        var limit = 0
        let library = DownloadLibrary(folder: folder, background: transport, storageLimit: { limit })
        try start("running", in: library, server: server, estimate: 1_100_000)
        limit = 1
        try start("blocked", in: library, server: server, estimate: nil)
        XCTAssertNotNil(library.error)
        XCTAssertEqual(library.transferIDs(for: account), ["\(account)|running"])
        XCTAssertTrue(transport.cancelled.isEmpty)

        limit = 0
        try start("unlimited", in: library, server: server, estimate: nil)
        XCTAssertEqual(library.transferIDs(for: account), ["\(account)|running", "\(account)|unlimited"])
        XCTAssertTrue(transport.cancelled.isEmpty)
    }

    func testRejectedManualDownloadPersistsAnOwnedRetryWithItsEditionAfterLimitChanges() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = makeServer()
        let account = server.session.accountID
        let foreign = makeServer(userID: "other")
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport, storageLimit: { 1 })
        try start("rejected", in: library, server: server, estimate: 1_200_000, sourceID: "alternate-cut")
        XCTAssertTrue(transport.started.isEmpty)
        XCTAssertTrue(library.transferIDs(for: account).isEmpty)
        XCTAssertTrue(library.failed(for: foreign.session.accountID).isEmpty)
        let denied = try XCTUnwrap(library.failed(for: account).first)
        XCTAssertEqual(denied.reason, library.error)
        XCTAssertEqual(denied.estimatedBytes, 1_200_000)
        XCTAssertEqual(denied.mediaSourceID, "alternate-cut")

        let next = Transport()
        let restored = DownloadLibrary(folder: folder, background: next, storageLimit: { 2 })
        let failure = try XCTUnwrap(restored.failed(for: account).first)
        XCTAssertEqual(failure.estimatedBytes, 1_200_000)
        XCTAssertEqual(failure.mediaSourceID, "alternate-cut")
        restored.retry(failure.id, accountID: foreign.session.accountID, session: foreign.session)
        XCTAssertTrue(next.started.isEmpty)
        restored.retry(failure.id, accountID: account, session: server.session)
        let retry = try XCTUnwrap(next.started.first)
        let request = try XCTUnwrap(retry.request.url)
        XCTAssertEqual(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "MediaSourceId", value: "alternate-cut")])
        XCTAssertEqual(restored.transferIDs(for: account), [failure.id])
    }

    func testFailedRetryKeepsItsEstimateAndRechecksConcurrentReservations() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = makeServer()
        let account = server.session.accountID
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport, storageLimit: { 1 })
        try start("retry", in: library, server: server, estimate: 600_000)
        let attempt = try XCTUnwrap(transport.started.first)
        transport.emit(.failed(attempt.id, URLError(.cannotConnectToHost)))

        let next = Transport()
        let reopened = DownloadLibrary(folder: folder, background: next, storageLimit: { 1 })
        let failure = try XCTUnwrap(reopened.failed(for: account).first)
        XCTAssertEqual(failure.estimatedBytes, 600_000)
        try start("smart", in: reopened, server: server, estimate: 500_000, automatic: true)
        reopened.retry(failure.id, accountID: account, session: server.session)
        XCTAssertEqual(next.started.count, 1)
        XCTAssertEqual(reopened.failed(for: account).map(\.id), [failure.id])

        reopened.cancel("\(account)|smart")
        reopened.retry(failure.id, accountID: "other", session: server.session)
        XCTAssertEqual(next.started.count, 1)
        reopened.retry(failure.id, accountID: account, session: server.session)
        XCTAssertEqual(next.started.count, 2)
        XCTAssertEqual(reopened.transferIDs(for: account), [failure.id])
    }

    private func start(_ id: String, in library: DownloadLibrary, server: MediaServer, estimate: Int64?,
                       automatic: Bool = false, sourceID: String? = nil) throws {
        let request = try server.downloadRequest(for: id, mediaSourceID: sourceID)
        library.download(itemID: id, title: id, accountID: server.session.accountID, request: request,
                         runtimeTicks: nil, mediaType: automatic ? "Episode" : "Movie",
                         seriesID: automatic ? "show" : nil, automatic: automatic, mediaSourceID: sourceID,
                         estimatedBytes: estimate)
    }

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeServer(userID: String = "viewer") -> MediaServer {
        .init(session: ServerSession(baseURL: URL(string: "https://example.test/prefix")!, serverName: "Fixture", kind: .jellyfin,
                                     userID: userID, userName: "Viewer", token: "fixture-only-token", deviceID: "phone"))
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receive: ((BackgroundDownloadEvent) -> Void)?
        private(set) var started: [(id: UUID, request: URLRequest)] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { self.receive = receive }
        func start(_ request: URLRequest, id: UUID) { started.append((id, request)) }
        private(set) var cancelled: [UUID] = []
        func cancel(_ id: UUID) { cancelled.append(id) }
        func emit(_ event: BackgroundDownloadEvent) { receive?(event) }
    }
}
#endif
