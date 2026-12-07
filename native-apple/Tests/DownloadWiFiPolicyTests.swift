#if os(iOS)
import Foundation
import Network
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadWiFiPolicyTests: XCTestCase {
    // Flutter checks the active Wi-Fi interface before preparing a download.
    func testRestrictedPathUsesWiFiOnlyWhenItsCurrentPathCanUseIt() {
        XCTAssertTrue(OfflineDownloadConnection.isConnected(.satisfied, requiredInterface: .wifi) {
            [NWInterface.InterfaceType.wifi, .cellular].contains($0)
        })
        XCTAssertFalse(OfflineDownloadConnection.isConnected(.satisfied, requiredInterface: .wifi) { $0 == .cellular })
        XCTAssertFalse(OfflineDownloadConnection.isConnected(.satisfied, requiredInterface: .wifi) { $0 == .wiredEthernet })
        XCTAssertFalse(OfflineDownloadConnection.isConnected(.unsatisfied, requiredInterface: .wifi) { $0 == .wifi })
        XCTAssertFalse(OfflineDownloadConnection.isConnected(.requiresConnection, requiredInterface: .wifi) { $0 == .wifi })
        XCTAssertTrue(OfflineDownloadConnection.isConnected(.satisfied) { _ in false })
    }

    func testDefaultOffAndSimulatedPathUpdatesGateAuthenticatedNewRetryAndSmartTransfers() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let domain = "Moonfin.DownloadWiFiTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let (updates, path) = AsyncStream<Bool>.makeStream()
        defer { path.finish() }
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport,
                                      wifiOnly: { defaults.bool(forKey: DownloadNetworkPolicy.wifiOnlyKey) },
                                      wifiUpdates: updates, maximumConcurrent: { 3 })
        let server = makeServer()
        let account = server.session.accountID
        let manual = try server.downloadRequest(for: "manual")
        XCTAssertTrue(manual.value(forHTTPHeaderField: "Authorization")?.contains("fixture-only-token") == true)
        let smart = try server.downloadRequest(for: "smart")
        XCTAssertEqual(library.wifiAvailability, .unknown)
        XCTAssertFalse(defaults.bool(forKey: DownloadNetworkPolicy.wifiOnlyKey))
        library.download(itemID: "manual", title: "Manual", accountID: account, request: manual,
                         runtimeTicks: nil, mediaType: "Movie")
        let original = try XCTUnwrap(transport.started.first)
        XCTAssertTrue(original.request.allowsCellularAccess)

        defaults.set(true, forKey: DownloadNetworkPolicy.wifiOnlyKey)
        XCTAssertFalse(library.canPrepareRemoteDownload())
        XCTAssertNotNil(library.error)
        XCTAssertEqual(library.transferIDs(for: account), ["\(account)|manual"])
        XCTAssertTrue(transport.cancelled.isEmpty)
        library.download(itemID: "startup", title: "Startup", accountID: account, request: manual,
                         runtimeTicks: nil, mediaType: "Movie", useBackgroundTransfer: false)
        XCTAssertEqual(library.transferIDs(for: account), ["\(account)|manual"])

        path.yield(false)
        try await wait(for: .unavailable, in: library)
        library.error = nil
        library.download(itemID: "smart", title: "Smart", accountID: account, request: smart,
                         runtimeTicks: nil, mediaType: "Episode", seriesID: "show", automatic: true)
        XCTAssertNil(library.error)
        XCTAssertEqual(transport.started.count, 1)

        transport.emit(.failed(original.id, URLError(.cannotConnectToHost)))
        let failed = try XCTUnwrap(library.failed(for: account).first)
        library.retry(failed.id, accountID: account, session: server.session)
        library.retry(failed.id, accountID: "another-profile", session: server.session)
        XCTAssertEqual(transport.started.count, 1)
        XCTAssertEqual(library.failed(for: account).map(\.id), [failed.id])

        path.yield(true)
        try await wait(for: .available, in: library)
        library.retry(failed.id, accountID: account, session: server.session)
        library.download(itemID: "smart", title: "Smart", accountID: account, request: smart,
                         runtimeTicks: nil, mediaType: "Episode", seriesID: "show", automatic: true)
        XCTAssertEqual(transport.started.count, 3)
        for entry in transport.started.dropFirst() {
            XCTAssertFalse(entry.request.allowsCellularAccess)
            XCTAssertEqual(entry.request.value(forHTTPHeaderField: "Authorization"),
                           manual.value(forHTTPHeaderField: "Authorization"))
        }
        XCTAssertTrue(original.request.allowsCellularAccess)
        XCTAssertTrue(transport.cancelled.isEmpty)

        defaults.set(false, forKey: DownloadNetworkPolicy.wifiOnlyKey)
        var alreadyRestricted = try server.downloadRequest(for: "already-restricted")
        alreadyRestricted.allowsCellularAccess = false
        library.download(itemID: "already-restricted", title: "Restricted", accountID: account, request: alreadyRestricted,
                         runtimeTicks: nil, mediaType: "Movie")
        XCTAssertEqual(transport.started.count, 4)
        XCTAssertFalse(try XCTUnwrap(transport.started.last).request.allowsCellularAccess)
    }

    func testRestrictedPendingTransfersReopenWithoutNewRequestsAndLocalFilesNeedNoWiFi() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (updates, path) = AsyncStream<Bool>.makeStream()
        defer { path.finish() }
        let transport = Transport()
        let prior = DownloadLibrary(folder: folder, background: transport, wifiOnly: { true }, wifiUpdates: updates)
        let server = makeServer()
        let account = server.session.accountID
        path.yield(true)
        try await wait(for: .available, in: prior)
        prior.download(itemID: "in-flight", title: "In flight", accountID: account, request: try server.downloadRequest(for: "in-flight"),
                       runtimeTicks: nil, mediaType: "Movie")
        XCTAssertFalse(try XCTUnwrap(transport.started.first).request.allowsCellularAccess)

        let reconnected = Transport()
        let restored = DownloadLibrary(folder: folder, background: reconnected, wifiOnly: { true })
        XCTAssertEqual(restored.wifiAvailability, .unknown)
        XCTAssertEqual(restored.transferIDs(for: account), ["\(account)|in-flight"])
        XCTAssertTrue(restored.transferIDs(for: "closed-profile").isEmpty)
        XCTAssertTrue(reconnected.started.isEmpty)
        XCTAssertTrue(reconnected.cancelled.isEmpty)

        let source = folder.appendingPathComponent("local.mp4")
        try Data([1, 2, 3]).write(to: source)
        restored.download(itemID: "local", title: "Local", accountID: account, request: URLRequest(url: source),
                          runtimeTicks: nil, mediaType: "Movie")
        for _ in 0..<100 where restored.items(for: account).isEmpty {
            try await Task.sleep(for: .milliseconds(15))
        }
        let saved = try XCTUnwrap(restored.items(for: account).first)
        XCTAssertEqual(saved.itemID, "local")
        XCTAssertEqual(try Data(contentsOf: restored.file(for: saved)), Data([1, 2, 3]))
        XCTAssertEqual(restored.transferIDs(for: account), ["\(account)|in-flight"])
    }

    func testDiscardingLibraryCancelsItsWiFiPathObservation() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (updates, path) = AsyncStream<Bool>.makeStream()
        let stopped = expectation(description: "Wi-Fi observation stopped")
        path.onTermination = { _ in stopped.fulfill() }
        defer { path.finish() }
        var library: DownloadLibrary? = DownloadLibrary(folder: folder, wifiOnly: { true }, wifiUpdates: updates)
        weak let releasedLibrary = library
        path.yield(true)
        try await wait(for: .available, in: XCTUnwrap(library))
        library = nil
        XCTAssertNil(releasedLibrary)
        await fulfillment(of: [stopped], timeout: 2)
    }

    private func wait(for state: DownloadNetworkPolicy.WiFiAvailability, in library: DownloadLibrary) async throws {
        for _ in 0..<100 {
            if library.wifiAvailability == state { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTFail("Wi-Fi path update was not observed")
    }

    private func makeFolder() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private func makeServer() -> MediaServer {
        .init(session: ServerSession(baseURL: URL(string: "https://example.test/prefix")!,
                                     serverName: "Fixture", kind: .jellyfin, userID: "viewer", userName: "Viewer",
                                     token: "fixture-only-token", deviceID: "phone"))
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receive: ((BackgroundDownloadEvent) -> Void)?
        private(set) var started: [(id: UUID, request: URLRequest)] = []
        private(set) var cancelled: [UUID] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { self.receive = receive }
        func start(_ request: URLRequest, id: UUID) { started.append((id, request)) }
        func cancel(_ id: UUID) { cancelled.append(id) }
        func emit(_ event: BackgroundDownloadEvent) { receive?(event) }
    }
}
#endif
