import Foundation
import XCTest
@testable import MoonfinNative

final class HomeLayoutTests: XCTestCase {
    private let defaults = ["builtin:resume", "builtin:latest", "library:movies", "library:shows"]

    // test/data/services/row_query_fields_test.dart
    func testContinueListeningRequestUsesAuthenticatedAudioResumeAndArtistFields() throws {
        func session(_ kind: ServerKind, token: String? = nil) -> ServerSession {
            let suffix = kind == .emby ? "/root/emby" : "/root"
            return ServerSession(baseURL: URL(string: "https://fixture.example.test" + suffix)!, serverName: "Fixture",
                                 kind: kind, userID: "viewer", userName: "Viewer",
                                 token: token ?? "fixture-\(kind.rawValue)", deviceID: "phone")
        }
        for kind in [ServerKind.jellyfin, .emby] {
            let session = session(kind)
            let server = MediaServer(session: session)
            for compact in [false, true] {
                let request = try server.request(for: .resumeAudio(startIndex: 6, limit: 18, compact: compact))
                let url = try XCTUnwrap(request.url)
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(url.path, kind == .jellyfin ? "/root/UserItems/Resume" : "/root/emby/Users/viewer/Items/Resume")
                XCTAssertEqual(values["MediaTypes"], "Audio")
                XCTAssertEqual(values["StartIndex"], "6")
                XCTAssertEqual(values["Limit"], "18")
                let fields = Set((values["Fields"] ?? "").split(separator: ",").map(String.init))
                XCTAssertTrue(fields.isSuperset(of: ["Artists", "AlbumArtist", "UserData"]))
                XCTAssertEqual(fields.contains("Overview"), !compact)
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-\(kind.rawValue)\"") == true)

                let video = try server.request(for: .resume(startIndex: 0))
                let videoQuery = try XCTUnwrap(URLComponents(url: try XCTUnwrap(video.url), resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(videoQuery.first { $0.name == "MediaTypes" }?.value, "Video")
                XCTAssertFalse(videoQuery.first { $0.name == "Fields" }?.value?.contains("Artists") == true)
            }
        }
        XCTAssertThrowsError(try MediaServer(session: session(.plex)).request(for: .resumeAudio(startIndex: 0)))
        XCTAssertThrowsError(try MediaServer(session: session(.jellyfin, token: "")).request(for: .resumeAudio(startIndex: 0))) {
            guard case MediaServerError.http(401) = $0 else { return XCTFail("Expected an authenticated profile.") }
        }
    }

    func testContinueListeningPagesRawOffsetsWhileFilteringAndDeduplicatingBookmarks() {
        let music = MediaItem(id: "audio", name: "Track", type: "Audio", runtimeTicks: 100, artists: ["Artist"],
                              userData: .init(positionTicks: 23, played: false))
        let movie = MediaItem(id: "video", name: "Movie", type: "Movie", runtimeTicks: 100,
                              userData: .init(positionTicks: 23, played: false))
        let finished = MediaItem(id: "finished", name: "Old Book", type: "AudioBook", runtimeTicks: 100,
                                 userData: .init(positionTicks: 99, played: true))
        let book = MediaItem(id: "book", name: "Book", type: "AudioBook", runtimeTicks: 100,
                             userData: .init(positionTicks: 12, played: false))
        var shelf = HomeListeningPage()
        shelf.append(MediaPage(items: [music, movie, finished], total: 5))
        XCTAssertEqual(shelf.items.map(\.id), ["audio"])
        XCTAssertEqual(shelf.items.first?.metadata, "Artist")
        XCTAssertEqual(shelf.nextOffset, 3)
        shelf.append(MediaPage(items: [music, book], total: 5))
        XCTAssertEqual(shelf.items.map(\.id), ["audio", "book"])
        XCTAssertNil(shelf.nextOffset)
        shelf.append(MediaPage(items: [movie], total: 100))
        XCTAssertEqual(shelf.items.map(\.id), ["audio", "book"])

        var emptyPage = HomeListeningPage()
        emptyPage.append(MediaPage(items: [], total: 50))
        XCTAssertNil(emptyPage.nextOffset)
    }

