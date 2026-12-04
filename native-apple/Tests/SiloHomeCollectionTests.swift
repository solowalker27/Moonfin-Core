import Foundation
import XCTest
@testable import MoonfinNative

final class SiloHomeCollectionTests: XCTestCase {
    func testHomeCollectionsAreProfileScopedAndOptIn() {
        let row = SiloHomeRows.collectionsRowID
        let home = [HomeLayout.resume, row, HomeLayout.nextUp]
        var layout = HomeLayout()
        XCTAssertEqual(layout.enabledRows(defaults: home, accountID: "family"), [HomeLayout.resume, HomeLayout.nextUp])
        layout.setEnabled(true, row: row, accountID: "family")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: row, accountID: "family"))
        XCTAssertFalse(restored.isEnabled(row: row, accountID: "child"))
        layout.setEnabled(false, row: row, accountID: "family")
        XCTAssertFalse(layout.isEnabled(row: row, accountID: "family"))
    }

    func testSourceFailuresDoNotReplaceOtherScopesOrFetchHiddenLibraries() async throws {
        for personalAvailable in [true, false] {
            let fixture = SiloHomeCollectionTransport(personalAvailable: personalAvailable)
            let (client, profile) = try await signedIn(fixture)
            let libraries = try await client.visibleNavigationLibraries(forProfile: profile)
            XCTAssertEqual(libraries.map(\.id), ["2", "1"])
            let cards = try await client.homeCollectionCards(visibleLibraryIDs: libraries.map(\.id) + ["1"], forProfile: profile)
            let curated = SiloCollection.ID(scope: .library("1"), providerID: "same-id")
            let personal = SiloCollection.ID(scope: .personal, providerID: "same-id")
            XCTAssertEqual(cards.map(\.id), personalAvailable ? [curated, personal] : [curated])
            let paths = await fixture.collectionPaths
            XCTAssertEqual(paths.sorted(), ["/api/v2/collections", "/api/v2/library/1/collections", "/api/v2/library/2/collections"])
        }
    }

    func testRetiredProfileOrShelfTaskCannotPublishACollectionSnapshot() async throws {
        for changesProfile in [true, false] {
            let fixture = SiloHomeCollectionTransport(holdsLibrary: true)
            let (client, profile) = try await signedIn(fixture)
            let task = Task { try await client.homeCollectionCards(visibleLibraryIDs: ["1"], forProfile: profile) }
            await fixture.waitForLibrary()
            if changesProfile {
                try await client.selectProfile(.init(id: "another", name: "Another", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                task.cancel()
            }
            await fixture.releaseLibrary()
            do {
                _ = try await task.value
                XCTFail("A held collection request cannot populate a changed profile or disabled shelf.")
            } catch is CancellationError {}
        }
    }

    func testRequiredProfilePINIsNotTreatedAsAnUnavailableCollection() async throws {
        let fixture = SiloHomeCollectionTransport(requiresPIN: true)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.homeCollectionCards(visibleLibraryIDs: ["1"], forProfile: profile)
            XCTFail("The authenticated Home flow must prompt for a fresh profile PIN.")
        } catch SiloClientError.pinRequired {}
    }

    private func signedIn(_ fixture: SiloHomeCollectionTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloHomeCollectionTransport {
    private(set) var collectionPaths: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    let personalAvailable: Bool
    let holdsLibrary: Bool
    let requiresPIN: Bool

    init(personalAvailable: Bool = true, holdsLibrary: Bool = false, requiresPIN: Bool = false) {
        self.personalAvailable = personalAvailable
        self.holdsLibrary = holdsLibrary
        self.requiresPIN = requiresPIN
    }

    func waitForLibrary() async {
        if held != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func releaseLibrary() {
        held?.resume()
        held = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"profile-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "profile-proof")
        }
        if url.path.hasSuffix("/collections") { collectionPaths.append(url.path) }
        switch url.path {
        case "/api/v2/user/libraries":
            XCTAssertNil(url.query())
            return json(#"{"items":[{"id":1,"name":"Curated","type":"movies"},{"id":2,"name":"Unavailable","type":"movies"},{"id":3,"name":"Hidden","type":"movies"}]}"#)
        case "/api/v2/settings/values/effective":
            return json(#"{"items":[{"key":"ui.library_order","value":[2,3,1]},{"key":"ui.disabled_library_ids","value":[3]}]}"#)
        case "/api/v2/collections":
            return personalAvailable
                ? json(#"{"items":[{"id":"same-id","name":"Personal Films"}]}"#)
                : json("{}", status: 503)
        case "/api/v2/library/1/collections":
            if holdsLibrary {
                await withCheckedContinuation { continuation in
                    held = continuation
                    arrived?.resume()
                    arrived = nil
                }
            }
            if requiresPIN { return json(#"{"code":"profile_verification_required"}"#, status: 403) }
            return json(#"{"library_id":1,"collections":[{"id":"same-id","title":"Curated Films"}]}"#)
        case "/api/v2/library/2/collections":
            return json("{}", status: 503)
        default:
            XCTFail("Unexpected Home collection request \(url.path).")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}
