import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryMultiGenreFacetTests: XCTestCase {
    func testProviderGenreDirectoriesKeepExactNamesAndOwningCredentials() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let source = LibraryBrowseFacets.Source(session: session(kind), parentID: "cinema", itemTypes: "Movie")
            let request = try LibraryBrowseFacets.request(for: source, facet: .genres)
            XCTAssertEqual(request, try LibraryBrowseFacets.request(for: source, facet: .years))
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Items/Filters")
            XCTAssertEqual(try queryItems(request), [URLQueryItem(name: "UserId", value: "viewer"),
                                                    URLQueryItem(name: "ParentId", value: "cinema"),
                                                    URLQueryItem(name: "IncludeItemTypes", value: "Movie")])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
        }
        let plex = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:12", itemTypes: "Series")
        let request = try LibraryBrowseFacets.request(for: plex, facet: .genres)
        XCTAssertEqual(request.url?.path, "/plex/library/sections/12/genre")
        XCTAssertEqual(try queryItems(request), [URLQueryItem(name: "type", value: "2")])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        let payload = Data(#"{"MediaContainer":{"Directory":[{"key":"412","title":"Action"},{"key":"451","title":"Drama"},{"key":"Only Key"},{"title":null},{"title":"Action"}]}}"#.utf8)
        XCTAssertEqual(try LibraryBrowseFacets.decode(payload, kind: .plex, facet: .genres).genres, ["Action", "Drama"])
    }

    func testLegacyGenreNamesTakePrecedenceOverModernNamedObjectsWithoutDroppingOtherFacets() throws {
        let legacy = Data(#"{"Years":[2019],"OfficialRatings":["PG"],"Tags":["Legacy"],"Genres":["Action, Adventure","Comedy","Comedy",null,""]}"#.utf8)
        let modern = Data(#"{"Tags":["Modern"],"Genres":[{"Name":"Drama","Id":"unused"},{"Id":"missing-name"},null],"AudioLanguages":[{"Name":"English","Value":"eng"}]}"#.utf8)
        for kind in [ServerKind.jellyfin, .emby] {
            let first = try LibraryBrowseFacets.decode(legacy, kind: kind, facet: .genres)
            let second = try LibraryBrowseFacets.decode(modern, kind: kind, facet: .audioLanguages)
            let values = LibraryBrowseFacets.mediaValues(legacy: first, modern: second)
            XCTAssertEqual(values.genres, ["Action, Adventure", "Comedy"])
            XCTAssertEqual(values.years, [2019])
            XCTAssertEqual(values.contentRatings, ["PG"])
            XCTAssertEqual(values.tags, ["Legacy"])
            XCTAssertEqual(values.audioLanguages, [.init(value: "eng", label: "English")])
            XCTAssertEqual(LibraryBrowseFacets.mediaValues(legacy: .init(), modern: second).genres, ["Drama"])
            XCTAssertEqual(LibraryBrowseFacets.mediaValues(legacy: first, modern: .init()).genres, first.genres)
        }
    }

    func testMergedGenreChoicesDeduplicateAndExcludeClosedProfilesAcrossFailures() async throws {
        let alpha = LibraryBrowseFacets.Source(session: session(.jellyfin), parentID: "alpha", itemTypes: "Movie")
        let beta = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:12", itemTypes: "Movie")
        let failed = LibraryBrowseFacets.Source(session: session(.emby), parentID: "failed", itemTypes: "Movie")
        let closed = LibraryBrowseFacets.Source(session: session(.jellyfin, token: "closed"), parentID: "hidden", itemTypes: "Movie")
        let access = AccessLog()
        let facets = LibraryBrowseFacets { source in
            await access.record(source.parentID)
            switch source.parentID {
            case "alpha": return .init(genres: ["Action", "Shared"])
            case "plex-section:12": return .init(genres: ["Drama", "Shared"])
            case "failed": throw MediaServerError.http(503)
            default: return .init(genres: ["Closed"])
            }
        }
        let values = try await facets.available(in: [alpha, beta, failed, closed], authorized: [alpha.session, beta.session, failed.session])
        let requests = await access.requests
        XCTAssertEqual(values.genres, ["Action", "Drama", "Shared"])
        XCTAssertEqual(requests, ["alpha", "plex-section:12", "failed"])
    }

    func testMultiselectPreservesDrilledGenreAndOtherProviderPredicatesOnLaterPages() throws {
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let genres: Set<String> = kind == .plex ? ["Comedy", "Drama"] : ["Action, Adventure", "Drama"]
            let filters = LibraryBrowseFilters(years: [2019], contentRatings: ["PG"], audioLanguages: ["eng"],
                                               subtitleLanguages: ["spa"], tags: ["Archive"], genres: genres)
            let server = MediaServer(session: session(kind))
            let library = kind == .plex ? "plex-section:12" : "cinema"
            let standalone = try server.request(for: .items(parentID: library, startIndex: 60, sort: .title,
                                                            filter: .all, browseFilters: filters))
            let genre = GenreCategory(id: kind == .plex ? "42" : "genre-42", name: "Original Genre", count: nil)
            let drilled = try GenreBrowser(server: server).itemRequest(parentID: library, genre: genre, scope: .movies,
                                                                     offset: 60, sort: .title, filter: .all, browseFilters: filters)
            let genreKey = kind == .plex ? "genre" : "Genres"
            let selected = kind == .plex ? "Comedy,Drama" : "Action, Adventure|Drama"
            XCTAssertEqual(try queryItems(standalone).filter { $0.name == genreKey }.compactMap(\.value), [selected])
            let query = try queryItems(drilled)
            XCTAssertEqual(query.filter { $0.name == genreKey }.compactMap(\.value),
                           kind == .plex ? [selected, "42"] : [selected])
            if kind != .plex { XCTAssertEqual(query.first { $0.name == "GenreIds" }?.value, "genre-42") }
            for (key, value) in [
                (kind == .plex ? "year" : "Years", "2019"),
                (kind == .plex ? "contentRating" : "OfficialRatings", "PG"),
                (kind == .plex ? "audioLanguage" : "AudioLanguages", "eng"),
                (kind == .plex ? "subtitleLanguage" : "SubtitleLanguages", "spa"),
                (kind == .plex ? "label" : "Tags", "Archive"),
                (kind == .plex ? "X-Plex-Container-Start" : "StartIndex", "60"),
            ] {
                XCTAssertEqual(query.first { $0.name == key }?.value, value)
            }
            XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(filters)), filters)
        }
    }

    func testOlderPreferencesAndDemoCatalogGenreMembership() throws {
        let saved = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                             from: Data(#"{"years":[2019],"audioLanguages":["eng"],"tags":["Archive"]}"#.utf8))
        XCTAssertEqual(saved, .init(years: [2019], audioLanguages: ["eng"], tags: ["Archive"]))
        XCTAssertTrue(saved.genres.isEmpty)
        let media = MediaItem(id: "title", name: "Title", type: "Movie", genres: ["Action, Adventure"])
        XCTAssertTrue(LibraryBrowseFilters(genres: ["Action, Adventure", "Drama"]).includes(media))
        XCTAssertFalse(LibraryBrowseFilters(genres: ["Action"]).includes(media))
    }

    private func session(_ kind: ServerKind, token: String = "fixture-token") -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: token, deviceID: "phone")
    }

    private func queryItems(_ request: URLRequest) throws -> [URLQueryItem] {
        let url = try XCTUnwrap(request.url)
        return try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    }

    private actor AccessLog {
        private(set) var requests = Set<String>()
        func record(_ parentID: String?) { if let parentID { requests.insert(parentID) } }
    }
}
