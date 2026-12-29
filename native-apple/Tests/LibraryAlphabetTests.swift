import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryAlphabetTests: XCTestCase {
    func testBucketsFollowServerSortNamesAndFoldAccents() throws {
        let titles = try items("""
        [
          {"Id":"1","Name":"The Alien","SortName":"  Álien","Type":"Movie"},
          {"Id":"2","Name":"Café","Type":"Movie"},
          {"Id":"3","Name":"America","SortName":"Žebra","Type":"Movie"},
          {"Id":"4","Name":"Łódź","Type":"Movie"},
          {"Id":"5","Name":"Æon","Type":"Movie"},
          {"Id":"6","Name":"42nd Street","Type":"Movie"},
          {"Id":"7","Name":"!Hello","Type":"Movie"},
          {"Id":"8","Name":"東京物語","Type":"Movie"},
          {"Id":"9","Name":"Unsuitable Fallback","SortName":" ","Type":"Movie"}
        ]
        """)
        XCTAssertEqual(titles.map(LibraryAlphabet.bucket), ["A", "C", "Z", "L", "A", "#", "#", "#", nil])
    }

    func testAlphabetAppliesToTitleSortAndExcludesFlatSongLists() {
        XCTAssertTrue(LibraryAlphabet.applies(sort: .title, genreScope: .movies))
        XCTAssertTrue(LibraryAlphabet.applies(sort: .title, genreScope: .albums))
        XCTAssertFalse(LibraryAlphabet.applies(sort: .title, genreScope: .songs))
        for sort in [LibrarySort.newest, .released, .rating] {
            XCTAssertFalse(LibraryAlphabet.applies(sort: sort, genreScope: .movies))
        }
    }

    func testShowAlphabetDefaultsOffAndCanBeSavedForOneBrowseScope() {
        let scope = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let otherScope = LibraryBrowsingPreferences.Scope(accountID: "other", libraryID: "movies", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var options = preferences.options(scope: scope, initialFilter: .all)
        XCTAssertFalse(options.showsAlphabet)
        options.showsAlphabet = true
        preferences.save(options, scope: scope)
        let restored = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertTrue(restored.options(scope: scope, initialFilter: .all).showsAlphabet)
        XCTAssertFalse(restored.options(scope: otherScope, initialFilter: .all).showsAlphabet)
    }

    @MainActor
    func testJumpLoadsPagesUntilFirstMatchingVisibleItemAndAllDoesNotPage() async throws {
        var visible = try items(#"[{"Id":"1","Name":"Alfa","Type":"Movie"}]"#)
        let next = try items(#"[{"Id":"2","Name":"A Film","SortName":"Žebra","Type":"Movie"},{"Id":"3","Name":"Za","Type":"Movie"}]"#)
        var calls = 0
        let first = await LibraryAlphabet.find("ALL", items: { visible }, loadNextPage: {
            XCTFail("Jumping to the beginning should never page.")
            return false
        }, isCurrent: { true })
        XCTAssertEqual(first, "1")
        let match = await LibraryAlphabet.find("Z", items: { visible }, loadNextPage: {
            calls += 1
            visible.append(contentsOf: next)
            return true
        }, isCurrent: { true })
        XCTAssertEqual(match, "2")
        XCTAssertEqual(calls, 1)
        let missing = await LibraryAlphabet.find("#", items: { visible }, loadNextPage: {
            calls += 1
            return false
        }, isCurrent: { true })
        XCTAssertNil(missing)
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testDelayedJumpCannotRevealAnItemAfterSortFilterOrSourceChanges() async throws {
        let source = session("first")
        let initial = query(session: source)
        let changes = [query(sort: .rating, session: source),
                       query(filters: .init(legacy: .favorite), session: source),
                       query(session: session("renewed")),
                       query(session: source, libraryID: "shows")]
        let arrived = try items(#"[{"Id":"stale","Name":"Zulu","Type":"Movie"}]"#)
        for change in changes {
            var current = initial
            var visible: [MediaItem] = []
            let match = await LibraryAlphabet.find("Z", items: { visible }, loadNextPage: {
                current = change
                visible = arrived
                return true
            }, isCurrent: { current == initial })
            XCTAssertNil(match)
        }
    }

    func testTitleSortedBrowseRequestsServerSortNameWithTheSameAccountAndFilters() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session("profile-token", kind: kind))
            let filters = LibraryBrowseFilters(legacy: .favorite)
            let requests = try [
                server.request(for: .items(parentID: "movies", startIndex: 60, sort: .title, filter: .all, browseFilters: filters)),
                GenreBrowser(server: server).itemRequest(parentID: "movies",
                    genre: .init(id: "drama", name: "Drama", count: nil), scope: .movies,
                    offset: 60, sort: .title, filter: .all, browseFilters: filters),
                StudioBrowser(server: server).itemsRequest(studio: "Studio", offset: 60, sort: .title, filters: filters)
            ]
            for request in requests {
                let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
                let parameters = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(parameters["SortBy"], "SortName")
                XCTAssertEqual(parameters["SortOrder"], "Ascending")
                XCTAssertEqual(parameters["StartIndex"], "60")
                XCTAssertTrue(parameters["Fields"]?.split(separator: ",").contains("SortName") ?? false)
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("profile-token") ?? false)
                XCTAssertTrue(request.url?.path.hasPrefix("/media/") ?? false)
                XCTAssertTrue(parameters["Filters"]?.contains("IsFavorite") == true || parameters["IsFavorite"] == "true")
            }
        }
    }

    func testLibraryTextSearchFoldsDisplayAndSortNamesInBrowseOrder() throws {
        let source = session("owner")
        let scope = LibraryBrowseTextQuery.Scope(query: query(session: source), profileRevision: UUID())
        let titles = try items("""
        [
          {"Id":"1","Name":"Cançó of the Archive","Type":"Movie"},
          {"Id":"2","Name":"Late Archive Feature","SortName":"Cañço Alias","Type":"Movie"},
          {"Id":"3","Name":"Arcadia","SortName":"Archive 3","Type":"Movie"}
        ]
        """)
        let search = try XCTUnwrap(LibraryBrowseTextQuery(text: "  CANCO  ", scope: scope))
        XCTAssertEqual(titles.filter(search.matches).map(\.id), ["1", "2"])
        XCTAssertNil(LibraryBrowseTextQuery(text: " \n ", scope: scope))
    }

    func testDelayedBrowseSearchPageCanServeEditedTextOnlyWithinTheExactScope() throws {
        let source = session("owner")
        let revision = UUID()
        let original = LibraryBrowseTextQuery.Scope(query: query(session: source), profileRevision: revision)
        let previous = try XCTUnwrap(LibraryBrowseTextQuery(text: "first", scope: original))
        let latest = try XCTUnwrap(LibraryBrowseTextQuery(text: "later", scope: original))
        XCTAssertTrue(previous.canApplyPage(to: latest))
        let arrived = try items(#"[{"Id":"1","Name":"Later Result","Type":"Movie"}]"#)
        XCTAssertTrue(latest.matches(try XCTUnwrap(arrived.first)))
        XCTAssertFalse(previous.matches(try XCTUnwrap(arrived.first)))
        XCTAssertFalse(previous.canApplyPage(to: nil))

        let changedQueries = [
            query(session: source, libraryID: "elsewhere"),
            query(session: session("new-token")),
            query(sort: .newest, session: source),
            query(filters: .init(legacy: .favorite), session: source)
        ]
        let changedScopes = changedQueries.map {
            LibraryBrowseTextQuery.Scope(query: $0, profileRevision: revision)
        } + [.init(query: query(session: source), profileRevision: UUID())]
        for scope in changedScopes {
            XCTAssertFalse(previous.canApplyPage(to: LibraryBrowseTextQuery(text: "later", scope: scope)))
        }
    }

    func testJellyfinSelectedLibraryRequestsSortNameForSearchUnderOtherSorts() throws {
        let server = MediaServer(session: session("profile-token"))
        let filters = LibraryBrowseFilters(legacy: .favorite)
        let request = try server.request(for: .items(parentID: "movies", startIndex: 60, sort: .newest,
                                                     filter: .all, browseFilters: filters))
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        let parameters = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(parameters["ParentId"], "movies")
        XCTAssertEqual(parameters["SortBy"], "DateCreated")
        XCTAssertEqual(parameters["SortOrder"], "Descending")
        XCTAssertEqual(parameters["StartIndex"], "60")
        XCTAssertEqual(parameters["Limit"], "60")
        XCTAssertTrue(parameters["Fields"]?.split(separator: ",").contains("SortName") ?? false)
        XCTAssertEqual(parameters["IsFavorite"], "true")
        XCTAssertNil(parameters["SearchTerm"])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("profile-token") ?? false)
    }

    func testJellyfinFolderRequestsDirectDirectoriesAndMediaForTheExactViewer() throws {
        let browser = JellyfinFolderBrowse(server: .init(session: session("folder-owner")))
        let groups: [JellyfinFolderBrowse.Group] = [.directories, .media(offset: 60)]
        for group in groups {
            let request = try browser.request(folderID: "selected-folder", group: group)
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let parameters = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(url.path, "/media/Users/owner/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("folder-owner") == true)
            XCTAssertEqual(parameters["ParentId"], "selected-folder")
            XCTAssertEqual(parameters["Recursive"], "false")
            XCTAssertEqual(parameters["SortBy"], "SortName")
            XCTAssertEqual(parameters["SortOrder"], "Ascending")
            XCTAssertNil(parameters["SearchTerm"])
            XCTAssertNil(parameters["Filters"])
            let types = "Folder,CollectionFolder,UserView,PhotoAlbum"
            switch group {
            case .directories:
                XCTAssertEqual(parameters["IncludeItemTypes"], types)
                XCTAssertNil(parameters["ExcludeItemTypes"])
                XCTAssertNil(parameters["Limit"])
            case .media:
                XCTAssertEqual(parameters["ExcludeItemTypes"], types)
                XCTAssertNil(parameters["IncludeItemTypes"])
                XCTAssertEqual(parameters["Limit"], "60")
                XCTAssertEqual(parameters["StartIndex"], "60")
            }
        }
        XCTAssertThrowsError(try browser.request(folderID: "", group: .directories))
        XCTAssertThrowsError(try JellyfinFolderBrowse(server: .init(session: session("token", kind: .emby)))
            .request(folderID: "folder", group: .directories))
    }

    func testJellyfinFolderKeepsDirectoriesFirstAndAdvancesByRawMediaCount() throws {
        let directories = try items(#"[{"Id":"directory","Name":"Zulu","Type":"Folder"}]"#)
        let firstMedia = try items(#"[{"Id":"show","Name":"Alfa","Type":"Series","IsFolder":true},{"Id":"movie","Name":"Bravo","Type":"Movie"}]"#)
        let next = try items(#"[{"Id":"movie","Name":"Bravo","Type":"Movie"},{"Id":"new","Name":"Charlie","Type":"Movie"}]"#)
        let first = JellyfinFolderBrowse.Contents().applying(directories: directories,
            media: MediaPage(items: firstMedia, total: 4), offset: 0)
        XCTAssertEqual(first.items.map(\.id), ["directory", "show", "movie"])
        XCTAssertEqual(first.nextOffset, 2)
        XCTAssertTrue(first.hasMore)
        let result = first.applying(directories: [], media: MediaPage(items: next, total: 4), offset: 2)
        XCTAssertEqual(result.items.map(\.id), ["directory", "show", "movie", "new"])
        XCTAssertEqual(result.nextOffset, 4)
        XCTAssertFalse(result.hasMore)
    }

    // The pinned random browse tests count raw windows independently of repeated titles.
    func testJellyfinLibraryRandomKeepsRawCursorAndExactTypedScope() throws {
        let browser = JellyfinFolderBrowse(server: .init(session: session("random-owner")))
        let filters = LibraryBrowseFilters(years: [2025])
        let options = LibraryBrowsingPreferences.Options(sort: .random, filters: filters, layout: .grid)
        let page = try items(#"[{"Id":"1","Name":"A","Type":"Movie"},{"Id":"2","Name":"B","Type":"Movie"},{"Id":"3","Name":"C","Type":"Movie"},{"Id":"4","Name":"D","Type":"Movie"}]"#)
        let later = try items(#"[{"Id":"4","Name":"D","Type":"Movie"},{"Id":"5","Name":"E","Type":"Movie"}]"#)
        let first = JellyfinFolderBrowse.Contents().applying(directories: [],
            media: MediaPage(items: page, total: 10), offset: 0)
        let repeated = first.applying(directories: [], media: MediaPage(items: Array(page.reversed()), total: 10),
                                      offset: first.nextOffset)
        XCTAssertEqual(first.items.map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(first.nextOffset, 4)
        XCTAssertEqual(repeated.items.map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(repeated.nextOffset, 8)
        XCTAssertTrue(repeated.hasMore)
        let tail = repeated.applying(directories: [], media: MediaPage(items: later, total: 10), offset: repeated.nextOffset)
        XCTAssertEqual(tail.items.map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(tail.nextOffset, 10)
        XCTAssertFalse(tail.hasMore)
        let empty = repeated.applying(directories: [], media: MediaPage(items: [], total: 10), offset: repeated.nextOffset)
        XCTAssertEqual(empty.nextOffset, 8)
        XCTAssertFalse(empty.hasMore)

        func parameters(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Users/owner/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("random-owner") == true)
            return Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") })
        }
        let libraries: [(JellyfinFolderBrowse.LibraryKind, String, String)] = [
            (.movies, "movie-root", "Movie"), (.series, "series-root", "Series")
        ]
        for (kind, id, type) in libraries {
            let mode = JellyfinFolderBrowse.LibraryMode(kind: kind, options: options)
            for offset in [0, first.nextOffset, repeated.nextOffset] {
                let request = try browser.request(folderID: id, group: .media(offset: offset),
                                                  library: .init(mode: mode, sort: .random, filters: filters))
                let query = try parameters(request)
                XCTAssertEqual(query["ParentId"], id)
                XCTAssertEqual(query["Recursive"], "true")
                XCTAssertEqual(query["IncludeItemTypes"], type)
                XCTAssertEqual(query["ExcludeItemTypes"], "BoxSet")
                XCTAssertEqual(query["SortBy"], "Random")
                XCTAssertEqual(query["SortOrder"], "Ascending")
                XCTAssertEqual(query["StartIndex"], String(offset))
                XCTAssertEqual(query["Limit"], "60")
                XCTAssertEqual(query["Years"], "2025")
                XCTAssertNil(query["SearchTerm"])
            }
        }
        var folder = options
        folder.folderView = true
        let folderMode = JellyfinFolderBrowse.LibraryMode(kind: .movies, options: folder)
        let request = try browser.request(folderID: "movie-root", group: .media(offset: 0),
                                          library: .init(mode: folderMode, sort: .random, filters: filters))
        XCTAssertEqual(try parameters(request)["SortBy"], "SortName")
        XCTAssertEqual(LibrarySort.random.limitingRandom(to: false), .title)
        XCTAssertFalse(LibraryAlphabet.applies(sort: .random, genreScope: .movies))
        let owner = LibraryBrowsingPreferences.Scope(accountID: "viewer", libraryID: "movie-root", genreID: nil)
        let peer = LibraryBrowsingPreferences.Scope(accountID: "peer", libraryID: "movie-root", genreID: nil)
        let other = LibraryBrowsingPreferences.Scope(accountID: "viewer", libraryID: "series-root", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        preferences.save(options, scope: owner)
        let restored = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertEqual(restored.options(scope: owner, initialFilter: .all), options)
        XCTAssertEqual(restored.options(scope: peer, initialFilter: .all).sort, .title)
        XCTAssertEqual(restored.options(scope: other, initialFilter: .all).sort, .title)
    }

    func testJellyfinFolderRefusesResultsFromRetiredOrRestrictedProfiles() {
        let owner = session("current")
        let revision = UUID()
        let scope = JellyfinFolderBrowse.Scope(session: owner, profileRevision: revision)
        XCTAssertTrue(scope.permits(active: owner, revision: revision, restricted: false))
        XCTAssertFalse(scope.permits(active: owner, revision: UUID(), restricted: false))
        XCTAssertFalse(scope.permits(active: session("retired"), revision: revision, restricted: false))
        XCTAssertFalse(scope.permits(active: nil, revision: revision, restricted: false))
        XCTAssertFalse(scope.permits(active: owner, revision: revision, restricted: true))
    }

    func testFolderViewDefaultsAndKeepsTheLatestExplicitSort() {
        let defaults = LibraryBrowsingPreferences.Options(sort: .title, filters: .init(), layout: .grid)
        let defaultsByCollection: [(String?, Bool)] = [(nil, true), ("", true), ("mixed", true), ("homevideos", true), ("movies", false)]
        for (collectionType, expected) in defaultsByCollection {
            let collection = JellyfinFolderBrowse.LibraryKind(collectionType: collectionType)
            let mode = collection.map { JellyfinFolderBrowse.LibraryMode(kind: $0, options: defaults) }
            XCTAssertEqual(mode?.folderView, expected)
            XCTAssertEqual(mode?.directoriesFirst, expected)
        }
        XCTAssertNil(JellyfinFolderBrowse.LibraryKind(collectionType: "music"))
        var edited = defaults
        edited.folderView = true
        XCTAssertTrue(JellyfinFolderBrowse.LibraryMode(kind: .movies, options: edited).directoriesFirst)
        edited.sort = .released
        XCTAssertFalse(JellyfinFolderBrowse.LibraryMode(kind: .movies, options: edited).directoriesFirst)
        edited.sort = .title
        edited.folderOrder = .selectedSort
        XCTAssertFalse(JellyfinFolderBrowse.LibraryMode(kind: .movies, options: edited).directoriesFirst)
    }

    func testFolderViewChoiceIsStoredPerViewerAndLibrary() {
        let owner = LibraryBrowsingPreferences.Scope(accountID: "viewer-a", libraryID: "mixed", genreID: nil)
        let otherViewer = LibraryBrowsingPreferences.Scope(accountID: "viewer-b", libraryID: "mixed", genreID: nil)
        let otherLibrary = LibraryBrowsingPreferences.Scope(accountID: "viewer-a", libraryID: "home", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var selected = preferences.options(scope: owner, initialFilter: .all)
        selected.folderView = false
        selected.folderOrder = .directoriesFirst
        preferences.save(selected, scope: owner)
        let reopened = LibraryBrowsingPreferences(data: preferences.data)
        let choice = reopened.options(scope: owner, initialFilter: .all)
        XCTAssertEqual(choice.folderView, false)
        XCTAssertEqual(choice.folderOrder, .directoriesFirst)
        for scope in [otherViewer, otherLibrary] {
            let unaffected = reopened.options(scope: scope, initialFilter: .all)
            XCTAssertNil(unaffected.folderView)
            XCTAssertNil(unaffected.folderOrder)
        }
    }

    func testFolderViewEncodesTheSelectedLibraryModeAndLeavesChildQueriesFixed() throws {
        let browser = JellyfinFolderBrowse(server: .init(session: session("folder-owner")))
        let types = "Folder,CollectionFolder,UserView,PhotoAlbum"
        func query(_ kind: JellyfinFolderBrowse.LibraryKind, folderView: Bool, folderOrder: LibraryBrowsingPreferences.FolderOrder?,
                   sort: LibrarySort, group: JellyfinFolderBrowse.Group) throws -> [String: String] {
            let options = LibraryBrowsingPreferences.Options(sort: sort,
                filters: .init(favoritesOnly: true, years: [2025]), layout: .grid,
                folderView: folderView, folderOrder: folderOrder)
            let mode = JellyfinFolderBrowse.LibraryMode(kind: kind, options: options)
            let request = try browser.request(folderID: "exact-library", group: group,
                                              library: .init(mode: mode, sort: sort, filters: options.filters))
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Users/owner/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("folder-owner") == true)
            let queryItems = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let values = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(values["ParentId"], "exact-library")
            XCTAssertEqual(values["IsFavorite"], "true")
            XCTAssertEqual(values["CollapseBoxSetItems"], "false")
            XCTAssertNil(values["SearchTerm"])
            return values
        }
        let directories = try query(.mixed, folderView: true, folderOrder: nil, sort: .title, group: .directories)
        XCTAssertEqual(directories["IncludeItemTypes"], types)
        XCTAssertEqual(directories["Recursive"], "false")
        XCTAssertEqual(directories["SortBy"], "SortName")
        XCTAssertNil(directories["Years"])
        let media = try query(.mixed, folderView: true, folderOrder: nil, sort: .title, group: .media(offset: 60))
        XCTAssertEqual(media["ExcludeItemTypes"], types)
        XCTAssertEqual(media["StartIndex"], "60")
        XCTAssertEqual(media["Limit"], "60")
        XCTAssertEqual(media["Years"], "2025")
        let flat = try query(.homeVideos, folderView: false, folderOrder: nil, sort: .title, group: .media(offset: 0))
        XCTAssertEqual(flat["Recursive"], "true")
        XCTAssertEqual(flat["ExcludeItemTypes"], types)
        let movies = try query(.movies, folderView: false, folderOrder: nil, sort: .title, group: .media(offset: 0))
        XCTAssertEqual(movies["Recursive"], "true")
        XCTAssertEqual(movies["IncludeItemTypes"], "Movie")
        XCTAssertEqual(movies["ExcludeItemTypes"], "BoxSet")
        let release = try query(.movies, folderView: true, folderOrder: .selectedSort, sort: .released, group: .media(offset: 0))
        XCTAssertEqual(release["Recursive"], "false")
        XCTAssertEqual(release["SortBy"], "PremiereDate,SortName")
        XCTAssertTrue(release["Fields"]?.split(separator: ",").contains("SortName") == true)
        XCTAssertNil(release["ExcludeItemTypes"])
        let child = try browser.request(folderID: "exact-folder", group: .media(offset: 60))
        XCTAssertTrue(child.url?.query?.contains("ParentId=exact-folder") == true)
        XCTAssertTrue(child.url?.query?.contains("Recursive=false") == true)
        XCTAssertTrue(child.url?.query?.contains("SortBy=SortName") == true)
    }

    func testChangingFolderViewRetiresADeferredLibrarySearchPage() throws {
        let revision = UUID()
        var initial = query(session: session("current"))
        let source = LibraryBrowsingPreferences.Options(sort: .title, filters: .init(), layout: .grid)
        initial.folderMode = .init(kind: .mixed, options: source)
        let current = try XCTUnwrap(LibraryBrowseTextQuery(text: "Reel", scope: .init(query: initial, profileRevision: revision)))
        var updated = initial
        var flat = source
        flat.folderView = false
        updated.folderMode = .init(kind: .mixed, options: flat)
        let changed = LibraryBrowseTextQuery(text: "Reel", scope: .init(query: updated, profileRevision: revision))
        XCTAssertFalse(current.canApplyPage(to: changed))
    }

    private func query(sort: LibrarySort = .title, filters: LibraryBrowseFilters = .init(legacy: .all),
                       session: ServerSession, libraryID: String = "movies") -> LibraryItemsView.Query {
        .init(sort: sort, filters: filters, session: session, libraryID: libraryID)
    }

    private func session(_ token: String, kind: ServerKind = .jellyfin) -> ServerSession {
        .init(baseURL: URL(string: "https://fixture.local/media")!, serverName: "Fixture", kind: kind,
              userID: "owner", userName: "Fixture", token: token, deviceID: "device")
    }

    private func items(_ json: String) throws -> [MediaItem] {
        try JSONDecoder().decode([MediaItem].self, from: Data(json.utf8))
    }
}
