import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseHomeSettingsTests: XCTestCase {
    func testVideoTimelinePublicationOnlyUsesExactFlutterFieldsAndMobileAuthorization() throws {
        let choices = MoonbaseVideoTimeChoices(slots: [
            .aboveLeft: .none, .aboveCenter: .elapsed, .aboveRight: .totalDuration,
            .belowLeft: .timeRemaining, .belowCenter: .endsAt, .belowRight: .time
        ])
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let companion = kind == .plex ? try PlexMoonbaseEndpoint("https://moonbase.example.test") : nil
            let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(kind)), companion: companion)
            let request = try client.request(.publishVideoPlaybackTime(choices))
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url?.path.hasSuffix("/Moonfin/Settings/Profile/mobile") == true)
            let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
            XCTAssertEqual(body["profile"] as? [String: String], [
                "playbackTimeAboveLeft": "none", "playbackTimeAboveCenter": "elapsed", "playbackTimeAboveRight": "totalDuration",
                "playbackTimeBelowLeft": "timeRemaining", "playbackTimeBelowCenter": "endsAt", "playbackTimeBelowRight": "time"
            ])
            if kind == .plex {
                XCTAssertEqual(request.url?.host, "moonbase.example.test")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-plex")
            } else {
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
            }
        }
    }

    @MainActor
    func testVideoTimelineImportKeepsTheLocalOverlayToggleAndUnrecognizedChoices() async throws {
        var current = true
        var retire = false
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            XCTAssertEqual(request.url?.path, "/root/Moonfin/Settings/Resolved/mobile")
            if retire { current = false }
            return Data(#"{"playbackTimeAboveCenter":"time","playbackTimeBelowLeft":"totalDuration","playbackTimeAboveLeft":"future","isEnabled":false}"#.utf8)
        })
        let imported = try await client.readVideoPlaybackTime(canSync: { current })
        var local = VideoPlaybackTimeLayout()
        local.isEnabled = true
        local[.aboveLeft] = .timeRemaining
        imported.apply(to: &local)
        XCTAssertTrue(local.isEnabled)
        XCTAssertEqual(local[.aboveLeft], .timeRemaining)
        XCTAssertEqual(local[.aboveCenter], .time)
        XCTAssertEqual(local[.belowLeft], .totalDuration)
        XCTAssertEqual(local[.belowRight], .totalDuration)

        retire = true
        do {
            _ = try await client.readVideoPlaybackTime(canSync: { current })
            XCTFail("The retired profile received imported settings")
        } catch is CancellationError {}
    }

    @MainActor
    func testVideoTimelinePublicationRevalidatesResolvedChoicesRevisionAndExactCompanion() async throws {
        let server = MediaServer(session: session(.plex))
        let first = try PlexMoonbaseEndpoint("https://first.example.test")
        let second = try PlexMoonbaseEndpoint("https://second.example.test")
        var revision = 100
        var current = true
        var reads = 0
        var writes = 0
        var inherited = "time"
        var stored = "timeRemaining"
        var loseReceipt = false
        var local = VideoPlaybackTimeLayout()
        local.isEnabled = true
        local[.aboveLeft] = .elapsed
        local[.aboveCenter] = .time
        local[.belowRight] = .endsAt
        let client = MoonbaseHomeSettingsClient(server: server, companion: first, transport: { request in
            reads += 1
            XCTAssertEqual(request.url?.host, "first.example.test")
            if request.httpMethod == "POST" {
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                XCTAssertEqual(body["profile"] as? [String: String], ["playbackTimeBelowRight": "endsAt"])
                stored = "endsAt"
                revision += 1
                writes += 1
                loseReceipt = true
                return Data(#"{"Success":true}"#.utf8)
            }
            if loseReceipt {
                loseReceipt = false
                throw MediaServerError.http(503)
            }
            let slots = ["playbackTimeAboveLeft": "future", "playbackTimeBelowRight": stored]
            if request.url?.path.hasSuffix("/Resolved/mobile") == true {
                return try JSONSerialization.data(withJSONObject: slots.merging(["playbackTimeAboveCenter": inherited]) { $1 })
            }
            return try JSONSerialization.data(withJSONObject: ["lastUpdated": revision, "mobile": slots,
                                                               "tv": ["playbackTimeBelowRight": "none"]])
        })
        let initial = try await client.prepareVideoPlaybackTime(local, canSync: { current })
        XCTAssertEqual(initial.changes.wire, ["playbackTimeBelowRight": "endsAt"])
        XCTAssertEqual(writes, 0)
        let other = MoonbaseHomeSettingsClient(server: server, companion: second, transport: { _ in
            XCTFail("An approval for the first companion sent a request to the replacement")
            return Data()
        })
        do { try await other.publishVideoPlaybackTime(initial, canSync: { true }); XCTFail("Accepted another companion") }
        catch is CancellationError {}

        inherited = "elapsed"
        do { try await client.publishVideoPlaybackTime(initial, canSync: { current }); XCTFail("Accepted changed inherited fields") }
        catch {}
        inherited = "time"
        revision += 1
        do { try await client.publishVideoPlaybackTime(initial, canSync: { current }); XCTFail("Accepted a changed revision") }
        catch {}

        let retry = try await client.prepareVideoPlaybackTime(local, canSync: { current })
        let readsBeforeRetirement = reads
        current = false
        do { try await client.publishVideoPlaybackTime(retry, canSync: { current }); XCTFail("Accepted a retired profile") }
        catch is CancellationError {}
        XCTAssertEqual(reads, readsBeforeRetirement)
        XCTAssertEqual(writes, 0)
        current = true
        do { try await client.publishVideoPlaybackTime(retry, canSync: { current }); XCTFail("Expected a lost confirmation") }
        catch {}
        XCTAssertEqual(writes, 1)
        let reconciled = try await client.prepareVideoPlaybackTime(local, canSync: { current })
        XCTAssertTrue(reconciled.changes.wire.isEmpty)
        try await client.publishVideoPlaybackTime(reconciled, canSync: { current })
        XCTAssertEqual(writes, 1)
    }

    func testVideoTimelineSyncOptInIsScopedToTheExactCompanion() throws {
        let plex = session(.plex)
        let first = try XCTUnwrap(MoonbaseFeatureContext(session: plex, companion: PlexMoonbaseEndpoint("https://first.example.test")))
        let second = try XCTUnwrap(MoonbaseFeatureContext(session: plex, companion: PlexMoonbaseEndpoint("https://second.example.test")))
        var choices = VideoTimelineSyncPreferences(data: Data())
        XCTAssertFalse(choices.isEnabled(for: first))
        choices.setEnabled(true, for: first)
        XCTAssertTrue(VideoTimelineSyncPreferences(data: choices.data).isEnabled(for: first))
        XCTAssertFalse(choices.isEnabled(for: second))
    }

    func testMusicPublicationUsesOnlyTheFlutterEnumFieldInTheMobileProfile() throws {
        let companion = try PlexMoonbaseEndpoint("https://moonbase.example.test")
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(kind)),
                                                    companion: kind == .plex ? companion : nil)
            for mode in MusicPlaybackTimeDisplay.allCases {
                let request = try client.request(.publishMusicPlaybackTime(.mobile, mode))
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(request.url?.path.hasSuffix("/Moonfin/Settings/Profile/mobile") == true)
                let payload = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                XCTAssertEqual(Set(payload.keys), ["profile", "clientId"])
                XCTAssertEqual(payload["clientId"] as? String, "moonfin-native-apple")
                XCTAssertEqual(payload["profile"] as? [String: String], ["musicPlaybackTimeDisplay": mode.rawValue])
                if kind == .plex {
                    XCTAssertEqual(request.url?.host, "moonbase.example.test")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-plex")
                } else {
                    XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
                }
            }
        }
    }

    @MainActor
    func testMusicReadUsesOnlyTheResolvedProfileAndRejectsAStaleReceipt() async throws {
        var current = true
        var requests: [String] = []
        var response = Data(#"{"MusicPlaybackTimeDisplay":"timeRemaining","appearance":"future"}"#.utf8)
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            requests.append(request.url?.path ?? "")
            return response
        })
        let imported = try await client.readMusicPlaybackTime(canSync: { current })
        XCTAssertEqual(imported, .timeRemaining)
        response = Data(#"{"musicPlaybackTimeDisplay":"futureMode"}"#.utf8)
        let unknown = try await client.readMusicPlaybackTime(canSync: { current })
        XCTAssertNil(unknown)

        let retiring = MoonbaseHomeSettingsClient(server: client.server, transport: { _ in
            current = false
            return Data(#"{"musicPlaybackTimeDisplay":"endsAt"}"#.utf8)
        })
        do { _ = try await retiring.readMusicPlaybackTime(canSync: { current }); XCTFail("Accepted a retired scope") }
        catch is CancellationError {}
        XCTAssertEqual(requests, ["/root/Moonfin/Settings/Resolved/mobile", "/root/Moonfin/Settings/Resolved/mobile"])
    }

    @MainActor
    func testMusicPublishRefusesMissingOrChangedRevisionAndRetiredAccessAfterRead() async throws {
        let original = #"{"lastUpdated":13,"mobile":{"musicPlaybackTimeDisplay":"timeRemaining"}}"#
        for (initial, second, retires) in [
            (#"{"lastUpdated":true,"mobile":{"musicPlaybackTimeDisplay":"timeRemaining"}}"#, original, false),
            (original, #"{"lastUpdated":14,"mobile":{"musicPlaybackTimeDisplay":"timeRemaining"}}"#, false),
            (original, #"{"lastUpdated":13,"mobile":{"musicPlaybackTimeDisplay":"totalDuration"}}"#, false),
            (original, original, true),
        ] {
            var current = true
            var reads = 0
            let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
                XCTAssertEqual(request.httpMethod, "GET", "An unsafe profile produced a write")
                reads += 1
                if reads == 2 && retires { current = false }
                return Data((reads == 1 ? initial : second).utf8)
            })
            do { try await client.publishMusicPlaybackTime(.endsAt, canSync: { current }); XCTFail("Published a stale value") }
            catch {}
            XCTAssertLessThanOrEqual(reads, 2)
        }
    }

    @MainActor
    func testMusicPublishConfirmsTheStoredFieldAndRetryDoesNotRepeatASuccessfulWrite() async throws {
        var settings = #"{"lastUpdated":13,"mobile":{"musicPlaybackTimeDisplay":"timeRemaining"}}"#
        var writes = 0
        var didLoseReceipt = false
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            if request.httpMethod == "POST" {
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                XCTAssertEqual(body["profile"] as? [String: String], ["musicPlaybackTimeDisplay": "endsAt"])
                writes += 1
                settings = #"{"lastUpdated":14,"mobile":{"musicPlaybackTimeDisplay":"endsAt"}}"#
                return Data(#"{"Success":true}"#.utf8)
            }
            if writes == 1 && !didLoseReceipt {
                didLoseReceipt = true
                throw MediaServerError.http(503)
            }
            return Data(settings.utf8)
        })
        do { try await client.publishMusicPlaybackTime(.endsAt, canSync: { true }); XCTFail("Expected the lost confirmation") }
        catch {}
        XCTAssertTrue(didLoseReceipt)
        XCTAssertEqual(writes, 1)
        try await client.publishMusicPlaybackTime(.endsAt, canSync: { true })
        XCTAssertEqual(writes, 1)
    }

    func testMusicSyncOptInRetainsOldDevicePreferencesAndIsScopedToTheExactCompanion() throws {
        let plex = session(.plex)
        let first = try XCTUnwrap(MoonbaseFeatureContext(session: plex, companion: PlexMoonbaseEndpoint("https://first.example.test")))
        let second = try XCTUnwrap(MoonbaseFeatureContext(session: plex, companion: PlexMoonbaseEndpoint("https://second.example.test")))
        let jellyfin = try XCTUnwrap(MoonbaseFeatureContext(session: session(.jellyfin), companion: nil))
        let previousData = try JSONEncoder().encode([plex.accountID: "timeRemaining", jellyfin.session.accountID: "endsAt"])
        var preferences = MusicPlaybackTimePreferences(data: previousData)
        XCTAssertEqual(preferences.mode(for: plex.accountID), .timeRemaining)
        XCTAssertFalse(preferences.syncEnabled(for: first))
        preferences.setSyncEnabled(true, for: first)
        let restored = MusicPlaybackTimePreferences(data: previousData, syncData: preferences.syncData)
        XCTAssertTrue(restored.syncEnabled(for: first))
        XCTAssertFalse(restored.syncEnabled(for: second))
        XCTAssertFalse(restored.syncEnabled(for: jellyfin))
        XCTAssertEqual(restored.mode(for: jellyfin.session.accountID), .endsAt)
    }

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

    // Flutter deletes a confirmed custom row by stable ID in external_lists_screen.dart.
    func testRemovalOnlyChangesTheExactUnmodifiedPublishedRow() throws {
        let original = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 7), profile: .mobile).sections)
        let baseline = try original.rowReceipts()
        XCTAssertEqual(Set(baseline.keys), ["custom_row_170"])
        let reduced = try original.removing(baseline)
        XCTAssertTrue(try reduced.importedRows().isEmpty)
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)))
        let request = try client.request(.publish(.mobile, reduced))
        let raw = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
        let fields = try XCTUnwrap(raw["profile"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["homeSections"])
        XCTAssertEqual(fields["homeSections"] as? [NSDictionary], [
            ["type": "future_builtin", "order": 8, "futureField": ["retain"]] as NSDictionary
        ])
        XCTAssertEqual(try reduced.removing(baseline), reduced, "A prior successful removal is safe to confirm on retry.")

        let edited = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 8, title: "Changed Elsewhere"), profile: .mobile).sections)
        XCTAssertThrowsError(try edited.removing(baseline), "A reused identifier is not evidence the row is unchanged.")
        let duplicate = try sectionsAfterAppendingDuplicate(to: envelope(revision: 7))
        XCTAssertThrowsError(try duplicate.removing(baseline), "An ambiguous identifier is not removable.")
        XCTAssertTrue(try duplicate.rowReceipts().isEmpty)
    }

    func testOnlyOwnedUneditedRowsCanQueueRemovalAndLocalCancelKeepsTheServerRow() throws {
        let raw = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 11), profile: .mobile).sections)
        let owned = try raw.importedRows(owning: raw)
        let inherited = try raw.importedRows()
        let owner = "profile-a", other = "profile-b"
        var home = HomeLayout()
        XCTAssertEqual(home.importMoonbaseRows(owned, accountID: owner), 1)
        XCTAssertEqual(home.importMoonbaseRows(inherited, accountID: other), 1)
        let ownedRow = try XCTUnwrap(home.externalRows(accountID: owner).first)
        let inheritedRow = try XCTUnwrap(home.externalRows(accountID: other).first)
        XCTAssertTrue(home.canRemovePublishedExternalRow(ownedRow.id, accountID: owner))
        XCTAssertFalse(home.canRemovePublishedExternalRow(inheritedRow.id, accountID: other))
        XCTAssertFalse(home.removeExternalRow(inheritedRow.id, accountID: other, includingMoonbase: true))
        XCTAssertEqual(home.externalRows(accountID: other).map(\.id), [inheritedRow.id])

        var renamed = home
        var draft = ExternalHomeRow.Draft(ownedRow)
        draft.title = "Locally Renamed"
        XCTAssertTrue(renamed.saveExternalRow(try draft.row(id: ownedRow.id), replacing: ownedRow, accountID: owner))
        XCTAssertFalse(renamed.canRemovePublishedExternalRow(ownedRow.id, accountID: owner))
        XCTAssertFalse(renamed.removeExternalRow(ownedRow.id, accountID: owner, includingMoonbase: true))

        XCTAssertTrue(home.removeExternalRow(ownedRow.id, accountID: owner, includingMoonbase: true))
        var recovered = HomeLayout(data: home.data)
        let pending = recovered.pendingMoonbaseExternalRemovals(accountID: owner)
        XCTAssertEqual(pending, try raw.rowReceipts())
        XCTAssertTrue(recovered.pendingMoonbaseExternalRemovals(accountID: other).isEmpty)
        recovered.confirmMoonbaseExternalRemovals(pending, accountID: other)
        XCTAssertEqual(recovered.pendingMoonbaseExternalRemovals(accountID: owner), pending)
        recovered.cancelMoonbaseExternalRemovals(accountID: owner)
        XCTAssertTrue(recovered.pendingMoonbaseExternalRemovals(accountID: owner).isEmpty)
        XCTAssertTrue(recovered.externalRows(accountID: owner).isEmpty)
        XCTAssertEqual(recovered.importMoonbaseRows(owned, accountID: owner), 0, "Canceling a server write preserves the local hide.")
        XCTAssertEqual(try raw.importedRows().count, 1)
    }

    @MainActor
    func testLinkedEditUsesExistingMobileRowIdentityAndReconcilesAnIdenticalResult() async throws {
        let baseline = try envelope(revision: 27)
        let snapshot = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let owner = session(.jellyfin).accountID
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try snapshot.importedRows(owning: snapshot), accountID: owner), 1)
        let original = try XCTUnwrap(layout.externalRows(accountID: owner).first)
        let receipt = try XCTUnwrap(layout.ownedExternalRowReceipt(original.id, accountID: owner))
        var draft = ExternalHomeRow.Draft(original)
        draft.title = "Edited MDBList"
        draft.reference = "https://mdblist.com/lists/official/movies/anticipated"
        draft.showsUserRatings = true
        let row = try draft.row(id: original.id)
        var stored = baseline
        var requests: [URLRequest] = []
        let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            requests.append(request)
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/root/Moonfin/Settings/Profile/mobile"):
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                let profile = try XCTUnwrap(body["profile"] as? [String: Any])
                let rows = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
                XCTAssertEqual(Set(profile.keys), ["homeSections"])
                XCTAssertEqual(body["clientId"] as? String, "moonfin-native-apple")
                XCTAssertEqual(rows.count, 2)
                XCTAssertEqual(rows.first as NSDictionary?, ["type": "future_builtin", "order": 8, "futureField": ["retain"]] as NSDictionary)
                let target = try XCTUnwrap(rows.last)
                XCTAssertEqual(target["pluginSection"] as? String, "custom_row_170")
                XCTAssertEqual(target["enabled"] as? Bool, false)
                XCTAssertEqual(target["order"] as? Int, 9)
                XCTAssertEqual(target["pluginDisplayText"] as? String, "Edited MDBList")
                let definition = try MoonbaseHomeJSON.object(Data(XCTUnwrap(target["pluginAdditionalData"] as? String).utf8))
                XCTAssertEqual(definition["source"] as? String, "mdblist")
                XCTAssertEqual(definition["type"] as? String, "list_url")
                XCTAssertEqual((definition["params"] as? [String: String])?["mediatype"], "movie")
                XCTAssertEqual(definition["show_user_ratings"] as? Bool, true)
                stored = try JSONSerialization.data(withJSONObject: ["lastUpdated": 28, "mobile": profile])
                return Data(#"{"success":true}"#.utf8)
            case ("GET", "/root/Moonfin/Settings"):
                return stored
            case ("GET", "/root/Moonfin/Ping"):
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            default:
                throw MediaServerError.invalidResponse
            }
        })
        let confirmed = try await settings.saveLinkedRow(row, replacing: original, receipt: receipt) { true }
        let repeated = try await settings.saveLinkedRow(row, replacing: original, receipt: receipt) { true }
        XCTAssertEqual(repeated, confirmed)
        XCTAssertEqual(requests.filter { $0.httpMethod == "POST" }.count, 1)
        XCTAssertFalse(layout.confirmLinkedExternalRow(row, replacing: original, receipt: confirmed, accountID: "other"))
        XCTAssertTrue(layout.confirmLinkedExternalRow(row, replacing: original, receipt: confirmed, accountID: owner))
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.externalRows(accountID: owner).first?.id, original.id)
        XCTAssertEqual(restored.externalRows(accountID: owner).first?.title, row.title)
        XCTAssertEqual(restored.ownedExternalRowReceipt(original.id, accountID: owner), confirmed)
        XCTAssertFalse(restored.isEnabled(row: original.chart.homeRowID, accountID: owner))
    }

    @MainActor
    func testLinkedEditFencesTheSecondReadAndRejectsAmbiguousAndChangedRows() async throws {
        let baseline = try envelope(revision: 27)
        let sections = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let entry = try XCTUnwrap(sections.importedRows(owning: sections).first)
        let receipt = try XCTUnwrap(entry.receipt)
        var draft = ExternalHomeRow.Draft(entry.row)
        draft.title = "Edited MDBList"
        let edited = try draft.row(id: entry.row.id)
        let changed = try envelope(revision: 28, title: "Changed Elsewhere")
        let duplicate = try duplicateEnvelope(baseline)
        let missing = Data(#"{"lastUpdated":28,"mobile":{"homeSections":[]}}"#.utf8)
        let inherited = Data(#"{"lastUpdated":28,"mobile":{}}"#.utf8)
        for invalid in [changed, duplicate, missing, inherited, try envelope(revision: 0)] {
            let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return request.url?.lastPathComponent == "Ping"
                    ? Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8) : invalid
            })
            do {
                _ = try await settings.saveLinkedRow(edited, replacing: entry.row, receipt: receipt) { true }
                XCTFail("An invalid or changed server row accepted a write.")
            } catch { }
        }
        for retirement in [false, true] {
            var current = true
            var reads = 0
            let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
                XCTAssertEqual(request.httpMethod, "GET")
                if request.url?.lastPathComponent == "Ping" {
                    return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
                }
                reads += 1
                if reads == 2, retirement { current = false }
                return reads == 2 && !retirement ? changed : baseline
            })
            do {
                _ = try await settings.saveLinkedRow(edited, replacing: entry.row, receipt: receipt) { current }
                XCTFail("A raced or retired edit reached publication.")
            } catch {
                XCTAssertEqual(error is CancellationError, retirement)
            }
            XCTAssertEqual(reads, 2)
        }
    }

    func testExplicitSyncAdoptsAnOwnedPeerEditOnlyIfLocalDraftStillMatchesItsReceipt() throws {
        let old = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 27), profile: .mobile).sections)
        let new = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(
            envelope: envelope(revision: 28, title: "Changed Elsewhere"), profile: .mobile).sections)
        let oldRows = try old.importedRows(owning: old)
        let newRows = try new.importedRows(owning: new)
        var visible = HomeLayout()
        XCTAssertEqual(visible.importMoonbaseRows(oldRows, accountID: "same"), 1)
        XCTAssertEqual(visible.importMoonbaseRows(oldRows, accountID: "other"), 1)
        let original = try XCTUnwrap(visible.externalRows(accountID: "same").first)
        let unlinked = try ExternalHomeRow.Draft(title: "Local Picks", reference: "55").row()
        XCTAssertTrue(visible.saveExternalRow(unlinked, replacing: nil, accountID: "same"))
        let placement = [original.chart.homeRowID, HomeLayout.nextUp, unlinked.chart.homeRowID]
        visible.move(row: original.chart.homeRowID, aheadOf: HomeLayout.nextUp, defaults: Array(placement.reversed()), accountID: "same")
        visible.setEnabled(true, row: original.chart.homeRowID, accountID: "same")
        let priorPlacement = visible.rows(defaults: placement, accountID: "same")

        var localOnly = visible
        var localDraft = ExternalHomeRow.Draft(original)
        localDraft.title = "Local Override"
        XCTAssertTrue(localOnly.saveExternalRow(try localDraft.row(id: original.id), replacing: original, accountID: "same"))
        XCTAssertEqual(localOnly.importMoonbaseRows(newRows, accountID: "same"), 0)
        XCTAssertEqual(localOnly.externalRows(accountID: "same").first?.title, "Local Override")

        XCTAssertEqual(visible.importMoonbaseRows(try new.importedRows(), accountID: "same"), 0)
        XCTAssertEqual(visible.externalRows(accountID: "same").first?.title, original.title)
        XCTAssertEqual(visible.importMoonbaseRows(newRows, accountID: "same"), 0)
        XCTAssertEqual(visible.externalRows(accountID: "same").first?.id, original.id)
        XCTAssertEqual(visible.externalRows(accountID: "same").first?.title, "Changed Elsewhere")
        XCTAssertEqual(visible.externalRows(accountID: "other").first?.title, original.title)
        XCTAssertEqual(visible.externalRows(accountID: "same").last, unlinked)
        let updated = try XCTUnwrap(visible.ownedExternalRowReceipt(original.id, accountID: "same"))
        XCTAssertEqual(updated, newRows.first?.receipt)
        XCTAssertTrue(HomeLayout(data: visible.data).isEnabled(row: original.chart.homeRowID, accountID: "same"))
        XCTAssertEqual(visible.rows(defaults: placement, accountID: "same"), priorPlacement)
        XCTAssertTrue(visible.isEnabled(row: original.chart.homeRowID, accountID: "same"))
    }

    func testPeerEditsAcrossAChangedCompanionNeedAnExactAuthorizedBaseline() throws {
        let before = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: envelope(revision: 41), profile: .mobile).sections)
        let after = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(
            envelope: envelope(revision: 42, title: "Remote Peer Edit"), profile: .mobile).sections)
        let original = try before.importedRows(owning: before)
        let edited = try after.importedRows(owning: after)
        let account = "plex-shared-account"
        let oldCompanion = URL(string: "https://first.example.test/moonbase")!
        let newCompanion = URL(string: "https://second.example.test/moonbase")!

        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(original, accountID: account), 1)
        let initial = try XCTUnwrap(layout.externalRows(accountID: account).first)
        XCTAssertEqual(layout.importMoonbaseRows(edited, accountID: account, companionURL: oldCompanion), 0)
        XCTAssertEqual(layout.externalRows(accountID: account).first, initial, "A receipt created before endpoint binding cannot authorize a foreign edit.")

        XCTAssertEqual(layout.importMoonbaseRows(original, accountID: account, companionURL: oldCompanion), 0)
        layout = HomeLayout(data: layout.data)
        XCTAssertEqual(layout.importMoonbaseRows(edited, accountID: account, companionURL: newCompanion), 0)
        XCTAssertEqual(layout.externalRows(accountID: account).first, initial)
        XCTAssertEqual(layout.importMoonbaseRows(edited, accountID: account, companionURL: oldCompanion), 0)
        XCTAssertEqual(layout.externalRows(accountID: account).first?.id, initial.id)
        XCTAssertEqual(layout.externalRows(accountID: account).first?.title, "Remote Peer Edit")
    }

    func testPeerEditDoesNotLinkAnUnrelatedLocalDraftWithACollidingIdentifier() throws {
        var localDraft = ExternalHomeRow.Draft(title: "Local Draft", kind: .mdbListURL,
                                               reference: "https://mdblist.com/lists/official/shows/anticipated", sort: .year)
        let local = try localDraft.row()
        let data = try envelope(revision: 7)
        let raw = try MoonbaseHomeJSON.object(data)
        let profile = try XCTUnwrap(raw["mobile"] as? [String: Any])
        var rows = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        rows[1]["pluginSection"] = local.moonbaseSectionID

        func imported(_ rows: [[String: Any]]) throws -> [MoonbaseHomeSections.ImportedRow] {
            let response = try JSONSerialization.data(withJSONObject: ["lastUpdated": 7, "mobile": ["homeSections": rows]])
            let sections = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: response, profile: .mobile).sections)
            return try sections.importedRows(owning: sections)
        }

        var layout = HomeLayout()
        XCTAssertTrue(layout.saveExternalRow(local, replacing: nil, accountID: "owner"))
        XCTAssertEqual(layout.importMoonbaseRows(try imported(rows), accountID: "owner"), 0)
        XCTAssertEqual(layout.externalRows(accountID: "owner"), [local])
        XCTAssertNil(layout.ownedExternalRowReceipt(local.id, accountID: "owner"))

        localDraft.title = "Remote MDBList"
        let matching = try localDraft.row(id: local.id)
        XCTAssertTrue(layout.saveExternalRow(matching, replacing: local, accountID: "owner"))
        XCTAssertEqual(layout.importMoonbaseRows(try imported(rows), accountID: "owner"), 0)
        XCTAssertEqual(layout.externalRows(accountID: "owner").first?.linkedMoonbaseSectionID, local.moonbaseSectionID)
        XCTAssertNotNil(layout.ownedExternalRowReceipt(local.id, accountID: "owner"))
    }

    @MainActor
    func testResolvedPeerReplyIsDiscardedIfTheActiveProfileRetiresDuringTheRead() async throws {
        let raw = try envelope(revision: 47)
        let bytes = try MoonbaseHomeJSON.object(raw)
        let profile = try JSONSerialization.data(withJSONObject: XCTUnwrap(bytes["mobile"]))
        var isCurrent = true
        var writes = 0
        let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            if request.httpMethod == "POST" { writes += 1 }
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            if request.url?.lastPathComponent == "mobile" {
                isCurrent = false
                return profile
            }
            return raw
        })

        do {
            _ = try await settings.synchronize(layout: HomeLayout()) { isCurrent }
            XCTFail("The retired profile's resolved settings escaped the read.")
        } catch is CancellationError { }
        XCTAssertFalse(isCurrent)
        XCTAssertEqual(writes, 0)
    }

    @MainActor
    func testLinkedVisibilityPreservesExactSectionShapeAndLocalPreferences() async throws {
        let data = try envelope(revision: 61)
        let decoded = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: data, profile: .mobile).sections)
        let session = session(.jellyfin)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try decoded.importedRows(owning: decoded), accountID: session.accountID), 1)
        let owned = try XCTUnwrap(layout.externalRows(accountID: session.accountID).first)
        let receipt = try XCTUnwrap(layout.ownedExternalRowReceipt(owned.id, accountID: session.accountID))
        let order = [owned.chart.homeRowID, HomeLayout.featured]
        layout.move(row: owned.chart.homeRowID, aheadOf: HomeLayout.featured,
                    defaults: [HomeLayout.featured, owned.chart.homeRowID], accountID: session.accountID)
        XCTAssertFalse(layout.isEnabled(row: owned.chart.homeRowID, accountID: session.accountID))

        var current = data
        let profile = try XCTUnwrap(MoonbaseHomeJSON.value("mobile", in: MoonbaseHomeJSON.object(data)) as? [String: Any])
        let original = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        var expected = original
        expected[1]["enabled"] = true
        var writes = 0
        let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
            switch request.url?.lastPathComponent {
            case "Ping":
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            case "Settings":
                return current
            case "mobile" where request.httpMethod == "POST":
                writes += 1
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                let fields = try XCTUnwrap(body["profile"] as? [String: Any])
                XCTAssertEqual(Set(fields.keys), ["homeSections"])
                XCTAssertEqual(body["clientId"] as? String, "moonfin-native-apple")
                XCTAssertEqual(fields["homeSections"] as? [NSDictionary], expected.map { $0 as NSDictionary })
                current = try JSONSerialization.data(withJSONObject: ["lastUpdated": 61 + writes, "mobile": fields])
                return Data(#"{"success":true}"#.utf8)
            default:
                throw MediaServerError.invalidResponse
            }
        })

        let shown = try await settings.saveLinkedRowVisibility(true, row: owned, receipt: receipt) { true }
        let existing = try await settings.saveLinkedRowVisibility(true, row: owned, receipt: receipt) { true }
        XCTAssertEqual(shown, existing)
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(layout.confirmLinkedExternalRow(owned, replacing: owned, receipt: shown, accountID: session.accountID))
        XCTAssertEqual(layout.ownedExternalRowReceipt(owned.id, accountID: session.accountID), shown)
        XCTAssertEqual(layout.externalRows(accountID: session.accountID), [owned])
        XCTAssertFalse(layout.isEnabled(row: owned.chart.homeRowID, accountID: session.accountID))
        XCTAssertEqual(layout.rows(defaults: order, accountID: session.accountID), order)

        expected = original
        let hidden = try await settings.saveLinkedRowVisibility(false, row: owned, receipt: shown) { true }
        XCTAssertEqual(writes, 2)
        XCTAssertEqual(hidden, receipt)
    }

    @MainActor
    func testLegacyNullVisibilityDefaultsToVisibleAndCanBePublishedAsHidden() async throws {
        var server = try MoonbaseHomeJSON.object(envelope(revision: 63))
        var mobile = try XCTUnwrap(server["mobile"] as? [String: Any])
        var sections = try XCTUnwrap(mobile["homeSections"] as? [[String: Any]])
        sections[1]["enabled"] = NSNull()
        mobile["homeSections"] = sections
        server["mobile"] = mobile
        var data = try JSONSerialization.data(withJSONObject: server)
        let decoded = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: data, profile: .mobile).sections)
        let owned = try XCTUnwrap(decoded.importedRows(owning: decoded).first)
        let receipt = try XCTUnwrap(owned.receipt)
        XCTAssertTrue(owned.enabled)

        var writes = 0
        let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            if request.url?.lastPathComponent == "Ping" {
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            }
            if request.httpMethod == "POST" {
                writes += 1
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                let profile = try XCTUnwrap(body["profile"] as? [String: Any])
                let layout = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
                XCTAssertEqual(layout[1]["enabled"] as? Bool, false)
                data = try JSONSerialization.data(withJSONObject: ["lastUpdated": 64, "mobile": profile])
                return Data(#"{"success":true}"#.utf8)
            }
            return data
        })
        let unchanged: Data
        do {
            unchanged = try await settings.saveLinkedRowVisibility(true, row: owned.row, receipt: receipt) { true }
        } catch {
            XCTFail("The default-visible legacy row should reconcile without a write. \(error.localizedDescription)")
            return
        }
        XCTAssertEqual(unchanged, receipt)
        XCTAssertEqual(writes, 0)
        let hidden = try await settings.saveLinkedRowVisibility(false, row: owned.row, receipt: receipt) { true }
        let amended = try MoonbaseHomeJSON.object(hidden)
        XCTAssertEqual(amended["enabled"] as? Bool, false)
        XCTAssertEqual(writes, 1)
    }

    @MainActor
    func testLinkedVisibilityRejectsRacedOrRetiredOwnership() async throws {
        let original = try envelope(revision: 64)
        let changed = try envelope(revision: 65, title: "Changed Elsewhere")
        let decoded = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: original, profile: .mobile).sections)
        let entry = try XCTUnwrap(decoded.importedRows(owning: decoded).first)
        let receipt = try XCTUnwrap(entry.receipt)
        for retirement in [false, true] {
            var inScope = true
            var reads = 0
            let settings = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
                XCTAssertEqual(request.httpMethod, "GET")
                if request.url?.lastPathComponent == "Ping" {
                    return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
                }
                reads += 1
                if reads == 2, retirement { inScope = false }
                return reads == 2 && !retirement ? changed : original
            })
            do {
                _ = try await settings.saveLinkedRowVisibility(true, row: entry.row, receipt: receipt) { inScope }
                XCTFail("An outdated visibility change reached publication.")
            } catch {
                XCTAssertEqual(error is CancellationError, retirement)
            }
            XCTAssertEqual(reads, 2)
        }
    }

    @MainActor
    func testLinkedOrderUsesOnlyExactOwnedSlotsAndReconcilesWithoutAnotherPost() async throws {
        let baseline = try orderEnvelope()
        let snapshot = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let session = session(.jellyfin)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try snapshot.importedRows(owning: snapshot), accountID: session.accountID), 3)
        let linked = layout.externalRows(accountID: session.accountID)
        let first = linked[0]
        let second = linked[1]
        let disabled = linked[2]
        let local = try ExternalHomeRow.Draft(title: "Same Name", reference: "77").row()
        XCTAssertTrue(layout.saveExternalRow(local, replacing: nil, accountID: session.accountID))
        layout.move(row: second.chart.homeRowID, aheadOf: first.chart.homeRowID,
                    defaults: [first, second, disabled, local].map { $0.chart.homeRowID }, accountID: session.accountID)
        let entries = layout.linkedExternalRowOrder(accountID: session.accountID)
        XCTAssertEqual(entries.map(\.row.id), [second.id, first.id])
        XCTAssertTrue(layout.linkedExternalRowOrder(accountID: "other").isEmpty)

        let envelope = try MoonbaseHomeJSON.object(baseline)
        let profile = try XCTUnwrap(envelope["mobile"] as? [String: Any])
        let old = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        var expected = old
        expected[1] = old[3]
        expected[1]["order"] = old[1]["order"]
        expected[3] = old[1]
        expected[3]["order"] = old[3]["order"]
        var stored = baseline
        var writes = 0
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
            switch request.url?.lastPathComponent {
            case "Ping":
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            case "Settings":
                return stored
            case "mobile" where request.httpMethod == "POST":
                writes += 1
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                let fields = try XCTUnwrap(body["profile"] as? [String: Any])
                XCTAssertEqual(body["clientId"] as? String, "moonfin-native-apple")
                XCTAssertEqual(Set(fields.keys), ["homeSections"])
                XCTAssertEqual(fields["homeSections"] as? [NSDictionary], expected.map { $0 as NSDictionary })
                stored = try JSONSerialization.data(withJSONObject: ["lastUpdated": 80, "mobile": fields])
                return Data(#"{"success":true}"#.utf8)
            default:
                throw MediaServerError.invalidResponse
            }
        })

        let written = try await client.saveLinkedRowOrder(entries) { true }
        let repeated = try await client.saveLinkedRowOrder(entries) { true }
        XCTAssertEqual(repeated, written)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(Set(written.keys), Set([first.moonbaseSectionID.lowercased(), second.moonbaseSectionID.lowercased()]))
        for entry in entries {
            let proof = try XCTUnwrap(written[entry.row.moonbaseSectionID.lowercased()])
            XCTAssertTrue(layout.confirmLinkedExternalRow(entry.row, replacing: entry.row,
                                                           receipt: proof, accountID: session.accountID))
        }
        XCTAssertEqual(layout.linkedExternalRowOrder(accountID: session.accountID).map(\.row.id), [second.id, first.id])
        XCTAssertEqual(layout.externalRows(accountID: session.accountID).last, local)
        XCTAssertFalse(layout.isEnabled(row: disabled.chart.homeRowID, accountID: session.accountID))
    }

    @MainActor
    func testLinkedOrderDeclinesPartialOrAmbiguousLayoutsAndRetiredScopes() async throws {
        let baseline = try orderEnvelope()
        let original = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let session = session(.jellyfin)
        var layout = HomeLayout()
        let incoming = try original.importedRows(owning: original)
        XCTAssertEqual(layout.importMoonbaseRows(incoming, accountID: session.accountID), 3)
        let first = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: session.accountID).first)
        let second = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: session.accountID).last)
        let order = [second, first]
        let duplicate = try orderEnvelope(addingDuplicateIdentity: true)
        let rankTie = try orderEnvelope(tyingOpaqueOrder: true)
        let missing = try orderEnvelope(omittingSecond: true)
        for invalid in [duplicate, rankTie, missing] {
            let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return request.url?.lastPathComponent == "Ping"
                    ? Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8) : invalid
            })
            do {
                _ = try await client.saveLinkedRowOrder(order) { true }
                XCTFail("A missing or ambiguous layout reached publication.")
            } catch { }
        }

        var reads = 0
        var active = true
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.lastPathComponent == "Ping" { return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8) }
            reads += 1
            if reads == 2 { active = false }
            return baseline
        })
        do {
            _ = try await client.saveLinkedRowOrder(order) { active }
            XCTFail("A retired profile's linked order reached publication.")
        } catch is CancellationError { }
        XCTAssertEqual(reads, 2)

        let oldCompanion = URL(string: "https://one.example.test/moonbase")!
        let newCompanion = URL(string: "https://two.example.test/moonbase")!
        XCTAssertEqual(layout.importMoonbaseRows(incoming, accountID: "plex", companionURL: oldCompanion), 3)
        XCTAssertEqual(layout.linkedExternalRowOrder(accountID: "plex", companionURL: oldCompanion).count, 2)
        XCTAssertTrue(layout.linkedExternalRowOrder(accountID: "plex", companionURL: newCompanion).isEmpty)
    }

    func testCompleteOwnedPeerOrderMovesOnlyUntouchedLinkedSlots() throws {
        let newLayout = try peerOrderEnvelope()
        let baseline = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: orderEnvelope(), profile: .mobile).sections)
        let server = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: newLayout, profile: .mobile).sections)
        let initial = try baseline.importedRows(owning: baseline)
        let verified = try server.importedRows(owning: server)
        let account = "receiving-home"
        var local = HomeLayout()
        local.move(row: HomeLayout.nextUp, aheadOf: HomeLayout.featured,
                   defaults: [HomeLayout.featured, HomeLayout.nextUp], accountID: account)
        XCTAssertEqual(local.importMoonbaseRows(Array(initial.prefix(1)), accountID: account), 1)
        let onlyHere = try ExternalHomeRow.Draft(title: "Local list", reference: "34").row()
        XCTAssertTrue(local.saveExternalRow(onlyHere, replacing: nil, accountID: account))
        XCTAssertEqual(local.importMoonbaseRows(Array(initial.dropFirst()), accountID: account), 2)
        let baselineRows = local.externalRows(accountID: account)
        let first = baselineRows[0]
        let second = baselineRows[2]
        let disabled = baselineRows[3]
        XCTAssertEqual(baselineRows.map(\.id), [first.id, onlyHere.id, second.id, disabled.id])

        let partial = verified.filter { $0.row.moonbaseSectionID == first.moonbaseSectionID }
        XCTAssertEqual(local.importMoonbaseRows(partial, accountID: account), 0)
        XCTAssertEqual(local.externalRows(accountID: account), baselineRows)
        XCTAssertEqual(local.importMoonbaseRows(try server.importedRows(), accountID: account), 0)
        XCTAssertEqual(local.externalRows(accountID: account), baselineRows)
        XCTAssertEqual(local.importMoonbaseRows(verified, accountID: account), 0)

        let reopened = HomeLayout(data: local.data)
        XCTAssertEqual(reopened.externalRows(accountID: account).map(\.id), [second.id, onlyHere.id, first.id, disabled.id])
        let defaults = [HomeLayout.featured, HomeLayout.nextUp] + reopened.externalRows(accountID: account).map(\.chart.homeRowID)
        XCTAssertEqual(reopened.rows(defaults: defaults, accountID: account), [HomeLayout.nextUp, HomeLayout.featured,
                        second.chart.homeRowID, onlyHere.chart.homeRowID, first.chart.homeRowID, disabled.chart.homeRowID])
        XCTAssertFalse(reopened.isEnabled(row: disabled.chart.homeRowID, accountID: account))
    }

    func testPeerOrderPreservesExplicitLocalPlacementAndForeignCompanionBaseline() throws {
        let baseline = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: orderEnvelope(), profile: .mobile).sections)
        let server = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: peerOrderEnvelope(), profile: .mobile).sections)
        let initial = try baseline.importedRows(owning: baseline)
        let verified = try server.importedRows(owning: server)
        let oldCompanion = URL(string: "https://one.example.test/moonbase")!
        let newCompanion = URL(string: "https://two.example.test/moonbase")!
        var local = HomeLayout()
        XCTAssertEqual(local.importMoonbaseRows(initial, accountID: "owner", companionURL: oldCompanion), 3)
        let original = local.externalRows(accountID: "owner")
        let defaults = [HomeLayout.featured] + original.map(\.chart.homeRowID)

        var edited = local
        edited.move(row: original[0].chart.homeRowID, aheadOf: HomeLayout.featured, defaults: defaults, accountID: "owner")
        let deliberate = edited.rows(defaults: defaults, accountID: "owner")
        XCTAssertEqual(edited.importMoonbaseRows(verified, accountID: "owner", companionURL: oldCompanion), 0)
        XCTAssertEqual(edited.externalRows(accountID: "owner"), original)
        XCTAssertEqual(edited.rows(defaults: defaults, accountID: "owner"), deliberate)

        XCTAssertEqual(local.importMoonbaseRows(verified, accountID: "owner", companionURL: newCompanion), 0)
        XCTAssertEqual(local.externalRows(accountID: "owner"), original)
        XCTAssertTrue(local.externalRows(accountID: "other").isEmpty)
    }

    private func peerOrderEnvelope() throws -> Data {
        var raw = try MoonbaseHomeJSON.object(orderEnvelope())
        var profile = try XCTUnwrap(raw["mobile"] as? [String: Any])
        var sections = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        let firstRank = sections[1]["order"]
        let secondRank = sections[3]["order"]
        sections.swapAt(1, 3)
        sections[1]["order"] = firstRank
        sections[3]["order"] = secondRank
        profile["homeSections"] = sections
        raw["mobile"] = profile
        raw["lastUpdated"] = 81
        return try JSONSerialization.data(withJSONObject: raw)
    }

    private func orderEnvelope(addingDuplicateIdentity: Bool = false, tyingOpaqueOrder: Bool = false,
                               omittingSecond: Bool = false) throws -> Data {
        var raw = try MoonbaseHomeJSON.object(envelope(revision: 79))
        var mobile = try XCTUnwrap(raw["mobile"] as? [String: Any])
        var rows = try XCTUnwrap(mobile["homeSections"] as? [[String: Any]])
        rows[1]["pluginDisplayText"] = "Same Name"
        rows[1]["enabled"] = true
        rows[1]["opaque"] = ["still": [false, "there"]]
        var second = rows[1]
        second["pluginSection"] = "Custom_Row_171"
        second["order"] = 19
        second["opaque"] = ["different": [NSNull(), 3]]
        rows.append(["type": "unknown", "pluginDisplayText": "Same Name", "order": tyingOpaqueOrder ? 19 : 13,
                     "unrelated": ["kept", 12, NSNull()]])
        if !omittingSecond { rows.append(second) }
        var disabled = rows[1]
        disabled["pluginSection"] = "Custom_Row_172"
        disabled["order"] = 31
        disabled["enabled"] = false
        rows.append(disabled)
        if addingDuplicateIdentity {
            rows.append(["type": "unknown", "pluginSection": "CUSTOM_ROW_171", "pluginDisplayText": "Same Name", "order": 33])
        }
        mobile["homeSections"] = rows
        raw["mobile"] = mobile
        return try JSONSerialization.data(withJSONObject: raw)
    }

    @MainActor
    func testMixedOrderUsesConcreteGenresAndCanReconcileAnAlreadyAppliedOrder() async throws {
        let baseline = try mixedOrderEnvelope()
        let session = session(.jellyfin)
        let owned = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try owned.importedRows(owning: owned), accountID: session.accountID), 2)
        let alpha = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: session.accountID).first)
        let order = [HomeLayout.genres, HomeLayout.studios, alpha.row.chart.homeRowID]

        let original = try MoonbaseHomeJSON.object(baseline)
        let global = try XCTUnwrap(original["global"] as? [String: Any])
        let mobile = try XCTUnwrap(original["mobile"] as? [String: Any])
        let originalRows = try XCTUnwrap(mobile["homeSections"] as? [[String: Any]])
        var wanted = originalRows
        wanted.swapAt(1, 3)
        wanted[1]["order"] = originalRows[1]["order"]
        wanted[3]["order"] = originalRows[3]["order"]
        var stored = baseline
        var writes = 0
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
            switch request.url?.lastPathComponent {
            case "Ping":
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            case "Settings":
                return stored
            case "mobile" where request.httpMethod == "POST":
                writes += 1
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                let profile = try XCTUnwrap(body["profile"] as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["profile", "clientId"])
                XCTAssertEqual(Set(profile.keys), ["homeSections"])
                XCTAssertEqual(profile["homeSections"] as? [NSDictionary], wanted.map { $0 as NSDictionary })
                stored = try JSONSerialization.data(withJSONObject: ["lastUpdated": 91, "global": global, "mobile": profile])
                return Data(#"{"success":true}"#.utf8)
            default:
                throw MediaServerError.invalidResponse
            }
        })

        let firstPreview = try await client.prepareMixedHomeOrder(homeOrder: order, linked: [alpha]) { true }
        let proposed = try XCTUnwrap(firstPreview)
        XCTAssertEqual(proposed.map(\.title), ["Genres", alpha.row.title])
        XCTAssertEqual(writes, 0)
        let result = try await client.saveMixedHomeOrder(proposed) { true }
        XCTAssertEqual(Set(result.keys), [alpha.row.moonbaseSectionID.lowercased()])
        XCTAssertEqual(writes, 1)

        let refreshed = try await client.prepareMixedHomeOrder(homeOrder: order, linked: [alpha]) { true }
        let retry = try XCTUnwrap(refreshed)
        let reconciled = try await client.saveMixedHomeOrder(retry) { true }
        XCTAssertEqual(result, reconciled)
        XCTAssertEqual(writes, 1)
    }

    @MainActor
    func testMixedOrderRejectsAmbiguousBuiltinsAndAChangeToTheApprovedSlot() async throws {
        let baseline = try mixedOrderEnvelope()
        let owned = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let linked = try XCTUnwrap(owned.importedRows(owning: owned).first)
        let proof = try XCTUnwrap(linked.receipt)
        let choice = MoonbaseLinkedRowOrderEntry(row: linked.row, receipt: proof)
        let order = [HomeLayout.genres, HomeLayout.studios, choice.row.chart.homeRowID]
        let duplicate = try mixedOrderEnvelope(duplicateGenres: true)
        let changed = try mixedOrderEnvelope(changedGenres: true)
        let malformed = try mixedOrderEnvelope(malformedGenres: true)
        var current = duplicate
        var writes = 0
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            if request.httpMethod == "POST" { writes += 1 }
            if request.url?.lastPathComponent == "Ping" {
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            }
            return current
        })

        let ambiguous = try await client.prepareMixedHomeOrder(homeOrder: order, linked: [choice]) { true }
        XCTAssertNil(ambiguous)
        current = malformed
        let unrecognized = try await client.prepareMixedHomeOrder(homeOrder: order, linked: [choice]) { true }
        XCTAssertNil(unrecognized, "Flutter treats a malformed built-in wire name as unknown.")
        current = baseline
        let preview = try await client.prepareMixedHomeOrder(homeOrder: order, linked: [choice]) { true }
        let proposed = try XCTUnwrap(preview)
        current = changed
        do {
            _ = try await client.saveMixedHomeOrder(proposed) { true }
            XCTFail("A changed owned built-in should not be moved under a stale preview.")
        } catch { }
        XCTAssertEqual(writes, 0)
    }

    private func mixedOrderEnvelope(duplicateGenres: Bool = false, changedGenres: Bool = false,
                                    malformedGenres: Bool = false) throws -> Data {
        var raw = try MoonbaseHomeJSON.object(orderEnvelope())
        var profile = try XCTUnwrap(raw["mobile"] as? [String: Any])
        var rows = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        rows[3] = ["type": malformedGenres ? " Genres " : "genres", "enabled": true, "order": 19,
                   "opaque": ["sentinel": changedGenres ? "changed" : "original"]]
        if duplicateGenres { rows.append(["kind": "builtin", "type": "genres", "enabled": true, "order": 25]) }
        profile["homeSections"] = rows
        raw["mobile"] = profile
        raw["global"] = ["homeSections": [["type": "studios", "enabled": true, "order": 1]]]
        raw["lastUpdated"] = changedGenres ? 90 : 89
        return try JSONSerialization.data(withJSONObject: raw)
    }

    @MainActor
    func testActivityOrderRequiresTheConcreteModeAndMovesTheHiddenMergedPartner() async throws {
        var profile = try activityOrderEnvelope(merged: false, nextEnabled: true)
        let original = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: profile, profile: .mobile).sections)
        let imported = try XCTUnwrap(original.importedRows(owning: original).first)
        let linked = MoonbaseLinkedRowOrderEntry(row: imported.row, receipt: try XCTUnwrap(imported.receipt))
        let localOrder = [HomeLayout.resume, HomeLayout.nextUp, imported.row.chart.homeRowID]
        var writes = 0
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            if request.httpMethod == "POST" { writes += 1 }
            if request.url?.lastPathComponent == "Ping" {
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            }
            return profile
        })

        let split = try await client.prepareMixedHomeOrder(homeOrder: localOrder, linked: [linked], localActivityMerged: false) { true }
        XCTAssertEqual(split?.map(\.title), ["Continue Watching", "Next Up", imported.row.title])
        XCTAssertEqual(split?.compactMap(\.activityMerged), [false, false])
        let localOverride = try await client.prepareMixedHomeOrder(homeOrder: localOrder, linked: [linked],
                                                                   localActivityMerged: true) { true }
        XCTAssertNil(localOverride)

        profile = try activityOrderEnvelope(merged: true, nextEnabled: false)
        let combined = try await client.prepareMixedHomeOrder(homeOrder: [HomeLayout.resume, imported.row.chart.homeRowID],
                                                              linked: [linked], localActivityMerged: true) { true }
        XCTAssertEqual(combined?.map(\.title), ["Continue Watching", "Next Up", imported.row.title])
        XCTAssertEqual(combined?.compactMap(\.activityMerged), [true, true])

        profile = try activityOrderEnvelope(merged: nil, nextEnabled: false)
        let inheritedMode = try await client.prepareMixedHomeOrder(homeOrder: localOrder, linked: [linked],
                                                                  localActivityMerged: true) { true }
        XCTAssertNil(inheritedMode)

        profile = try activityOrderEnvelope(merged: true, nextEnabled: false, omittingPartner: true)
        let inheritedPartner = try await client.prepareMixedHomeOrder(homeOrder: localOrder, linked: [linked],
                                                                     localActivityMerged: true) { true }
        XCTAssertNil(inheritedPartner)

        profile = try activityOrderEnvelope(merged: true, nextEnabled: false, introducingGap: true)
        do {
            _ = try await client.prepareMixedHomeOrder(homeOrder: localOrder, linked: [linked], localActivityMerged: true) { true }
            XCTFail("A group should decline an order whose new slots would split the partners around an unrelated row.")
        } catch { }
        XCTAssertEqual(writes, 0)
    }

    @MainActor
    func testActivityOrderRejectsAStaleConcreteCapabilityBeforeWriting() async throws {
        let baseline = try activityOrderEnvelope(merged: true, nextEnabled: false)
        let split = try activityOrderEnvelope(merged: false, nextEnabled: false)
        let sections = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let imported = try XCTUnwrap(sections.importedRows(owning: sections).first)
        let row = MoonbaseLinkedRowOrderEntry(row: imported.row, receipt: try XCTUnwrap(imported.receipt))
        var reads = 0
        var writes = 0
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.jellyfin)), transport: { request in
            if request.httpMethod == "POST" { writes += 1 }
            if request.url?.lastPathComponent == "Ping" {
                return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
            }
            reads += 1
            return reads >= 3 ? split : baseline
        })

        let preview = try await client.prepareMixedHomeOrder(homeOrder: [HomeLayout.resume, row.row.chart.homeRowID],
                                                             linked: [row], localActivityMerged: true) { true }
        let proposed = try XCTUnwrap(preview)
        do {
            _ = try await client.saveMixedHomeOrder(proposed) { true }
            XCTFail("Changing the merge field at the last read must invalidate the proposed pair even at the same revision.")
        } catch { }
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(writes, 0)
    }

    private func activityOrderEnvelope(merged: Bool?, nextEnabled: Bool, omittingPartner: Bool = false,
                                       introducingGap: Bool = false) throws -> Data {
        var raw = try MoonbaseHomeJSON.object(envelope(revision: 97))
        var profile = try XCTUnwrap(raw["mobile"] as? [String: Any])
        var rows = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        rows[1]["enabled"] = true
        rows[1]["order"] = 9
        if introducingGap { rows.append(["type": "unknown", "order": 10, "opaque": [1, NSNull()]]) }
        rows.append(["type": "resume", "enabled": true, "order": 11, "opaque": ["keep": 1]])
        if !omittingPartner {
            rows.append(["kind": "builtin", "type": "nextup", "enabled": nextEnabled, "order": 12])
        }
        rows.append(["kind": "future", "type": "resume", "order": 21])
        profile["homeSections"] = rows
        profile["mergeContinueWatchingNextUp"] = merged
        raw["mobile"] = profile
        raw["global"] = ["mergeContinueWatchingNextUp": true, "homeSections": [["type": "nextup", "enabled": true, "order": 1]]]
        return try JSONSerialization.data(withJSONObject: raw)
    }

    private func sectionsAfterAppendingDuplicate(to data: Data) throws -> MoonbaseHomeSections {
        try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: duplicateEnvelope(data), profile: .mobile).sections)
    }

    private func duplicateEnvelope(_ data: Data) throws -> Data {
        var raw = try MoonbaseHomeJSON.object(data)
        var mobile = try XCTUnwrap(raw["mobile"] as? [String: Any])
        var values = try XCTUnwrap(mobile["homeSections"] as? [[String: Any]])
        values.append(try XCTUnwrap(values.last))
        mobile["homeSections"] = values
        raw["mobile"] = mobile
        return try JSONSerialization.data(withJSONObject: raw)
    }

    @MainActor
    func testReceivedMixedOrderRequiresAnUnchangedConcreteAndMatchingResolvedProfile() async throws {
        let baseline = try mixedOrderEnvelope()
        let session = session(.jellyfin)
        let baselineObject = try MoonbaseHomeJSON.object(baseline)
        let mobile = try XCTUnwrap(baselineObject["mobile"] as? [String: Any])
        let originalRows = try XCTUnwrap(mobile["homeSections"] as? [[String: Any]])
        let originalSections = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: baseline, profile: .mobile).sections)
        let available = try originalSections.importedRows(owning: originalSections)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(available, accountID: session.accountID), 2)
        layout.setEnabled(true, row: HomeLayout.genres, accountID: session.accountID)
        let alpha = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: session.accountID).first?.row)
        let defaults = [HomeLayout.genres, HomeLayout.studios, alpha.chart.homeRowID]
        let intended = [alpha.chart.homeRowID, HomeLayout.genres]
        var rawSettings = baseline
        var resolved = mobile
        var settingsReads = 0
        var race = false
        var retired = false
        var retireOnResolved = false
        var requestMethods: [String] = []
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
            requestMethods.append(try XCTUnwrap(request.httpMethod))
            if request.url?.lastPathComponent == "Settings" {
                settingsReads += 1
                if race && settingsReads == 2 {
                    var changed = try MoonbaseHomeJSON.object(self.mixedOrderEnvelope(changedGenres: true))
                    changed["lastUpdated"] = baselineObject["lastUpdated"]
                    return try JSONSerialization.data(withJSONObject: changed)
                }
                return rawSettings
            }
            XCTAssertTrue(request.url?.path.hasSuffix("/Moonfin/Settings/Resolved/mobile") == true)
            if retireOnResolved { retired = true }
            return try JSONSerialization.data(withJSONObject: resolved)
        })

        let valid = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { !retired }
        XCTAssertEqual(valid.peerMixedOrder?.rows, intended)
        XCTAssertEqual(settingsReads, 2)
        XCTAssertEqual(layout.externalRows(accountID: session.accountID).count, 2)
        XCTAssertEqual(Set(requestMethods), ["GET"])

        resolved["homeSections"] = originalRows.filter { $0["type"] as? String != "genres" } +
            [["type": "studios", "enabled": true, "order": 19]]
        let partial = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { !retired }
        XCTAssertNil(partial.peerMixedOrder)

        resolved = mobile
        rawSettings = try mixedOrderEnvelope(duplicateGenres: true)
        resolved = try XCTUnwrap(try MoonbaseHomeJSON.object(rawSettings)["mobile"] as? [String: Any])
        let ambiguous = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { !retired }
        XCTAssertNil(ambiguous.peerMixedOrder)

        settingsReads = 0
        rawSettings = baseline
        resolved = mobile
        race = true
        let unstable = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { !retired }
        XCTAssertNil(unstable.peerMixedOrder)
        XCTAssertEqual(settingsReads, 2)
        race = false

        var foreign = HomeLayout()
        XCTAssertEqual(foreign.importMoonbaseRows(available, accountID: session.accountID,
                                                  companionURL: URL(string: "https://elsewhere.example.test")), 2)
        foreign.setEnabled(true, row: HomeLayout.genres, accountID: session.accountID)
        let foreignRow = try XCTUnwrap(foreign.externalRows(accountID: session.accountID).first)
        let wrongOwner = try await client.synchronize(layout: foreign,
            peerOrderDefaults: [HomeLayout.genres, foreignRow.chart.homeRowID]) { !retired }
        XCTAssertNil(wrongOwner.peerMixedOrder)

        retireOnResolved = true
        do {
            _ = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { !retired }
            XCTFail("A retired active profile received a placement change")
        } catch is CancellationError {}
        XCTAssertEqual(Set(requestMethods), ["GET"])
    }

    func testPeerMixedOrderPreservesNativeSlotsLocalMovesAndEndpointScope() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://media.example.test/root"))
        let differentEndpoint = try XCTUnwrap(URL(string: "https://other.example.test/root"))
        let account = "moonbase-peer-mixed"
        let source = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: mixedOrderEnvelope(), profile: .mobile).sections)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try source.importedRows(owning: source), accountID: account), 2)
        let alpha = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: account).first?.row)
        let alphaID = alpha.chart.homeRowID
        let defaults = [HomeLayout.featured, HomeLayout.genres, HomeLayout.studios, alphaID, HomeLayout.resume]
        let peerOrder = MoonbasePeerHomeOrder(rows: [alphaID, HomeLayout.genres])
        let applied = [HomeLayout.featured, alphaID, HomeLayout.studios, HomeLayout.genres, HomeLayout.resume]
        layout.setEnabled(true, row: HomeLayout.genres, accountID: account)
        XCTAssertTrue(layout.applyMoonbasePeerOrder(peerOrder, endpoint: endpoint, defaults: defaults, accountID: account))
        var reopened = HomeLayout(data: layout.data)
        XCTAssertEqual(reopened.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint), applied)
        XCTAssertEqual(reopened.enabledRows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint),
                       [HomeLayout.featured, alphaID, HomeLayout.genres, HomeLayout.resume])
        XCTAssertEqual(reopened.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: differentEndpoint), defaults)
        XCTAssertEqual(reopened.rows(defaults: defaults, accountID: "other", moonbaseOrderEndpoint: endpoint), defaults)
        XCTAssertFalse(reopened.isEnabled(row: HomeLayout.studios, accountID: account))

        reopened.move(row: HomeLayout.genres, aheadOf: alphaID, defaults: defaults, accountID: account,
                      moonbaseOrderEndpoint: endpoint)
        let manual = [HomeLayout.featured, HomeLayout.genres, alphaID, HomeLayout.studios, HomeLayout.resume]
        XCTAssertEqual(reopened.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint), manual)
        XCTAssertFalse(reopened.applyMoonbasePeerOrder(peerOrder, endpoint: endpoint, defaults: defaults, accountID: account))
        XCTAssertEqual(reopened.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint), manual)
    }

    @MainActor
    func testActivityGroupingImportUsesTypedProfileBooleanAndCurrentScope() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = session(kind)
            var response = #"{"mergeContinueWatchingNextUp":true}"#
            var current = true
            var retireOnRead = false
            let client = MoonbaseHomeSettingsClient(server: MediaServer(session: session), transport: { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
                if request.url?.lastPathComponent == "Ping" {
                    return Data(#"{"installed":true,"settingsSyncEnabled":true}"#.utf8)
                }
                XCTAssertTrue(request.url?.path.hasSuffix("/Moonfin/Settings/Resolved/mobile") == true)
                if retireOnRead { current = false }
                return Data(response.utf8)
            })
            let tv = try client.request(.publishActivityGrouping(.tv, true))
            XCTAssertTrue(tv.url?.path.hasSuffix("/Moonfin/Settings/Profile/tv") == true)
            let body = try MoonbaseHomeJSON.object(XCTUnwrap(tv.httpBody))
            let fields = try XCTUnwrap(body["profile"] as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["mergeContinueWatchingNextUp"])
            XCTAssertEqual(MoonbaseHomeJSON.boolean("mergeContinueWatchingNextUp", in: fields), true)
            let merged = try await client.readActivityGrouping(profile: .mobile) { current }
            XCTAssertEqual(merged, true)
            response = #"{"mergeContinueWatchingNextUp":false}"#
            let split = try await client.readActivityGrouping(profile: .mobile) { current }
            XCTAssertEqual(split, false)
            response = #"{"mergeContinueWatchingNextUp":null}"#
            let inheritedMissing = try await client.readActivityGrouping(profile: .mobile) { current }
            XCTAssertNil(inheritedMissing)
            response = #"{"mergeContinueWatchingNextUp":1}"#
            do {
                _ = try await client.readActivityGrouping(profile: .mobile) { current }
                XCTFail("A numeric value was interpreted as the typed setting.")
            } catch MediaServerError.invalidResponse {}

            response = #"{"mergeContinueWatchingNextUp":true}"#
            retireOnRead = true
            do {
                _ = try await client.readActivityGrouping(profile: .mobile) { current }
                XCTFail("A retired profile received the grouping preference.")
            } catch is CancellationError {}
        }

        let unavailable = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.plex)), transport: { _ in
            XCTFail("A provider without the pinned grouping contract made a request.")
            throw MediaServerError.invalidResponse
        })
        do {
            _ = try await unavailable.readActivityGrouping(profile: .mobile) { true }
            XCTFail("A provider without the pinned contract was used.")
        } catch MediaServerError.http(403) {}
    }

    @MainActor
    func testActivityGroupingPublishesOnlyTheApprovedBooleanAndReconcilesAnUncertainReadback() async throws {
        let base = session(.jellyfin)
        var revision = 92
        var stored: Bool? = nil
        var supports = true
        var current = true
        var writes = 0
        var loseReadback = false
        var retireOnSettings = false
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: base), transport: { request in
            switch request.url?.lastPathComponent {
            case "Ping":
                return try JSONSerialization.data(withJSONObject: ["installed": true, "settingsSyncEnabled": supports])
            case "Settings":
                if retireOnSettings { current = false }
                if loseReadback, writes == 1 {
                    loseReadback = false
                    throw MediaServerError.http(503)
                }
                let profile: [String: Any] = ["mergeContinueWatchingNextUp": stored.map { $0 as Any } ?? NSNull(),
                                               "homeSections": [["type": "resume", "order": 13]], "opaque": ["keep"]]
                return try JSONSerialization.data(withJSONObject: [
                    "lastUpdated": revision, "mobile": profile, "global": ["mergeContinueWatchingNextUp": false]
                ])
            case "mobile" where request.httpMethod == "POST":
                writes += 1
                XCTAssertTrue(request.url?.path.hasSuffix("/Moonfin/Settings/Profile/mobile") == true)
                let body = try MoonbaseHomeJSON.object(XCTUnwrap(request.httpBody))
                XCTAssertEqual(Set(body.keys), ["clientId", "profile"])
                let profile = try XCTUnwrap(body["profile"] as? [String: Any])
                XCTAssertEqual(Set(profile.keys), ["mergeContinueWatchingNextUp"])
                XCTAssertEqual(MoonbaseHomeJSON.boolean("mergeContinueWatchingNextUp", in: profile), false)
                stored = false
                revision += 1
                return Data(#"{"success":true}"#.utf8)
            default:
                throw MediaServerError.invalidResponse
            }
        })

        let missing = try await client.prepareActivityGrouping(false, profile: .mobile) { current }
        let approved = try XCTUnwrap(missing, "An inherited default still needs explicit ownership of the requested field")
        XCTAssertEqual(writes, 0)
        let otherClient = MoonbaseHomeSettingsClient(server: MediaServer(session: session(.emby)), transport: { _ in
            XCTFail("An approval from a different profile reached the network.")
            throw MediaServerError.invalidResponse
        })
        do {
            try await otherClient.publishActivityGrouping(approved) { true }
            XCTFail("A publication approval crossed authenticated profiles.")
        } catch is CancellationError {}

        stored = true
        do {
            try await client.publishActivityGrouping(approved) { current }
            XCTFail("A peer changed the value at the same revision after preview.")
        } catch { XCTAssertFalse(error is CancellationError) }
        XCTAssertEqual(writes, 0)

        let fresh = try await client.prepareActivityGrouping(false, profile: .mobile) { current }
        let refreshed = try XCTUnwrap(fresh)
        supports = false
        do {
            try await client.publishActivityGrouping(refreshed) { current }
            XCTFail("Revoked Settings Sync capability allowed a POST.")
        } catch MediaServerError.http(403) {}
        XCTAssertEqual(writes, 0)
        supports = true

        retireOnSettings = true
        do {
            try await client.publishActivityGrouping(refreshed) { current }
            XCTFail("A retired account allowed a POST.")
        } catch is CancellationError {}
        XCTAssertEqual(writes, 0)
        current = true
        retireOnSettings = false

        loseReadback = true
        do {
            try await client.publishActivityGrouping(refreshed) { current }
            XCTFail("An unconfirmed write appeared successful.")
        } catch MediaServerError.http(503) {}
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(stored, false)
        let retry = try await client.prepareActivityGrouping(false, profile: .mobile) { current }
        XCTAssertNil(retry)
        XCTAssertEqual(writes, 1)
    }

    func testActivityGroupingSyncOptInIsPerAccountAndPreservesLegacyDefaults() throws {
        let legacy = Data(#"{"mine":{"order":[],"hidden":[],"pinned":[],"mergesContinueWatchingAndNextUp":true}}"#.utf8)
        var layout = HomeLayout(data: legacy)
        XCTAssertTrue(layout.mergesContinueWatchingAndNextUp(accountID: "mine"))
        XCTAssertFalse(layout.syncsActivityGrouping(accountID: "mine"))
        XCTAssertFalse(layout.mergesContinueWatchingAndNextUp(accountID: "different"))
        layout.setSyncsActivityGrouping(true, accountID: "mine")
        var reopened = HomeLayout(data: layout.data)
        XCTAssertTrue(reopened.syncsActivityGrouping(accountID: "mine"))
        XCTAssertFalse(reopened.syncsActivityGrouping(accountID: "different"))
        reopened.setSyncsActivityGrouping(false, accountID: "mine")
        XCTAssertFalse(reopened.syncsActivityGrouping(accountID: "mine"))
        XCTAssertTrue(reopened.mergesContinueWatchingAndNextUp(accountID: "mine"))
    }

    @MainActor
    func testReceivedActivityOrderRequiresExactMatchingExplicitGroupingAndStablePair() async throws {
        let user = session(.jellyfin)
        var stored = try activityOrderEnvelope(merged: false, nextEnabled: true)
        let owned = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(envelope: stored, profile: .mobile).sections)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try owned.importedRows(owning: owned), accountID: user.accountID), 1)
        let alpha = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: user.accountID).first?.row.chart.homeRowID)
        let defaults = [HomeLayout.resume, HomeLayout.nextUp, alpha]
        var sameRevisionReplacement: Data?
        var changeAtRepeat = false
        var settingsReads = 0
        var writes = 0
        var resolvedMode: Bool? = false
        let client = MoonbaseHomeSettingsClient(server: MediaServer(session: user), transport: { request in
            if request.httpMethod == "POST" { writes += 1 }
            if request.url?.lastPathComponent == "Settings" {
                settingsReads += 1
                if changeAtRepeat, settingsReads == 2, let sameRevisionReplacement { return sameRevisionReplacement }
                return stored
            }
            XCTAssertTrue(request.url?.path.hasSuffix("/Moonfin/Settings/Resolved/mobile") == true)
            var resolved = try XCTUnwrap(try MoonbaseHomeJSON.object(stored)["mobile"] as? [String: Any])
            resolved["mergeContinueWatchingNextUp"] = resolvedMode
            return try JSONSerialization.data(withJSONObject: resolved)
        })

        let split = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertEqual(split.peerMixedOrder?.rows, [alpha, HomeLayout.resume, HomeLayout.nextUp])
        XCTAssertEqual(split.peerMixedOrder?.activityMerged, false)

        stored = try activityOrderEnvelope(merged: true, nextEnabled: false)
        resolvedMode = true
        let localOverride = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertNil(localOverride.peerMixedOrder)
        layout.setMergesContinueWatchingAndNextUp(true, accountID: user.accountID)

        let merged = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertEqual(merged.peerMixedOrder?.rows, [alpha, HomeLayout.resume])
        XCTAssertEqual(merged.peerMixedOrder?.activityMerged, true)

        stored = try activityOrderEnvelope(merged: nil, nextEnabled: false)
        let inherited = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertNil(inherited.peerMixedOrder)
        stored = try activityOrderEnvelope(merged: true, nextEnabled: false, omittingPartner: true)
        let missingPartner = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertNil(missingPartner.peerMixedOrder)

        stored = try activityOrderEnvelope(merged: true, nextEnabled: false)
        var gap = try MoonbaseHomeJSON.object(stored)
        var profile = try XCTUnwrap(gap["mobile"] as? [String: Any])
        var rows = try XCTUnwrap(profile["homeSections"] as? [[String: Any]])
        let next = try XCTUnwrap(rows.firstIndex { $0["type"] as? String == "nextup" })
        rows[next]["order"] = 15
        rows.insert(["type": "future", "order": 13, "opaque": [NSNull(), 1]], at: next)
        profile["homeSections"] = rows
        gap["mobile"] = profile
        stored = try JSONSerialization.data(withJSONObject: gap)
        let nonadjacent = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertNil(nonadjacent.peerMixedOrder)

        stored = try activityOrderEnvelope(merged: true, nextEnabled: false)
        sameRevisionReplacement = try activityOrderEnvelope(merged: false, nextEnabled: false)
        settingsReads = 0
        changeAtRepeat = true
        let stale = try await client.synchronize(layout: layout, peerOrderDefaults: defaults) { true }
        XCTAssertNil(stale.peerMixedOrder)
        XCTAssertEqual(settingsReads, 2)
        XCTAssertEqual(writes, 0)
    }

    func testReceivedActivityPlacementFollowsLocalModeWithoutRewritingOtherRows() throws {
        let user = session(.jellyfin)
        let endpoint = user.baseURL
        let account = user.accountID
        let source = try XCTUnwrap(MoonbaseHomeLayoutSnapshot(
            envelope: activityOrderEnvelope(merged: false, nextEnabled: true), profile: .mobile
        ).sections)
        var layout = HomeLayout()
        XCTAssertEqual(layout.importMoonbaseRows(try source.importedRows(owning: source), accountID: account), 1)
        let alpha = try XCTUnwrap(layout.linkedExternalRowOrder(accountID: account).first?.row.chart.homeRowID)
        let defaults = [HomeLayout.featured, HomeLayout.resume, HomeLayout.nextUp, HomeLayout.studios, alpha]
        let splitOrder = MoonbasePeerHomeOrder(rows: [HomeLayout.resume, alpha, HomeLayout.nextUp], activityMerged: false)
        XCTAssertTrue(layout.applyMoonbasePeerOrder(splitOrder, endpoint: endpoint, defaults: defaults, accountID: account))
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint),
                       [HomeLayout.featured, HomeLayout.resume, alpha, HomeLayout.studios, HomeLayout.nextUp])
        XCTAssertFalse(layout.mergesContinueWatchingAndNextUp(accountID: account))

        layout.setMergesContinueWatchingAndNextUp(true, accountID: account)
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint), defaults)
        let groupedOrder = MoonbasePeerHomeOrder(rows: [alpha, HomeLayout.resume], activityMerged: true)
        XCTAssertTrue(layout.applyMoonbasePeerOrder(groupedOrder, endpoint: endpoint, defaults: defaults, accountID: account))
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint),
                       [HomeLayout.featured, alpha, HomeLayout.nextUp, HomeLayout.studios, HomeLayout.resume])
        XCTAssertTrue(layout.isEnabled(row: HomeLayout.nextUp, accountID: account))
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.studios, accountID: account))

        var reopened = HomeLayout(data: layout.data)
        XCTAssertEqual(reopened.enabledRows(defaults: defaults, accountID: account, mergingActivity: true,
                                            moonbaseOrderEndpoint: endpoint), [HomeLayout.featured, alpha, HomeLayout.resume])
        reopened.move(row: HomeLayout.resume, aheadOf: alpha, defaults: defaults, accountID: account, moonbaseOrderEndpoint: endpoint)
        XCTAssertFalse(reopened.applyMoonbasePeerOrder(groupedOrder, endpoint: endpoint, defaults: defaults, accountID: account))
        XCTAssertEqual(reopened.enabledRows(defaults: defaults, accountID: account, mergingActivity: true,
                                            moonbaseOrderEndpoint: endpoint), [HomeLayout.featured, HomeLayout.resume, alpha])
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
