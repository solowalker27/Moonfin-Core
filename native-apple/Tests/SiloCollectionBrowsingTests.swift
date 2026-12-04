import Foundation
import XCTest
@testable import MoonfinNative

final class SiloCollectionBrowsingTests: XCTestCase {
    func testPersonalAndLibraryListsDecodeSeparateIdentitiesAndExactMemberRequests() async throws {
        let fixture = SiloCollectionTransport()
        let (client, profile) = try await signedIn(fixture)
        let personal = try await client.collections(in: .personal, forProfile: profile)
        let library = try await client.collections(in: .library("1"), forProfile: profile)
        XCTAssertEqual(personal.map(\.name), ["Weekend Films"])
        XCTAssertEqual(library.map(\.name), ["Studio Collection"])
        let own = try XCTUnwrap(personal.first)
        let curated = try XCTUnwrap(library.first)
        XCTAssertEqual(own.id.providerID, curated.id.providerID)
        XCTAssertNotEqual(own.id, curated.id)
        XCTAssertEqual(own.description, "A personal list for the household profile.")
        XCTAssertEqual(own.itemCount, 2)
        XCTAssertEqual(curated.backdrop, "/api/v2/artwork/studio.webp?sig=preview")
        let first = try await client.collectionMembers(own.id, cursor: nil, forProfile: profile)
        XCTAssertEqual(first.items.map(\.id), ["movie-personal-first"])
        XCTAssertEqual(first.nextCursor, "paper+cursor/1")
        let next = try await client.collectionMembers(own.id, cursor: first.nextCursor, forProfile: profile)
        XCTAssertEqual(next.items.map(\.id), ["movie-personal-next"])
        XCTAssertNil(next.nextCursor)
        let libraryItems = try await client.collectionMembers(curated.id, cursor: nil, forProfile: profile)
        XCTAssertEqual(libraryItems.items.map(\.id), ["series-curated"])
        let calls = await fixture.memberQueries
        XCTAssertEqual(calls, [
            ["source": "user_collection", "collection_id": "same-collection", "image_size": "medium", "limit": "100"],
            ["source": "user_collection", "collection_id": "same-collection", "image_size": "medium", "limit": "100",
             "cursor": "paper+cursor/1"],
            ["source": "library_collection", "collection_id": "same-collection", "library_id": "1", "image_size": "medium", "limit": "100"],
        ])
    }

    func testMismatchedLibraryEnvelopeCannotScopeItsCardsToTheRequestedLibrary() async throws {
        let fixture = SiloCollectionTransport(wrongLibrary: true)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.collections(in: .library("1"), forProfile: profile)
            XCTFail("Cards returned for a different library cannot belong to this collection list.")
        } catch SiloClientError.invalidResponse {}
        let memberQueries = await fixture.memberQueries
        XCTAssertTrue(memberQueries.isEmpty)
    }

    func testProfileChangeAndNavigationCancellationDiscardHeldMembership() async throws {
        for changesProfile in [true, false] {
            let fixture = SiloCollectionTransport()
            let (client, profile) = try await signedIn(fixture)
            let listing = try await client.collections(in: .personal, forProfile: profile)
            let scope = try XCTUnwrap(listing.first?.id)
            let request = Task { try await client.collectionMembers(scope, cursor: "hold", forProfile: profile) }
            await fixture.waitForHeldRequest()
            if changesProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                request.cancel()
            }
            await fixture.releaseHeldRequest()
            do {
                _ = try await request.value
                XCTFail("A held page must not be delivered after leaving its collection or profile.")
            } catch is CancellationError {}
        }
    }

    private func signedIn(_ fixture: SiloCollectionTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloCollectionTransport {
    let wrongLibrary: Bool
    private(set) var memberQueries: [[String: String]] = []
    private var hold: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?

    init(wrongLibrary: Bool = false) { self.wrongLibrary = wrongLibrary }

    func waitForHeldRequest() async {
        if hold != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func releaseHeldRequest() {
        hold?.resume()
        hold = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/root/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"fixture-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        }
        switch url.path {
        case "/root/api/v2/collections":
            XCTAssertNil(url.query())
            return json("""
            {"items":[{"id":"same-collection","name":"Weekend Films","item_count":2,"description":"A personal list for the household profile."},
                      "bad row", {"name":"Missing Identity"}, {"id":"same-collection","name":"Duplicate"}]}
            """)
        case "/root/api/v2/library/1/collections":
            XCTAssertNil(url.query())
            return json("""
            {"library_id":\(wrongLibrary ? 2 : 1),"collections":[{"id":"same-collection","title":"Studio Collection",
             "backdrop_url":"/api/v2/artwork/studio.webp?sig=preview"}]}
            """)
        case "/root/api/v2/catalog":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            memberQueries.append(fields)
            if fields["cursor"] == "hold" {
                await withCheckedContinuation { continuation in
                    hold = continuation
                    arrival?.resume()
                    arrival = nil
                }
            }
            switch (fields["source"], fields["cursor"]) {
            case ("library_collection", _):
                return json(#"{"items":[{"content_id":"series-curated","type":"series","title":"Curated Series"}],"page":{"has_more":false}}"#)
            case ("user_collection", nil):
                return json(#"{"items":[{"content_id":"movie-personal-first","type":"movie","title":"First"}],"page":{"has_more":true,"next_cursor":"paper+cursor/1"}}"#)
            default:
                return json(#"{"items":[{"content_id":"movie-personal-next","type":"movie","title":"Next"}],"page":{"has_more":false}}"#)
            }
        default:
            XCTFail("Unexpected collection route \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ value: String) -> (Data, Int) { (Data(value.utf8), 200) }
}
