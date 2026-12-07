#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadQueueTests: XCTestCase {
    // Translated from test/offline/download_retry_state_test.dart.
    func testDefaultTwoSlotsAndSharedFIFOWithProfileScopedDuplicateIDs() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = server("first")
        let second = server("second")
        let firstID = first.session.accountID
        let secondID = second.session.accountID
        let background = Transport()
        let library = DownloadLibrary(folder: folder, background: background)
        XCTAssertEqual(DownloadQueuePolicy.defaultLimit, 2)
        XCTAssertEqual(Array(DownloadQueuePolicy.options), Array(1...8))
        XCTAssertEqual(DownloadQueuePolicy.effectiveLimit(0), 1)
        XCTAssertEqual(DownloadQueuePolicy.effectiveLimit(99), 8)

        try request("shared", first, library)
        try request("shared", second, library)
        try request("oldest", first, library)
        try request("newest", second, library, automatic: true)
        try request("a-later", first, library)
        try request("oldest", first, library)
        XCTAssertEqual(background.items, ["shared", "shared"])
        XCTAssertEqual(library.transferIDs(for: firstID), ["\(firstID)|shared", "\(firstID)|oldest", "\(firstID)|a-later"])
        XCTAssertEqual(library.transferIDs(for: secondID), ["\(secondID)|shared", "\(secondID)|newest"])
        XCTAssertTrue(library.isQueued("\(firstID)|oldest", accountID: firstID))
        XCTAssertFalse(library.isQueued("\(firstID)|oldest", accountID: secondID))
        XCTAssertTrue(library.isQueued("\(secondID)|newest", accountID: secondID))

        background.fail(try XCTUnwrap(background.started.first).id)
        XCTAssertEqual(background.items, ["shared", "shared", "oldest"])
        XCTAssertFalse(library.isQueued("\(firstID)|oldest", accountID: firstID))
        background.fail(background.started[1].id)
        XCTAssertEqual(background.items, ["shared", "shared", "oldest", "newest"])
        XCTAssertTrue(background.started[2].request.value(forHTTPHeaderField: "Authorization")?.contains("token-first") == true)
        XCTAssertTrue(background.started[3].request.value(forHTTPHeaderField: "Authorization")?.contains("token-second") == true)
    }

    func testChangingTheLimitAdmitsVacanciesWithoutCancelingAdmittedTransfers() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = server()
        let background = Transport()
        var maximum = 2
        let library = DownloadLibrary(folder: folder, background: background, maximumConcurrent: { maximum })
        for id in ["first", "second", "third", "fourth", "fifth"] { try request(id, source, library) }
        XCTAssertEqual(background.items, ["first", "second"])

        maximum = 1
        library.downloadConcurrencyChanged()
        XCTAssertTrue(background.canceled.isEmpty)
        background.fail(background.started[0].id)
        XCTAssertEqual(background.items, ["first", "second"])
        background.fail(background.started[1].id)
        XCTAssertEqual(background.items, ["first", "second", "third"])

        maximum = 3
        library.downloadConcurrencyChanged()
        XCTAssertEqual(background.items, ["first", "second", "third", "fourth", "fifth"])
        XCTAssertTrue(background.canceled.isEmpty)
    }

    func testCancelAllClearsItsOwnQueueBeforeAnotherProfileTakesTheSlot() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = server("first")
        let second = server("second")
        let firstID = first.session.accountID
        let secondID = second.session.accountID
        let background = Transport()
        let library = DownloadLibrary(folder: folder, background: background, maximumConcurrent: { 1 })
        try request("running", first, library)
        try request("z-owned-waiter", first, library)
        try request("foreign-first", second, library)
        try request("foreign-second", second, library)
        let active = try XCTUnwrap(background.started.first).id
        library.cancel("\(secondID)|foreign-first", for: firstID)
        XCTAssertTrue(library.isQueued("\(secondID)|foreign-first", accountID: secondID))

        library.cancelAllTransfers(for: firstID)
        XCTAssertEqual(background.canceled, [active])
        XCTAssertEqual(background.items, ["running", "foreign-first"])
        XCTAssertEqual(background.events, ["start running", "cancel", "start foreign-first"])
        XCTAssertTrue(library.transferIDs(for: firstID).isEmpty)
        XCTAssertTrue(library.isQueued("\(secondID)|foreign-second", accountID: secondID))
        library.cancel("\(secondID)|foreign-second", for: secondID)
        XCTAssertEqual(library.transferIDs(for: secondID), ["\(secondID)|foreign-first"])
        XCTAssertEqual(background.canceled, [active])
        XCTAssertEqual(background.items, ["running", "foreign-first"])
    }

    func testStorageChecksAtAdmissionAgainstSavedFilesAndActiveReservations() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = server("owner")
        let stranger = server("stranger")
        let ownerID = owner.session.accountID
        let strangerID = stranger.session.accountID
        let background = Transport()
        let library = DownloadLibrary(folder: folder, background: background, storageLimit: { 1 })
        try request("reserved", stranger, library, estimate: 550_000)
        try request("actually-saved", owner, library, estimate: 100_000)
        try request("fits-first", owner, library, estimate: 200_000)
        try request("over-budget", owner, library, estimate: 500_000, automatic: true)
        try request("fits", owner, library, estimate: 390_000)
        XCTAssertEqual(background.items, ["reserved", "actually-saved"])
        XCTAssertTrue(library.isQueued("\(ownerID)|over-budget", accountID: ownerID))
        XCTAssertNil(library.smartError(seriesID: "series", accountID: ownerID))

        let source = folder.appending(component: "fixture.mp4")
        try Data(repeating: 0, count: 100_000).write(to: source)
        background.emit(.completed(background.started[1].id, source, suggestedName: "fixture.mp4"))
        XCTAssertEqual(background.items, ["reserved", "actually-saved", "fits-first"])
        XCTAssertNil(library.smartError(seriesID: "series", accountID: ownerID))
        background.fail(try XCTUnwrap(background.started.last).id)
        XCTAssertEqual(background.items, ["reserved", "actually-saved", "fits-first", "fits"])
        XCTAssertEqual(library.items(for: ownerID).map(\.itemID), ["actually-saved"])
        XCTAssertTrue(library.items(for: strangerID).isEmpty)
        XCTAssertNotNil(library.smartError(seriesID: "series", accountID: ownerID))
        XCTAssertNil(library.smartError(seriesID: "series", accountID: strangerID))
        XCTAssertFalse(library.isQueued("\(ownerID)|over-budget", accountID: ownerID))
    }

    func testRecoveryKeepsAnAdmittedSlotButNeverPersistsTheQueuedIntentOrToken() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = server()
        let accountID = source.session.accountID
        let background = Transport()
        let first = DownloadLibrary(folder: folder, background: background, maximumConcurrent: { 1 })
        try request("admitted", source, first, estimate: 650_000)
        try request("memory-only", source, first, estimate: 999_999)
        let active = try XCTUnwrap(background.started.first)
        let saved = try String(contentsOf: folder.appending(component: "pending-downloads.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains("admitted"))
        XCTAssertFalse(saved.contains("memory-only"))
        XCTAssertFalse(saved.contains("token-viewer"))
        let reconnected = Transport()
        let restored = DownloadLibrary(folder: folder, background: reconnected, storageLimit: { 1 }, maximumConcurrent: { 1 })
        XCTAssertEqual(restored.transferIDs(for: accountID), ["\(accountID)|admitted"])
        try request("fresh", source, restored, estimate: 500_000)
        XCTAssertTrue(reconnected.started.isEmpty)
        reconnected.emit(.recovered([active.id]))
        XCTAssertTrue(reconnected.started.isEmpty)
        reconnected.fail(active.id)
        XCTAssertEqual(reconnected.items, ["fresh"])
        XCTAssertEqual(restored.transferIDs(for: accountID), ["\(accountID)|fresh"])
    }

    func testRetryEntersQueueOnceAndRechecksTheNetworkPolicyAtItsSlot() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = server()
        let accountID = source.session.accountID
        let background = Transport()
        var wifiOnly = false
        let wifi = AsyncStream<Bool>.makeStream()
        defer { wifi.continuation.finish() }
        let library = DownloadLibrary(folder: folder, background: background, wifiOnly: { wifiOnly },
                                      wifiUpdates: wifi.stream, maximumConcurrent: { 1 })
        try request("retry", source, library, estimate: 25)
        background.fail(try XCTUnwrap(background.started.first).id)
        let failure = try XCTUnwrap(library.failed(for: accountID).first)
        try request("running", source, library)
        library.retry(failure.id, accountID: accountID, session: source.session)
        library.retry(failure.id, accountID: accountID, session: source.session)
        XCTAssertTrue(library.isQueued(failure.id, accountID: accountID))
        XCTAssertTrue(library.failed(for: accountID).isEmpty)

        wifiOnly = true
        wifi.continuation.yield(false)
        for _ in 0..<50 where library.wifiAvailability != .unavailable { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(library.wifiAvailability, .unavailable)
        background.fail(background.started[1].id)
        XCTAssertEqual(background.items, ["retry", "running"])
        XCTAssertFalse(library.isQueued(failure.id, accountID: accountID))
        XCTAssertEqual(library.failed(for: accountID).first(where: { $0.id == failure.id })?.estimatedBytes, 25)

        wifi.continuation.yield(true)
        for _ in 0..<50 where library.wifiAvailability != .available { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(library.wifiAvailability, .available)
        library.retry(failure.id, accountID: accountID, session: source.session)
        XCTAssertEqual(background.items, ["retry", "running", "retry"])
        XCTAssertEqual(background.started.last?.request.allowsCellularAccess, false)
    }

    func testForegroundLocalCopyWaitsForAnActiveNativeTransferToReleaseItsSlot() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = server()
        let accountID = source.session.accountID
        let background = Transport()
        let library = DownloadLibrary(folder: folder, background: background, maximumConcurrent: { 1 })
        try request("native", source, library)
        let local = folder.appending(component: "fixture.mp4")
        try Data([1, 2, 3, 4]).write(to: local)
        library.download(itemID: "local", title: "Local", accountID: accountID, request: URLRequest(url: local),
                         runtimeTicks: nil, mediaType: "Movie")
        XCTAssertTrue(library.isQueued("\(accountID)|local", accountID: accountID))
        XCTAssertTrue(library.items(for: accountID).isEmpty)
        background.fail(try XCTUnwrap(background.started.first).id)
        for _ in 0..<50 where library.items(for: accountID).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let item = try XCTUnwrap(library.items(for: accountID).first)
        XCTAssertEqual(item.itemID, "local")
        XCTAssertEqual(try Data(contentsOf: library.file(for: item)), Data([1, 2, 3, 4]))
        XCTAssertEqual(background.items, ["native"])
    }

    private func request(_ item: String, _ server: MediaServer, _ library: DownloadLibrary,
                         estimate: Int64? = nil, automatic: Bool = false) throws {
        library.download(itemID: item, title: item, accountID: server.session.accountID,
                         request: try server.downloadRequest(for: item), runtimeTicks: nil,
                         mediaType: automatic ? "Episode" : "Movie", seriesID: automatic ? "series" : nil,
                         automatic: automatic, estimatedBytes: estimate)
    }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func server(_ user: String = "viewer") -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Fixture",
                                           kind: .jellyfin, userID: user, userName: user, token: "token-\(user)", deviceID: "phone"))
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receiver: ((BackgroundDownloadEvent) -> Void)?
        private(set) var started: [(id: UUID, request: URLRequest)] = []
        private(set) var canceled: [UUID] = []
        private(set) var events: [String] = []
        var items: [String] { started.compactMap { $0.request.url?.deletingLastPathComponent().lastPathComponent } }
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { receiver = receive }
        func start(_ request: URLRequest, id: UUID) {
            started.append((id, request))
            events.append("start \(request.url?.deletingLastPathComponent().lastPathComponent ?? "unknown")")
        }
        func cancel(_ id: UUID) {
            canceled.append(id)
            events.append("cancel")
        }
        func emit(_ event: BackgroundDownloadEvent) { receiver?(event) }
        func fail(_ id: UUID) { emit(.failed(id, URLError(.networkConnectionLost))) }
    }
}
#endif
