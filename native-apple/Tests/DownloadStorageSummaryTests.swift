#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadStorageSummaryTests: XCTestCase {
    // test/ui/screens/downloads/downloads_home_test.dart and test/offline/download_catalog_test.dart
    func testStorageCountsCompletedFilesPerProfileIncludingEachGroupedEpisode() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = save("first", account: "viewer", episode: true)
        let second = save("second", account: "viewer", episode: true)
        let foreign = save("foreign", account: "other")
        let missing = save("missing", account: "viewer")
        let empty = save("empty", account: "viewer")
        let link = save("link", account: "viewer")
        try Data(repeating: 0x01, count: 140).write(to: folder.appendingPathComponent(first.fileName))
        try Data(repeating: 0x02, count: 60).write(to: folder.appendingPathComponent(second.fileName))
        try Data(repeating: 0x03, count: 500).write(to: folder.appendingPathComponent(foreign.fileName))
        try Data().write(to: folder.appendingPathComponent(empty.fileName))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(link.fileName),
                                                  withDestinationURL: folder.appendingPathComponent(foreign.fileName))
        let saved = [first, second, foreign, missing, empty, link]
        try JSONEncoder().encode(saved).write(to: folder.appendingPathComponent("index.json"))
        let library = DownloadLibrary(folder: folder)

        XCTAssertEqual(DownloadCatalog(items: library.items(for: "viewer")).series.count, 1)
        let summary = library.storageSummary(for: "viewer")
        XCTAssertEqual(summary.itemCount, 2)
        XCTAssertEqual(summary.totalBytes, 200)
        XCTAssertEqual(library.storageSummary(for: "other").totalBytes, 500)
        XCTAssertEqual(library.storageSummary(for: "signed-out").itemCount, 0)
        XCTAssertEqual(library.storageSummary(for: "signed-out").totalBytes, 0)

        library.remove(first)
        XCTAssertEqual(library.storageSummary(for: "viewer").itemCount, 1)
        XCTAssertEqual(library.storageSummary(for: "viewer").totalBytes, 60)
        XCTAssertEqual(library.storageSummary(for: "other").totalBytes, 500)
    }

    // Flutter's Active Downloads offers a cancel-all action for its current scope.
    func testCancelAllOnlyStopsTransfersForTheOpenedProfile() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = SuspendedTransport()
        let library = DownloadLibrary(folder: folder, background: transport, maximumConcurrent: { 3 })
        let request = URLRequest(url: URL(string: "https://example.test/Items/shared/Download")!)
        library.download(itemID: "shared", title: "Viewer's title", accountID: "viewer", request: request,
                         runtimeTicks: nil, mediaType: "Movie")
        library.download(itemID: "another", title: "Viewer's next title", accountID: "viewer", request: request,
                         runtimeTicks: nil, mediaType: "Movie")
        library.download(itemID: "shared", title: "Other profile's title", accountID: "other", request: request,
                         runtimeTicks: nil, mediaType: "Movie")

        XCTAssertEqual(library.transferIDs(for: "viewer"), ["viewer|another", "viewer|shared"])
        XCTAssertEqual(transport.started.count, 3)
        XCTAssertEqual(library.storageSummary(for: "viewer").itemCount, 0)
        library.cancelAllTransfers(for: "viewer")
        XCTAssertTrue(library.transferIDs(for: "viewer").isEmpty)
        XCTAssertEqual(library.transferIDs(for: "other"), ["other|shared"])
        XCTAssertEqual(Set(transport.cancelled), Set(transport.started.prefix(2)))
        XCTAssertEqual(library.transfers["other|shared"], "Other profile's title")
        XCTAssertTrue(library.failed(for: "viewer").isEmpty)
    }

    private func save(_ id: String, account: String, episode: Bool = false) -> DownloadedMedia {
        .init(id: "\(account)|\(id)", title: id, fileName: "\(id).mp4", accountID: account, itemID: id,
              mediaType: episode ? "Episode" : "Movie", seriesID: episode ? "show" : nil)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private final class SuspendedTransport: BackgroundDownloadTransport {
        private(set) var started: [UUID] = []
        private(set) var cancelled: [UUID] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) { cancelled.append(id) }
    }
}
#endif
