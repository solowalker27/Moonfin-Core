import Foundation
import XCTest
@testable import MoonfinNative

final class SiloLibraryAlphabetTests: XCTestCase {
    // Flutter silo_items_api_library_test.dart uses a signed fixed-limit catalog window.
    func testLetterIndexAndCatalogSeekUseTheSameLibraryAndUnlockedProfile() async throws {
        let fixture = IndexServer()
        let client = try client(fixture)
        let profile = try await openFamily(in: client)
        let library = SiloLibrary(id: "42", name: "Family Films", type: "mixed")

        let first = try await client.catalog(library: library, forProfile: profile)
        XCTAssertEqual(first.nextCursor, "next-catalog")
        XCTAssertEqual(first.windowCursor, "signed-window")
        let index = try await client.libraryLetters(library: library, forProfile: profile)
        XCTAssertEqual(index.position(of: "#"), 0)
        XCTAssertNil(index.position(of: "Q"))
        let position = try XCTUnwrap(index.position(of: "z"))
        XCTAssertEqual(position, 205)

        let next = try await client.catalog(library: library, cursor: first.nextCursor, forProfile: profile)
        XCTAssertEqual(next.items.first?.id, "movie-next")
        let window = try XCTUnwrap(first.windowCursor)
        let sought = try await client.catalog(library: library, cursor: window, seek: position, forProfile: profile)
        XCTAssertEqual(sought.items.first?.id, "movie-target")
        XCTAssertEqual(sought.items.first?.catalogSortTitle, "Žebra")
        let requests = await fixture.catalogRequests
        XCTAssertEqual(requests, [.first, .letters, .next, .seek])
    }

    func testExpiredCatalogCursorIsReportedOnlyForACursorProblem() async throws {
        for code in ["invalid_cursor", "validation_failed"] {
            let fixture = IndexServer(rejectedSeek: code)
            let client = try client(fixture)
            let profile = try await openFamily(in: client)
            let library = SiloLibrary(id: "42", name: "Family Films", type: "mixed")
            do {
                _ = try await client.catalog(library: library, cursor: "signed-window", seek: 205, forProfile: profile)
                XCTFail("The fixture rejected the seek.")
            } catch SiloClientError.invalidCatalogCursor {
                XCTAssertEqual(code, "invalid_cursor")
            } catch SiloClientError.http(422) {
                XCTAssertEqual(code, "validation_failed")
            }
        }
    }

    func testOldSelectionCannotRequestAnIndexOrUseItsWindow() async throws {
        let fixture = IndexServer()
        let client = try client(fixture)
        let old = try await openFamily(in: client)
        try await client.selectProfile(.init(id: "guest", name: "Guest", hasPIN: false, isPrimary: false, isChild: false))
        let library = SiloLibrary(id: "42", name: "Family Films", type: "mixed")
        do {
            _ = try await client.libraryLetters(library: library, forProfile: old)
            XCTFail("A closed profile must not issue a letter-index request.")
        } catch is CancellationError {}
        do {
            _ = try await client.catalog(library: library, cursor: "signed-window", seek: 205, forProfile: old)
            XCTFail("A closed profile must not reuse a catalog window.")
        } catch is CancellationError {}
        let requests = await fixture.catalogRequests
        XCTAssertTrue(requests.isEmpty)
    }

    func testCatalogSortTitleUsesProviderValueThenSiloArticleFallback() throws {
        let response = Data("""
        [
          {"content_id":"movie-sort","type":"movie","title":"A Film","sort_title":"Žebra"},
          {"content_id":"movie-default","type":"movie","title":" THE  Étude"},
          {"content_id":"movie-blank","type":"movie","title":"an Autumn","sort_title":" "},
          {"content_id":"movie-bare","type":"movie","title":"The"},
          {"content_id":"movie-symbol","type":"movie","title":"42nd Street"}
        ]
        """.utf8)
        let titles = try JSONDecoder().decode([SiloTitle].self, from: response)
        XCTAssertEqual(titles.map(\.catalogSortTitle), ["Žebra", "Étude, The", "Autumn, An", "The", "42nd Street"])
    }

