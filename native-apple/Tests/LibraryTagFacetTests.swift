import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryTagFacetTests: XCTestCase {
    func testProviderTagDirectoriesKeepExactLabelsAndOwningCredentials() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let source = LibraryBrowseFacets.Source(session: session(kind), parentID: "cinema", itemTypes: "Movie")
            let request = try LibraryBrowseFacets.request(for: source, facet: .tags)
            XCTAssertEqual(request, try LibraryBrowseFacets.request(for: source, facet: .years))
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Items/Filters")
            XCTAssertEqual(try parameters(request), ["UserId": "viewer", "ParentId": "cinema", "IncludeItemTypes": "Movie"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
        }
        let plex = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:12", itemTypes: "Series")
        let request = try LibraryBrowseFacets.request(for: plex, facet: .tags)
        XCTAssertEqual(request.url?.path, "/plex/library/sections/12/label")
        XCTAssertEqual(try parameters(request), ["type": "2"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        let payload = Data(#"{"MediaContainer":{"Directory":[{"key":"412","title":"Archive"},{"key":"451","title":"Festival"},{"key":"Opaque Only"},{"title":null},{"title":"Archive"}]}}"#.utf8)
        let values = try LibraryBrowseFacets.decode(payload, kind: .plex, facet: .tags)
        XCTAssertEqual(values.tags, ["Archive", "Festival"])
    }

    func testJellyfinAndEmbyPreferLegacyTagsAndFallBackToModernTags() throws {
        let legacy = Data(#"{"Years":[2019],"OfficialRatings":["PG"],"Tags":["Classic, Restored","Legacy",null,"","Legacy"]}"#.utf8)
        let modern = Data(#"{"Tags":["Modern"],"AudioLanguages":[{"Name":"English","Value":"eng"}],"SubtitleLanguages":[{"Name":"Spanish","Value":"spa"}]}"#.utf8)
        for kind in [ServerKind.jellyfin, .emby] {
            let first = try LibraryBrowseFacets.decode(legacy, kind: kind, facet: .tags)
            let second = try LibraryBrowseFacets.decode(modern, kind: kind, facet: .audioLanguages)
            let values = LibraryBrowseFacets.mediaValues(legacy: first, modern: second)
            XCTAssertEqual(values.tags, ["Classic, Restored", "Legacy"])
            XCTAssertEqual(values.years, [2019])
            XCTAssertEqual(values.contentRatings, ["PG"])
            XCTAssertEqual(values.audioLanguages, [.init(value: "eng", label: "English")])
            XCTAssertEqual(values.subtitleLanguages, [.init(value: "spa", label: "Spanish")])
            XCTAssertEqual(LibraryBrowseFacets.mediaValues(legacy: .init(), modern: second).tags, ["Modern"])
            XCTAssertEqual(LibraryBrowseFacets.mediaValues(legacy: first, modern: .init()).tags, first.tags)
        }
    }

    func testMergedTagsDeduplicateAndIgnoreClosedOrFailedLibraryMembers() async throws {
        let open = LibraryBrowseFacets.Source(session: session(.jellyfin), parentID: "open", itemTypes: "Movie")
        let plex = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:12", itemTypes: "Movie")
        let failed = LibraryBrowseFacets.Source(session: session(.emby), parentID: "failed", itemTypes: "Movie")
        let closed = LibraryBrowseFacets.Source(session: session(.jellyfin, token: "closed"), parentID: "hidden", itemTypes: "Movie")
        let access = AccessLog()
        let facets = LibraryBrowseFacets { source in
            await access.record(source.parentID)
            switch source.parentID {
            case "open": return .init(tags: ["Shared", "Classic, Restored"])
            case "plex-section:12": return .init(tags: ["Festival", "Shared"])
            case "failed": throw MediaServerError.http(503)
            default: return .init(tags: ["Closed"])
            }
        }
        let values = try await facets.available(in: [open, plex, failed, closed], authorized: [open.session, plex.session, failed.session])
        let requests = await access.requests
        XCTAssertEqual(values.tags, ["Classic, Restored", "Festival", "Shared"])
        XCTAssertEqual(requests, ["open", "plex-section:12", "failed"])
    }

    func testTagsUseProviderSeparatorsAndComposeWithExistingPageFilters() throws {
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let tags: Set<String> = kind == .plex ? ["Archive", "Festival"] : ["Classic, Restored", "Festival"]
            let filters = LibraryBrowseFilters(years: [2019], contentRatings: ["PG"], audioLanguages: ["eng"],
                                               subtitleLanguages: ["spa"], tags: tags)
            let server = MediaServer(session: session(kind))
            let parentID = kind == .plex ? "plex-section:12" : "cinema"
            let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title,
                                                         filter: .all, browseFilters: filters))
            let query = try parameters(request)
            XCTAssertEqual(query[kind == .plex ? "label" : "Tags"], kind == .plex ? "Archive,Festival" : "Classic, Restored|Festival")
            XCTAssertEqual(query[kind == .plex ? "year" : "Years"], "2019")
            XCTAssertEqual(query[kind == .plex ? "contentRating" : "OfficialRatings"], "PG")
            XCTAssertEqual(query[kind == .plex ? "audioLanguage" : "AudioLanguages"], "eng")
            XCTAssertEqual(query[kind == .plex ? "subtitleLanguage" : "SubtitleLanguages"], "spa")
            XCTAssertEqual(query[kind == .plex ? "X-Plex-Container-Start" : "StartIndex"], "60")
            XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(filters)), filters)
        }
        let saved = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                             from: Data(#"{"years":[2019],"contentRatings":["PG"],"audioLanguages":["eng"]}"#.utf8))
        XCTAssertEqual(saved, .init(years: [2019], contentRatings: ["PG"], audioLanguages: ["eng"]))
        XCTAssertTrue(saved.tags.isEmpty)
        let media = MediaItem(id: "title", name: "Title", type: "Movie", tags: ["Classic, Restored"])
        XCTAssertTrue(LibraryBrowseFilters(tags: ["Classic, Restored", "Festival"]).includes(media))
        XCTAssertFalse(LibraryBrowseFilters(tags: ["Restored"]).includes(media))
    }

    private func session(_ kind: ServerKind, token: String = "fixture-token") -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: token, deviceID: "phone")
    }

    private func parameters(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor AccessLog {
        private(set) var requests = Set<String>()
        func record(_ parentID: String?) { if let parentID { requests.insert(parentID) } }
    }
}
