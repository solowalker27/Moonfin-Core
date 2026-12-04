import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryContentRatingFacetTests: XCTestCase {
    func testContentRatingRoutesUseTheOwningLibraryAndAuthenticatedProfile() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let source = LibraryBrowseFacets.Source(session: session(kind), parentID: "library", itemTypes: "Movie")
            let request = try LibraryBrowseFacets.request(for: source, facet: .contentRatings)
            XCTAssertEqual(request, try LibraryBrowseFacets.request(for: source, facet: .years))
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Items/Filters")
            XCTAssertEqual(try query(request), ["ParentId": "library", "UserId": "viewer", "IncludeItemTypes": "Movie"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
        }
        let plex = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:9", itemTypes: "Series")
        let request = try LibraryBrowseFacets.request(for: plex, facet: .contentRatings)
        XCTAssertEqual(request.url?.path, "/plex/library/sections/9/contentRating")
        XCTAssertEqual(try query(request), ["type": "2"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        let unauthenticated = LibraryBrowseFacets.Source(session: session(.plex, token: ""), parentID: "plex-section:9", itemTypes: "Movie")
        XCTAssertThrowsError(try LibraryBrowseFacets.request(for: unauthenticated, facet: .contentRatings))
    }

    func testProviderDecodersKeepExactRatingLabelsAndPartiallyAvailableFacets() throws {
        let media = Data(#"{"Years":[2019,"2024",false],"OfficialRatings":["TV-14","PG","PG","Unrated","",null]}"#.utf8)
        for kind in [ServerKind.jellyfin, .emby] {
            XCTAssertEqual(try LibraryBrowseFacets.decode(media, kind: kind, facet: .contentRatings),
                           .init(years: [2019, 2024], contentRatings: ["PG", "TV-14", "Unrated"]))
        }
        let missingRatings = Data(#"{"Years":[2024],"OfficialRatings":{}}"#.utf8)
        XCTAssertEqual(try LibraryBrowseFacets.decode(missingRatings, kind: .emby, facet: .years),
                       .init(years: [2024]))
        let missingYears = Data(#"{"Years":{},"OfficialRatings":["PG"]}"#.utf8)
        XCTAssertEqual(try LibraryBrowseFacets.decode(missingYears, kind: .jellyfin, facet: .contentRatings),
                       .init(contentRatings: ["PG"]))
        let plex = Data(#"{"MediaContainer":{"Directory":[{"key":"pg","title":"PG"},{"key":"tvma","title":"TV-MA"},{"key":"label-missing"},{"title":false}]}}"#.utf8)
        XCTAssertEqual(try LibraryBrowseFacets.decode(plex, kind: .plex, facet: .contentRatings),
                       .init(contentRatings: ["PG", "TV-MA"]))
    }

    func testUnionKeepsSuccessfulMembersAndNeverLoadsClosedProfile() async throws {
        let alpha = LibraryBrowseFacets.Source(session: session(.jellyfin), parentID: "alpha", itemTypes: "Movie")
        let beta = LibraryBrowseFacets.Source(session: session(.emby), parentID: "beta", itemTypes: "Movie")
        let failed = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:9", itemTypes: "Movie")
        let locked = LibraryBrowseFacets.Source(session: session(.jellyfin, token: "closed-profile"), parentID: "locked", itemTypes: "Series")
        let access = AccessLog()
        let facets = LibraryBrowseFacets { source in
            await access.record(source.session.token, parentID: source.parentID)
            switch source.parentID {
            case "alpha": return .init(years: [2024], contentRatings: ["PG", "G"])
            case "beta": return .init(years: [2019, 2024], contentRatings: ["PG", "R"])
            case "plex-section:9": throw MediaServerError.http(503)
            default: return .init(years: [2000], contentRatings: ["Closed"])
            }
        }
        let values = try await facets.available(in: [alpha, beta, failed, locked], authorized: [alpha.session, beta.session, failed.session])
        XCTAssertEqual(values, .init(years: [2019, 2024], contentRatings: ["G", "PG", "R"]))
        let accessed = await access.requests
        XCTAssertEqual(accessed, ["fixture-token:alpha", "fixture-token:beta", "fixture-token:plex-section:9"])
    }

    func testRatingsComposeWithViewingFiltersAndNextPagesAcrossProviders() throws {
        let filters = LibraryBrowseFilters(playedStatus: .inProgress, favoritesOnly: true, years: [2024], contentRatings: ["TV-14", "PG"])
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let server = MediaServer(session: session(kind))
            let parentID = kind == .plex ? "plex-section:9" : "library"
            let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title,
                                                         filter: .all, browseFilters: filters))
            let parameters = try query(request)
            XCTAssertEqual(parameters[kind == .plex ? "contentRating" : "OfficialRatings"], kind == .plex ? "PG,TV-14" : "PG|TV-14")
            XCTAssertEqual(parameters[kind == .plex ? "year" : "Years"], "2024")
            XCTAssertEqual(parameters[kind == .plex ? "inProgress" : "Filters"], kind == .plex ? "1" : "IsResumable")
            XCTAssertEqual(parameters[kind == .plex ? "userRating" : "IsFavorite"], kind == .plex ? "10" : "true")
            XCTAssertEqual(parameters[kind == .plex ? "X-Plex-Container-Start" : "StartIndex"], "60")
        }
        let saved = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                             from: Data(#"{"playedStatus":"played","favoritesOnly":true,"years":[2025]}"#.utf8))
        XCTAssertTrue(saved.contentRatings.isEmpty)
        XCTAssertEqual(saved.years, [2025])
        XCTAssertEqual(saved.playedStatus, .played)
        XCTAssertTrue(saved.favoritesOnly)
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(filters)), filters)
    }

    private func session(_ kind: ServerKind, token: String = "fixture-token") -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: token, deviceID: "phone")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor AccessLog {
        private(set) var requests = Set<String>()
        func record(_ token: String, parentID: String?) { requests.insert("\(token):\(parentID ?? "")") }
    }
}
