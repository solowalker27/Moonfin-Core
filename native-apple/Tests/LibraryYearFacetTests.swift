import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryYearFacetTests: XCTestCase {
    func testFacetRoutesUseTheOwningProfileAndActualProviderCatalog() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let source = LibraryBrowseFacets.Source(session: session(kind), parentID: "library-a", itemTypes: "Movie")
            let request = try LibraryBrowseFacets.request(for: source, facet: .years)
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Items/Filters")
            XCTAssertEqual(try query(request), ["ParentId": "library-a", "UserId": "viewer", "IncludeItemTypes": "Movie"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
        }
        let source = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:9", itemTypes: "Series")
        let request = try LibraryBrowseFacets.request(for: source, facet: .years)
        XCTAssertEqual(request.url?.path, "/plex/library/sections/9/year")
        XCTAssertEqual(try query(request), ["type": "2"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        let globalPlex = LibraryBrowseFacets.Source(session: session(.plex), parentID: nil, itemTypes: "Series")
        XCTAssertThrowsError(try LibraryBrowseFacets.request(for: globalPlex, facet: .years))
    }

    func testUnionSkipsClosedSourcesAndMalformedValuesWithoutLosingAvailableYears() async throws {
        let alpha = LibraryBrowseFacets.Source(session: session(.jellyfin), parentID: "a", itemTypes: "Movie")
        let beta = LibraryBrowseFacets.Source(session: session(.emby), parentID: "b", itemTypes: "Movie")
        let locked = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:9", itemTypes: "Movie")
        let log = AccessLog()
        let facets = LibraryBrowseFacets { source in
            await log.record(source.session.kind)
            if source.session.kind == .jellyfin {
                return try LibraryBrowseFacets.decode(Data(#"{"Years":[2026,2021,2026,0,true,"junk"]}"#.utf8), kind: .jellyfin, facet: .years)
            }
            if source.session.kind == .emby { return .init(years: [2019, 2021]) }
            return .init(years: [2000])
        }
        let values = try await facets.available(in: [alpha, beta, locked], authorized: [alpha.session, beta.session])
        XCTAssertEqual(values.years, [2019, 2021, 2026])
        let called = await log.called
        XCTAssertEqual(called, [.jellyfin, .emby])
        let plexPayload = Data(#"{"MediaContainer":{"Directory":[{"key":"2024"},{"key":2020},{"title":"2025"},{"key":"watched"}]}}"#.utf8)
        XCTAssertEqual(try LibraryBrowseFacets.decode(plexPayload, kind: .plex, facet: .years).years, [2020, 2024])
    }

    func testSelectedYearsJoinAsOneProviderFacetAndKeepOtherFiltersAndOlderPreferences() throws {
        let criteria = LibraryBrowseFilters(playedStatus: .inProgress, favoritesOnly: true, years: [2024, 2019])
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let server = MediaServer(session: session(kind))
            let parentID = kind == .plex ? "plex-section:9" : "library-a"
            let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title,
                                                         filter: .all, browseFilters: criteria))
            let values = try query(request)
            XCTAssertEqual(values[kind == .plex ? "year" : "Years"], "2019,2024")
            XCTAssertEqual(values[kind == .plex ? "inProgress" : "Filters"], kind == .plex ? "1" : "IsResumable")
            XCTAssertEqual(values[kind == .plex ? "userRating" : "IsFavorite"], kind == .plex ? "10" : "true")
            XCTAssertEqual(values[kind == .plex ? "X-Plex-Container-Start" : "StartIndex"], "60")
        }
        let old = try JSONDecoder().decode(LibraryBrowseFilters.self, from: Data(#"{"playedStatus":"played","favoritesOnly":true}"#.utf8))
        XCTAssertEqual(old, .init(playedStatus: .played, favoritesOnly: true))
        let data = try JSONEncoder().encode(criteria)
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: data), criteria)
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor AccessLog {
        private(set) var called = Set<ServerKind>()
        func record(_ kind: ServerKind) { called.insert(kind) }
    }
}