    // lib/preference/home_section_config.dart
    func testContinueListeningVisibilityStartsOffAndIsLocalToTheAccount() {
        let row = HomeLayout.resumeAudio
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: row, accountID: "owner"))
        layout.setEnabled(true, row: row, accountID: "owner")
        let saved = HomeLayout(data: layout.data)
        XCTAssertTrue(saved.isEnabled(row: row, accountID: "owner"))
        XCTAssertFalse(saved.isEnabled(row: row, accountID: "guest"))
    }

    // lib/preference/home_section_config.dart
    func testNewRowsAppendAfterSavedOrderAndKeepTheirDefaultVisibility() {
        var layout = HomeLayout()
        layout.setEnabled(false, row: "builtin:resume", accountID: "owner")
        layout.move(row: "library:movies", aheadOf: "builtin:resume", defaults: defaults, accountID: "owner")
        let saved = HomeLayout(data: layout.data)
        let rows = saved.rows(defaults: defaults + ["library:music"], accountID: "owner")
        XCTAssertEqual(rows, ["library:movies", "builtin:resume", "builtin:latest", "library:shows", "library:music"])
        XCTAssertEqual(saved.enabledRows(defaults: rows, accountID: "owner"),
                       ["library:movies", "builtin:latest", "library:shows", "library:music"])
    }

    func testUnavailableRowsRetainPositionsAndSettingsAcrossAccounts() {
        var layout = HomeLayout()
        layout.setEnabled(false, row: "library:movies", accountID: "owner")
        layout.move(row: "library:movies", aheadOf: "builtin:resume", defaults: defaults, accountID: "owner")
        let available = defaults.filter { $0 != "library:movies" }
        layout.move(row: "library:shows", aheadOf: "builtin:latest", defaults: available, accountID: "owner")
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: "owner").first, "library:movies")
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "guest"), defaults)
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: "guest"), defaults)
    }

    // test/ui/screens/home/row_see_all_test.dart
    func testPinnedLibraryUsesStableIdentityDespiteRenamingAndCanBeRemoved() {
        var layout = HomeLayout()
        layout.setPinned(true, libraryID: "library-42", accountID: "owner")
        let renamed = MediaItem(id: "library-42", name: "Renamed", type: "CollectionFolder")
        let next = MediaItem(id: "library-51", name: "Original Name", type: "CollectionFolder")
        XCTAssertEqual(HomeLayout(data: layout.data).pinned(in: [renamed, next], accountID: "owner"), [renamed])
        XCTAssertTrue(layout.pinned(in: [renamed, next], accountID: "guest").isEmpty)
        layout.setPinned(false, libraryID: renamed.id, accountID: "owner")
        XCTAssertTrue(layout.pinned(in: [renamed, next], accountID: "owner").isEmpty)
    }

    func testInvalidSavedStateFallsBackAndResetRestoresTheAccountOnly() {
        var layout = HomeLayout(data: Data("invalid".utf8))
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), defaults)
        layout.setEnabled(false, row: "builtin:latest", accountID: "owner")
        layout.setEnabled(false, row: "builtin:resume", accountID: "guest")
        layout.reset(accountID: "owner")
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), defaults)
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "guest"), Array(defaults.dropFirst()))
    }

    func testNextUpWindowUsesTheFlutterChoicesAndExactElapsedUTCDays() throws {
        XCTAssertEqual(HomeNextUpWindow.allCases.map(\.rawValue), [0, 30, 90, 180, 365, 730])
        let springForward = try Date.ISO8601FormatStyle().parse("2026-03-09T06:30:00Z")
        XCTAssertNil(HomeNextUpWindow.unlimited.cutoff(at: springForward))
        let boundary = try XCTUnwrap(HomeNextUpWindow.days30.cutoff(at: springForward))
        XCTAssertEqual(springForward.timeIntervalSince(boundary), 30 * 86_400)
        XCTAssertEqual(boundary.ISO8601Format(), "2026-02-07T06:30:00Z")
    }

    @MainActor
    func testOnlyANewJellyfinProfileGetsThe365DayDefaultAndResetStaysScoped() throws {
        let domain = "org.moonfin.native.home-next-up-tests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let keychain = AccountKeychain(service: domain)
        defer {
            try? keychain.save([])
            userDefaults.removePersistentDomain(forName: domain)
        }
        let server = try XCTUnwrap(URL(string: "https://fixture.example.test/media"))
        func session(_ id: String, kind: ServerKind = .jellyfin) -> ServerSession {
            ServerSession(baseURL: server, serverName: "Home Fixture", kind: kind,
                          userID: id, userName: id, token: "fixture-token", deviceID: "fixture")
        }
        func currentLayout() -> HomeLayout { HomeLayout(data: userDefaults.data(forKey: HomeLayout.storageKey) ?? Data()) }
        let existing = session("existing")
        let new = session("new")
        let emby = session("new", kind: .emby)
        try keychain.save([existing])
        var before = HomeLayout()
        before.setMergesContinueWatchingAndNextUp(true, accountID: existing.accountID)
        userDefaults.set(before.data, forKey: HomeLayout.storageKey)

        let accounts = Accounts(demo: false, keychain: keychain, defaults: userDefaults)
        try accounts.add(existing)
        XCTAssertEqual(currentLayout().nextUpWindow(accountID: existing.accountID), .unlimited)
        XCTAssertTrue(currentLayout().mergesContinueWatchingAndNextUp(accountID: existing.accountID))
        try accounts.add(emby)
        XCTAssertEqual(currentLayout().nextUpWindow(accountID: emby.accountID), .unlimited)
        try accounts.add(new)
        XCTAssertEqual(currentLayout().nextUpWindow(accountID: new.accountID), .days365)

        var edited = currentLayout()
        edited.setNextUpWindow(.days30, accountID: existing.accountID)
        edited.setNextUpWindow(.unlimited, accountID: new.accountID)
        userDefaults.set(edited.data, forKey: HomeLayout.storageKey)
        try accounts.add(new)
        XCTAssertEqual(currentLayout().nextUpWindow(accountID: new.accountID), .unlimited)

        var reset = currentLayout()
        reset.reset(accountID: existing.accountID, nextUpDefault: .days365)
        XCTAssertEqual(reset.nextUpWindow(accountID: existing.accountID), .days365)
        XCTAssertFalse(reset.mergesContinueWatchingAndNextUp(accountID: existing.accountID))
        XCTAssertEqual(reset.nextUpWindow(accountID: new.accountID), .unlimited)
        XCTAssertEqual(reset.nextUpWindow(accountID: emby.accountID), .unlimited)
    }


    func testHomeActivityDefaultActionPreservesDetailsAndIsScopedToTheSavedProfile() {
        var layout = HomeLayout()
        XCTAssertEqual(layout.activityDefaultAction(accountID: "owner"), .details)
        layout.setActivityDefaultAction(.play, accountID: "owner")
        layout.setMergesContinueWatchingAndNextUp(true, accountID: "owner")

        var stored = HomeLayout(data: layout.data)
        XCTAssertEqual(stored.activityDefaultAction(accountID: "owner"), .play)
        XCTAssertEqual(stored.activityDefaultAction(accountID: "viewer"), .details)

        stored.setMergesContinueWatchingAndNextUp(false, accountID: "owner")
        XCTAssertEqual(stored.activityDefaultAction(accountID: "owner"), .play)
        stored.reset(accountID: "owner", nextUpDefault: .days365)
        XCTAssertEqual(stored.activityDefaultAction(accountID: "owner"), .details)
        XCTAssertEqual(stored.nextUpWindow(accountID: "owner"), .days365)
    }

}