    func testIndexRejectsOutOfRangePositions() throws {
        let response = Data("""
        {"total":200,"letters":[{"letter":"#","count":1,"position":0},
          {"letter":"A","count":2,"position":-1},{"letter":"Y","count":2,"position":200},
          {"letter":"Z","count":4,"position":196}]}
        """.utf8)
        let index = try JSONDecoder().decode(SiloLibraryLetterIndex.self, from: response)
        XCTAssertEqual(index.position(of: "#"), 0)
        XCTAssertEqual(index.position(of: "Z"), 196)
        XCTAssertNil(index.position(of: "A"))
        XCTAssertNil(index.position(of: "Y"))
    }

    private func client(_ fixture: IndexServer) throws -> SiloClient {
        let base = try XCTUnwrap(URL(string: "https://silo.example/prefix"))
        return SiloClient(baseURL: base, deviceID: "fixture-1") { try await fixture.respond(to: $0) }
    }

    private func openFamily(in client: SiloClient) async throws -> SiloClient.ProfileIdentity {
        _ = try await client.signIn(username: "viewer", password: "temporary")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false),
                                       pin: "1234")
        let selected = await client.activeProfile
        return try XCTUnwrap(selected)
    }

    private actor IndexServer {
        enum CatalogRequest: Equatable { case first, letters, next, seek }
        var catalogRequests: [CatalogRequest] = []
        let rejectedSeek: String?

        init(rejectedSeek: String? = nil) { self.rejectedSeek = rejectedSeek }

        func respond(to request: URLRequest) throws -> (Data, Int) {
            let url = try XCTUnwrap(request.url)
            let path = url.path
            if path == "/prefix/api/v2/auth/login" {
                return (Data(#"{"access_token":"token","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"viewer"}}"#.utf8), 200)
            }
            if path == "/prefix/api/v2/profiles/family/verify-pin" {
                return (Data(#"{"valid":true,"profile_token":"verified"}"#.utf8), 200)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "verified")
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if path == "/prefix/api/v2/catalog/letters" {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(parameters.isEmpty)
                let decoded = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
                XCTAssertEqual(decoded as? [String: String], ["library_id": "42", "type": "video", "order": "asc"])
                catalogRequests.append(.letters)
                return (Data(##"{"total":220,"letters":[{"letter":"#","count":1,"position":0},{"letter":"Z","count":15,"position":205}]}"##.utf8), 200)
            }
            XCTAssertEqual(path, "/prefix/api/v2/catalog")
            XCTAssertEqual(request.httpMethod, "GET")
            var query = Dictionary(uniqueKeysWithValues: parameters.compactMap { parameter in parameter.value.map { (parameter.name, $0) } })
            let cursor = query.removeValue(forKey: "cursor")
            let seek = query.removeValue(forKey: "seek")
            XCTAssertEqual(query, ["image_size": "medium", "limit": "100", "library_id": "42", "type": "video", "sort": "title"])
            if cursor == "signed-window" {
                catalogRequests.append(.seek)
                XCTAssertEqual(seek, "205")
                if let rejectedSeek { return (try JSONEncoder().encode(["code": rejectedSeek]), 422) }
                return (Data(#"{"items":[{"content_id":"movie-target","type":"movie","title":"A Later Film","sort_title":"Žebra"}],"page":{"has_more":false}}"#.utf8), 200)
            }
            XCTAssertNil(seek)
            if cursor == "next-catalog" {
                catalogRequests.append(.next)
                return (Data(#"{"items":[{"content_id":"movie-next","type":"movie","title":"Middle"}],"page":{"has_more":false}}"#.utf8), 200)
            }
            XCTAssertNil(cursor)
            catalogRequests.append(.first)
            return (Data(#"{"items":[{"content_id":"movie-first","type":"movie","title":"The First Film"}],"window_cursor":"signed-window","page":{"has_more":true,"next_cursor":"next-catalog"}}"#.utf8), 200)
        }
    }
}
