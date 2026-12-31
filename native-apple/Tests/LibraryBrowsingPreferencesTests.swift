import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryBrowsingPreferencesTests: XCTestCase {

    #if os(tvOS)
    func testBookAuthorsKeepDistinctCreditIdentitiesAndIgnoreNonAuthors() throws {
        let data = Data("""
        {
          "TotalRecordCount": 6,
          "Items": [
            {"Id":"b1","Name":"One","Type":"Book","People":[{"Id":"p1","Name":"Avery Same","Type":"Author"}]},
            {"Id":"b2","Name":"Two","Type":"Book","People":[{"Id":"p2","Name":"Avery Same","Role":"Author"}]},
            {"Id":"b3","Name":"Three","Type":"AudioBook","People":[{"Id":"p1","Name":"Avery Same","Type":"Author"}],
              "AlbumArtist":"Avery Same","Artists":["Avery Same"],"ArtistItems":[{"Id":"mirror","Name":"Avery Same"}]},
            {"Id":"b4","Name":"Four","Type":"AudioBook","Artists":["Avery Same"],
              "AlbumArtists":[{"Id":"a4","Name":"Avery Same"}],"ArtistItems":[{"Id":"a4","Name":"Avery Same"}]},
            {"Id":"b5","Name":"Five","Type":"AudioBook","AlbumArtist":"Avery Same"},
            {"Id":"b6","Name":"Six","Type":"Book","People":[{"Id":"pencil","Name":"Illustrator","Type":"Penciller"}]}
          ]
        }
        """.utf8)
        let page = try JSONDecoder().decode(JellyfinBookAuthors.Page.self, from: data)
        let groups = JellyfinBookAuthors.groups(titles: page.media.items, credits: page.credits)
        let memberships = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.titles.map(\.id)) })
        XCTAssertEqual(memberships, [
            .person("p1"): ["b1", "b3"],
            .person("p2"): ["b2"],
            .artist("a4"): ["b4"],
            .name("avery same"): ["b5"],
        ])
        XCTAssertEqual(Set(groups.map(\.name)), ["Avery Same"])
    }
    #endif
    @MainActor
    func testJellyfinLibraryPosterPreferencesAndExactViewerWatchData() throws {
        let decoder = JSONDecoder()
        let movie = try decoder.decode(MediaItem.self, from: Data(#"{"Id":"m","Name":"Movie","Type":"Movie","RunTimeTicks":100,"UserData":{"PlaybackPositionTicks":30,"Played":false,"UnplayedItemCount":4}}"#.utf8))
        let series = try decoder.decode(MediaItem.self, from: Data(#"{"Id":"s","Name":"Series","Type":"Series","UserData":{"Played":false,"UnplayedItemCount":2,"PlayedPercentage":40}}"#.utf8))
        let finished = try decoder.decode(MediaItem.self, from: Data(#"{"Id":"f","Name":"Finished","Type":"Series","UserData":{"Played":true,"UnplayedItemCount":0,"PlayedPercentage":100}}"#.utf8))
        let resumed = try decoder.decode(MediaItem.self, from: Data(#"{"Id":"r","Name":"Resumed","Type":"Movie","UserData":{"PlaybackPositionTicks":3}}"#.utf8))
        let unknown = try decoder.decode(MediaItem.self, from: Data(#"{"Id":"u","Name":"Unknown","Type":"Series","RecursiveItemCount":100}"#.utf8))
        let visible = LibraryPosterPresentation()
        XCTAssertEqual(visible.progress(for: movie), 0.3)
        XCTAssertEqual(visible.progress(for: series), 0.4)
        XCTAssertEqual(visible.progress(for: resumed), 0.03)
        XCTAssertNil(visible.progress(for: finished))
        XCTAssertNil(visible.progress(for: unknown))
        XCTAssertEqual(visible.unwatchedCount(for: series), 2)
        XCTAssertNil(visible.unwatchedCount(for: finished))
        XCTAssertNil(visible.unwatchedCount(for: movie))
        XCTAssertNil(visible.unwatchedCount(for: unknown))

        var cachedMovie = movie
        cachedMovie.userData?.playedPercentage = 30
        let catalog = CatalogModel.demo()
        catalog.updateLocalProgress(itemID: movie.id, ticks: 65, finished: false)
        XCTAssertEqual(visible.progress(for: catalog.resolved(cachedMovie)), 0.65)
        catalog.updateLocalProgress(itemID: movie.id, ticks: 0, finished: false)
        XCTAssertNil(visible.progress(for: catalog.resolved(cachedMovie)))

        var preferences = LibraryPosterPreferences(data: Data("legacy".utf8))
        XCTAssertEqual(preferences.presentation(for: "viewer"), visible)
        XCTAssertEqual(preferences.presentation(for: "peer"), visible)
        preferences.set(LibraryPosterPresentation(hidesWatchProgress: true), for: "viewer")
        preferences.set(LibraryPosterPresentation(hidesUnwatchedCount: true), for: "peer")
        let saved = LibraryPosterPreferences(data: preferences.data)
        XCTAssertNil(saved.presentation(for: "viewer").progress(for: movie))
        XCTAssertEqual(saved.presentation(for: "viewer").unwatchedCount(for: series), 2)
        XCTAssertEqual(saved.presentation(for: "peer").progress(for: movie), 0.3)
        XCTAssertNil(saved.presentation(for: "peer").unwatchedCount(for: series))
        XCTAssertEqual(saved.presentation(for: "unknown"), visible)

        let mobileScope = SettingsSearchIndex.Scope(profileRevision: UUID(), kind: .jellyfin, platform: .mobile,
                                                    verified: [.libraryPosterPresentation])
        XCTAssertTrue(mobileScope.permits(.libraryPosterPresentation))
        let tvScope = SettingsSearchIndex.Scope(profileRevision: UUID(), kind: .jellyfin, platform: .tv,
                                                verified: [.libraryPosterPresentation])
        XCTAssertFalse(tvScope.permits(.libraryPosterPresentation))
    }

    func testPersonSortPersistsByExactJellyfinAccountAndDefaultsWithoutWritingPeers() throws {
        func profile(_ host: String, user: String, kind: ServerKind = .jellyfin,
                     token: String = "fixture-token") throws -> ServerSession {
            ServerSession(baseURL: try XCTUnwrap(URL(string: "https://" + host)), serverName: "Fixture",
                          kind: kind, userID: user, userName: "Viewer", token: token, deviceID: "sim")
        }

        let owner = try profile("media.example", user: "viewer")
        let refreshedOwner = try profile("media.example", user: "viewer", token: "refreshed-fixture-token")
        let peer = try profile("media.example", user: "peer")
        let otherServer = try profile("other.example", user: "viewer")
        let otherProvider = try profile("media.example", user: "viewer", kind: .emby)
        let corrupt = try profile("media.example", user: "corrupt")

        let initial = try JSONEncoder().encode([corrupt.accountID: "unknown-future-order"])
        var settings = PersonFilmographySortPreferences(data: initial)
        XCTAssertEqual(settings.order(for: owner), .alphabetical)
        XCTAssertEqual(settings.order(for: peer), .alphabetical)
        XCTAssertEqual(settings.order(for: otherServer), .alphabetical)
        XCTAssertEqual(settings.order(for: otherProvider), .alphabetical)
        XCTAssertEqual(settings.order(for: corrupt), .alphabetical)

        settings.set(.oldestFirst, for: owner)
        let ownerOnly = try JSONDecoder().decode([String: String].self, from: settings.data)
        XCTAssertEqual(ownerOnly, [
            owner.accountID: "releaseDateAsc", corrupt.accountID: "unknown-future-order",
        ])
        XCTAssertEqual(settings.order(for: refreshedOwner), .oldestFirst)
        XCTAssertEqual(settings.order(for: peer), .alphabetical)
        XCTAssertEqual(settings.order(for: otherServer), .alphabetical)

        settings.set(.newestFirst, for: peer)
        settings.set(.newestFirst, for: otherProvider)
        var reopened = PersonFilmographySortPreferences(data: settings.data)
        XCTAssertEqual(reopened.order(for: owner), .oldestFirst)
        XCTAssertEqual(reopened.order(for: peer), .newestFirst)
        XCTAssertEqual(reopened.order(for: otherServer), .alphabetical)
        XCTAssertEqual(reopened.order(for: otherProvider), .alphabetical)
        XCTAssertEqual(reopened.order(for: corrupt), .alphabetical)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: reopened.data)[peer.accountID],
                       "releaseDateDesc")
        reopened.set(.alphabetical, for: owner)
        let reset = PersonFilmographySortPreferences(data: reopened.data)
        XCTAssertEqual(reset.order(for: owner), .alphabetical)
        XCTAssertEqual(reset.order(for: peer), .newestFirst)
        XCTAssertEqual(PersonFilmographySortPreferences(data: Data([0xff])).order(for: owner), .alphabetical)
    }

    #if os(iOS)
    func testJellyfinBookSeriesUsesAuthorizedFoldersAndOrdersExactMembers() throws {
        func book(_ id: String, _ name: String, parent: String, series: String, number: Int? = nil) -> MediaItem {
            MediaItem(id: id, name: name, type: "Book", indexNumber: number, seriesName: series, parentID: parent)
        }
        let root = MediaItem(id: "physical-root", name: "Books", type: "Folder", parentID: "outside-root")
        let harbor = MediaItem(id: "harbor", name: "Harbor Cases", type: "Folder", parentID: root.id)
        let nested = MediaItem(id: "nested", name: "Footnotes", type: "Folder", parentID: harbor.id)
        let books = [
            book("later", "Alpha Later", parent: root.id, series: " Paper Skies ", number: 10),
            book("first", "Zulu First", parent: root.id, series: "Paper Skies", number: 2),
            book("afterword", "A Afterword", parent: root.id, series: "Paper Skies"),
            book("harbor-later", "Alpha Harbor", parent: harbor.id, series: "Harbor West", number: 10),
            book("harbor-first", "Zulu Harbor", parent: harbor.id, series: "Harbor East", number: 2),
            book("footnote", "Footnote", parent: nested.id, series: "Notes"),
            MediaItem(id: "not-a-book", name: "Same Named Movie", type: "Movie", seriesName: "Paper Skies"),
        ]
        let metadata = JellyfinBookSeries.groups(books: books, folders: nil)
        XCTAssertEqual(metadata.map(\.id), [.metadata("Paper Skies")])
        XCTAssertEqual(metadata.first?.books.map(\.id), ["first", "later", "afterword"])

        let organized = JellyfinBookSeries.groups(books: books, folders: [root, harbor, nested])
        XCTAssertEqual(organized.map(\.id), [.folder("harbor"), .metadata("Paper Skies")])
        XCTAssertEqual(organized.first?.books.map(\.id), ["harbor-first", "harbor-later"])
        XCTAssertEqual(JellyfinBookSeries.groups(books: books, folders: [harbor]).map(\.id), metadata.map(\.id))

        var preference = JellyfinBookSeries.Preferences()
        XCTAssertFalse(preference.usesFolders(accountID: "viewer"))
        preference.setUsesFolders(true, accountID: "viewer")
        let restored = JellyfinBookSeries.Preferences(data: preference.data)
        XCTAssertTrue(restored.usesFolders(accountID: "viewer"))
        XCTAssertFalse(restored.usesFolders(accountID: "peer"))

        var pages = JellyfinBookSeries.Pages(kinds: ["Book"])
        try pages.append(MediaPage(items: [books[0]], total: 2))
        XCTAssertEqual(pages.offset, 1)
        XCTAssertFalse(pages.isComplete)
        XCTAssertThrowsError(try pages.append(MediaPage(items: [], total: 2)))
        XCTAssertThrowsError(try pages.append(MediaPage(items: [books[0]], total: 2)))
        XCTAssertThrowsError(try pages.append(MediaPage(items: [books[1]], total: 3)))
        XCTAssertThrowsError(try pages.append(MediaPage(items: [books.last!], total: 2)))
        try pages.append(MediaPage(items: [books[1]], total: 2))
        XCTAssertTrue(pages.isComplete)
        XCTAssertEqual(pages.items.map(\.id), ["later", "first"])
    }
    #endif

    #if os(iOS)
    func testJellyfinBookTitlesClassifiesKnownFormatsWithoutChangingSeriesScope() throws {
        let response = Data("""
        {
          "TotalRecordCount": 7,
          "Items": [
            {"Id":"epub","Name":"Field Guide","Type":"Book","Path":"/titles/Field Guide.EPUB"},
            {"Id":"audio","Name":"Field Narration","Type":"AudioBook","Path":"/titles/Field Narration.m4b"},
            {"Id":"comic","Name":"Wind Atlas","Type":"Book","Path":"/titles/Wind Atlas.CBZ","SeriesName":"Maps"},
            {"Id":"pathless","Name":"Pathless Book","Type":"Book"},
            {"Id":"zip","Name":"Ordinary Archive","Type":"Book","Container":"zip"},
            {"Id":"comic-source","Name":"Comic with Source","Type":"Book","MediaSources":[{"Id":"source","Container":"CBR"}]},
            {"Id":"comic-file-name","Name":"Comic with Name","Type":"Book","FileName":"Map.cb7?version=2"}
          ]
        }
        """.utf8)
        let page = try JSONDecoder().decode(JellyfinBookTitles.Page.self, from: response)
        let all = JellyfinBookTitles.Snapshot(titles: page.media.items, formats: page.formatByID)
        XCTAssertEqual(all.choices, [.all, .books, .audiobooks, .comics])
        XCTAssertEqual(all.titles(for: .books).map(\.id), ["epub", "pathless", "zip"])
        XCTAssertEqual(all.titles(for: .audiobooks).map(\.id), ["audio"])
        XCTAssertEqual(all.titles(for: .comics).map(\.id), ["comic", "comic-source", "comic-file-name"])
        XCTAssertEqual(all.titles(for: .all).map(\.id), page.media.items.map(\.id))
        let booksOnly = JellyfinBookTitles.Snapshot(titles: all.titles(for: .books), formats: page.formatByID)
        XCTAssertEqual(booksOnly.choices, [.all])
        let none = JellyfinBookTitles.Snapshot(titles: [], formats: [:])
        XCTAssertEqual(none.choices, [.all])
        XCTAssertTrue(none.titles(for: .books).isEmpty)
        XCTAssertEqual(page.media.items.first(where: { $0.id == "comic" })?.seriesName, "Maps")
    }
    #endif

    func testCollectionDefaultMigratesLegacyChoicesAndKeepsExplicitOverrides() throws {
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let series = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "series", genreID: nil)
        let peer = LibraryBrowsingPreferences.Scope(accountID: "peer", libraryID: "movies", genreID: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let legacy: [String: [String: Any]] = [try encoder.encode(movies).base64EncodedString(): [
            "sort": LibrarySort.title.rawValue, "filter": LibraryFilter.all.rawValue,
            "layout": "List", "groupsByDecade": true, "groupsItemsIntoCollections": true,
        ], try encoder.encode(series).base64EncodedString(): [
            "sort": LibrarySort.title.rawValue, "filter": LibraryFilter.all.rawValue, "layout": "Grid",
        ]]
        var preferences = LibraryBrowsingPreferences(data: try JSONSerialization.data(withJSONObject: legacy))
        var defaults = LibraryCollectionGroupingDefaults()
        func grouped(_ scope: LibraryBrowsingPreferences.Scope, kind: JellyfinFolderBrowse.LibraryKind = .movies,
                     allowsGrouping: Bool = true) -> Bool {
            let options = preferences.options(scope: scope, initialFilter: .all)
            return JellyfinFolderBrowse.LibraryMode(kind: kind, options: options, allowsCollectionGrouping: allowsGrouping,
                collectionGroupingDefault: defaults.isEnabled(for: scope.accountID)).groupsItemsIntoCollections
        }
        XCTAssertTrue(grouped(movies))
        XCTAssertFalse(grouped(series, kind: .series))
        XCTAssertFalse(grouped(peer))

        defaults.setEnabled(true, for: "owner")
        defaults = LibraryCollectionGroupingDefaults(data: defaults.data)
        XCTAssertTrue(grouped(series, kind: .series))
        XCTAssertFalse(grouped(peer))
        XCTAssertFalse(grouped(series, kind: .series, allowsGrouping: false))
        var choice = preferences.options(scope: movies, initialFilter: .all)
        XCTAssertEqual(choice.layout, .list)
        XCTAssertEqual(choice.grouping, .decade)
        choice.collectionGroupingOverride = false
        preferences.save(choice, scope: movies)
        preferences = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertFalse(grouped(movies))
        XCTAssertTrue(grouped(series, kind: .series))

        choice.collectionGroupingOverride = nil
        preferences.save(choice, scope: movies)
        preferences = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertTrue(grouped(movies))
        choice.folderView = true
        preferences.save(choice, scope: movies)
        XCTAssertFalse(grouped(movies))
        defaults.setEnabled(false, for: "owner")
        XCTAssertFalse(grouped(series, kind: .series))
    }

    func testSortFilterAndLayoutPersistIndependentlyAcrossLibrariesAndProfiles() {
        var prefs = LibraryBrowsingPreferences()
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let series = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "shows", genreID: nil)
        let guest = LibraryBrowsingPreferences.Scope(accountID: "guest", libraryID: "movies", genreID: nil)
        var editing = prefs.options(scope: movies, initialFilter: .all)
        editing.sort = .newest
        editing.filter = .unplayed
        editing.layout = .list
        prefs.save(editing, scope: movies)
        let restored = LibraryBrowsingPreferences(data: prefs.data)
        XCTAssertEqual(restored.options(scope: movies, initialFilter: .all), editing)
        XCTAssertEqual(restored.options(scope: series, initialFilter: .all).sort, .title)
        XCTAssertEqual(restored.options(scope: guest, initialFilter: .all).layout, .grid)
    }

    func testGenreAndSavedFavoritesDoNotChangeMainLibraryPreferences() {
        var prefs = LibraryBrowsingPreferences()
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let genre = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: "fav")
        let favorites = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: nil, genreID: nil)
        var editing = prefs.options(scope: genre, initialFilter: .all)
        editing.filter = .played
        prefs.save(editing, scope: genre)
        XCTAssertEqual(prefs.options(scope: movies, initialFilter: .all).filter, .all)
        XCTAssertEqual(prefs.options(scope: favorites, initialFilter: .favorite).filter, .favorite)
    }

    func testMovieGroupingReadsLegacyDecadeAndKeepsEachPreferenceScoped() throws {
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let other = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "other", genreID: nil)
        let peer = LibraryBrowsingPreferences.Scope(accountID: "peer", libraryID: "movies", genreID: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let legacy: [String: [String: Any]] = [try encoder.encode(movies).base64EncodedString(): [
            "sort": LibrarySort.title.rawValue, "filter": LibraryFilter.all.rawValue,
            "layout": "List", "groupsByDecade": true,
        ], try encoder.encode(other).base64EncodedString(): [
            "sort": LibrarySort.title.rawValue, "filter": LibraryFilter.all.rawValue, "layout": "Grid",
        ]]
        var prefs = LibraryBrowsingPreferences(data: try JSONSerialization.data(withJSONObject: legacy))
        var editing = prefs.options(scope: movies, initialFilter: .all)
        XCTAssertEqual(editing.grouping, .decade)
        XCTAssertEqual(editing.layout, .list)
        XCTAssertEqual(prefs.options(scope: other, initialFilter: .all).grouping, .none)
        editing.grouping = .parentalRating
        editing.folderView = true
        editing.filters.years = [1994]
        prefs.save(editing, scope: movies)
        let restored = LibraryBrowsingPreferences(data: prefs.data)
        XCTAssertEqual(restored.options(scope: movies, initialFilter: .all), editing)
        XCTAssertEqual(restored.options(scope: peer, initialFilter: .all).grouping, .none)
    }

    func testMovieGroupingRanksKnownAndRegionalRatingsBeforeUnrated() {
        let ratings: [String?] = ["Unknown", "R", " \n ", "TV-G", "NC-17", "R", "PG-13", "GB-12",
                                  "Generic label", "NR", "Other", "TV-Y7-FV", nil, "Regional TV-MA", "GB-18"]
        let movies = ratings.enumerated().map { index, rating in
            MediaItem(id: String(index), name: "Movie \(index)", type: "Movie", officialRating: rating)
        }
        let sections = LibraryTitleGroup.sections(for: movies, grouping: .parentalRating)
        XCTAssertEqual(sections.map(\.title), ["TV-G", "TV-Y7-FV", "GB-12", "PG-13", "R", "Regional TV-MA",
                                               "NC-17", "GB-18", "Generic label", "NR", "Other", "Unknown", "Unrated"])
        XCTAssertEqual(sections.first { $0.title == "R" }?.items.map(\.id), ["1", "5"])
        XCTAssertEqual(sections.last?.items.map(\.id), ["2", "12"])
    }

    func testMovieGenreGroupingKeepsEveryMembershipAndOtherLast() {
        let movies = [
            MediaItem(id: "a", name: "Movie A", type: "Movie", genres: ["Comedy", "Western", "Comedy"]),
            MediaItem(id: "b", name: "Movie B", type: "Movie", genres: ["Comedy"]),
            MediaItem(id: "c", name: "Movie C", type: "Movie"),
        ]
        let groups = LibraryTitleGroup.sections(for: movies, grouping: .genres)
        XCTAssertEqual(groups.map(\.title), ["Comedy", "Western", "Other"])
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["a", "b"], ["a"], ["c"]])
    }

    func testMovieStudioGroupingKeepsEveryMembershipAndIgnoresBlankNames() {
        let movies = [
            MediaItem(id: "a", name: "Movie A", type: "Movie",
                      studios: [.init(name: "Warner Bros."), .init(name: "A24"), .init(name: "")]),
            MediaItem(id: "b", name: "Movie B", type: "Movie", studios: [.init(name: "Warner Bros.")]),
            MediaItem(id: "c", name: "Movie C", type: "Movie", studios: []),
            MediaItem(id: "d", name: "Movie D", type: "Movie", studios: [.init(name: "")]),
        ]
        let groups = LibraryTitleGroup.sections(for: movies, grouping: .studio)
        XCTAssertEqual(groups.map(\.title), ["A24", "Warner Bros.", "Unknown"])
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["a"], ["a", "b"], ["c"]])
    }

    func testMovieGenreAndStudioPreferencesStayScopedAfterReload() {
        let genreScope = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let studioScope = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "archive", genreID: nil)
        let peerScope = LibraryBrowsingPreferences.Scope(accountID: "peer", libraryID: "movies", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var choice = preferences.options(scope: genreScope, initialFilter: .all)
        choice.grouping = .genres
        preferences.save(choice, scope: genreScope)
        choice.grouping = .studio
        preferences.save(choice, scope: studioScope)
        let reopened = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertEqual(reopened.options(scope: genreScope, initialFilter: .all).grouping, .genres)
        XCTAssertEqual(reopened.options(scope: studioScope, initialFilter: .all).grouping, .studio)
        XCTAssertEqual(reopened.options(scope: peerScope, initialFilter: .all).grouping, .none)
    }

    #if os(tvOS)
    func testMovieGroupingMetadataIsRequestedOnlyOnFlatMoviePages() throws {
        let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://jellyfin.example")), serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "tv")
        let browser = JellyfinFolderBrowse(server: .init(session: session))
        func fields(kind: JellyfinFolderBrowse.LibraryKind, folderView: Bool,
                    group: JellyfinFolderBrowse.Group) throws -> Set<String> {
            var options = LibraryBrowsingPreferences().options(scope: .init(accountID: "viewer", libraryID: "catalog", genreID: nil),
                                                               initialFilter: .all)
            options.folderView = folderView
            let mode = JellyfinFolderBrowse.LibraryMode(kind: kind, options: options)
            let request = try browser.request(folderID: "catalog", group: group,
                                             library: .init(mode: mode, sort: .title, filters: .init()))
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            return Set((query?.first { $0.name == "Fields" }?.value ?? "").components(separatedBy: ","))
        }
        for offset in [0, MediaServer.pageSize] {
            XCTAssertTrue(try fields(kind: .movies, folderView: false, group: .media(offset: offset))
                .isSuperset(of: ["Genres", "Studios"]))
        }
        XCTAssertFalse(try fields(kind: .movies, folderView: true, group: .media(offset: 0)).contains("Studios"))
        XCTAssertFalse(try fields(kind: .movies, folderView: true, group: .directories).contains("Studios"))
        XCTAssertFalse(try fields(kind: .mixed, folderView: false, group: .media(offset: 0)).contains("Studios"))
    }
    #endif

    func testTitleGroupingRequestsOnlyScopedFlatMovieAndSeriesMetadata() throws {
        let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://jellyfin.example")), serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "grouping")
        let browser = JellyfinFolderBrowse(server: .init(session: session))
        let filter = LibraryBrowseFilters(years: [1994])
        func query(_ kind: JellyfinFolderBrowse.LibraryKind, folders: Bool? = nil,
                   group: JellyfinFolderBrowse.Group) throws -> [String: String] {
            let options = LibraryBrowsingPreferences.Options(sort: .title, filters: filter, layout: .grid, folderView: folders)
            let mode = JellyfinFolderBrowse.LibraryMode(kind: kind, options: options)
            let request = try browser.request(folderID: "controlled", group: group,
                                              library: .init(mode: mode, sort: options.sort, filters: options.filters))
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/Users/viewer/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture") == true)
            let queryItems = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })
        }
        for (kind, type) in [(JellyfinFolderBrowse.LibraryKind.movies, "Movie"), (.series, "Series")] {
            let flat = try query(kind, group: .media(offset: 60))
            XCTAssertEqual(flat["ParentId"], "controlled")
            XCTAssertEqual(flat["IncludeItemTypes"], type)
            XCTAssertEqual(flat["ExcludeItemTypes"], "BoxSet")
            XCTAssertEqual(flat["Recursive"], "true")
            XCTAssertEqual(flat["Years"], "1994")
            XCTAssertEqual(flat["StartIndex"], "60")
            XCTAssertTrue(Set(flat["Fields"]?.split(separator: ",") ?? []).isSuperset(of: ["Genres", "Studios"]))
            let folder = try query(kind, folders: true, group: .directories)
            XCTAssertEqual(folder["Recursive"], "false")
            XCTAssertFalse(folder["Fields"]?.contains("Studios") ?? true)
            XCTAssertFalse(try query(kind, folders: true, group: .media(offset: 0))["Fields"]?.contains("Studios") ?? true)
        }
        XCTAssertFalse(try query(.mixed, folders: false, group: .media(offset: 0))["Fields"]?.contains("Studios") ?? true)
    }

    func testJellyfinGenreCollectionRequestsKeepTypedParentAndMemberScope() throws {
        func browser(_ kind: ServerKind) throws -> GenreBrowser {
            let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://media.example")), serverName: "Fixture",
                                        kind: kind, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "genre")
            return GenreBrowser(server: .init(session: session))
        }
        func parameters(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/Users/viewer/Items")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        }
        let genre = GenreCategory(id: "showcase", name: "Showcase", count: nil)
        let jellyfin = try browser(.jellyfin)
        for scope in [GenreScope.movies, .shows] {
            let browse = try parameters(jellyfin.itemRequest(parentID: "exact-library", genre: genre, scope: scope,
                offset: 60, sort: .title, filter: .all, collapsesCollections: true))
            XCTAssertEqual(browse["ParentId"], "exact-library")
            XCTAssertEqual(browse["GenreIds"], genre.id)
            XCTAssertEqual(browse["IncludeItemTypes"], scope.itemTypes + ",BoxSet")
            XCTAssertEqual(browse["CollapseBoxSetItems"], "true")
            XCTAssertEqual(browse["Recursive"], "true")
            XCTAssertEqual(browse["StartIndex"], "60")
            let members = try parameters(jellyfin.collectionMembersRequest(collectionID: "exact-collection", genre: genre,
                                                                          scope: scope, offset: 60))
            XCTAssertEqual(members["ParentId"], "exact-collection")
            XCTAssertEqual(members["GenreIds"], genre.id)
            XCTAssertEqual(members["IncludeItemTypes"], scope.itemTypes)
            XCTAssertEqual(members["Recursive"], "false")
            XCTAssertEqual(members["StartIndex"], "60")
            XCTAssertNil(members["CollapseBoxSetItems"])
        }
        for (server, parent, scope, filters) in [(jellyfin, nil, GenreScope.movies, LibraryBrowseFilters()),
                  (jellyfin, "library", .moviesAndShows, .init()), (try browser(.emby), "library", .movies, .init()),
                  (jellyfin, "library", .movies, .init(years: [2001]))] {
            let plain = try parameters(server.itemRequest(parentID: parent, genre: genre, scope: scope, offset: 0,
                sort: .title, filter: .all, browseFilters: filters, collapsesCollections: true))
            XCTAssertEqual(plain["IncludeItemTypes"], scope.itemTypes)
            XCTAssertNil(plain["CollapseBoxSetItems"])
        }
        XCTAssertThrowsError(try jellyfin.collectionMembersRequest(collectionID: "collection", genre: genre,
                                                                  scope: .moviesAndShows, offset: 0))
    }

    func testGenreGroupingAddsStudiosOnlyToExactTypedJellyfinLibraryRequests() throws {
        func query(_ kind: ServerKind, parent: String?, scope: GenreScope, grouping: Bool) throws -> [String: String] {
            let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://media.example")), serverName: "Fixture",
                                        kind: kind, userID: "current", userName: "Viewer", token: "fixture", deviceID: "genres")
            let genre = GenreCategory(id: "chosen-genre", name: "Comédie", count: nil)
            let request = try GenreBrowser(server: .init(session: session)).itemRequest(
                parentID: parent, genre: genre, scope: scope, offset: 60, sort: .title, filter: .all,
                browseFilters: .init(years: [2018]), includesGroupingMetadata: grouping)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/Users/current/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture") == true)
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }

        for (scope, type) in [(GenreScope.movies, "Movie"), (.shows, "Series")] {
            let filtered = try query(.jellyfin, parent: "controlled", scope: scope, grouping: true)
            XCTAssertEqual(filtered["ParentId"], "controlled")
            XCTAssertEqual(filtered["GenreIds"], "chosen-genre")
            XCTAssertEqual(filtered["IncludeItemTypes"], type)
            XCTAssertEqual(filtered["Recursive"], "true")
            XCTAssertEqual(filtered["Years"], "2018")
            XCTAssertEqual(filtered["StartIndex"], "60")
            XCTAssertEqual(filtered["Limit"], "60")
            XCTAssertTrue(Set(filtered["Fields"]?.split(separator: ",") ?? []).isSuperset(of: ["Genres", "Studios"]))
        }
        for fields in [
            try query(.jellyfin, parent: "controlled", scope: .movies, grouping: false)["Fields"],
            try query(.jellyfin, parent: nil, scope: .movies, grouping: true)["Fields"],
            try query(.jellyfin, parent: "controlled", scope: .moviesAndShows, grouping: true)["Fields"],
            try query(.emby, parent: "controlled", scope: .movies, grouping: true)["Fields"],
        ] {
            XCTAssertFalse(fields?.split(separator: ",").contains("Studios") ?? true)
        }
    }

    func testSeriesGroupingReusesStableIDsAndTrimsRatings() {
        let series = [
            MediaItem(id: "series", name: "Series", type: "Series", productionYear: 2017, officialRating: "  TV-G \n",
                      genres: ["Comedy", "Action"], studios: [.init(name: "A24"), .init(name: "Warner Bros.")]),
            MediaItem(id: "other", name: "Other Series", type: "Series", officialRating: " \n "),
        ]
        for (choice, ids) in [(LibraryBrowsingPreferences.Grouping.genres, ["genre.Action", "genre.Comedy", "genre.Other"]),
                              (.studio, ["studio.A24", "studio.Warner Bros.", "studio.Unknown"]),
                              (.parentalRating, ["rating.TV-G", "rating.Unrated"]),
                              (.decade, ["decade.2010", "decade.unknown"])] {
            let groups = LibraryTitleGroup.sections(for: series, grouping: choice)
            XCTAssertEqual(groups.map(\.id), ids)
            XCTAssertEqual(groups.first?.items.map(\.id), ["series"])
            XCTAssertEqual(groups.last?.items.map(\.id), ["other"])
        }
    }
    #if os(iOS)
    func testIPhoneCollectionGroupingKeepsExactFlatRequestAndSavedScope() throws {
        let library = LibraryBrowsingPreferences.Scope(accountID: "viewer", libraryID: "movies", genreID: nil)
        let series = LibraryBrowsingPreferences.Scope(accountID: "viewer", libraryID: "series", genreID: nil)
        let peer = LibraryBrowsingPreferences.Scope(accountID: "peer", libraryID: "movies", genreID: nil)
        var prefs = LibraryBrowsingPreferences()
        var choice = prefs.options(scope: library, initialFilter: .all)
        XCTAssertNil(choice.collectionGroupingOverride)
        choice.collectionGroupingOverride = true
        choice.grouping = .decade
        prefs.save(choice, scope: library)
        let reopened = LibraryBrowsingPreferences(data: prefs.data)
        XCTAssertEqual(reopened.options(scope: library, initialFilter: .all), choice)
        XCTAssertNil(reopened.options(scope: series, initialFilter: .all).collectionGroupingOverride)
        XCTAssertNil(reopened.options(scope: peer, initialFilter: .all).collectionGroupingOverride)

        let session = ServerSession(baseURL: URL(string: "https://jellyfin.example")!, serverName: "Library",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "catalog")
        let browse = JellyfinFolderBrowse(server: MediaServer(session: session))
        func parameters(_ mode: JellyfinFolderBrowse.LibraryMode) throws -> [String: String] {
            let request = try browse.request(folderID: "exact-library", group: .media(offset: 60),
                                             library: .init(mode: mode, sort: .title, filters: .init()))
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        }

        for (kind, type): (JellyfinFolderBrowse.LibraryKind, String) in [(.movies, "Movie"), (.series, "Series")] {
            let enabled = try parameters(.init(kind: kind, options: choice, allowsCollectionGrouping: true))
            XCTAssertEqual(enabled["ParentId"], "exact-library")
            XCTAssertEqual(enabled["StartIndex"], "60")
            XCTAssertEqual(enabled["Limit"], String(MediaServer.pageSize))
            XCTAssertEqual(enabled["Recursive"], "true")
            XCTAssertEqual(enabled["IncludeItemTypes"], type + ",BoxSet")
            XCTAssertNil(enabled["ExcludeItemTypes"])
            XCTAssertEqual(enabled["CollapseBoxSetItems"], "true")

            let otherContext = try parameters(.init(kind: kind, options: choice))
            XCTAssertEqual(otherContext["IncludeItemTypes"], type)
            XCTAssertEqual(otherContext["ExcludeItemTypes"], "BoxSet")
            XCTAssertEqual(otherContext["CollapseBoxSetItems"], "false")
        }

        var folderChoice = choice
        folderChoice.folderView = true
        let folder = try parameters(.init(kind: .movies, options: folderChoice, allowsCollectionGrouping: true))
        XCTAssertEqual(folder["Recursive"], "false")
        XCTAssertEqual(folder["CollapseBoxSetItems"], "false")
        XCTAssertFalse(folder["IncludeItemTypes"]?.contains("BoxSet") == true)
        let unsupported = try parameters(.init(kind: .mixed, options: choice, allowsCollectionGrouping: true))
        XCTAssertEqual(unsupported["CollapseBoxSetItems"], "false")
    }
    #endif

    #if os(iOS) && targetEnvironment(simulator)
    @MainActor
    func testSeedStockIPadMovieLibraryViewer() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard fixture[prefix + "SEEDED_IPAD"] == "1", let address = fixture[prefix + "URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let username = fixture[prefix + "USER"], let password = fixture[prefix + "PASSWORD"],
              let viewerID = fixture[prefix + "VIEWER_ID"] else {
            throw XCTSkip("Use the stock Jellyfin fixture for the iPad Movie Library.")
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.removeObject(forKey: LibraryBrowsingPreferences.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username,
                                                 password: password, deviceID: accounts.deviceID)
        XCTAssertEqual(viewer.userID, viewerID)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    @MainActor
    func testSeedStockIPhoneLibraryGroupingViewers() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        let movieGenreQueue = fixture["MOONFIN_IPHONE_MOVIE_GENRE_COLLECTION_QUEUE"] == "1"
        guard let address = fixture[prefix + "URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let username = fixture[prefix + "USER"], let password = fixture[prefix + "PASSWORD"],
              let peerName = fixture[prefix + "DECADE_PEER_NAME"], let peerPassword = fixture[prefix + "DECADE_PEER_PASSWORD"],
              fixture[prefix + "SERIES"] != nil || movieGenreQueue else {
            throw XCTSkip("Run with the disposable stock iPhone Jellyfin library grouping fixture.")
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.removeObject(forKey: LibraryBrowsingPreferences.storageKey)
        if fixture["MOONFIN_IPHONE_LIBRARY_COLLECTION_DEFAULT"] == "1" {
            defaults.removeObject(forKey: LibraryCollectionGroupingDefaults.storageKey)
        }
        let accounts = Accounts(demo: false, defaults: defaults)
        let peer = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: peerName,
                                               password: peerPassword, deviceID: accounts.deviceID)
        let viewer = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username,
                                                 password: password, deviceID: accounts.deviceID)
        XCTAssertEqual(peer.userID, fixture[prefix + "DECADE_PEER_ID"])
        XCTAssertNotEqual(peer.userID, viewer.userID)
        try accounts.add(peer)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        if fixture["MOONFIN_IPHONE_HOME_GENRE_LIBRARY_FILTER"] == "1" {
            var layout = HomeLayout()
            layout.setEnabled(true, row: HomeLayout.genres, accountID: viewer.accountID)
            layout.move(row: HomeLayout.genres, aheadOf: HomeLayout.featured,
                        defaults: [HomeLayout.featured, HomeLayout.genres], accountID: viewer.accountID)
            defaults.set(layout.data, forKey: HomeLayout.storageKey)
        }
        if movieGenreQueue {
            var defaultsByAccount = LibraryCollectionGroupingDefaults()
            defaultsByAccount.setEnabled(true, for: viewer.accountID)
            defaults.set(defaultsByAccount.data, forKey: LibraryCollectionGroupingDefaults.storageKey)
            defaults.set(true, forKey: "resumePlayback")
        }
        if fixture["MOONFIN_IPHONE_GENRE_COLLECTIONS"] == "1" {
            var defaultsByAccount = LibraryCollectionGroupingDefaults()
            defaultsByAccount.setEnabled(true, for: viewer.accountID)
            defaults.set(defaultsByAccount.data, forKey: LibraryCollectionGroupingDefaults.storageKey)
            let scope = LibraryBrowsingPreferences.Scope(accountID: viewer.accountID,
                libraryID: try XCTUnwrap(fixture[prefix + "OWNED"]), genreID: nil)
            var preferences = LibraryBrowsingPreferences()
            var options = preferences.options(scope: scope, initialFilter: .all)
            options.collectionGroupingOverride = false
            preferences.save(options, scope: scope)
            defaults.set(preferences.data, forKey: LibraryBrowsingPreferences.storageKey)
        }
        XCTAssertEqual(accounts.active, viewer)
    }
    #endif
}
