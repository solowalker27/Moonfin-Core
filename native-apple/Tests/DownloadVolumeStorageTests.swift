#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadVolumeStorageTests: XCTestCase {
    // lib/data/services/download_service.dart:721–779 and ios/Runner/AppDelegate.swift:282–301.
    private let reserve: Int64 = 209_715_200

    func testAvailableCapacityMustCoverTheReserveEstimateAndAcceptedTransfers() {
        XCTAssertEqual(DownloadStoragePolicy.volumeReserve, reserve)
        XCTAssertTrue(DownloadStoragePolicy.admitsVolume(availableBytes: reserve + 1000,
                                                         reservations: [200, 300], estimatedBytes: 500))
        XCTAssertFalse(DownloadStoragePolicy.admitsVolume(availableBytes: reserve + 999,
                                                          reservations: [200, 300], estimatedBytes: 500))
        XCTAssertTrue(DownloadStoragePolicy.admitsVolume(availableBytes: reserve, reservations: [], estimatedBytes: 0))
        XCTAssertFalse(DownloadStoragePolicy.admitsVolume(availableBytes: reserve - 1, reservations: [], estimatedBytes: 0))
        XCTAssertFalse(DownloadStoragePolicy.admitsVolume(availableBytes: 0, reservations: [], estimatedBytes: 0))
        XCTAssertTrue(DownloadStoragePolicy.admitsVolume(availableBytes: nil,
                                                         reservations: [Int64.max], estimatedBytes: Int64.max))
        XCTAssertFalse(DownloadStoragePolicy.admitsVolume(availableBytes: Int64.max,
                                                          reservations: [Int64.max, 1], estimatedBytes: 1))
        XCTAssertTrue(DownloadStoragePolicy.admitsVolume(availableBytes: Int64.max,
                                                         reservations: [0], estimatedBytes: Int64.max - reserve))
    }

    func testDeviceRefusalWithNoConfiguredLimitPersistsOwnedRetryAndUsesTheExactOfflineDirectory() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = makeServer()
        let other = makeServer(userID: "other")
        let account = server.session.accountID
        let transport = Transport()
        var inspected: [URL] = []
        let initial = DownloadLibrary(folder: folder, background: transport, availableVolumeBytes: { url in
            inspected.append(url)
            return self.reserve + 499
        })
        try start("extended-film", in: initial, server: server, estimate: 500, sourceID: "alternate")
        XCTAssertEqual(inspected, [folder])
        XCTAssertTrue(transport.starts.isEmpty)
        XCTAssertTrue(initial.failed(for: other.session.accountID).isEmpty)
        let failed = try XCTUnwrap(initial.failed(for: account).first)
        XCTAssertEqual(failed.estimatedBytes, 500)
        XCTAssertEqual(failed.mediaSourceID, "alternate")
        XCTAssertTrue(failed.reason.contains("Not enough storage"))
        XCTAssertEqual(failed.reason, initial.error)

        let reopenedTransport = Transport()
        var available = reserve + 499
        let reopened = DownloadLibrary(folder: folder, background: reopenedTransport, availableVolumeBytes: { _ in available })
        reopened.retry(failed.id, accountID: account, session: server.session)
        XCTAssertTrue(reopenedTransport.starts.isEmpty)
        XCTAssertEqual(reopened.failed(for: account).first?.estimatedBytes, 500)
        available += 1
        reopened.retry(failed.id, accountID: other.session.accountID, session: other.session)
        XCTAssertTrue(reopenedTransport.starts.isEmpty)
        reopened.retry(failed.id, accountID: account, session: server.session)
        let request = try XCTUnwrap(reopenedTransport.starts.first?.request.url)
        XCTAssertEqual(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "MediaSourceId", value: "alternate")])
        XCTAssertEqual(reopened.transferIDs(for: account), [failed.id])
    }

    func testQueuedSmartAdmissionRechecksSpaceAndCountsLiveRecoveredReservationsAcrossProfiles() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let other = makeServer(userID: "other")
        let server = makeServer()
        let account = server.session.accountID
        let otherAccount = other.session.accountID
        let first = Transport()
        let original = DownloadLibrary(folder: folder, background: first)
        try start("recover", in: original, server: other, estimate: 300)
        let recovering = try XCTUnwrap(first.starts.first?.id)

        let next = Transport()
        var capacity = reserve + 999
        var slots = 1
        var readings = 0
        let reopened = DownloadLibrary(folder: folder, background: next, maximumConcurrent: { slots },
                                       availableVolumeBytes: { _ in
            readings += 1
            return capacity
        })
        next.emit(.recovered([recovering]))
        XCTAssertEqual(readings, 0)
        XCTAssertEqual(reopened.transferIDs(for: otherAccount), ["\(otherAccount)|recover"])
        let candidate = "\(account)|episode"
        try start("episode", in: reopened, server: server, estimate: 500, automatic: true)
        XCTAssertTrue(reopened.isQueued(candidate, accountID: account))
        XCTAssertEqual(readings, 0)

        capacity = reserve + 799
        slots = 2
        reopened.downloadConcurrencyChanged()
        XCTAssertEqual(readings, 1)
        XCTAssertTrue(next.starts.isEmpty)
        XCTAssertTrue(next.cancellations.isEmpty)
        XCTAssertTrue(reopened.transferIDs(for: account).isEmpty)
        XCTAssertEqual(reopened.transferIDs(for: otherAccount), ["\(otherAccount)|recover"])
        XCTAssertTrue(reopened.smartError(seriesID: "series", accountID: account)?.contains("Not enough storage") == true)
        XCTAssertNil(reopened.smartError(seriesID: "series", accountID: otherAccount))
        XCTAssertTrue(reopened.failed(for: account).isEmpty)
        XCTAssertNil(reopened.error)

        capacity += 1
        try start("episode", in: reopened, server: server, estimate: 500, automatic: true)
        XCTAssertEqual(next.starts.count, 1)
        XCTAssertEqual(reopened.transferIDs(for: account), [candidate])
    }

    func testVolumeCountDoesNotSubtractCompletedFilesAgainAndUnknownCapacityStillChecksAppCap() throws {
        let folder = makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let server = makeServer()
        let account = server.session.accountID
        let saved = DownloadedMedia(id: "\(account)|saved", title: "Saved", fileName: "fixture.mp4", accountID: account)
        let savedFile = folder.appendingPathComponent(saved.fileName)
        try Data(repeating: 0, count: 200).write(to: savedFile)
        try JSONEncoder().encode([saved]).write(to: folder.appendingPathComponent("index.json"))
        var appLimit = 0
        var capacity: Int64? = reserve + 500
        var readings = 0
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport, storageLimit: { appLimit },
                                      availableVolumeBytes: { _ in
            readings += 1
            return capacity
        })
        try start("physical-fits", in: library, server: server, estimate: 500)
        XCTAssertEqual(transport.starts.count, 1)
        XCTAssertEqual(readings, 1)
        appLimit = 1
        capacity = nil
        try start("logical-too-large", in: library, server: server, estimate: 1_048_576)
        XCTAssertEqual(transport.starts.count, 1)
        XCTAssertEqual(readings, 1)
        XCTAssertTrue(library.error?.contains("Storage limit reached") == true)
        try start("unknown-physical-capacity", in: library, server: server, estimate: nil)
        XCTAssertEqual(transport.starts.count, 2)
        XCTAssertEqual(readings, 2)
        XCTAssertEqual(library.items(for: account).map(\.id), [saved.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedFile.path))
    }

    func testSignedHostDeclaresTheLocalDiskSpaceRequiredReason() throws {
        let url = try XCTUnwrap(Bundle(for: DownloadLibrary.self).url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url),
                                                                             options: [], format: nil) as? [String: Any])
        let accesses = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let disk = try XCTUnwrap(accesses.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryDiskSpace" })
        XCTAssertEqual(disk["NSPrivacyAccessedAPITypeReasons"] as? [String], ["E174.1"])
    }

    private func makeFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func makeServer(userID: String = "viewer") -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test")!, serverName: "Fixture",
                                           kind: .jellyfin, userID: userID, userName: "Viewer", token: "stub", deviceID: "phone"))
    }

    private func start(_ id: String, in library: DownloadLibrary, server: MediaServer, estimate: Int64?,
                       automatic: Bool = false, sourceID: String? = nil) throws {
        let request = try server.downloadRequest(for: id, mediaSourceID: sourceID)
        library.download(itemID: id, title: id, accountID: server.session.accountID, request: request, runtimeTicks: nil,
                         mediaType: automatic ? "Episode" : "Movie", seriesID: automatic ? "series" : nil,
                         automatic: automatic, mediaSourceID: sourceID, estimatedBytes: estimate)
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receive: ((BackgroundDownloadEvent) -> Void)?
        private(set) var starts: [(id: UUID, request: URLRequest)] = []
        private(set) var cancellations: [UUID] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { self.receive = receive }
        func start(_ request: URLRequest, id: UUID) { starts.append((id, request)) }
        func cancel(_ id: UUID) { cancellations.append(id) }
        func emit(_ event: BackgroundDownloadEvent) { receive?(event) }
    }
}
#endif
