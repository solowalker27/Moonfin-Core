import Foundation
import XCTest
@testable import MoonfinNative

final class SiloLibraryBrowseOptionsTests: XCTestCase {
    // Flutter's silo_sort_map.dart and silo_filters_mapper.dart.
    func testCatalogUsesTheMappedOrderingForEveryNativeLibrarySort() async throws {
        let fixture = CatalogServer()
        let (client, profile) = try await open(fixture)
        for sort in [LibrarySort.title, .newest, .released, .rating] {
            _ = try await client.catalog(library: library, browseOptions: .init(sort: sort), forProfile: profile)
        }
        let requests = await fixture.requests
        XCTAssertEqual(requests.map(\.sort), ["title", "-added_at", "-release_date", "-rating_tmdb"])
        XCTAssertTrue(requests.allSatisfy { $0.groups.isEmpty })
    }

    func testPlayedAndFavoriteOptionsKeepTheirExactSiloFieldsAndValues() async throws {
        let fixture = CatalogServer()
        let (client, profile) = try await open(fixture)
        for played in [LibraryBrowseFilters.PlayedStatus.played, .unplayed, .inProgress] {
            let options = SiloLibraryBrowseOptions(filters: .init(playedStatus: played, favoritesOnly: true))
            _ = try await client.catalog(library: library, browseOptions: options, forProfile: profile)
        }
        let favorites = RuleGroup(match: "any", rules: [.init(field: "favorited", op: "is", value: true)])
        let requests = await fixture.requests
        XCTAssertEqual(requests.map(\.groups), [
            [.init(match: "any", rules: [.init(field: "watched", op: "is", value: true)]), favorites],
            [.init(match: "any", rules: [.init(field: "watched", op: "is", value: false)]), favorites],
            [.init(match: "any", rules: [.init(field: "in_progress", op: "is", value: true)]), favorites]
        ])
    }

    func testTitleLetterIndexAndSignedWindowShareTheExactFilteredScope() async throws {
        let fixture = CatalogServer()
        let (client, profile) = try await open(fixture)
        let options = SiloLibraryBrowseOptions(filters: .init(playedStatus: .inProgress, favoritesOnly: true))
        let first = try await client.catalog(library: library, browseOptions: options, forProfile: profile)
        let index = try await client.libraryLetters(library: library, browseOptions: options, forProfile: profile)
        let offset = try XCTUnwrap(index.position(of: "Z"))
        let cursor = try XCTUnwrap(first.windowCursor)
        _ = try await client.catalog(library: library, cursor: cursor, seek: offset, browseOptions: options, forProfile: profile)

        let requests = await fixture.requests
        XCTAssertEqual(requests.map(\.library), ["42", "42", "42"])
        XCTAssertEqual(requests.map(\.type), ["movie", "movie", "movie"])
        XCTAssertEqual(requests.map(\.route), ["catalog", "letters", "catalog"])
        XCTAssertEqual(requests.first?.groups.count, 2)
        XCTAssertEqual(requests.first?.groups, requests.last?.groups)
        XCTAssertEqual(requests.first?.groups, requests.dropFirst().first?.groups)
        XCTAssertEqual(requests.last?.cursor, "family-signed-window")
        XCTAssertEqual(requests.last?.seek, "205")
    }

    func testNonTitleOrderingCannotRequestAnAlphabetIndex() async throws {
        let fixture = CatalogServer()
        let (client, profile) = try await open(fixture)
        do {
            _ = try await client.libraryLetters(library: library, browseOptions: .init(sort: .released), forProfile: profile)
            XCTFail("An alphabet index is only valid for Title order.")
        } catch SiloClientError.invalidItem {}
        let requests = await fixture.requests
        XCTAssertTrue(requests.isEmpty)
    }

    private var library: SiloLibrary { .init(id: "42", name: "Films", type: "movies") }

    private func open(_ fixture: CatalogServer) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let base = try XCTUnwrap(URL(string: "https://silo.example/prefix"))
        let client = SiloClient(baseURL: base, deviceID: "fixture-1") { try await fixture.respond(to: $0) }
        _ = try await client.signIn(username: "viewer", password: "temporary")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false),
                                       pin: "1234")
        let selected = await client.activeProfile
        return (client, try XCTUnwrap(selected))
    }

    private struct RuleGroup: Decodable, Equatable, Sendable {
        struct Rule: Decodable, Equatable, Sendable {
            let field: String
            let op: String
            let value: Bool
        }
        let match: String
        let rules: [Rule]
    }

    private actor CatalogServer {
        struct Request: Sendable {
            let route: String
            let library: String?
            let type: String?
            let sort: String?
            let groups: [RuleGroup]
            let cursor: String?
            let seek: String?
        }

        private struct LetterBody: Decodable {
            let libraryID: String
            let type: String
            let order: String
            let groups: [RuleGroup]?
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
            if url.path.hasSuffix("/catalog/letters") {
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode(LetterBody.self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(body.order, "asc")
                requests.append(.init(route: "letters", library: body.libraryID, type: body.type, sort: nil,
                                      groups: body.groups ?? [], cursor: nil, seek: nil))
                return (Data(#"{"total":260,"letters":[{"letter":"Z","count":55,"position":205}]}"#.utf8), 200)
            }
            XCTAssertEqual(url.path, "/prefix/api/v2/catalog")
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: parameters.compactMap { item in item.value.map { (item.name, $0) } })
            XCTAssertEqual(query["limit"], "100")
            XCTAssertEqual(query["image_size"], "medium")
            let groups = try query["groups"].map { try JSONDecoder().decode([RuleGroup].self, from: Data($0.utf8)) } ?? []
            requests.append(.init(route: "catalog", library: query["library_id"], type: query["type"], sort: query["sort"],
                                  groups: groups, cursor: query["cursor"], seek: query["seek"]))
            return (Data(#"{"items":[],"window_cursor":"family-signed-window","page":{"has_more":false}}"#.utf8), 200)
        }
    }
}
