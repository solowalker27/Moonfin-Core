#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadSelectionTests: XCTestCase {
    // Flutter selects every saved episode behind a show row, including a partly selected show.
    func testGroupSelectionExpandsUniqueVisibleFilesAndPartialSelectionFillsTheGroup() throws {
        let first = item("first", series: "show")
        let second = item("second", series: "show")
        let movie = item("movie")
        let catalog = DownloadCatalog(items: [first, second, movie])
        let show = try XCTUnwrap(catalog.rows(in: .shows).first)
        let episodes = catalog.rows(in: .episodes)
        let film = try XCTUnwrap(catalog.rows(in: .movies).first)
        var selection = DownloadCatalog.Selection()

        selection.toggle(try XCTUnwrap(episodes.first))
        XCTAssertFalse(selection.contains(show))
        selection.toggle(show)
        XCTAssertTrue(selection.contains(show))
        XCTAssertEqual(selection.files(in: [show] + episodes).map(\.id), [first.id, second.id])

        selection.toggle(film)
        XCTAssertEqual(selection.files(in: [show]).map(\.id), [first.id, second.id])
        XCTAssertTrue(selection.files(in: []).isEmpty)
        selection.retainVisible(in: [film])
        XCTAssertFalse(selection.contains(show))
        XCTAssertEqual(selection.files(in: [show, film]).map(\.id), [movie.id])

        selection.toggle(film)
        XCTAssertTrue(selection.files(in: [film]).isEmpty)
    }

    func testRemovingConfirmedDownloadsRequiresExactFileAndOwnerAndLeavesActiveTransfers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let selected = item("shared")
        let retained = item("retained")
        let foreign = item("shared", account: "other")
        let newer = item("newer")
        let stale = item("newer", fileName: "replaced.mp4")
        let fresh = [selected, retained, foreign, newer]
        for record in fresh {
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent(record.fileName))
        }
        try JSONEncoder().encode(fresh).write(to: folder.appendingPathComponent("index.json"))
        let transport = SuspendedTransport()
        let library = DownloadLibrary(folder: folder, background: transport)
        let request = URLRequest(url: URL(string: "https://example.test/Items/pending/Download")!)
        library.download(itemID: "pending", title: "Active download", accountID: "viewer", request: request,
                         runtimeTicks: nil, mediaType: "Movie")

        library.removeCompleted([selected, foreign, stale, item("pending")], for: "viewer")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(selected.fileName).path))
        for record in [retained, foreign, newer] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(record.fileName).path))
        }
        XCTAssertEqual(library.items(for: "viewer").map(\.id), [retained.id, newer.id])
        XCTAssertEqual(library.items(for: "other").map(\.id), [foreign.id])
        XCTAssertEqual(library.storageSummary(for: "viewer").itemCount, 2)
        XCTAssertEqual(library.transferIDs(for: "viewer"), ["viewer|pending"])
        XCTAssertFalse(transport.didCancel)
    }

    private func item(_ id: String, account: String = "viewer", series: String? = nil,
                      fileName: String? = nil) -> DownloadedMedia {
        .init(id: "\(account)|\(id)", title: id, fileName: fileName ?? "\(account)-\(id).mp4",
              accountID: account, itemID: id, mediaType: series == nil ? "Movie" : "Episode",
              seriesID: series, episodeMetadata: series.map { _ in .init(seriesName: "Saved Show", season: 1, episode: nil) })
    }

    private final class SuspendedTransport: BackgroundDownloadTransport {
        private(set) var didCancel = false

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) {}
        func cancel(_ id: UUID) { didCancel = true }
    }
}
#endif
