import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryLanguageFacetTests: XCTestCase {
    func testLanguageRoutesAreAuthenticatedAndScopedToTheOwningLibrary() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let source = LibraryBrowseFacets.Source(session: session(kind), parentID: "films", itemTypes: "Movie")
            let audio = try LibraryBrowseFacets.request(for: source, facet: .audioLanguages)
            let subtitles = try LibraryBrowseFacets.request(for: source, facet: .subtitleLanguages)
            XCTAssertEqual(audio, subtitles)
            XCTAssertEqual(audio.url?.path, "/\(kind.rawValue)/Items/Filters2")
            XCTAssertEqual(try parameters(audio), ["ParentId": "films", "UserId": "viewer", "IncludeItemTypes": "Movie"])
            XCTAssertTrue(audio.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
        }
        let plex = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:9", itemTypes: "Series")
        let audio = try LibraryBrowseFacets.request(for: plex, facet: .audioLanguages)
        let subtitles = try LibraryBrowseFacets.request(for: plex, facet: .subtitleLanguages)
        XCTAssertEqual(audio.url?.path, "/plex/library/sections/9/audioLanguage")
        XCTAssertEqual(subtitles.url?.path, "/plex/library/sections/9/subtitleLanguage")
        for request in [audio, subtitles] {
            XCTAssertEqual(try parameters(request), ["type": "2"])
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        }
    }

    func testLanguageDecodingUsesProviderValuesAndPreservesAvailableLabels() throws {
        let media = Data(#"{"AudioLanguages":[{"Name":"Español","Value":"spa"},{"Value":"und"},{"Name":"Missing"}],"SubtitleLanguages":[{"Name":"English","Value":"eng"},null,{"Name":"","Value":"jpn"}]}"#.utf8)
        for kind in [ServerKind.jellyfin, .emby] {
            let values = try LibraryBrowseFacets.decode(media, kind: kind, facet: .audioLanguages)
            XCTAssertEqual(values.audioLanguages, [.init(value: "spa", label: "Español"), .init(value: "und", label: "und")])
            XCTAssertEqual(values.subtitleLanguages, [.init(value: "eng", label: "English"), .init(value: "jpn", label: "jpn")])
        }
        let partial = Data(#"{"AudioLanguages":[{"Name":"English","Value":"eng"}],"SubtitleLanguages":{}}"#.utf8)
        let partialValues = try LibraryBrowseFacets.decode(partial, kind: .emby, facet: .subtitleLanguages)
        XCTAssertEqual(partialValues.audioLanguages, [.init(value: "eng", label: "English")])
        XCTAssertTrue(partialValues.subtitleLanguages.isEmpty)

        let plex = Data(#"{"MediaContainer":{"Directory":[{"key":"en-US","title":"English (US)"},{"key":"und"},{"title":"Missing Key"}]}}"#.utf8)
        let audio = try LibraryBrowseFacets.decode(plex, kind: .plex, facet: .audioLanguages)
        let subtitles = try LibraryBrowseFacets.decode(plex, kind: .plex, facet: .subtitleLanguages)
        let expected: [LibraryBrowseFacets.Language] = [.init(value: "en-US", label: "English (US)"), .init(value: "und", label: "und")]
        XCTAssertEqual(audio.audioLanguages, expected)
        XCTAssertTrue(audio.subtitleLanguages.isEmpty)
        XCTAssertEqual(subtitles.subtitleLanguages, expected)
        XCTAssertTrue(subtitles.audioLanguages.isEmpty)
    }

    func testMergedLanguageOptionsDeduplicateByExactValueWithoutAccessingClosedProfiles() async throws {
        let alpha = LibraryBrowseFacets.Source(session: session(.jellyfin), parentID: "alpha", itemTypes: "Movie")
        let beta = LibraryBrowseFacets.Source(session: session(.emby), parentID: "beta", itemTypes: "Movie")
        let failed = LibraryBrowseFacets.Source(session: session(.plex), parentID: "plex-section:4", itemTypes: "Movie")
        let closed = LibraryBrowseFacets.Source(session: session(.emby, token: "closed"), parentID: "hidden", itemTypes: "Movie")
        let access = AccessLog()
        let facets = LibraryBrowseFacets { source in
            await access.record(source.parentID)
            switch source.parentID {
            case "alpha":
                try await Task.sleep(for: .milliseconds(12))
                return .init(years: [2019], contentRatings: ["PG"],
                             audioLanguages: [.init(value: "eng", label: "English (Alpha)")],
                             subtitleLanguages: [.init(value: "jpn", label: "Japanese")])
            case "beta":
                return .init(years: [2024], contentRatings: ["R"],
                             audioLanguages: [.init(value: "eng", label: "English (Beta)"), .init(value: "fr-FR", label: "French")],
                             subtitleLanguages: [.init(value: "spa", label: "Spanish")])
            case "plex-section:4": throw MediaServerError.http(503)
            default: return .init(audioLanguages: [.init(value: "closed", label: "Closed")])
            }
        }
        let values = try await facets.available(in: [alpha, beta, failed, closed], authorized: [alpha.session, beta.session, failed.session])
        XCTAssertEqual(values.years, [2019, 2024])
        XCTAssertEqual(values.contentRatings, ["PG", "R"])
        XCTAssertEqual(values.audioLanguages, [.init(value: "eng", label: "English (Beta)"), .init(value: "fr-FR", label: "French")])
        XCTAssertEqual(values.subtitleLanguages, [.init(value: "jpn", label: "Japanese"), .init(value: "spa", label: "Spanish")])
        let requests = await access.requests
        XCTAssertEqual(requests, ["alpha", "beta", "plex-section:4"])
    }

    func testSelectionsComposeWithRatingsYearsAndPagingAndDecodeOlderPreferences() throws {
        let filters = LibraryBrowseFilters(years: [2019], contentRatings: ["PG"],
                                           audioLanguages: ["fr-FR", "eng"], subtitleLanguages: ["spa"])
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let server = MediaServer(session: session(kind))
            let library = kind == .plex ? "plex-section:9" : "films"
            let request = try server.request(for: .items(parentID: library, startIndex: 60, sort: .title,
                                                         filter: .all, browseFilters: filters))
            let query = try parameters(request)
            XCTAssertEqual(query[kind == .plex ? "audioLanguage" : "AudioLanguages"], "eng,fr-FR")
            XCTAssertEqual(query[kind == .plex ? "subtitleLanguage" : "SubtitleLanguages"], "spa")
            XCTAssertEqual(query[kind == .plex ? "contentRating" : "OfficialRatings"], "PG")
            XCTAssertEqual(query[kind == .plex ? "year" : "Years"], "2019")
            XCTAssertEqual(query[kind == .plex ? "X-Plex-Container-Start" : "StartIndex"], "60")
        }
        let old = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                          from: Data(#"{"years":[2019],"contentRatings":["PG"]}"#.utf8))
        XCTAssertEqual(old, .init(years: [2019], contentRatings: ["PG"]))
        XCTAssertTrue(old.audioLanguages.isEmpty)
        XCTAssertTrue(old.subtitleLanguages.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(filters)), filters)
    }

    func testLocalCatalogChecksAudioAndSubtitleTracksIndependently() throws {
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(#"""
        {"Id":"film","Name":"Film","Type":"Movie","MediaStreams":[
          {"Type":"Audio","Index":0,"Language":"eng"},
          {"Type":"Subtitle","Index":1,"Language":"spa"}
        ]}
        """#.utf8))
        XCTAssertTrue(LibraryBrowseFilters(audioLanguages: ["eng"], subtitleLanguages: ["spa"]).includes(item))
        XCTAssertFalse(LibraryBrowseFilters(audioLanguages: ["spa"], subtitleLanguages: ["eng"]).includes(item))
        XCTAssertFalse(LibraryBrowseFilters(subtitleLanguages: ["eng"]).includes(item))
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
