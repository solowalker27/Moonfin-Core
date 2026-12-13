import Foundation
import XCTest
@testable import MoonfinNative

final class TitleMetadataEditorTests: XCTestCase {
    // test/ui/screens/admin/admin_metadata_edit_screen_test.dart
    func testSavingOverlaysEditsOnFreshMetadataAndLeavesPlaybackAndComputedSortOutOfTheUpdate() async throws {
        let fixture = MetadataFixture()
        let client = withFixture(fixture)
        var draft = try await client.loadTitleMetadata(id: "m1")
        XCTAssertEqual(draft[.title], "Alien")
        XCTAssertEqual(draft[.sortTitle], "")
        XCTAssertEqual(draft[.premiereDate], "1979-05-25")
        XCTAssertEqual(draft.providers.map(\.id), ["Imdb", "Tmdb"])
        draft[.title] = "Alien (1979)"
        draft[.communityRating] = ""
        draft[.originalLanguage] = "fr"
        draft[.tagline] = "A new tagline"
        draft.providerIDs["Imdb"] = "tt1"

        await fixture.changeOnServer("Overview", value: "Changed elsewhere")
        await fixture.changeOnServer("ProviderIds", value: ["Imdb": "tt0078748", "Tmdb": "348", "PluginX": "updated"])
        try await client.saveTitleMetadata(draft)

        let recorded = await fixture.updates
        let body = try object(XCTUnwrap(recorded.first))
        XCTAssertEqual(body["Name"] as? String, "Alien (1979)")
        XCTAssertTrue(body["CommunityRating"] is NSNull)
        XCTAssertEqual(body["OriginalLanguage"] as? String, "fr")
        XCTAssertEqual(body["Overview"] as? String, "Changed elsewhere")
        XCTAssertEqual(body["ProviderIds"] as? [String: String], ["Imdb": "tt1", "Tmdb": "348", "PluginX": "updated"])
        XCTAssertEqual(body["PremiereDate"] as? String, "1979-05-25T04:00:00.0000000Z")
        XCTAssertEqual(body["People"] as? [[String: String]], [["Name": "Sigourney Weaver", "Id": "p1"]])
        XCTAssertEqual(body["Taglines"] as? [String], ["A new tagline", "Second tagline"])
        XCTAssertNil(body["SortName"])
        XCTAssertNil(body["ForcedSortName"])
        XCTAssertNil(body["UserData"])
        XCTAssertNil(body["ImageTags"])
        XCTAssertNil(body["MediaSources"])
        XCTAssertNil(body["Path"])
    }

    func testEmbyUsesNamedTagItemsWithoutDroppingExistingTagIDsAndWritesOnlyForcedSortName() async throws {
        let fixture = MetadataFixture(kind: .emby)
        let client = withFixture(fixture, kind: .emby)
        var draft = try await client.loadTitleMetadata(id: "m1")
        XCTAssertEqual(draft[.tags], "Space")
        draft[.tags] = "Space\nCreature"
        draft[.sortTitle] = "Alien 1"
        try await client.saveTitleMetadata(draft)

        let recorded = await fixture.updates
        let body = try object(XCTUnwrap(recorded.first))
        XCTAssertEqual(body["TagItems"] as? [[String: String]], [["Name": "Space", "Id": "9"], ["Name": "Creature"]])
        XCTAssertNil(body["Tags"])
        XCTAssertEqual(body["ForcedSortName"] as? String, "Alien 1")
        XCTAssertNil(body["SortName"])
    }

    // test/ui/screens/detail/detail_admin_actions_test.dart
    func testAuthorizationIsRecheckedAndNonAdminsCannotLoadOrPost() async throws {
        let fixture = MetadataFixture()
        let client = withFixture(fixture)
        var draft = try await client.loadTitleMetadata(id: "m1")
        draft[.title] = "Aliens"
        await fixture.revokeAdministration()

        do {
            _ = try await client.loadTitleMetadata(id: "m1")
            XCTFail("A non-administrator loaded the editor")
        } catch MediaServerError.http(403) {}
        do {
            try await client.saveTitleMetadata(draft)
            XCTFail("An administrator lost permission before saving")
        } catch MediaServerError.http(403) {}
        let updates = await fixture.updates
        XCTAssertTrue(updates.isEmpty)
        XCTAssertFalse(TitleMetadataDraft.canEdit(kind: .plex, itemType: "Movie", kidsMode: false))
        XCTAssertFalse(TitleMetadataDraft.canEdit(kind: .jellyfin, itemType: "Movie", kidsMode: true))
        XCTAssertTrue(TitleMetadataDraft.canEdit(kind: .emby, itemType: "Series", kidsMode: false))
    }

