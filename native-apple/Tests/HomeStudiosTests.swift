import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class HomeStudiosTests: XCTestCase {
    func testStudioListsAndExactTitleBrowseUseTheOwnersProviderAndFilters() throws {
        let name = "Film, Media + Friends"
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let server = MediaServer(session: session(kind.rawValue, kind: kind))
            let browser = StudioBrowser(server: server)
            let list = try browser.studiosRequest(section: kind == .plex ? "plex-section:7" : nil, media: .movies,
                                                 options: .init(sort: .random, descending: true), offset: 200, limit: 200)
            let items = try browser.itemsRequest(studio: name, offset: 60, sort: .title,
                                                 filters: .init(playedStatus: .unplayed, favoritesOnly: true))
            let listQueries = try query(list)
            let itemQueries = try query(items)
            if kind == .plex {
                XCTAssertEqual(list.url?.path, "/plex/library/sections/7/studio")
                XCTAssertEqual(listQueries, ["type": "1"])
                XCTAssertEqual(items.url?.path, "/plex/library/all")
                XCTAssertEqual(itemQueries["studio"], name)
                XCTAssertEqual(itemQueries["type"], "1,2")
                XCTAssertEqual(itemQueries["sort"], "titleSort")
                XCTAssertEqual(itemQueries["X-Plex-Container-Start"], "60")
                XCTAssertEqual(itemQueries["X-Plex-Container-Size"], "60")
                XCTAssertEqual(itemQueries["unwatched"], "1")
                XCTAssertEqual(itemQueries["userRating"], "10")
                XCTAssertEqual(items.value(forHTTPHeaderField: "X-Plex-Token"), "plex-token")
            } else {
                XCTAssertEqual(list.url?.path, "/\(kind.rawValue)/Studios")
                XCTAssertEqual(listQueries, ["UserId": "fixture", "Recursive": "true", "SortBy": "Random",
                                             "SortOrder": "Descending", "StartIndex": "200", "Limit": "200",
                                             "IncludeItemTypes": "Movie", "Fields": "ItemCounts,PrimaryImageAspectRatio"])
                XCTAssertEqual(items.url?.path, "/\(kind.rawValue)/Users/fixture/Items")
                XCTAssertEqual(itemQueries["Studios"], name)
                XCTAssertEqual(itemQueries["IncludeItemTypes"], "Movie,Series")
                XCTAssertEqual(itemQueries["Recursive"], "true")
                XCTAssertEqual(itemQueries["StartIndex"], "60")
                XCTAssertEqual(itemQueries["Limit"], "60")
                XCTAssertEqual(itemQueries["Filters"], "IsUnplayed")
                XCTAssertEqual(itemQueries["IsFavorite"], "true")
                XCTAssertTrue(items.value(forHTTPHeaderField: "Authorization")?.contains("\(kind.rawValue)-token") == true)
            }
        }
    }

    // test/data/repositories/tmdb_studio_logos_test.dart
    func testMoonbaseLogoWinsByExactNameThenOwnedPrimaryThenOwnedThumb() throws {
        let response = Data(#"""
        {"success":true,"companies":[
            {"name":"  Cinema Studio  ","logoUrl":"https://image.tmdb.org/t/p/w500_filter(duotone,ffffff,bababa)/logo.png"},
            {"name":"Rejected Logo","logoUrl":"https://other.example.test/logo.png"},
            {"name":" ","logoUrl":"https://image.tmdb.org/t/p/w500/logo.png"},
            {"name":"No Logo"},
            "malformed"
        ]}
        """#.utf8)
        let browser = StudioBrowser(server: MediaServer(session: session("alpha")))
        let logos = try StudioBrowser.decodeLogos(response)
        let studio = MediaItem(id: "studio", name: "CINEMA Studio ", type: "Studio",
                               imageTags: ["Primary": "primary-tag", "Thumb": "thumb-tag"])
        let logoRequest = try XCTUnwrap(browser.logosRequest())
        XCTAssertEqual(logoRequest.url?.path, "/alpha/Moonfin/Tmdb/StudioLogos")
        XCTAssertTrue(logoRequest.value(forHTTPHeaderField: "Authorization")?.contains("alpha-token") == true)
        XCTAssertNil(try StudioBrowser(server: MediaServer(session: session("plex", kind: .plex))).logosRequest())
        XCTAssertEqual(logos.keys.sorted(), ["cinema studio"])
        let plugin = try XCTUnwrap(browser.artwork(for: studio, logos: logos))
        XCTAssertEqual(plugin.host, "image.tmdb.org")
        XCTAssertNil(plugin.query)
        XCTAssertTrue(plugin.path.contains("w500_filter"))

        let primary = try XCTUnwrap(browser.artwork(for: studio, logos: [:]))
        XCTAssertEqual(primary.path, "/alpha/Items/studio/Images/Primary")
        XCTAssertEqual(try query(URLRequest(url: primary))["tag"], "primary-tag")
        let emby = StudioBrowser(server: MediaServer(session: session("emby", kind: .emby)))
        let thumbnail = try XCTUnwrap(emby.artwork(
            for: MediaItem(id: "studio", name: "Other", type: "Studio", imageTags: ["Thumb": "thumb-tag"]), logos: logos))
        XCTAssertEqual(thumbnail.path, "/emby/Items/studio/Images/Thumb")
        XCTAssertEqual(try query(URLRequest(url: thumbnail))["api_key"], "emby-token")
        XCTAssertNil(browser.artwork(for: MediaItem(id: "studio", name: "Absent", type: "Studio"), logos: logos))
    }

    func testDefaultSourcesRetainSameIDCopiesAndASelectionWalksOnlyItsOwnRawPages() async throws {
        let alpha = session("alpha"), beta = session("beta"), closed = session("closed")
        let same = MediaItem(id: "shared", name: "The Same Studio", type: "Studio")
        let target = MediaItem(id: "selected", name: "Selected Studio", type: "Studio")
        let log = StudioReadLog()
        let catalog = HomeStudioShelf(list: { source, _, offset, limit in
            await log.record(source: source, offset: offset, limit: limit)
            return .init(studios: offset == 0 ? [same, same] : [target, target], nextOffset: offset == 0 ? 200 : 400)
        })
        let sources = FederatedSearch.sources(active: alpha, authorized: [alpha, beta], includeOthers: true)
        let defaults = try await catalog.cards(sources: sources, options: .init())
        XCTAssertEqual(defaults.map(\.session), [alpha, beta])
        XCTAssertEqual(Set(defaults.map(\.id)).count, 2)
        let first = await log.calls
        XCTAssertEqual(Set(first.map(\.account)), [alpha.accountID, beta.accountID])
        XCTAssertEqual(Set(first.map(\.limit)), [45])
        XCTAssertFalse(first.contains { $0.account == closed.accountID })

        let selected = try await catalog.cards(sources: sources, options: .init(
            selected: [.init(accountID: alpha.accountID, studioID: target.id), .init(accountID: closed.accountID, studioID: same.id)]
        ))
        XCTAssertEqual(selected.map(\.item.id), [target.id])
        XCTAssertEqual(selected.map(\.session), [alpha])
        let added = await log.calls.dropFirst(first.count)
        XCTAssertEqual(added.map(\.account), [alpha.accountID, alpha.accountID])
        XCTAssertEqual(added.map(\.offset), [0, 200])
        XCTAssertEqual(added.map(\.limit), [200, 200])
    }

    func testSavedStudioChoicesAreProfileScopedAndDefaultToHidden() {
        let alpha = session("alpha"), beta = session("beta")
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.studios, accountID: alpha.accountID))
        let options = HomeStudioShelf.Options(sort: .dateAdded, descending: true,
                                              selected: [.init(accountID: alpha.accountID, studioID: "studio")])
        layout.setEnabled(true, row: HomeLayout.studios, accountID: alpha.accountID)
        layout.setStudioOptions(options, accountID: alpha.accountID)
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.studios, accountID: alpha.accountID))
        XCTAssertFalse(restored.isEnabled(row: HomeLayout.studios, accountID: beta.accountID))
        XCTAssertEqual(restored.studioOptions(accountID: alpha.accountID), options)
        XCTAssertEqual(restored.studioOptions(accountID: beta.accountID), .init())
    }

    private func session(_ name: String, kind: ServerKind = .jellyfin) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(name)")!, serverName: name, kind: kind,
              userID: "fixture", userName: "Viewer", token: "\(name)-token", deviceID: "phone")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: parts.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor StudioReadLog {
        struct Call: Sendable {
            let account: String
            let offset: Int
            let limit: Int
        }

        private(set) var calls: [Call] = []

        func record(source: ServerSession, offset: Int, limit: Int) {
            calls.append(.init(account: source.accountID, offset: offset, limit: limit))
        }
    }
}
