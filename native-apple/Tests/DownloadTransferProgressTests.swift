#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadTransferProgressTests: XCTestCase {
    // Translated from test/util/transfer_rate_tracker_test.dart.
    func testRateUsesTheWindowSampleGapAndOneSecondMinimum() {
        var tracker = DownloadTransferRateTracker(window: 4)
        tracker.add(received: 0, at: 0)
        tracker.add(received: 100, at: 0.1)
        tracker.add(received: 500, at: 0.6)
        XCTAssertNil(tracker.bytesPerSecond)
        tracker.add(received: 2_000, at: 2)
        XCTAssertEqual(tracker.bytesPerSecond, 1_000)
        XCTAssertEqual(tracker.etaSeconds(received: 2_000, expected: 5_001), 4)
        XCTAssertNil(tracker.etaSeconds(received: 2_000, expected: 2_000))
        tracker.add(received: 2_000, at: 5)
        tracker.add(received: 2_000, at: 8)
        XCTAssertNil(tracker.bytesPerSecond)
    }

    func testRetryResetsTheRateAndAnExtremeETAStaysRepresentable() {
        var tracker = DownloadTransferRateTracker()
        tracker.add(received: 0, at: 0)
        tracker.add(received: 4_000, at: 2)
        XCTAssertEqual(tracker.bytesPerSecond, 2_000)
        tracker.add(received: 1, at: 4)
        XCTAssertNil(tracker.bytesPerSecond)
        tracker.add(received: 2, at: 5)
        XCTAssertEqual(tracker.bytesPerSecond, 1)
        XCTAssertEqual(tracker.etaSeconds(received: 2, expected: 7), 5)
        XCTAssertEqual(tracker.etaSeconds(received: 2, expected: Int64.max), Int64.max - 2)
    }

    func testSamplerThrottlesSmallChangesAndClearsOnlyRateAndETAWhenStale() throws {
        var sampler = DownloadTransferProgressSampler()
        let first = try XCTUnwrap(sampler.receive(received: 100, expected: 100_000, original: true, at: 0))
        XCTAssertEqual(first.fraction, 0.001)
        XCTAssertNil(first.bytesPerSecond)
        XCTAssertNil(sampler.receive(received: 200, expected: 100_000, original: true, at: 0.2))
        XCTAssertNil(sampler.receive(received: 350, expected: 100_000, original: true, at: 1))
        let rate = try XCTUnwrap(sampler.receive(received: 600, expected: 100_000, original: true, at: 2))
        XCTAssertEqual(rate.bytesPerSecond, 250)
        XCTAssertEqual(rate.etaSeconds, 398)
        XCTAssertEqual(rate.receivedBytes, 600)
        XCTAssertEqual(rate.totalBytes, 100_000)
        XCTAssertNil(sampler.expire(at: 6.99))
        let stale = try XCTUnwrap(sampler.expire(at: 7))
        XCTAssertEqual(stale.receivedBytes, 600)
        XCTAssertEqual(stale.totalBytes, 100_000)
        XCTAssertEqual(stale.fraction, rate.fraction)
        XCTAssertNil(stale.bytesPerSecond)
        XCTAssertNil(stale.etaSeconds)
        XCTAssertNil(sampler.expire(at: 8))
        let resumed = try XCTUnwrap(sampler.receive(received: 1_300, expected: 100_000, original: true, at: 9))
        XCTAssertEqual(resumed.bytesPerSecond, 133)
        XCTAssertEqual(resumed.etaSeconds, 743)
    }

    func testMissingLengthAndTranscodesDoNotInventAProgressRateOrETA() throws {
        var sampler = DownloadTransferProgressSampler()
        let unknown = try XCTUnwrap(sampler.receive(received: 10_000, expected: -1, original: true, at: 0))
        XCTAssertEqual(unknown.receivedBytes, 10_000)
        XCTAssertNil(unknown.totalBytes)
        XCTAssertNil(unknown.fraction)
        XCTAssertNil(unknown.bytesPerSecond)
        XCTAssertNil(unknown.etaSeconds)
        XCTAssertNil(sampler.receive(received: 20_000, expected: -1, original: true, at: 0.1))
        let known = try XCTUnwrap(sampler.receive(received: 20_000, expected: 30_000, original: true, at: 0.2))
        XCTAssertEqual(known.totalBytes, 30_000)
        XCTAssertNil(known.bytesPerSecond)
        let coerced = try XCTUnwrap(sampler.receive(received: -1, expected: 500, original: false, at: 2))
        XCTAssertEqual(coerced.receivedBytes, 0)
        let converted = try XCTUnwrap(sampler.receive(received: 250, expected: 500, original: false, at: 4))
        XCTAssertEqual(converted.fraction, 0.5)
        XCTAssertNil(converted.bytesPerSecond)
        XCTAssertNil(converted.etaSeconds)
    }

    func testRecoveredProgressUsesTheOwnedAttemptAndDoesNotLeakIntoQueuedOrRetriedItems() throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = server("owner")
        let accountID = owner.session.accountID
        let foreign = server("foreign")
        let before = Transport()
        let first = DownloadLibrary(folder: folder, background: before, maximumConcurrent: { 1 })
        try request("held", from: owner, in: first)
        let oldAttempt = try XCTUnwrap(before.started.first)

        let after = Transport()
        var time: TimeInterval = 0
        let library = DownloadLibrary(folder: folder, background: after, maximumConcurrent: { 1 }, progressTime: { time })
        after.emit(.recovered([oldAttempt]))
        let held = "\(accountID)|held"
        after.emit(.progress(oldAttempt, received: 1_000, expected: 10_000))
        XCTAssertEqual(library.downloadProgress(for: held, accountID: accountID)?.fraction, 0.1)
        XCTAssertNil(library.downloadProgress(for: held, accountID: foreign.session.accountID))
        XCTAssertNil(library.downloadProgress(for: held, accountID: accountID)?.bytesPerSecond)
        try request("waiting", from: owner, in: library)
        let waiting = "\(accountID)|waiting"
        XCTAssertTrue(library.isQueued(waiting, accountID: accountID))
        XCTAssertNil(library.downloadProgress(for: waiting, accountID: accountID))
        XCTAssertTrue(after.started.isEmpty)

        time = 2
        after.emit(.progress(oldAttempt, received: 3_000, expected: 10_000))
        XCTAssertEqual(library.downloadProgress(for: held, accountID: accountID)?.bytesPerSecond, 1_000)
        XCTAssertEqual(library.downloadProgress(for: held, accountID: accountID)?.etaSeconds, 7)
        time = 7
        library.expireStaleTransferRates()
        XCTAssertNil(library.downloadProgress(for: held, accountID: accountID)?.bytesPerSecond)
        XCTAssertEqual(library.downloadProgress(for: held, accountID: accountID)?.receivedBytes, 3_000)

        library.cancel(held, for: accountID)
        let newAttempt = try XCTUnwrap(after.started.first)
        XCTAssertEqual(after.canceled, [oldAttempt])
        after.emit(.progress(oldAttempt, received: 8_000, expected: 10_000))
        XCTAssertNil(library.downloadProgress(for: held, accountID: accountID))
        XCTAssertNil(library.downloadProgress(for: waiting, accountID: accountID))
        after.emit(.progress(newAttempt, received: 20, expected: 100))
        XCTAssertEqual(library.downloadProgress(for: waiting, accountID: accountID)?.receivedBytes, 20)
        XCTAssertNil(library.downloadProgress(for: waiting, accountID: accountID)?.bytesPerSecond)
        after.emit(.failed(newAttempt, URLError(.networkConnectionLost)))
        library.retry(waiting, accountID: accountID, session: owner.session)
        XCTAssertEqual(after.started.count, 2)
        after.emit(.progress(newAttempt, received: 88, expected: 100))
        XCTAssertNil(library.downloadProgress(for: waiting, accountID: accountID))
    }

    private func request(_ item: String, from server: MediaServer, in library: DownloadLibrary) throws {
        library.download(itemID: item, title: item, accountID: server.session.accountID,
                         request: try server.downloadRequest(for: item), runtimeTicks: nil, mediaType: "Movie")
    }

    private func server(_ user: String) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Fixture",
                                           kind: .jellyfin, userID: user, userName: user, token: "fixture-token", deviceID: "phone"))
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receiver: ((BackgroundDownloadEvent) -> Void)?
        private(set) var started: [UUID] = []
        private(set) var canceled: [UUID] = []
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { receiver = receive }
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) { canceled.append(id) }
        func emit(_ event: BackgroundDownloadEvent) { receiver?(event) }
    }
}
#endif