    func testConflictingOrInvalidEditsDoNotPost() async throws {
        let fixture = MetadataFixture()
        let client = withFixture(fixture)
        var draft = try await client.loadTitleMetadata(id: "m1")
        draft[.title] = "My Title"
        await fixture.changeOnServer("Name", value: "Someone Else’s Title")
        do {
            try await client.saveTitleMetadata(draft)
            XCTFail("A concurrent edit to the same field was replaced")
        } catch TitleMetadataError.conflict {}
        draft[.title] = ""
        do {
            try await client.saveTitleMetadata(draft)
            XCTFail("A blank title passed validation")
        } catch TitleMetadataError.invalidField(.title) {}
        let updates = await fixture.updates
        XCTAssertTrue(updates.isEmpty)
    }

    func testExpectedMetadataIdentityRejectsARetypedOrDifferentTitleBeforeOpeningTheEditor() async throws {
        let fixture = MetadataFixture()
        let client = withFixture(fixture)
        let initial = try await client.loadTitleMetadata(id: "m1", expectedType: "Movie")
        XCTAssertEqual(initial.id, "m1")
        await fixture.changeOnServer("Type", value: "Series")
        do {
            _ = try await client.loadTitleMetadata(id: "m1", expectedType: "Movie")
            XCTFail("The exact selection must still be a movie.")
        } catch TitleMetadataError.invalidItem {}
        await fixture.changeOnServer("Type", value: "Movie")
        await fixture.changeOnServer("Id", value: "M1")
        do {
            _ = try await client.loadTitleMetadata(id: "m1", expectedType: "Movie")
            XCTFail("The scoped handoff must keep the exact server identity.")
        } catch TitleMetadataError.invalidItem {}
        let optionsReads = await fixture.optionsReads
        let updates = await fixture.updates
        XCTAssertEqual(optionsReads, 1)
        XCTAssertTrue(updates.isEmpty)
    }

    private func withFixture(_ fixture: MetadataFixture, kind: ServerKind = .jellyfin) -> ServerAdministrationClient {
        let session = ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Fixture",
                                    kind: kind, userID: "viewer", userName: "Viewer", token: "token-fixture", deviceID: "test")
        return ServerAdministrationClient(session: session) { try await fixture.send($0) }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

private actor MetadataFixture {
    let kind: ServerKind
    var enabled = true
    private(set) var updates: [Data] = []
    private(set) var optionsReads = 0
    private var item: [String: Any] = [
        "Id": "m1", "Name": "Alien", "Type": "Movie", "SortName": "alien", "OriginalLanguage": "en",
        "ProductionYear": 1979, "CommunityRating": 8.5, "Overview": "A crew answers a distress call.",
        "Taglines": ["First tagline", "Second tagline"],
        "PremiereDate": "1979-05-25T04:00:00.0000000Z",
        "ProviderIds": ["Imdb": "tt0078748", "Tmdb": "348", "PluginX": "abc"],
        "People": [["Name": "Sigourney Weaver", "Id": "p1"]], "UserData": ["Played": true],
        "ImageTags": ["Primary": "tag1"], "MediaSources": [["Id": "stream1"]], "Path": "/media/alien",
    ]

    init(kind: ServerKind = .jellyfin) { self.kind = kind }

    func revokeAdministration() { enabled = false }
    func changeOnServer<Value: Sendable>(_ key: String, value: Value) { item[key] = value }

    func send(_ request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("token-fixture") == true)
        switch (request.httpMethod, request.url?.path) {
        case ("GET", kind == .emby ? "/media/Users/viewer" : "/media/Users/Me"):
            return try JSONSerialization.data(withJSONObject: ["Policy": ["IsAdministrator": enabled]])
        case ("GET", "/media/Users/viewer/Items/m1"):
            var response = item
            if kind == .emby { response["TagItems"] = [["Name": "Space", "Id": "9"]] }
            return try JSONSerialization.data(withJSONObject: response)
        case ("GET", "/media/Items/m1/MetadataEditor"):
            optionsReads += 1
            return Data(#"{"ExternalIdInfos":[{"Key":"Imdb","Name":"IMDb"},{"Key":"Tmdb","Name":"TMDB"},{"Name":"Informational Link"}]}"#.utf8)
        case ("POST", "/media/Items/m1"):
            updates.append(try XCTUnwrap(request.httpBody))
            return Data()
        default:
            XCTFail("Unexpected metadata request \(request)")
            throw URLError(.badServerResponse)
        }
    }
}
