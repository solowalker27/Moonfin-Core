import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseHomeSettingsTests: XCTestCase {
    func testDeviceProfileWireContractPreservesExistingLayoutAndLeavesOtherSettingsOut() throws {
        let snapshot = try MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 15), profile: .mobile)
        let original = try XCTUnwrap(snapshot.sections)
        let row = try ExternalHomeRow.Draft(title: "Offline Picks", kind: .tmdbCollection, reference: "17",
                                            sort: .rating, order: .ascending, showsUserRatings: true).row()
        let sections = try XCTUnwrap(original.appending([row], enabled: { _ in false }))
        XCTAssertEqual(sections.added, [row.moonbaseSectionID])
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.emby)))
        let request = try client.request(.publish(.mobile, sections.layout))
        XCTAssertEqual(request.url?.path, "/root/emby/Moonfin/Settings/Profile/mobile")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["profile", "clientId"])
        let payload = try XCTUnwrap(body["profile"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["homeSections"])
        let rows = try XCTUnwrap(payload["homeSections"] as? [[String: Any]])
        let untouched = try XCTUnwrap(rows.first)
        XCTAssertEqual(untouched["type"] as? String, "future_builtin")
        XCTAssertEqual(untouched["futureField"] as? [String], ["retain"])
        XCTAssertEqual(untouched["order"] as? Int, 8)

        let last = try XCTUnwrap(rows.last)
        XCTAssertEqual(last["kind"] as? String, "pluginDynamic")
        XCTAssertEqual(last["pluginSource"] as? String, "custom")
        XCTAssertEqual(last["serverId"] as? String, "custom")
        XCTAssertEqual(last["pluginSection"] as? String, row.moonbaseSectionID)
        XCTAssertEqual(last["enabled"] as? Bool, false)
        XCTAssertEqual(last["order"] as? Int, 10)
        let additional = try XCTUnwrap(last["pluginAdditionalData"] as? String)
        let definition = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(additional.utf8)) as? [String: Any])
        XCTAssertEqual(definition["source"] as? String, "tmdb")
        XCTAssertEqual(definition["type"] as? String, "movie_collection")
        XCTAssertEqual(definition["sort_by"] as? String, "rating")
        XCTAssertEqual(definition["sort_order"] as? String, "asc")
        XCTAssertEqual(definition["show_user_ratings"] as? Bool, true)
        XCTAssertEqual(definition["params"] as? [String: String], ["id": "17"])
        XCTAssertNil(try sections.layout.appending([row], enabled: { _ in true }))
    }

    func testRevisionGuardFailsClosedForAbsentInheritedOrChangedSettings() throws {
        let stable = try MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 15), profile: .mobile)
        let same = try MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 15), profile: .mobile)
        let changedRevision = try MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 16), profile: .mobile)
        let changedLayout = try MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 15, title: "Changed"), profile: .mobile)
        let inherited = try MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 15), profile: .tv)
        let noRevision = try MoonbaseHomeLayoutSnapshot(envelope: Data(#"{"mobile":{"homeSections":[]}}"#.utf8), profile: .mobile)
        XCTAssertTrue(stable.matchesRevision(of: same))
        XCTAssertFalse(stable.matchesRevision(of: changedRevision))
        XCTAssertFalse(stable.matchesRevision(of: changedLayout))
        XCTAssertFalse(inherited.matchesRevision(of: inherited))
        XCTAssertFalse(noRevision.matchesRevision(of: noRevision))

        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.plex)),
                                               companion: try PlexMoonbaseEndpoint("https://moonbase.example.test"))
        let request = try client.request(.resolved(.tv))
        XCTAssertEqual(request.url?.host, "moonbase.example.test")
        XCTAssertEqual(request.url?.path, "/Moonfin/Settings/Resolved/tv")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-plex")
    }

    func testImportPreservesLocalEditsAndPlacementAndRemembersLocalRemoval() throws {
        let original = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 15), profile: .mobile).sections)
        let incoming = try original.importedRows()
        XCTAssertEqual(incoming.count, 1)
        XCTAssertEqual(incoming[0].row.title, "Remote MDBList")
        XCTAssertEqual(incoming[0].row.kind, .mdbListURL)
        XCTAssertEqual(incoming[0].row.parameters["mediatype"], "show")
        XCTAssertEqual(incoming[0].row.sort, .year)
        let account = "jellyfin|host|viewer"
        let other = "jellyfin|host|other"
        var home = HomeLayout()
        XCTAssertEqual(home.importMoonbaseRows(incoming, accountID: account), 1)
        let imported = try XCTUnwrap(home.externalRows(accountID: account).first)
        XCTAssertEqual(imported.linkedMoonbaseSectionID, "custom_row_170")
        XCTAssertFalse(home.isEnabled(row: imported.chart.homeRowID, accountID: account))
        XCTAssertEqual(home.importMoonbaseRows(incoming, accountID: account), 0)
        var draft = ExternalHomeRow.Draft(imported)
        draft.title = "Local Edit"
        let edited = try draft.row(id: imported.id)
        XCTAssertTrue(home.saveExternalRow(edited, replacing: imported, accountID: account))
        home.setEnabled(true, row: imported.chart.homeRowID, accountID: account)
        XCTAssertEqual(home.importMoonbaseRows(incoming, accountID: account), 0)
        XCTAssertEqual(home.externalRows(accountID: account).first?.title, "Local Edit")
        XCTAssertEqual(home.externalRows(accountID: account).first?.linkedMoonbaseSectionID, "custom_row_170")
        XCTAssertTrue(home.isEnabled(row: imported.chart.homeRowID, accountID: account))

        home.removeExternalRow(imported.id, accountID: account)
        var restored = HomeLayout(data: home.data)
        XCTAssertEqual(restored.importMoonbaseRows(incoming, accountID: account), 0)
        XCTAssertEqual(restored.importMoonbaseRows(incoming, accountID: other), 1)
    }

    // test/data/services/plugin_sync_seasonal_row_test.dart
    func testSeasonalProfileDecodesItsFourWireFieldsAndPrefersAnExplicitBuiltinRow() throws {
        let remote = try MoonbaseSeasonalPreferences.fromProfile([
            "SeasonalRowEnabled": true, "seasonalRowCountry": " ca ", "seasonalRowAllYear": false,
            "seasonalRowHiddenHolidays": ["pride", "easter", "futureHoliday", "pride"],
            "homeSections": [["kind": "builtin", "type": "seasonal", "enabled": false, "order": 4]]
        ])
        XCTAssertEqual(remote, .init(enabled: false, country: "CA", allYear: false,
                                     hiddenHolidays: ["pride", "easter", "futureHoliday"]))
        let absent = try MoonbaseSeasonalPreferences.fromProfile([
            "seasonalRowEnabled": true, "seasonalRowCountry": "everywhere", "seasonalRowAllYear": 1,
            "homeSections": [["kind": "builtin", "type": "resume", "enabled": true]],
            "seasonalRowHiddenHolidays": []
        ])
        XCTAssertEqual(absent, .init(enabled: true, hiddenHolidays: []))
        XCTAssertEqual(try MoonbaseSeasonalPreferences.fromProfile(["seasonalRowCountry": " Other "]).country, "other")
    }

    func testSeasonalPublicationUsesTheOwnedMobileProfileAndPreservesEveryOtherLayoutEntry() throws {
        let owner = session(.jellyfin)
        let other: [String: Any] = ["type": "future", "order": 2, "unknown": ["keep"]]
        let row: [String: Any] = ["kind": "builtin", "type": "seasonal", "enabled": false, "order": 7, "unknown": "keep"]
        let layout = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: JSONSerialization.data(withJSONObject: [
            "lastUpdated": 100, "mobile": ["homeSections": [other, row]]
        ]), profile: .mobile).sections)
        let edited = try XCTUnwrap(layout.updatingSeasonalVisibility(true))
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: owner))
        let request = try client.request(.publishSeasonalPreferences(.mobile,
            .init(enabled: true, hiddenHolidays: ["pride", "easter"]), edited))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/root/Moonfin/Settings/Profile/mobile")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains(owner.token) == true)
        let data = try XCTUnwrap(request.httpBody)
        let envelope = try MoonbaseHomeJSON.object(data)
        XCTAssertEqual(Set(envelope.keys), ["profile", "clientId"])
        let fields = try XCTUnwrap(envelope["profile"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["seasonalRowEnabled", "seasonalRowHiddenHolidays", "homeSections"])
        XCTAssertEqual(fields["seasonalRowHiddenHolidays"] as? [String], ["easter", "pride"])
        let rows = try XCTUnwrap(fields["homeSections"] as? [NSDictionary])
        XCTAssertEqual(rows.first, other as NSDictionary)
        XCTAssertEqual(rows.last, row.merging(["enabled": true]) { _, new in new } as NSDictionary)
    }

    func testSeasonalOptInPreservesLegacyPreferencesAndRejectsAStaleProfileReceipt() throws {
        let owner = "profile-a", other = "profile-b"
        var legacy = HomeLayout()
        legacy.setSeasonalHomePreferences(.init(country: "CA", allYear: true, hiddenHolidays: ["halloween"]), accountID: owner)
        legacy.setEnabled(true, row: HomeLayout.seasonal, accountID: owner)
        var layout = HomeLayout(data: legacy.data)
        let pull = MoonbaseSeasonalPreferences(enabled: false, country: "US", allYear: false, hiddenHolidays: [])
        XCTAssertFalse(layout.syncsSeasonalPreferences(accountID: owner))
        layout.applySyncedSeasonalPreferences(pull, confirming: .init(), accountID: owner)
        XCTAssertEqual(layout.seasonalHomePreferences(accountID: owner).country, "CA")
        XCTAssertTrue(layout.isEnabled(row: HomeLayout.seasonal, accountID: owner))

        layout.setSyncsSeasonalPreferences(true, accountID: owner)
        layout.applySyncedSeasonalPreferences(pull, confirming: .init(), accountID: owner)
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.seasonal, accountID: owner))
        XCTAssertEqual(layout.seasonalHomePreferences(accountID: owner), .init(country: "US"))
        layout.setSeasonalHomePreferences(.init(country: "CA"), accountID: owner)
        let first = layout.pendingSeasonalPreferences(accountID: owner)
        XCTAssertEqual(first, .init(country: "CA"))
        layout.setSeasonalHomePreferences(.init(country: "other"), accountID: owner)
        layout.setEnabled(true, row: HomeLayout.seasonal, accountID: owner)

        var reopened = HomeLayout(data: layout.data)
        reopened.applySyncedSeasonalPreferences(.init(country: "CA"), confirming: first, accountID: owner)
        reopened.applySyncedSeasonalPreferences(.init(country: "CA"), confirming: first, accountID: other)
        XCTAssertEqual(reopened.pendingSeasonalPreferences(accountID: owner), .init(enabled: true, country: "other"))
        XCTAssertEqual(reopened.seasonalHomePreferences(accountID: owner).country, "other")
        XCTAssertEqual(reopened.seasonalHomePreferences(accountID: other), .init())
        reopened.setSyncsSeasonalPreferences(false, accountID: owner)
        XCTAssertTrue(reopened.pendingSeasonalPreferences(accountID: owner).isEmpty)
        XCTAssertTrue(reopened.isEnabled(row: HomeLayout.seasonal, accountID: owner))
        XCTAssertEqual(reopened.seasonalHomePreferences(accountID: owner).country, "other")
    }

    private func envelope(revision: Int64, title: String = "Remote MDBList") throws -> Data {
        let custom: [String: Any] = [
            "kind": "pluginDynamic", "type": "none", "pluginSection": "custom_row_170", "pluginSource": "custom",
            "serverId": "custom", "order": 9, "enabled": false, "pluginDisplayText": title,
            "pluginAdditionalData": #"{"source":"mdblist","type":"list_url","params":{"username":"official","listname":"anticipated","mediatype":"show"},"sort_by":"year","sort_order":"desc"}"#
        ]
        return try JSONSerialization.data(withJSONObject: [
            "lastUpdated": revision, "lastUpdatedBy": "moonfin-flutter",
            "mobile": ["homeSections": [["type": "future_builtin", "order": 8, "futureField": ["retain"]], custom],
                       "tmdbApiKey": "fixture-key"]
        ])
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        let url = URL(string: kind == .emby ? "https://media.example.test/root/emby" : "https://media.example.test/root")!
        return ServerSession(baseURL: url, serverName: "Fixture", kind: kind, userID: "viewer", userName: "Viewer",
                             token: "fixture-\(kind.rawValue)", deviceID: "phone",
                             plexHome: kind == .plex ? PlexHomeCredential(cloudToken: "fixture-cloud", serverIdentifier: "server") : nil)
    }
}
