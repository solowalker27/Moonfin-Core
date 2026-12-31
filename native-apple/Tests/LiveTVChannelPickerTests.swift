import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVChannelPickerTests: XCTestCase {
    #if os(tvOS) && targetEnvironment(simulator)
    @MainActor
    func testAppleTVTitleLinkDecodesOnlyExactJellyfinDisplayRoutes() throws {
        let id = "11111111111111111111111111111111"
        let viewer = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let baseURL = try XCTUnwrap(URL(string: "https://fixture.example/jellyfin"))
        let session = ServerSession(baseURL: baseURL, serverName: "Title Fixture", kind: .jellyfin,
                                    userID: viewer, userName: "Viewer", token: "fixture-token", deviceID: "fixture")
        func decode(_ address: String) throws -> JellyfinTVTitleLink? {
            JellyfinTVTitleLink(try XCTUnwrap(URL(string: address)))
        }
        let display = try XCTUnwrap(decode("moonfin://item?id=11111111-1111-1111-1111-111111111111&serverId=https%3A%2F%2Ffixture.example%3A443%2Fjellyfin%2F"))
        XCTAssertEqual(display.itemID, id)
        XCTAssertNil(display.viewerID)
        XCTAssertTrue(display.permits(session))
        XCTAssertTrue(try XCTUnwrap(decode("moonfin://item?id=\(id)&userId=\(viewer.uppercased())")).permits(session))
        XCTAssertFalse(try XCTUnwrap(decode("moonfin://item?id=\(id)&userId=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")).permits(session))
        XCTAssertFalse(try XCTUnwrap(decode("moonfin://item?id=\(id)&serverId=https%3A%2F%2Ffixture.example%2Fother")).permits(session))
        XCTAssertFalse(try XCTUnwrap(decode("moonfin://item?id=\(id)&serverId=https%3A%2F%2Fother.example%2Fjellyfin")).permits(session))
        for invalid in [
            "https://item?id=\(id)", "moonfin://play?id=\(id)", "moonfin://item/extra?id=\(id)",
            "moonfin://viewer@item?id=\(id)", "moonfin://item?id=\(id)#fragment", "moonfin://item?id=\(id)&id=\(id)",
            "moonfin://item?id=%2E%2E%2F\(id)", "moonfin://item?id=\(id)&autoPlay=true", "moonfin://item?id=\(id)&userId=",
            "moonfin://item?id=\(id)&serverId=bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            "moonfin://item?id=\(id)&serverId=https%3A%2F%2Fuser%40fixture.example%2Fjellyfin",
        ] {
            XCTAssertNil(try decode(invalid), invalid)
        }
    }

    @MainActor
    func testSeedAppleTVTitleLinkViewers() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_TITLE_LINK_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin title-link fixtures.")
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        let accounts = Accounts(demo: false, defaults: defaults)
        let other = ServerSession(baseURL: baseURL, serverName: "Title Fixture", kind: .jellyfin,
                                  userID: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", userName: "Other Viewer",
                                  token: "synthetic-tvos-other-viewer-token", deviceID: "fixture-title-links")
        let viewer = ServerSession(baseURL: baseURL, serverName: "Title Fixture", kind: .jellyfin,
                                   userID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", userName: "Selected Viewer",
                                   token: "synthetic-tvos-title-viewer-token", deviceID: "fixture-title-links")
        try accounts.add(other)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
        if ProcessInfo.processInfo.environment["MOONFIN_TV_RECENT_SEARCH_FIXTURE"] == address {
            var history = NativeSearchHistory()
            history.add("arrival", accountID: viewer.accountID)
            history.add("other viewer history", accountID: other.accountID)
            defaults.set(history.data, forKey: NativeSearchHistory.storageKey)
        }
    }

    @MainActor
    func testSeedAppleTVJellyfinLibraryDecadeViewers() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKeys: ["MOONFIN_BROWSE_SEARCH_OWNED"], includeDecadePeer: true)
        UserDefaults.standard.set(true, forKey: "resumePlayback")
        UserDefaults.standard.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
    }

    @MainActor
    func testSeedAppleTVJellyfinGroupedFavoritesViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKeys: ["MOONFIN_BROWSE_SEARCH_OWNED"]) {
            $0.grouping = .genres
            $0.filters.favoritesOnly = true
        }
    }

    @MainActor
    func testSeedAppleTVJellyfinLibraryCardPlaybackViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKey: "MOONFIN_BROWSE_SEARCH_OWNED")
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
    }

    @MainActor
    func testSeedAppleTVJellyfinSecondaryHLSViewer() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_TV_SECONDARY_EPISODE_CHOICE"] != nil || fixture["MOONFIN_SECONDARY_MOVIE_CHOICE"] != nil
            || fixture["MOONFIN_TV_SECONDARY_HLS_AUDIO"] != nil || fixture["MOONFIN_TV_SECONDARY_HLS_QUALITY"] != nil
            || fixture["MOONFIN_TV_PRIMARY_PGS_HLS_QUALITY"] != nil || fixture["MOONFIN_TV_PRIMARY_SUBRIP_HLS_QUALITY"] != nil else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin HLS subtitle fixture.")
        }
        try await seedAppleTVStockLibraryPreferences(libraryKey: "MOONFIN_BROWSE_SEARCH_OWNED")
        let defaults = UserDefaults.standard
        let active = try XCTUnwrap(defaults.string(forKey: "activeAccount"))
        var preferred = SecondarySubtitleLanguagePreferences(data: Data())
        preferred.setLanguage("spa", for: active)
        defaults.set(preferred.data, forKey: SecondarySubtitleLanguagePreferences.storageKey)
        defaults.set(true, forKey: SecondarySubtitleRules.enabledPreferenceKey)
    }

    @MainActor
    func testSeedAppleTVJellyfinLetterIndexViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKey: "MOONFIN_BROWSE_SEARCH_OWNED", year: 2025)
    }

    @MainActor
    func testSeedAppleTVJellyfinClearFiltersViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKey: "MOONFIN_BROWSE_SEARCH_TV_CLEAR_SELECTED", year: 2024)
    }

    @MainActor
    func testSeedAppleTVJellyfinFolderViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKey: "MOONFIN_BROWSE_SEARCH_FOLDER_LIBRARY")
    }

    @MainActor
    func testSeedAppleTVJellyfinFolderViewViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKey: "MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_LIBRARY")
    }

    @MainActor
    func testSeedAppleTVJellyfinTypedFolderDefaultsViewer() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKeys: [
            "MOONFIN_BROWSE_SEARCH_PREFERENCE_MIXED_LIBRARY",
            "MOONFIN_BROWSE_SEARCH_PREFERENCE_HOME_LIBRARY",
        ])
    }

    @MainActor
    func testSeedAppleTVJellyfinPeopleSortViewers() async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKeys: ["MOONFIN_BROWSE_SEARCH_OWNED"], includeDecadePeer: true)
    }

    @MainActor
    private func seedAppleTVStockLibraryPreferences(libraryKey: String, year: Int? = nil) async throws {
        try await seedAppleTVStockLibraryPreferences(libraryKeys: [libraryKey], year: year)
    }

    @MainActor
    private func seedAppleTVStockLibraryPreferences(libraryKeys: [String], year: Int? = nil,
                                                  includeDecadePeer: Bool = false,
                                                  configure: (inout LibraryBrowsingPreferences.Options) -> Void = { _ in }) async throws {
        let fixture = ProcessInfo.processInfo.environment
        let libraries = libraryKeys.compactMap { fixture[$0] }
        guard libraries.count == libraryKeys.count, let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1",
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"] else {
            throw XCTSkip("Seed only the disposable stock Apple TV library fixture.")
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        let genreCollections = fixture["MOONFIN_TV_GENRE_COLLECTIONS"] == "1"
        let movieGenreQueue = fixture["MOONFIN_TV_MOVIE_GENRE_COLLECTION_QUEUE"] == "1"
        if fixture["MOONFIN_TV_LIBRARY_COLLECTION_DEFAULT"] == "1" || genreCollections || movieGenreQueue {
            defaults.removeObject(forKey: LibraryBrowsingPreferences.storageKey)
            defaults.removeObject(forKey: LibraryCollectionGroupingDefaults.storageKey)
            defaults.set(false, forKey: "mergeOpenServerLibraries")
        }
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: baseURL, kind: .jellyfin, username: username,
                                                  password: password, deviceID: accounts.deviceID)
        if includeDecadePeer {
            let peerName = try XCTUnwrap(fixture["MOONFIN_BROWSE_SEARCH_DECADE_PEER_NAME"])
            let peerPassword = try XCTUnwrap(fixture["MOONFIN_BROWSE_SEARCH_DECADE_PEER_PASSWORD"])
            let peer = try await MediaServer.signIn(baseURL: baseURL, kind: .jellyfin, username: peerName,
                                                    password: peerPassword, deviceID: accounts.deviceID)
            XCTAssertEqual(peer.userID, fixture["MOONFIN_BROWSE_SEARCH_DECADE_PEER_ID"])
            XCTAssertNotEqual(peer.userID, viewer.userID)
            try accounts.add(peer)
        }
        let sheet = fixture["MOONFIN_TV_PLAYER_SHEET"]
        if ["subtitles-colors-paused", "subtitles-secondary-colors-paused", "subtitles-secondary-size-paused",
            "subtitles-secondary-spacing-paused", "framing-relaunch-paused"]
            .contains(sheet ?? "") {
            let peerPrefix = sheet == "framing-relaunch-paused" ? "MOONFIN_TV_PLAYBACK_INFO_PEER" : "MOONFIN_TV_CAPTION_PEER"
            let peerName = try XCTUnwrap(fixture[peerPrefix + "_NAME"])
            let peerPassword = try XCTUnwrap(fixture[peerPrefix + "_PASSWORD"])
            let peer = try await MediaServer.signIn(baseURL: baseURL, kind: .jellyfin, username: peerName,
                                                    password: peerPassword, deviceID: accounts.deviceID)
            XCTAssertEqual(peer.userID, fixture[peerPrefix + "_ID"])
            XCTAssertNotEqual(peer.userID, viewer.userID)
            try accounts.add(peer)
        }
        if sheet == "subtitles-colors-paused" {
            var captions = JellyfinTVCaptionPreferences(data: Data())
            captions.setSize(26, for: viewer.accountID, isHDR: false, separatesHDR: false)
            captions.setOffset(0.12, for: viewer.accountID, isHDR: false, separatesHDR: false)
            defaults.set(captions.data, forKey: JellyfinTVCaptionPreferences.storageKey)
            var secondary = SecondarySubtitleAppearance()
            secondary.foreground = .cyan
            defaults.set(secondary.data, forKey: SecondarySubtitleAppearance.storageKey)
            defaults.removeObject(forKey: CaptionAppearance.storageKey)
            defaults.removeObject(forKey: CaptionProfiles.alternateKey)
            defaults.set(false, forKey: CaptionProfiles.separateHDRKey)
        } else if sheet == "subtitles-secondary-colors-paused" {
            var captions = JellyfinTVCaptionPreferences(data: Data())
            captions.setForeground(.yellow, for: viewer.accountID, isHDR: false, separatesHDR: false)
            defaults.set(captions.data, forKey: JellyfinTVCaptionPreferences.storageKey)
            defaults.removeObject(forKey: SecondarySubtitleAppearance.storageKey)
            defaults.removeObject(forKey: CaptionAppearance.storageKey)
            defaults.removeObject(forKey: CaptionProfiles.alternateKey)
            defaults.set(false, forKey: CaptionProfiles.separateHDRKey)
        } else if sheet == "subtitles-secondary-size-paused" {
            defaults.removeObject(forKey: JellyfinTVCaptionPreferences.storageKey)
            defaults.removeObject(forKey: CaptionAppearance.storageKey)
            defaults.removeObject(forKey: CaptionProfiles.alternateKey)
            defaults.set(false, forKey: CaptionProfiles.separateHDRKey)
            var secondary = SecondarySubtitleAppearance()
            secondary.separation = 0.04
            defaults.set(secondary.data, forKey: SecondarySubtitleAppearance.storageKey)
            var colors = JellyfinSecondaryCaptionColors()
            colors.set(.green, for: viewer.accountID)
            defaults.set(colors.data, forKey: JellyfinSecondaryCaptionColors.tvStorageKey)
        } else if sheet == "subtitles-secondary-spacing-paused" || sheet == "subtitles-secondary-timing-paused" {
            var captions = JellyfinTVCaptionPreferences(data: Data())
            captions.setSize(24, for: viewer.accountID, isHDR: false, separatesHDR: false)
            captions.setOffset(0.12, for: viewer.accountID, isHDR: false, separatesHDR: false)
            defaults.set(captions.data, forKey: JellyfinTVCaptionPreferences.storageKey)
            defaults.removeObject(forKey: CaptionAppearance.storageKey)
            defaults.removeObject(forKey: CaptionProfiles.alternateKey)
            defaults.set(false, forKey: CaptionProfiles.separateHDRKey)
            var legacy = SecondarySubtitleAppearance()
            legacy.separation = 0.05
            defaults.set(legacy.data, forKey: SecondarySubtitleAppearance.storageKey)
            if sheet == "subtitles-secondary-timing-paused" {
                var spacing = JellyfinSecondaryCaptionSpacing()
                spacing.setOffset(0.04, for: viewer.accountID)
                defaults.set(spacing.data, forKey: JellyfinSecondaryCaptionSpacing.tvStorageKey)
            }
            var colors = JellyfinSecondaryCaptionColors()
            colors.set(.green, for: viewer.accountID)
            defaults.set(colors.data, forKey: JellyfinSecondaryCaptionColors.tvStorageKey)
            var sizes = JellyfinSecondaryCaptionSizes()
            sizes.setAdjustment(20, for: viewer.accountID)
            defaults.set(sizes.data, forKey: JellyfinSecondaryCaptionSizes.tvStorageKey)
        } else if sheet == "subtitles-offset-paused" {
            defaults.removeObject(forKey: SecondarySubtitleAppearance.storageKey)
        } else if sheet == "subtitles-pgs-paused" {
            var captions = JellyfinTVCaptionPreferences(data: Data())
            captions.setForeground(.red, for: viewer.accountID, isHDR: false, separatesHDR: false)
            captions.setBackground(.magenta, for: viewer.accountID, isHDR: false, separatesHDR: false)
            defaults.set(captions.data, forKey: JellyfinTVCaptionPreferences.storageKey)
        }
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)

        if fixture["MOONFIN_TV_HOME_GENRE_LIBRARY_FILTER"] == "1" {
            defaults.set(false, forKey: "mergeOpenServerLibraries")
            var mediaBar = NativeMediaBarPreferences(data: Data())
            mediaBar.set(.off, for: viewer.accountID)
            defaults.set(mediaBar.data, forKey: NativeMediaBarPreferences.storageKey)

            var layout = HomeLayout()
            let libraryRows = ["OWNED", "OTHER", "SERIES"].compactMap { fixture["MOONFIN_BROWSE_SEARCH_" + $0] }
                .map(HomeLayout.latestInLibrary)
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest,
                        HomeLayout.resume, HomeLayout.nextUp, HomeLayout.rewatch] + libraryRows {
                layout.setEnabled(false, row: row, accountID: viewer.accountID)
            }
            layout.setDiscoversGenreRows(true, accountID: viewer.accountID)
            layout.setEnabled(true, row: HomeLayout.genres, accountID: viewer.accountID)
            layout.move(row: HomeLayout.genres, aheadOf: HomeLayout.featured,
                        defaults: [HomeLayout.featured, HomeLayout.genres], accountID: viewer.accountID)
            defaults.set(layout.data, forKey: HomeLayout.storageKey)
        }

        var preferences = LibraryBrowsingPreferences()
        for library in libraries {
            let scope = LibraryBrowsingPreferences.Scope(accountID: viewer.accountID, libraryID: library, genreID: nil)
            var options = preferences.options(scope: scope, initialFilter: .all)
            options.showsAlphabet = true
            if let year { options.filters.years = [year] }
            if genreCollections { options.collectionGroupingOverride = false }
            configure(&options)
            preferences.save(options, scope: scope)
        }
        defaults.set(preferences.data, forKey: LibraryBrowsingPreferences.storageKey)
        if genreCollections || movieGenreQueue {
            var profileDefaults = LibraryCollectionGroupingDefaults()
            profileDefaults.setEnabled(true, for: viewer.accountID)
            defaults.set(profileDefaults.data, forKey: LibraryCollectionGroupingDefaults.storageKey)
        }
        if movieGenreQueue {
            defaults.set(true, forKey: "resumePlayback")
            defaults.set(true, forKey: "applyEDL")
        }
    }

    @MainActor
    func testSeedAppleTVJellyfinMusicViewer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_MUSIC_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin Music fixture.")
        }
        try await seedAppleTVJellyfinViewer(baseURL, resumePlayback: false)
    }

    @MainActor
    func testSeedAppleTVJellyfinBookViewer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_BOOK_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin Apple TV Books fixture.")
        }
        try await seedAppleTVJellyfinViewer(baseURL)
    }

    @MainActor
    func testSeedAppleTVJellyfinAudiobookSiblingViewers() async throws {
        try await seedAppleTVStockAudioViewers(fixtureKey: "MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_FIXTURE",
                                              serverName: "Jellyfin Audiobooks Fixture", resumePlayback: true)
    }

    @MainActor
    func testSeedAppleTVJellyfinAudiobookControlsViewer() async throws {
        try await seedAppleTVStockAudioViewers(fixtureKey: "MOONFIN_TV_JELLYFIN_AUDIOBOOK_CONTROLS_FIXTURE",
                                              serverName: "Jellyfin Audiobook Controls Fixture", resumePlayback: true)
        UserDefaults.standard.removeObject(forKey: "audiobookDefaultSpeed")
    }

    @MainActor
    func testReadAppleTVJellyfinAudiobookDirectNoteStaysScopedToItsViewerAndSource() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_CONTROLS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Read the saved result of the disposable Jellyfin Apple TV Add Note run.")
        }
        struct Receipt: Decodable {
            struct Book: Decodable {
                let ordered: [String]
                let viewer: String
                let otherBook: String
            }
            struct Event: Decodable {
                let event: String
                let viewer: String?
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let paused: Bool?
            }
            let book: Book
            let transport: [Event]
        }
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        let book = receipt.book
        let item = try XCTUnwrap(book.ordered.first)
        let started = try XCTUnwrap(receipt.transport.first { $0.event == "start" })
        let paused = try XCTUnwrap(receipt.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(paused.item, item)
        XCTAssertEqual(paused.viewer, book.viewer)
        XCTAssertEqual(paused.source, started.source)
        XCTAssertEqual(paused.session, started.session)
        let positionMs = try XCTUnwrap(paused.position) / 10_000

        let accounts = Accounts(demo: false, defaults: .standard)
        let viewer = try XCTUnwrap(accounts.saved.first { $0.baseURL == baseURL && $0.userID == book.viewer })
        let other = try XCTUnwrap(accounts.saved.first { $0.baseURL == baseURL && $0.userID != book.viewer })
        let store = AudiobookSavedPlacesStore(defaults: .standard)
        let notes = store.notes(for: ReaderBookmarkKey(accountID: viewer.accountID, itemID: item))
        XCTAssertEqual(notes.map(\.body), ["Source note"])
        XCTAssertLessThanOrEqual(abs(try XCTUnwrap(notes.first?.positionMs) - positionMs), 100)
        XCTAssertTrue(store.notes(for: ReaderBookmarkKey(accountID: viewer.accountID, itemID: book.otherBook)).isEmpty)
        XCTAssertTrue(store.notes(for: ReaderBookmarkKey(accountID: other.accountID, itemID: item)).isEmpty)
    }

    @MainActor
    func testSeedAppleTVJellyfinAudiobookEditNotesViewer() async throws {
        try await seedAppleTVStockAudioViewers(fixtureKey: "MOONFIN_TV_JELLYFIN_AUDIOBOOK_CONTROLS_FIXTURE",
                                              serverName: "Jellyfin Audiobook Note Edit Fixture", resumePlayback: true)
        UserDefaults.standard.removeObject(forKey: "audiobookDefaultSpeed")
        let scope = try await appleTVStockNoteEditScope()
        let store = AudiobookSavedPlacesStore(defaults: .standard)
        store.saveNote("Original note", at: 12_000, id: "fixture-edit-target", for: scope.selected,
                       now: Date(timeIntervalSince1970: 100))
        store.saveNote("Unrelated note", at: 26_000, id: "fixture-edit-control", for: scope.selected,
                       now: Date(timeIntervalSince1970: 101))
        store.saveNote("Other book note", at: 12_000, id: "fixture-edit-target", for: scope.otherBook,
                       now: Date(timeIntervalSince1970: 102))
        store.saveNote("Other viewer note", at: 12_000, id: "fixture-edit-target", for: scope.otherViewer,
                       now: Date(timeIntervalSince1970: 103))
    }

    @MainActor
    func testReadAppleTVJellyfinAudiobookEditedNotePreservesItsSourceAndOtherRecords() async throws {
        let scope = try await appleTVStockNoteEditScope()
        let store = AudiobookSavedPlacesStore(defaults: .standard)
        let entries = store.notes(for: scope.selected)
        XCTAssertEqual(entries.map(\.id), ["fixture-edit-target", "fixture-edit-control"])
        XCTAssertEqual(entries.map(\.body), ["Confirmed edit", "Unrelated note"])
        XCTAssertEqual(entries.map(\.positionMs), [12_000, 26_000])
        XCTAssertEqual(entries.last?.updatedAt, Date(timeIntervalSince1970: 101))
        XCTAssertEqual(store.notes(for: scope.otherBook), [
            AudiobookNote(id: "fixture-edit-target", positionMs: 12_000, body: "Other book note",
                          updatedAt: Date(timeIntervalSince1970: 102))
        ])
        XCTAssertEqual(store.notes(for: scope.otherViewer), [
            AudiobookNote(id: "fixture-edit-target", positionMs: 12_000, body: "Other viewer note",
                          updatedAt: Date(timeIntervalSince1970: 103))
        ])
    }

    @MainActor
    private func appleTVStockNoteEditScope() async throws -> (selected: ReaderBookmarkKey, otherBook: ReaderBookmarkKey, otherViewer: ReaderBookmarkKey) {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_CONTROLS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV note edit fixture.")
        }
        struct State: Decodable {
            struct Book: Decodable {
                let ordered: [String]
                let viewer: String
                let otherBook: String
            }
            let book: Book
        }
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let book = try JSONDecoder().decode(State.self, from: data).book
        let item = try XCTUnwrap(book.ordered.first)
        let accounts = Accounts(demo: false, defaults: .standard)
        let selected = try XCTUnwrap(accounts.saved.first { $0.baseURL == baseURL && $0.userID == book.viewer })
        let other = try XCTUnwrap(accounts.saved.first { $0.baseURL == baseURL && $0.userID != book.viewer })
        return (
            ReaderBookmarkKey(accountID: selected.accountID, itemID: item),
            ReaderBookmarkKey(accountID: selected.accountID, itemID: book.otherBook),
            ReaderBookmarkKey(accountID: other.accountID, itemID: item)
        )
    }

    @MainActor
    func testSeedAppleTVJellyfinMusicCreditViewer() async throws {
        try await seedAppleTVStockAudioViewers(fixtureKey: "MOONFIN_TV_JELLYFIN_MUSIC_CREDITS_FIXTURE",
                                              serverName: "Jellyfin Music Credits Fixture", resumePlayback: false)
    }

    @MainActor
    private func seedAppleTVStockAudioViewers(fixtureKey: String, serverName: String, resumePlayback: Bool) async throws {
        guard let value = ProcessInfo.processInfo.environment[fixtureKey],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable stock Jellyfin audio fixture.")
        }
        struct Profile: Decodable {
            let userID: String
            let name: String
            let token: String
        }
        struct Profiles: Decodable {
            let selected: Profile
            let other: Profile?
        }
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/profiles"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let profiles = try JSONDecoder().decode(Profiles.self, from: data)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(resumePlayback, forKey: "resumePlayback")
        let accounts = Accounts(demo: false, defaults: defaults)
        for profile in [profiles.other, profiles.selected].compactMap({ $0 }) {
            let session = ServerSession(baseURL: baseURL, serverName: serverName, kind: .jellyfin,
                                        userID: profile.userID, userName: profile.name, token: profile.token,
                                        deviceID: accounts.deviceID)
            try accounts.add(session)
        }
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active?.userID, profiles.selected.userID)
    }

    @MainActor
    func testSeedAppleTVJellyfinAudiobookDetailViewer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_DETAIL_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the selected disposable Jellyfin audio fixture.")
        }
        try await seedAppleTVJellyfinViewer(baseURL, resumePlayback: true)
    }

    @MainActor
    private func seedAppleTVJellyfinViewer(_ baseURL: URL, resumePlayback: Bool? = nil) async throws {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        if let resumePlayback { defaults.set(resumePlayback, forKey: "resumePlayback") }
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: baseURL, kind: .jellyfin, username: "viewer", password: "",
                                                  deviceID: accounts.deviceID)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active?.userID, "viewer")
    }

    func testAppleTVQuickConnectApprovalLinkMatchesTheExactJellyfinWebOrigin() throws {
        let base = try XCTUnwrap(URL(string: "https://media.example.test:8443/proxy/jellyfin/"))
        let expected = "https://media.example.test:8443/proxy/jellyfin/web/#/quickconnect?code=123456"
        for version in [nil, "", "unknown", "10.9.0", "10.11.8", "12.4.0"] {
            XCTAssertEqual(QuickConnectCode.approvalURL(baseURL: base, code: "123 456",
                                                        serverVersion: version)?.absoluteString, expected)
        }
        for version in ["9.9.9", "10.8.13"] {
            XCTAssertNil(QuickConnectCode.approvalURL(baseURL: base, code: "123456", serverVersion: version))
        }
        for code in ["", "12345", "1234567", "fake-approval?token=abc"] {
            XCTAssertNil(QuickConnectCode.approvalURL(baseURL: base, code: code, serverVersion: "12.4.0"))
        }
        let root = try XCTUnwrap(URL(string: "http://192.168.1.10:8096"))
        XCTAssertEqual(QuickConnectCode.approvalURL(baseURL: root, code: "123456", serverVersion: "10.9.0")?.absoluteString,
                       "http://192.168.1.10:8096/web/#/quickconnect?code=123456")
        for unsafe in ["https://example.test/path?token=fixture", "https://user@example.test", "file:///tmp/example", "relative.example.test"] {
            let url = try XCTUnwrap(URL(string: unsafe))
            XCTAssertNil(QuickConnectCode.approvalURL(baseURL: url, code: "123456", serverVersion: "12.4.0"))
        }
    }

    @MainActor
    func testSeedAppleTVQuickConnectViewer() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_QUICK_CONNECT_FIXTURE"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Quick Connect fixture.")
        }
        struct Viewer: Decodable {
            let id: String
            let name: String
            let token: String
        }
        let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/initial"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let viewer = try JSONDecoder().decode(Viewer.self, from: data)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        let accounts = Accounts(demo: false, defaults: defaults)
        let session = ServerSession(baseURL: url, serverName: "Jellyfin Quick Connect Fixture", kind: .jellyfin,
                                    userID: viewer.id, userName: viewer.name, token: viewer.token,
                                    deviceID: accounts.deviceID)
        try accounts.add(session)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active?.userID, viewer.id)
    }

    @MainActor
    func testSeedStockAppleTVJellyfinDetailsSectionViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_DETAIL_SECTIONS_"
        guard let origin = environment[prefix + "URL"].flatMap(URL.init(string:)), origin.host == "127.0.0.1",
              let name = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let peer = environment[prefix + "PEER"], let peerPassword = environment[prefix + "PEER_PASSWORD"],
              let bytes = environment[prefix + "STOCK"].map({ Data($0.utf8) }) else {
            throw XCTSkip("Seed only the two disposable stock Apple TV Details Section viewers.")
        }
        struct Stock: Decodable { let users: [String: String] }
        let stock = try JSONDecoder().decode(Stock.self, from: bytes)
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        var styles = NativeDetailStylePreferences(data: Data())
        var viewers: [ServerSession] = []
        for (username, secret) in [(name, password), (peer, peerPassword)] {
            let session = try await MediaServer.signIn(baseURL: origin, kind: .jellyfin, username: username,
                                                      password: secret, deviceID: accounts.deviceID)
            XCTAssertEqual(session.userName, username)
            XCTAssertEqual(session.userID, stock.users[username])
            styles.set(.modern, for: session.accountID)
            viewers.append(session)
        }
        XCTAssertNotEqual(viewers[0].accountID, viewers[1].accountID)
        try AccountKeychain().save(viewers)
        defaults.set(styles.data, forKey: NativeDetailStylePreferences.storageKey)
        defaults.removeObject(forKey: "jellyfinDetailSectionsByAccount")
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.lastUsed.rawValue, forKey: "startupAccountBehavior")
        defaults.set(viewers[0].accountID, forKey: "activeAccount")
    }

    @MainActor
    func testSeedAppleTVStockHomeAccountViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_HOME_ACCOUNT_"
        guard let endpoint = environment[prefix + "URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
              let eastName = environment[prefix + "EAST_NAME"], let eastPassword = environment[prefix + "EAST_PASSWORD"],
              let westName = environment[prefix + "WEST_NAME"], let westPassword = environment[prefix + "WEST_PASSWORD"] else {
            throw XCTSkip("Seed only the disposable Apple TV stock Jellyfin Home account fixture.")
        }
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let east = try await MediaServer.signIn(baseURL: endpoint, kind: .jellyfin, username: eastName,
                                               password: eastPassword, deviceID: accounts.deviceID)
        let west = try await MediaServer.signIn(baseURL: endpoint, kind: .jellyfin, username: westName,
                                               password: westPassword, deviceID: accounts.deviceID)
        XCTAssertEqual(east.baseURL, west.baseURL)
        XCTAssertNotEqual(east.accountID, west.accountID)
        XCTAssertNotEqual(east.userID, west.userID)
        XCTAssertEqual(east.userName, eastName)
        XCTAssertEqual(west.userName, westName)
        try AccountKeychain().save([east, west])
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.lastUsed.rawValue, forKey: "startupAccountBehavior")
        defaults.set(east.accountID, forKey: "activeAccount")
    }

    @MainActor
    func testSeedAppleTVStockHomeVisibilityViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let tvLibrary = environment["MOONFIN_HOME_UNWATCHED_LIBRARY"],
              let movieLibrary = environment["MOONFIN_POSTER_MOVIE_LIBRARY"] else {
            throw XCTSkip("Seed only the exact stock Home visibility libraries.")
        }
        try await testSeedAppleTVStockHomeAccountViewers()
        let viewers = try AccountKeychain().load()
        XCTAssertEqual(viewers.count, 2)
        let favoriteShows = HomeSupplement.favoriteShows.id
        let visibleRows = [HomeLayout.resume, favoriteShows]
        let otherRows = [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.nextUp, HomeLayout.latest,
                         HomeLayout.rewatch, HomeLayout.latestInLibrary(tvLibrary), HomeLayout.latestInLibrary(movieLibrary)]
        var layout = HomeLayout()
        for viewer in viewers {
            for row in otherRows { layout.setEnabled(false, row: row, accountID: viewer.accountID) }
            layout.setDisplaysFavoriteRows(true, accountID: viewer.accountID)
            layout.setFavoriteRowEnabledInLayout(true, row: favoriteShows, accountID: viewer.accountID)
            layout.move(row: favoriteShows, after: HomeLayout.resume, defaults: visibleRows, accountID: viewer.accountID)
        }
        let defaults = UserDefaults.standard
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        defaults.set(NativeHomeRowsStyle.carousel.rawValue, forKey: NativeHomeRowsStyle.storageKey)
        defaults.set(false, forKey: "showServerMessagesButton")
    }

    @MainActor
    func testSeedAppleTVStockKnownJellyfinServerAccounts() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let url = fixture["MOONFIN_TV_KNOWN_SERVER_FIXTURE"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let eastName = fixture["MOONFIN_TV_KNOWN_EAST_NAME"], let eastPassword = fixture["MOONFIN_TV_KNOWN_EAST_PASSWORD"],
              let westName = fixture["MOONFIN_TV_KNOWN_WEST_NAME"], let westPassword = fixture["MOONFIN_TV_KNOWN_WEST_PASSWORD"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin known-server fixture.")
        }
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let east = try await MediaServer.signIn(baseURL: url.appending(path: "east"), kind: .jellyfin,
                                               username: eastName, password: eastPassword, deviceID: accounts.deviceID)
        let west = try await MediaServer.signIn(baseURL: url.appending(path: "west"), kind: .jellyfin,
                                               username: westName, password: westPassword, deviceID: accounts.deviceID)
        XCTAssertNotEqual(east.baseURL, west.baseURL)
        XCTAssertNotEqual(east.userID, west.userID)
        XCTAssertEqual(east.userName, eastName)
        XCTAssertEqual(west.userName, westName)
        // Exercise migration from an installation with actual saved accounts and no separate server history.
        try AccountKeychain().save([east, west])
        defaults.removeObject(forKey: "jellyfinRecentServerAddresses")
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.lastUsed.rawValue, forKey: "startupAccountBehavior")
        defaults.set(west.accountID, forKey: "activeAccount")
    }

    @MainActor
    func testAppleTVKnownJellyfinAddressesMigrateAcrossProfileRemoval() throws {
        let domain = "org.moonfin.native.test.known-jellyfin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let keychain = AccountKeychain(service: domain)
        let storageKey = "jellyfinRecentServerAddresses"
        defer {
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
        func session(_ address: String, user: String, kind: ServerKind = .jellyfin) throws -> ServerSession {
            ServerSession(baseURL: try XCTUnwrap(URL(string: address)), serverName: "Test Server", kind: kind,
                          userID: user, userName: user, token: "fixture-credential", deviceID: "fixture-device")
        }
        let east = try session("https://media.example.test/east", user: "East")
        let west = try session("https://media.example.test/west", user: "Removed West")
        let duplicate = try session("https://media.example.test/west/", user: "Older West")
        let emby = try session("https://media.example.test/other-provider", user: "Other", kind: .emby)
        try keychain.save([east, duplicate, west, emby])
        let original = Accounts(demo: false, keychain: keychain, defaults: defaults)
        XCTAssertEqual(original.recentJellyfinAddresses, [west.baseURL.absoluteString, east.baseURL.absoluteString])
        original.remove(west)
        original.remove(duplicate)

        let restored = Accounts(demo: false, keychain: keychain, defaults: defaults)
        XCTAssertEqual(try keychain.load(), [east, emby])
        XCTAssertEqual(restored.saved, [east, emby])
        XCTAssertEqual(restored.recentJellyfinAddresses, [west.baseURL.absoluteString, east.baseURL.absoluteString])
        XCTAssertEqual(defaults.stringArray(forKey: storageKey), restored.recentJellyfinAddresses)
        try restored.add(east)
        XCTAssertEqual(restored.recentJellyfinAddresses, [east.baseURL.absoluteString, west.baseURL.absoluteString])
        for index in 1...6 {
            try restored.add(session("https://new.example.test/scope/\(index)/", user: "Fixture \(index)"))
        }
        let latest = (2...6).reversed().map { "https://new.example.test/scope/\($0)" }
        XCTAssertEqual(restored.recentJellyfinAddresses, latest)
        XCTAssertEqual(defaults.stringArray(forKey: storageKey), latest)
    }

    @MainActor
    func testAppleTVRecentServerRemovalChecksExactUnusedAddress() throws {
        let domain = "org.moonfin.native.test.remove-jellyfin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let keychain = AccountKeychain(service: domain)
        defer {
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
        func session(_ path: String, user: String) throws -> ServerSession {
            let address = try XCTUnwrap(URL(string: "https://media.example.test/\(path)"))
            return ServerSession(baseURL: address, serverName: "Test Server", kind: .jellyfin,
                                 userID: user, userName: user, token: "fixture-credential", deviceID: "fixture-device")
        }
        let east = try session("east", user: "East")
        let west = try session("west", user: "West")
        let otherWest = try session("west/", user: "Other West")
        let accounts = Accounts(demo: false, keychain: keychain, defaults: defaults)
        try accounts.add(east)
        try accounts.add(west)
        try accounts.add(otherWest)
        accounts.remove(west)
        accounts.removeRecentJellyfinServer(west.baseURL.absoluteString)
        XCTAssertEqual(accounts.removableRecentJellyfinAddresses, [])
        XCTAssertEqual(accounts.recentJellyfinAddresses, [west.baseURL.absoluteString, east.baseURL.absoluteString])
        XCTAssertEqual(try keychain.load(), [east, otherWest])

        accounts.remove(otherWest)
        XCTAssertEqual(accounts.removableRecentJellyfinAddresses, [west.baseURL.absoluteString])
        accounts.removeRecentJellyfinServer(east.baseURL.absoluteString)
        accounts.removeRecentJellyfinServer(otherWest.baseURL.absoluteString)
        let restored = Accounts(demo: false, keychain: keychain, defaults: defaults)
        XCTAssertEqual(restored.recentJellyfinAddresses, [east.baseURL.absoluteString])
        XCTAssertEqual(try keychain.load(), [east])
        try restored.add(west)
        XCTAssertEqual(restored.recentJellyfinAddresses, [west.baseURL.absoluteString, east.baseURL.absoluteString])
    }

    @MainActor
    func testSeedAppleTVRecentJellyfinServers() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_RECENT_SERVER_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin server recall fixture.")
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        let accounts = Accounts(demo: false, defaults: defaults)
        let east = ServerSession(baseURL: baseURL.appending(path: "east"), serverName: "East Jellyfin Fixture",
                                 kind: .jellyfin, userID: String(repeating: "a", count: 32), userName: "East Saved Viewer",
                                 token: "fixture-east-saved-token", deviceID: "fixture-server-recall")
        let west = ServerSession(baseURL: baseURL.appending(path: "west"), serverName: "West Jellyfin Fixture",
                                 kind: .jellyfin, userID: String(repeating: "b", count: 32), userName: "West Saved Viewer",
                                 token: "fixture-west-saved-token", deviceID: "fixture-server-recall")
        let duplicate = ServerSession(baseURL: west.baseURL, serverName: west.serverName, kind: .jellyfin,
                                      userID: String(repeating: "d", count: 32), userName: "Duplicate West Viewer",
                                      token: "fixture-west-duplicate-token", deviceID: "fixture-server-recall")
        let emby = ServerSession(baseURL: baseURL.appending(path: "unrelated"), serverName: "Unrelated Saved Server",
                                 kind: .emby, userID: "unused", userName: "Unrelated Saved Viewer",
                                 token: "fixture-unrelated-token", deviceID: "fixture-server-recall")
        var sessions = [west, duplicate, emby]
        if ProcessInfo.processInfo.environment["MOONFIN_TV_REMEMBERED_JELLYFIN_USER_FIXTURE"] == "1" {
            let remembered = ServerSession(baseURL: west.baseURL, serverName: west.serverName, kind: .jellyfin,
                                           userID: String(repeating: "c", count: 32), userName: "Remote Fixture Viewer",
                                           token: "fixture-west-fresh-token", deviceID: "fixture-server-recall")
            let duplicateName = ServerSession(baseURL: west.baseURL, serverName: west.serverName, kind: .jellyfin,
                                              userID: String(repeating: "e", count: 32), userName: remembered.userName,
                                              token: "fixture-west-other-token", deviceID: "fixture-server-recall")
            let otherProvider = ServerSession(baseURL: west.baseURL, serverName: west.serverName, kind: .emby,
                                              userID: "other-provider", userName: "Other Provider Username",
                                              token: "fixture-west-emby-token", deviceID: "fixture-server-recall")
            sessions += [remembered, duplicateName, otherProvider]
        }
        for session in sessions + [east] { try accounts.add(session) }
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, east)
    }

    @MainActor
    func testSeedAppleTVChannelCarouselAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_TV_CAROUSEL_SEED"] == "1",
              let endpoint = environment["MOONFIN_LIVE_TV_CAROUSEL_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV channel carousel fixture.")
        }
        try seedCarouselAccount(endpoint)
    }

    @MainActor
    func testSeedAppleTVPlayerChannelOrderAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_TV_PLAYER_ORDER_SEED"] == "1",
              let endpoint = environment["MOONFIN_LIVE_TV_PLAYER_ORDER_TV_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV player order fixture.")
        }
        try seedCarouselAccount(endpoint, sort: .favoritesFirst)
    }

    @MainActor
    func testSeedAppleTVPlayerGuideAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_SEED"] == "1",
              let endpoint = environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV program guide fixture.")
        }
        let kind: ServerKind = environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_PROVIDER"] == "emby" ? .emby : .jellyfin
        try seedCarouselAccount(endpoint, kind: kind)
    }

    @MainActor
    func testSeedAppleTVSavedRecordingFavoriteAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_FAVORITE"] == "YES",
              let endpoint = environment["MOONFIN_DVR_SAVED_SHELVES_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin Saved Recordings fixture.")
        }
        try seedCarouselAccount(endpoint, token: "synthetic-native-track-token")
    }

    @MainActor
    private func seedCarouselAccount(_ endpoint: URL, sort: LiveTVChannelSort? = nil, kind: ServerKind = .jellyfin,
                                     token: String = "native-dvr-fixture-token") throws {
        let server = ServerSession(baseURL: endpoint, serverName: "Native DVR Fixture", kind: kind,
                                   userID: "viewer", userName: "Viewer", token: token,
                                   deviceID: "fixture-carousel")
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(server.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        if let sort {
            var preferences = LiveTVChannelSortPreferences(data: defaults.data(forKey: LiveTVChannelSortPreferences.storageKey) ?? Data())
            preferences.set(sort, for: server.accountID)
            defaults.set(preferences.data, forKey: LiveTVChannelSortPreferences.storageKey)
        }
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(server)
        XCTAssertEqual(accounts.active, server)
    }
    #endif

    func testCarouselPrefetchesOnlyFocusedNeighborsInServerOrder() throws {
        let channels = try (0..<12).map { index in
            try channel("ch\(index)", name: "Channel \(index)", number: "\(index)")
        }
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(channels, focusedChannelID: "ch6"), (3...9).map { "ch\($0)" })
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(channels, focusedChannelID: "ch11"), (8...11).map { "ch\($0)" })
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(channels, focusedChannelID: "missing"), (0...3).map { "ch\($0)" })
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs([], focusedChannelID: "missing"), [])
    }

    func testCarouselArtworkUsesOnlyAChannelPrimaryTagOnTheCurrentServer() throws {
        let tagged = try JSONDecoder().decode(LiveTVItem.self, from: Data(#"""
        {"Id":"news","Name":"Local News","ImageTags":{"Primary":"channel-tag"}}
        """#.utf8))
        let untagged = try channel("plain", name: "Unknown", number: "8")
        for (kind, tokenKey) in [(ServerKind.jellyfin, "ApiKey"), (.emby, "api_key")] {
            let client = LiveTVClient(session: session(kind))
            let url = try XCTUnwrap(client.channelArtwork(tagged))
            XCTAssertEqual(url.host, "fixture.test")
            XCTAssertEqual(url.path, "/prefix/Items/news/Images/Primary")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(query.contains(URLQueryItem(name: tokenKey, value: "synthetic")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "tag", value: "channel-tag")))
            XCTAssertNil(client.channelArtwork(untagged))
        }
        XCTAssertNil(LiveTVClient(session: session(.plex)).channelArtwork(tagged))
    }

    func testBrowseLoadsCurrentProgramAndAuthenticatedFavoriteData() throws {
        for provider: ServerKind in [.jellyfin, .emby] {
            let server = session(provider)
            let request = try LiveTVClient(session: server).channelsRequest()
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/prefix/LiveTv/Channels")
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(query.contains(URLQueryItem(name: "UserId", value: "viewer")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "AddCurrentProgram", value: "true")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "EnableUserData", value: "true")))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.authorization)
        }

        let favorite = try channel("first", name: "Local News", number: "101.2", favorite: true)
        let missing = try channel("second", name: "Film Channel", number: "15")
        XCTAssertTrue(favorite.isFavorite)
        XCTAssertFalse(missing.isFavorite)
        XCTAssertEqual(favorite.label, "101.2  Local News")
    }

    func testChannelFavoriteUsesEachProviderUserLibraryRoute() throws {
        for (provider, path): (ServerKind, String) in [
            (.jellyfin, "/prefix/UserFavoriteItems/channel"), (.emby, "/prefix/Users/viewer/FavoriteItems/channel")
        ] {
            let server = session(provider)
            let client = LiveTVClient(session: server)
            for (enabled, method) in [(true, "POST"), (false, "DELETE")] {
                let request = try client.channelFavoriteRequest("channel", enabled: enabled)
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, method)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.authorization)
            }
        }
        XCTAssertThrowsError(try LiveTVClient(session: session(.plex)).channelFavoriteRequest("channel", enabled: true))
    }

    func testPickerFiltersFavoritesAndChannelNumbersWithoutChangingLineupOrder() throws {
        let channels = try [
            channel("first", name: "Local News", number: "101.2", favorite: true),
            channel("second", name: "Film Channel", number: "15"),
            channel("third", name: "NEWS World", number: "222", favorite: true),
        ]
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: "", favoritesOnly: false).map(\.id), ["first", "second", "third"])
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: " news ", favoritesOnly: true).map(\.id), ["first", "third"])
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: "101.2", favoritesOnly: false).map(\.id), ["first"])
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: "Film", favoritesOnly: true).map(\.id), [])
    }

    // Flutter test/viewmodels/live_tv_guide_view_model_test.dart, with player-owned channel identity.
    func testPlayerLineupAppliesTheCurrentProfileSortAndConfirmedFavoriteChange() throws {
        let profile = session(.jellyfin)
        let scope = LiveTVChannelLineup.Scope(session: profile, generation: UUID())
        let alpha = try channel("alpha", name: "Later Alpha", number: "10.10", favorite: true)
        let beta = try channel("beta", name: "Earlier Beta", number: "10.2")
        var lineup = LiveTVChannelLineup.Snapshot(scope: scope, channels: [alpha, beta, beta])

        var preferences = LiveTVChannelSortPreferences()
        XCTAssertEqual(lineup.ordered(in: scope, preferences: preferences)?.map(\.id), ["beta", "alpha"])
        preferences.set(.favoritesFirst, for: profile.accountID)
        XCTAssertEqual(lineup.ordered(in: scope, preferences: preferences)?.map(\.id), ["alpha", "beta"])
        lineup.confirmFavorite(channelID: "beta", enabled: true, in: scope)
        let favored = try XCTUnwrap(lineup.ordered(in: scope, preferences: preferences))
        XCTAssertEqual(favored.map(\.id), ["beta", "alpha"])
        XCTAssertEqual(LiveTVChannelLineup.visible(favored, query: "", favoritesOnly: true).map(\.id), ["beta", "alpha"])
        XCTAssertEqual(LiveTVChannelLineup.initialFocusID(favored, currentChannelID: "alpha"), "alpha")
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(favored, focusedChannelID: "alpha"), ["beta", "alpha"])

        lineup.confirmFavorite(channelID: "beta", enabled: false, in: scope)
        XCTAssertEqual(lineup.ordered(in: scope, preferences: preferences)?.map(\.id), ["alpha", "beta"])
        preferences.set(.name, for: profile.accountID)
        XCTAssertEqual(lineup.ordered(in: scope, preferences: preferences)?.map(\.id), ["beta", "alpha"])
    }

    func testRetiredLineupAndFavoriteCompletionCannotCrossSessionOrReloadScope() throws {
        let active = session(.jellyfin)
        let anotherAccount = ServerSession(baseURL: active.baseURL, serverName: active.serverName, kind: active.kind,
                                           userID: "another", userName: "Another", token: "other-token", deviceID: active.deviceID)
        let replacementToken = ServerSession(baseURL: active.baseURL, serverName: active.serverName, kind: active.kind,
                                             userID: active.userID, userName: active.userName, token: "new-token", deviceID: active.deviceID)
        let generation = UUID()
        let first = LiveTVChannelLineup.Scope(session: active, generation: generation)
        let resumed = LiveTVChannelLineup.Scope(session: active, generation: UUID())
        let target = try channel("reused", name: "Scoped channel", number: "12")
        let empty = try channel("", name: "Invalid", number: "0")
        var retired = LiveTVChannelLineup.Snapshot(scope: first, channels: [target, empty])
        var preferences = LiveTVChannelSortPreferences()
        preferences.set(.favoritesFirst, for: active.accountID)
        preferences.set(.name, for: anotherAccount.accountID)
        XCTAssertEqual(active.accountID, replacementToken.accountID)

        for scope in [resumed, .init(session: replacementToken, generation: generation),
                      .init(session: anotherAccount, generation: generation)] {
            XCTAssertNil(retired.ordered(in: scope, preferences: preferences))
            XCTAssertNil(retired.channel("reused", in: scope))
            retired.confirmFavorite(channelID: "reused", enabled: true, in: scope)
        }
        XCTAssertEqual(retired.channel("reused", in: first)?.isFavorite, false)
        XCTAssertEqual(retired.ordered(in: first, preferences: preferences)?.map(\.id), ["reused"])

        let alpha = try channel("alpha", name: "Later", number: "2", favorite: true)
        let beta = try channel("beta", name: "Earlier", number: "3")
        let second = LiveTVChannelLineup.Scope(session: anotherAccount, generation: UUID())
        let secondSnapshot = LiveTVChannelLineup.Snapshot(scope: second, channels: [alpha, beta])
        XCTAssertEqual(secondSnapshot.ordered(in: second, preferences: preferences)?.map(\.id), ["beta", "alpha"])
        XCTAssertNil(secondSnapshot.ordered(in: first, preferences: preferences))
    }

    func testPlayerFocusFallsBackToTheFirstVisibleChannelWhenTheCurrentChannelIsAbsent() throws {
        let first = try channel("first", name: "First", number: "1")
        let second = try channel("second", name: "Second", number: "2")
        XCTAssertEqual(LiveTVChannelLineup.initialFocusID([first, second], currentChannelID: "second"), "second")
        XCTAssertEqual(LiveTVChannelLineup.initialFocusID([first, second], currentChannelID: "missing"), "first")
        XCTAssertNil(LiveTVChannelLineup.initialFocusID([], currentChannelID: "missing"))
    }

    func testRetuningPreservesAccountAndStreamPreferencesButDropsOldTunerSelection() throws {
        let selected = try channel("next", name: "Cinema", number: "5")
        let authorized = session(.jellyfin)
        var request = playback(authorized)
        request.resumeTicks = 800_000
        request.mediaSourceID = "old-source"
        request.runtimeTicks = 1_200_000
        let next = try XCTUnwrap(request.replacingLiveChannel(with: selected, session: authorized))
        XCTAssertEqual(next.itemID, "next")
        XCTAssertEqual(next.title, "Cinema")
        XCTAssertEqual(next.accountID, authorized.accountID)
        XCTAssertEqual(next.accessToken, authorized.token)
        XCTAssertEqual(next.authorization, authorized.authorization)
        XCTAssertEqual(next.maxStreamingBitrate, 8_000_000)
        XCTAssertEqual(next.resumeTicks, 0)
        XCTAssertNil(next.mediaSourceID)
        XCTAssertNil(next.runtimeTicks)
        XCTAssertTrue(next.isLive)
        XCTAssertNil(request.replacingLiveChannel(with: try channel("current", name: "Same", number: "4"), session: authorized))
        XCTAssertNil(request.replacingLiveChannel(with: selected, session: session(.jellyfin, user: "other")))
        request.isLive = false
        XCTAssertNil(request.replacingLiveChannel(with: selected, session: authorized))
    }

    func testStoppedReportAttemptsTunerCloseAndRequiresBothAcknowledgements() async throws {
        for (stopped, closed, success) in [(204, 204, true), (503, 204, false), (204, 503, false)] {
            let authorized = session(.jellyfin)
            let recorder = ReleaseRecorder(stopped: stopped, closed: closed)
            let server = PlaybackServer(request: playback(authorized), baseURL: authorized.baseURL, transport: { request in
                await recorder.response(for: request)
            })
            let stream = PlaybackServer.Stream(url: authorized.baseURL.appending(path: "live.m3u8"), sourceID: "source",
                                               sessionID: "stream", liveStreamID: "tuner", runtime: nil, method: "DirectStream")
            let released = await server.report(.stop, stream: stream, seconds: 17, paused: false, muted: false)
            XCTAssertEqual(released, success)
            let calls = await recorder.requests
            XCTAssertEqual(calls.compactMap { $0.url?.path }, ["/prefix/Sessions/Playing/Stopped", "/prefix/LiveStreams/Close"])
            XCTAssertEqual(calls.last?.url?.query, "LiveStreamId=tuner")
            let stopData = try XCTUnwrap(calls.first?.httpBody)
            let stop = try XCTUnwrap(JSONSerialization.jsonObject(with: stopData) as? [String: Any])
            XCTAssertEqual(stop["ItemId"] as? String, "current")
            XCTAssertEqual(stop["PlaySessionId"] as? String, "stream")
            XCTAssertEqual(stop["MediaSourceId"] as? String, "source")
            XCTAssertNil(stop["LiveStreamId"], "Only the explicit close should release the tuner.")
        }
    }

    private func channel(_ id: String, name: String, number: String, favorite: Bool? = nil) throws -> LiveTVItem {
        var fields: [String: Any] = ["Id": id, "Name": name, "ChannelNumber": number]
        if let favorite { fields["UserData"] = ["IsFavorite": favorite] }
        return try JSONDecoder().decode(LiveTVItem.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func session(_ kind: ServerKind, user: String = "viewer") -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture", kind: kind,
                      userID: user, userName: "Viewer", token: "synthetic", deviceID: "fixture")
    }

    private func playback(_ session: ServerSession) -> PlaybackRequest {
        PlaybackRequest(title: "Current", itemID: "current", serverURL: session.baseURL, userID: session.userID,
                        authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: false,
                        isLive: true, deviceID: session.deviceID, maxStreamingBitrate: 8_000_000,
                        serverKind: session.kind, accountID: session.accountID)
    }

    private actor ReleaseRecorder {
        let stopped: Int
        let closed: Int
        private(set) var requests: [URLRequest] = []

        init(stopped: Int, closed: Int) {
            self.stopped = stopped
            self.closed = closed
        }

        func response(for request: URLRequest) -> (Data, HTTPURLResponse) {
            requests.append(request)
            let url = request.url!
            let status = url.path.hasSuffix("/Stopped") ? stopped : closed
            return (Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}
