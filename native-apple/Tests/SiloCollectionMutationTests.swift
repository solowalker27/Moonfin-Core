import Foundation
import XCTest
@testable import MoonfinNative

final class SiloCollectionMutationTests: XCTestCase {
    func testOnlyTheActingProfilesManualCollectionsCanReceiveATitle() async throws {
        let fixture = SiloCollectionEditTransport()
        let (client, profile) = try await signedIn(fixture)
        let available = try await client.editableCollections(forProfile: profile)
        XCTAssertEqual(available.map(\.name), ["Movie Night", "To Watch"])

        let personal = try await client.collections(in: .personal, forProfile: profile)
        let library = try await client.collections(in: .library("1"), forProfile: profile)
        let denied = personal.filter { ["smart", "imported", "shared", "unowned"].contains($0.id.providerID) } + library
        XCTAssertEqual(denied.count, 5)
        for collection in denied {
            do {
                try await client.addTitle("movie-exact", to: collection, forProfile: profile)
                XCTFail("Only the profile's own manual personal collections can be changed.")
            } catch SiloClientError.invalidItem {}
        }
        try await client.addTitle("movie-exact", to: try XCTUnwrap(available.first), forProfile: profile)
        let writes = await fixture.writes
        XCTAssertEqual(writes, [.init(method: "PUT", path: "/root/api/v2/collections/own-a/items/movie-exact",
                                      body: #"{"position":0}"#)])
    }

    func testCreateUsesTheReturnedProviderIDAndKeepsItAfterAnAddRefusal() async throws {
        let fixture = SiloCollectionEditTransport(rejectFirstAdd: true)
        let (client, profile) = try await signedIn(fixture)
        let created = try await client.createCollection(named: "  Rainy Night  ", forProfile: profile)
        XCTAssertEqual(created.id, .init(scope: .personal, providerID: "new/list"))
        do {
            try await client.addTitle("movie-exact", to: created, forProfile: profile)
            XCTFail("The first rejected add must reach the caller.")
        } catch SiloClientError.http(409) {}
        try await client.addTitle("movie-exact", to: created, forProfile: profile)
        let writes = await fixture.writes
        let add = SiloCollectionEditTransport.Write(method: "PUT", path: "/root/api/v2/collections/new%2Flist/items/movie-exact",
                                                    body: #"{"position":0}"#)
        XCTAssertEqual(writes, [.init(method: "POST", path: "/root/api/v2/collections",
                                     body: #"{"collection_type":"manual","name":"Rainy Night"}"#), add, add])
    }

    func testAmbiguousCreateIsSentOnceAndAnUnownedResponseCannotBeUsed() async throws {
        for status in [401, 201] {
            let fixture = SiloCollectionEditTransport(createStatus: status, createdOwner: "another-profile")
            let (client, profile) = try await signedIn(fixture)
            do {
                let created = try await client.createCollection(named: "Rainy Night", forProfile: profile)
                try await client.addTitle("movie-exact", to: created, forProfile: profile)
                XCTFail("An unauthorized or foreign create response must never provide a write destination.")
            } catch SiloClientError.http(401) where status == 401 {
            } catch SiloClientError.invalidResponse where status == 201 {
            }
            let writes = await fixture.writes
            XCTAssertEqual(writes.map(\.method), ["POST"])
            let refreshes = await fixture.refreshes
            XCTAssertEqual(refreshes, 0)
        }
    }

    func testCancelOrProfileChangeDuringCreateCannotSendTheAdd() async throws {
        for switchProfile in [true, false] {
            let fixture = SiloCollectionEditTransport(holdsCreate: true)
            let (client, profile) = try await signedIn(fixture)
            let pending = Task {
                let created = try await client.createCollection(named: "Rainy Night", forProfile: profile)
                try await client.addTitle("movie-exact", to: created, forProfile: profile)
            }
            await fixture.waitForCreate()
            if switchProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                pending.cancel()
            }
            await fixture.releaseCreate()
            do {
                try await pending.value
                XCTFail("A late create response cannot continue the write after leaving the title or profile.")
            } catch is CancellationError {}
            let writes = await fixture.writes
            XCTAssertEqual(writes.map(\.method), ["POST"])
        }
    }

    private func signedIn(_ fixture: SiloCollectionEditTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let profile = await client.activeProfile
        return (client, try XCTUnwrap(profile))
    }
}

private actor SiloCollectionEditTransport {
    struct Write: Equatable {
        let method: String
        let path: String
        let body: String
    }

    private(set) var writes: [Write] = []
    private(set) var refreshes = 0
    private var create: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    private var rejectFirstAdd: Bool
    private let createStatus: Int
    private let createdOwner: String
    private let holdsCreate: Bool

    init(rejectFirstAdd: Bool = false, createStatus: Int = 201, createdOwner: String = "family", holdsCreate: Bool = false) {
        self.rejectFirstAdd = rejectFirstAdd
        self.createStatus = createStatus
        self.createdOwner = createdOwner
        self.holdsCreate = holdsCreate
    }

    func waitForCreate() async {
        if create != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func releaseCreate() {
        create?.resume()
        create = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        let method = try XCTUnwrap(request.httpMethod)
        switch url.path {
        case "/root/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/root/api/v2/auth/refresh":
            refreshes += 1
            return json("{}", status: 401)
        case "/root/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"profile-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "profile-proof")
        }

        switch (method, url.path) {
        case ("GET", "/root/api/v2/collections"):
            return json("""
            {"items":[{"id":"own-b","name":"To Watch","collection_type":"manual","creator_profile_id":"family"},
            {"id":"own-a","name":"Movie Night","collection_type":"manual","creator_profile_id":"family"},
            {"id":"smart","name":"Smart","collection_type":"smart","creator_profile_id":"family"},
            {"id":"imported","name":"Imported","collection_type":"mdblist","creator_profile_id":"family"},
            {"id":"shared","name":"Shared","collection_type":"manual","creator_profile_id":"other"},
            {"id":"unowned","name":"Unowned","collection_type":"manual"}]}
            """)
        case ("GET", "/root/api/v2/library/1/collections"):
            return json(#"{"library_id":"1","collections":[{"id":"own-a","title":"Curated","collection_type":"manual","creator_profile_id":"family"}]}"#)
        case ("POST", "/root/api/v2/collections"):
            try record(request, url: url, method: method)
            if holdsCreate {
                await withCheckedContinuation { continuation in
                    create = continuation
                    arrived?.resume()
                    arrived = nil
                }
            }
            return json("""
            {"id":"new/list","name":"Rainy Night","collection_type":"manual","creator_profile_id":"\(createdOwner)"}
            """, status: createStatus)
        case ("PUT", _):
            try record(request, url: url, method: method)
            if rejectFirstAdd {
                rejectFirstAdd = false
                return json(#"{"code":"collection_not_manual"}"#, status: 409)
            }
            return (Data(), 204)
        default:
            XCTFail("Unexpected Silo collection request \(method) \(url.path).")
            throw URLError(.unsupportedURL)
        }
    }

    private func record(_ request: URLRequest, url: URL, method: String) throws {
        let payload = try XCTUnwrap(request.httpBody)
        let object = try JSONSerialization.jsonObject(with: payload)
        let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let path = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath)
        writes.append(.init(method: method, path: path, body: String(decoding: sorted, as: UTF8.self)))
        XCTAssertNil(url.query())
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}
