import Foundation
import XCTest
@testable import MoonfinNative

final class SiloLibraryFacetTests: XCTestCase {
    // Flutter's silo_filters_mapper.dart preserves the provider's facet values.
    func testLoadsAvailableFacetChoicesForTheExactUnlockedLibrary() async throws {
        let fixture = FacetServer()
        let (client, profile) = try await open(fixture)
        let facets = try await client.libraryFacets(library: library, forProfile: profile)
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(facets.choices(for: .genres, locale: locale).map(\.value), ["Comedy", "Drama"])
        XCTAssertEqual(facets.choices(for: .contentRatings, locale: locale).map(\.value), ["PG", "TV-14"])
        let audio = facets.choices(for: .audioLanguages, locale: locale)
        XCTAssertEqual(audio.map(\.value), ["eng", "pt-BR"])
        XCTAssertEqual(audio.map(\.label), ["English", "Portuguese"])
        let subtitles = facets.choices(for: .subtitleLanguages, locale: locale)
        XCTAssertEqual(subtitles.map(\.value), ["jpn"])
        XCTAssertEqual(subtitles.map(\.label), ["Japanese"])
        let requests = await fixture.requests
        XCTAssertEqual(requests.map(\.kind), ["facets"])
    }

    func testFacetChoicesFromAnOldProfileCannotBeLoaded() async throws {
        let fixture = FacetServer()
        let (client, oldProfile) = try await open(fixture)
        try await client.selectProfile(.init(id: "guest", name: "Guest", hasPIN: false, isPrimary: false, isChild: false))
        do {
            _ = try await client.libraryFacets(library: library, forProfile: oldProfile)
            XCTFail("A closed profile should not fetch facet values.")
        } catch is CancellationError {}
        let requests = await fixture.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testCatalogIndexAndSignedWindowShareTheExactFacetGroups() async throws {
        let fixture = FacetServer()
        let (client, profile) = try await open(fixture)
        let selected = SiloLibraryFacetSelection(genres: ["Drama", "Comedy"], contentRatings: ["PG"],
                                                 audioLanguages: ["eng"], subtitleLanguages: ["jpn"])
        let options = SiloLibraryBrowseOptions(filters: .init(playedStatus: .inProgress, favoritesOnly: true),
                                               facetSelection: selected)
        let page = try await client.catalog(library: library, browseOptions: options, forProfile: profile)
        let index = try await client.libraryLetters(library: library, browseOptions: options, forProfile: profile)
        let cursor = try XCTUnwrap(page.windowCursor)
        _ = try await client.catalog(library: library, cursor: cursor, seek: XCTUnwrap(index.position(of: "Z")),
                                     browseOptions: options, forProfile: profile)
        let requests = await fixture.requests
        XCTAssertEqual(requests.map(\.kind), ["catalog", "letters", "catalog"])
        let expected: [RuleGroup] = [
            .init(match: "any", rules: [.init(field: "genre", op: "is", value: .text("Comedy")),
                                           .init(field: "genre", op: "is", value: .text("Drama"))]),
            .init(match: "any", rules: [.init(field: "content_rating", op: "is", value: .text("PG"))]),
            .init(match: "any", rules: [.init(field: "in_progress", op: "is", value: .flag(true))]),
            .init(match: "any", rules: [.init(field: "favorited", op: "is", value: .flag(true))]),
            .init(match: "any", rules: [.init(field: "audio_language", op: "is", value: .text("eng"))]),
            .init(match: "any", rules: [.init(field: "subtitle_language", op: "is", value: .text("jpn"))])
        ]
        XCTAssertEqual(requests.map(\.groups), [expected, expected, expected])
        XCTAssertEqual(requests.last?.cursor, "family-window")
        XCTAssertEqual(requests.last?.seek, "205")
    }

    func testSavingFacetsRetainsExistingOptionsAndKeepsTheScopeIndependent() {
        let family = LibraryBrowsingPreferences.Scope(accountID: "family@fixture", libraryID: "8", genreID: nil)
        let guest = LibraryBrowsingPreferences.Scope(accountID: "guest@fixture", libraryID: "8", genreID: nil)
        let other = LibraryBrowsingPreferences.Scope(accountID: "family@fixture", libraryID: "9", genreID: nil)
        var stored = LibraryBrowsingPreferences()
        var options = stored.options(scope: family, initialFilter: .all)
        options.sort = .rating
        options.filters = .init(playedStatus: .played, favoritesOnly: true)
        options.showsAlphabet = true
        stored.save(options, scope: family)

        var reloaded = LibraryBrowsingPreferences(data: stored.data)
        var edited = reloaded.options(scope: family, initialFilter: .all)
        XCTAssertEqual(edited.siloFacets, SiloLibraryFacetSelection())
        edited.siloFacets.genres = ["Comedy", "Drama"]
        edited.siloFacets.audioLanguages = ["eng"]
        reloaded.save(edited, scope: family)
        let reopened = LibraryBrowsingPreferences(data: reloaded.data)
        XCTAssertEqual(reopened.options(scope: family, initialFilter: .all), edited)
        XCTAssertEqual(reopened.options(scope: guest, initialFilter: .all).siloFacets, SiloLibraryFacetSelection())
        XCTAssertEqual(reopened.options(scope: other, initialFilter: .all).siloFacets, SiloLibraryFacetSelection())
    }

    private var library: SiloLibrary { .init(id: "8", name: "Family Media", type: "mixed") }

    private func open(_ fixture: FacetServer) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let url = try XCTUnwrap(URL(string: "https://silo.example/prefix"))
        let client = SiloClient(baseURL: url, deviceID: "fixture-1") { try await fixture.respond(to: $0) }
        _ = try await client.signIn(username: "viewer", password: "temporary")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false),
                                       pin: "1234")
        let selected = await client.activeProfile
        return (client, try XCTUnwrap(selected))
    }

    private struct RuleGroup: Decodable, Equatable, Sendable {
        struct Rule: Decodable, Equatable, Sendable {
            enum Value: Decodable, Equatable, Sendable {
                case flag(Bool)
                case text(String)

                init(from decoder: Decoder) throws {
                    let value = try decoder.singleValueContainer()
                    if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
                    else { self = .text(try value.decode(String.self)) }
                }
            }
            let field: String
            let op: String
            let value: Value
        }
        let match: String
        let rules: [Rule]
    }

    private actor FacetServer {
        struct Request: Sendable {
            let kind: String
            var groups: [RuleGroup] = []
            var cursor: String? = nil
            var seek: String? = nil
        }
        private struct IndexBody: Decodable {
            let libraryID: String
            let type: String
            let order: String
            let groups: [RuleGroup]
            enum CodingKeys: String, CodingKey {
                case libraryID = "library_id"
                case type, order, groups
            }
        }
        var requests: [Request] = []

        func respond(to request: URLRequest) throws -> (Data, Int) {
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/prefix/api/v2/auth/login":
                return (Data(#"{"access_token":"token","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"viewer"}}"#.utf8), 200)
            case "/prefix/api/v2/profiles/family/verify-pin":
                return (Data(#"{"valid":true,"profile_token":"verified"}"#.utf8), 200)
            default:
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "verified")
            }
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: parameters.compactMap { item in item.value.map { (item.name, $0) } })
            switch url.path {
            case "/prefix/api/v2/catalog/filters":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(query, ["library_id": "8", "type": "video"])
                requests.append(.init(kind: "facets"))
                return (Data(#"{"genres":["Drama","Comedy","Drama"," "],"content_ratings":["TV-14","PG"],"technical":{"audio_languages":["pt-BR","eng","eng","und"],"subtitle_languages":["jpn","zxx","mis"]}}"#.utf8), 200)
            case "/prefix/api/v2/catalog/letters":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(query.isEmpty)
                let body = try JSONDecoder().decode(IndexBody.self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(body.libraryID, "8")
                XCTAssertEqual(body.type, "video")
                XCTAssertEqual(body.order, "asc")
                requests.append(.init(kind: "letters", groups: body.groups))
                return (Data(#"{"total":260,"letters":[{"letter":"Z","count":55,"position":205}]}"#.utf8), 200)
            default:
                XCTAssertEqual(url.path, "/prefix/api/v2/catalog")
                XCTAssertEqual(query["library_id"], "8")
                XCTAssertEqual(query["type"], "video")
                XCTAssertEqual(query["limit"], "100")
                XCTAssertEqual(query["sort"], "title")
                let raw = try XCTUnwrap(query["groups"])
                let groups = try JSONDecoder().decode([RuleGroup].self, from: Data(raw.utf8))
                requests.append(.init(kind: "catalog", groups: groups, cursor: query["cursor"], seek: query["seek"]))
                return (Data(#"{"items":[],"window_cursor":"family-window","page":{"has_more":false}}"#.utf8), 200)
            }
        }
    }
}
