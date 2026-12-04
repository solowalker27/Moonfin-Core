import XCTest
@testable import MoonfinNative

final class MoonbaseHomeRowImagesTests: XCTestCase {
    func testReplacingOneRowPreservesUnrecognizedPairsAndOtherProfiles() throws {
        let wire = " genres : Poster ,latestMEDIA:thumb,latestmedia:poster,upstreamFuture:stretch,nextup:thumb,raw:keep:value"
        let rows = MoonbaseHomeRowImages(wire: wire)
        XCTAssertEqual(rows.type(for: HomeLayout.latest), .poster)
        XCTAssertEqual(rows.type(for: HomeLayout.nextUp), .thumb)
        XCTAssertNil(rows.type(for: HomeLayout.resume))
        XCTAssertNil(rows.type(for: HomeLayout.latestInLibrary("123")))
        XCTAssertEqual(rows.updating([HomeLayout.latest: .image(.banner)]).wire,
                       " genres : Poster ,upstreamFuture:stretch,nextup:thumb,raw:keep:value,latestmedia:banner")
        XCTAssertEqual(rows.updating([HomeLayout.latest: .default]).wire,
                       " genres : Poster ,upstreamFuture:stretch,nextup:thumb,raw:keep:value")
        XCTAssertEqual(MoonbaseHomeRowImages(wire: "latestmedia:thumb").updating([HomeLayout.latest: .default]).wire, "")

        let session = ServerSession(baseURL: URL(string: "https://fixture.example/scope")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "user", userName: "Viewer", token: "fixture-token", deviceID: "phone")
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session))
        let update = try client.request(.publishRowImages(.mobile, rows.updating([HomeLayout.latest: .image(.banner)])))
        XCTAssertEqual(update.httpMethod, "POST")
        XCTAssertEqual(update.url?.path, "/scope/Moonfin/Settings/Profile/mobile")
        XCTAssertTrue(update.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(update.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["profile", "clientId"])
        XCTAssertEqual(body["profile"] as? [String: String], [
            "homeRowImageTypes": " genres : Poster ,upstreamFuture:stretch,nextup:thumb,raw:keep:value,latestmedia:banner"
        ])
        let tv = try client.request(.resolved(.tv))
        XCTAssertEqual(tv.url?.path, "/scope/Moonfin/Settings/Resolved/tv")
    }

    func testResolvedChoicesAndLocalPendingEditsStayAccountScoped() {
        let account = "main"
        let other = "other"
        let latest = HomeLayout.latest
        let next = HomeLayout.nextUp
        let separate = HomeLayout.latestInLibrary("movies")
        var layout = HomeLayout()
        layout.setImageType(.poster, row: latest, accountID: account)
        layout.setImageType(.thumb, row: separate, accountID: account)
        layout.setImageType(.poster, row: latest, accountID: other)
        layout.setEnabled(false, row: next, accountID: account)
        XCTAssertFalse(layout.syncsRowImages(accountID: account))

        layout.setSyncsRowImages(true, accountID: account)
        let remote = MoonbaseHomeRowImages(wire: "latestmedia:thumb,nextup:banner")
        layout.applyMoonbaseRowImages(remote, confirmed: [:], accountID: account)
        XCTAssertEqual(layout.imageType(row: latest, accountID: account), .thumb)
        XCTAssertEqual(layout.imageType(row: next, accountID: account), .banner)
        XCTAssertEqual(layout.imageType(row: separate, accountID: account), .thumb)
        XCTAssertEqual(layout.imageType(row: latest, accountID: other), .poster)
        XCTAssertFalse(layout.isEnabled(row: next, accountID: account))

        layout.setImageType(nil, row: latest, accountID: account)
        layout.applyMoonbaseRowImages(remote, confirmed: [:], accountID: account)
        layout = HomeLayout(data: layout.data)
        XCTAssertNil(layout.imageType(row: latest, accountID: account))
        XCTAssertEqual(layout.pendingMoonbaseRowImages(accountID: account), [latest: .default])

        layout.setImageType(.banner, row: latest, accountID: account)
        layout.applyMoonbaseRowImages(.init(wire: "nextup:banner"), confirmed: [latest: .default], accountID: account)
        XCTAssertEqual(layout.pendingMoonbaseRowImages(accountID: account), [latest: .image(.banner)])
        layout.applyMoonbaseRowImages(.init(wire: "latestmedia:banner,nextup:banner"),
                                     confirmed: [latest: .image(.banner)], accountID: account)
        XCTAssertTrue(layout.pendingMoonbaseRowImages(accountID: account).isEmpty)
        XCTAssertEqual(layout.imageType(row: latest, accountID: account), .banner)
        layout.setSyncsRowImages(false, accountID: account)
        XCTAssertEqual(layout.imageType(row: latest, accountID: account), .banner)
        XCTAssertNil(layout.imageType(row: next, accountID: account))
    }

    func testOmittedServerRowsPreserveExistingLocalChoices() {
        let account = "viewer"
        var layout = HomeLayout()
        layout.setImageType(.banner, row: HomeLayout.nextUp, accountID: account)
        layout.setSyncsRowImages(true, accountID: account)
        layout.applyMoonbaseRowImages(.init(wire: "latestmedia:thumb"), confirmed: [:], accountID: account)
        XCTAssertEqual(layout.imageType(row: HomeLayout.latest, accountID: account), .thumb)
        XCTAssertEqual(layout.imageType(row: HomeLayout.nextUp, accountID: account), .banner)
    }

    func testRevisionProtectsInheritedAndDeviceArtworkFields() throws {
        func snapshot(_ raw: String, _ profile: MoonbaseHomeDeviceProfile = .mobile) throws -> MoonbaseHomeRowImageSnapshot {
            try .init(envelope: Data(raw.utf8), profile: profile)
        }
        let base = try snapshot(#"{"LastUpdated":12,"Global":{"HomeRowImageTypes":"nextup:thumb"},"mobile":{"homeSections":[]}}"#)
        XCTAssertNil(base.device)
        XCTAssertEqual(base.global?.wire, "nextup:thumb")
        XCTAssertEqual(base.revision, 12)
        XCTAssertEqual(base, try snapshot(#"{"lastUpdated":12,"global":{"homeRowImageTypes":"nextup:thumb"},"mobile":{"homeSections":[{}]}}"#))
        XCTAssertNotEqual(base, try snapshot(#"{"lastUpdated":13,"global":{"homeRowImageTypes":"nextup:banner"}}"#))
        XCTAssertNotEqual(base, try snapshot(#"{"lastUpdated":12,"global":{"homeRowImageTypes":"nextup:thumb"}}"#, .tv))
        XCTAssertEqual(try snapshot(#"{"lastUpdated":13,"mobile":{"homeRowImageTypes":""}}"#).device?.wire, "")
    }
}
