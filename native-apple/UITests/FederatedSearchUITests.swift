import XCTest

#if os(iOS)
final class FederatedSearchUITests: XCTestCase {

    @MainActor
    func testStockIPhoneJellyfinMovieGenreCollectionPlaysAndShufflesTheCompleteExactQueue() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard fixture["MOONFIN_IPHONE_MOVIE_GENRE_COLLECTION_QUEUE"] == "1",
              let url = fixture[prefix + "URL"].flatMap(URL.init(string:)), url.host() == "127.0.0.1",
              let key = fixture[prefix + "KEY"] else { throw XCTSkip("Run the stock iPhone Movie Genre Collection queue fixture.") }
        func id(_ suffix: String) throws -> String { try XCTUnwrap(fixture[prefix + suffix]) }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let source: String?
                let session: String?
                let position: Int64?
                let method: String?
            }
            struct Read: Decodable {
                let parent: String
                let genre: String
                let types: String
                let recursive: String
                let authorized: Bool
                let status: Int
                let ids: [String]
                let includesAllMovies: Bool?
            }
            let transport: [Event]
            let collectionMembers: [Read]
            let queueSources: [String: String]
            let queueIDs: [String]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: bytes)
        }
        func received(_ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var value = try await receipt()
            while !ready(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await receipt()
            }
            XCTAssertTrue(ready(value))
            return value
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let genre = try id("COLLECTION_GENRE")
        let collection = try id("MOVIE_COLLECTION")
        let authorizedOutside = try id("PLAY_QUEUE_AUTHORIZED")
        let nonmatching = try id("UNKNOWN")
        let hidden = try id("PLAY_QUEUE_HIDDEN")
        let resumed = try id("NEWEST")
        let collectionCard = app.buttons["catalog.item." + collection].firstMatch
        let details = app.navigationBars["Details"]
        let queueButton = app.buttons["playback.queue"].firstMatch
        let close = app.playerCloseControl
        let pause = app.buttons["Pause"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.43))
        let nativeQueue = app.navigationBars["Playback Queue"]
        let queueRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item."))
        let members = try await receipt()
        XCTAssertEqual(members.queueIDs.count, 62)
        XCTAssertEqual(members.queueIDs.first, resumed)
        XCTAssertTrue(members.queueIDs.contains(authorizedOutside))
        XCTAssertFalse(members.queueIDs.contains(nonmatching) || members.queueIDs.contains(hidden))

        tap(app.tabBars.buttons["Libraries"].firstMatch)
        tap(app.buttons["catalog.library." + (try id("OWNED"))].firstMatch)
        tap(app.buttons["catalog.genres"].firstMatch)
        tap(app.buttons["genre." + genre].firstMatch)
        tap(collectionCard)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)

        func reveal(_ control: XCUIElement) {
            for _ in 0..<4 where !control.isHittable { picture.tap() }
            XCTAssertTrue(control.isHittable, app.debugDescription)
        }
        func verifyQueue(first: String, inOrder: Bool) {
            reveal(pause)
            tap(pause)
            reveal(queueButton)
            tap(queueButton)
            XCTAssertTrue(nativeQueue.waitForExistence(timeout: 8), app.debugDescription)
            let expected = members.queueIDs.filter { $0 != first }
            let list = app.collectionViews.firstMatch
            let basis = list.exists ? list : app
            let start = basis.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.80))
            let end = basis.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.35))
            var ordered: [String] = []
            var seen: Set<String> = []
            for _ in 0..<23 {
                let visible = queueRows.allElementsBoundByAccessibilityElement.filter { $0.exists && $0.isHittable }
                    .sorted { $0.frame.minY < $1.frame.minY }
                for row in visible {
                    let id = String(row.identifier.dropFirst("playback.queue.item.".count))
                    if seen.insert(id).inserted { ordered.append(id) }
                }
                if seen.count >= expected.count { break }
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertEqual(seen, Set(expected))
            if inOrder { XCTAssertEqual(ordered, expected) }
            XCTAssertFalse(seen.contains(nonmatching) || seen.contains(hidden))
            tap(nativeQueue.buttons["Done"])
        }

        let beforePlay = try await receipt()
        XCTAssertTrue(beforePlay.transport.isEmpty)
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Resume")
        tap(play)
        let playing = try await received { $0.transport.contains { $0.event == "start" } && $0.transport.contains { $0.event == "stream" } }
        let first = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        XCTAssertEqual(first.item, resumed)
        XCTAssertEqual(first.position, 180_000_000)
        XCTAssertEqual(first.source, members.queueSources[resumed])
        XCTAssertTrue(first.authorized)
        XCTAssertEqual(first.method, "DirectPlay")
        verifyQueue(first: resumed, inOrder: true)
        reveal(close)
        tap(close)
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        let playStopped = try await received { $0.transport.filter { $0.event == "stop" }.count >= 1 }
        XCTAssertEqual(playStopped.transport.filter { $0.event == "stop" }.map(\.session), [first.session])

        tap(app.buttons["Shuffle"].firstMatch)
        let shuffling = try await received { $0.transport.filter { $0.event == "start" }.count >= 2 }
        let shuffled = try XCTUnwrap(shuffling.transport.last { $0.event == "start" })
        XCTAssertTrue(members.queueIDs.contains(shuffled.item))
        XCTAssertEqual(shuffled.position, 0)
        XCTAssertEqual(shuffled.source, members.queueSources[shuffled.item])
        XCTAssertTrue(shuffled.authorized)
        XCTAssertEqual(shuffled.method, "DirectPlay")
        verifyQueue(first: shuffled.item, inOrder: false)
        reveal(close)
        tap(close)
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        let finished = try await received { $0.transport.filter { $0.event == "stop" }.count >= 2 }
        XCTAssertEqual(finished.transport.filter { $0.event == "stop" }.map(\.session), [first.session, shuffled.session])
        XCTAssertTrue(finished.transport.allSatisfy { $0.authorized && [first.item, shuffled.item].contains($0.item) })
        let reads = finished.collectionMembers.filter { $0.includesAllMovies == true }
        XCTAssertEqual(reads.count, 2)
        XCTAssertTrue(reads.allSatisfy { $0.parent == collection && $0.genre == genre && $0.types == "Movie" &&
            $0.recursive == "false" && $0.authorized && $0.status == 200 && $0.ids == members.queueIDs })
        tap(details.buttons["BackButton"])
        XCTAssertTrue(app.navigationBars["Showcase"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(collectionCard.isHittable)
    }

    @MainActor
    func testStockIPhoneJellyfinTypedGenreCollectionsKeepExactMembersAndBack() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard fixture["MOONFIN_IPHONE_GENRE_COLLECTIONS"] == "1",
              let url = fixture[prefix + "URL"].flatMap(URL.init(string:)), url.host() == "127.0.0.1",
              let key = fixture[prefix + "KEY"] else { throw XCTSkip("Run the stock typed Genre Collection fixture.") }
        func id(_ suffix: String) throws -> String { try XCTUnwrap(fixture[prefix + suffix]) }
        struct Report: Decodable {
            struct Page: Decodable, Equatable {
                let parent: String
                let role: String?
                let authorized: Bool
                let genre: String
                let types: String
                let offset: Int
                let total: Int
                let count: Int
                let boxes: [String]
            }
            struct Members: Decodable {
                let parent: String
                let authorized: Bool
                let status: Int
                let genre: String
                let recursive: String
                let types: String
                let ids: [String]
            }
            let collectionPages: [Page]
            let collectionMembers: [Members]
        }
        func receipt() async throws -> Report {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Report.self, from: data)
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launch()
        defer { app.terminate() }
        let genres = app.buttons["catalog.genres"].firstMatch
        let listing = app.navigationBars["Showcase"]
        let index = app.navigationBars["Genres"]
        let detail = app.navigationBars["Details"]
        let options = app.buttons["catalog.view-options"].firstMatch
        let loadMore = app.buttons["Load More"].firstMatch
        let movieLibrary = try id("OWNED")
        let seriesLibrary = try id("SERIES")
        let genre = try id("COLLECTION_GENRE")
        let outside = try id("OUTSIDE_COLLECTION")
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func back(_ bar: XCUIElement) { tap(bar.buttons["BackButton"]) }
        func openTab(_ title: String) {
            let button = app.tabBars.buttons[title].firstMatch
            for _ in 0..<4 where !button.isHittable { app.swipeDown() }
            tap(button)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openLibrary(_ id: String, name: String) -> XCUIElement {
            openTab("Libraries")
            tap(app.buttons["catalog.library." + id].firstMatch)
            let bar = app.navigationBars[name]
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
            return bar
        }
        func openGenre() {
            tap(genres)
            XCTAssertTrue(index.waitForExistence(timeout: 8), app.debugDescription)
            tap(app.buttons["genre." + genre].firstMatch)
            XCTAssertTrue(listing.waitForExistence(timeout: 8), app.debugDescription)
        }
        func verify(_ parent: String, kind: String, fixture type: String, otherBox: String) async throws {
            let genuine = try id(type + "_COLLECTION")
            let mixed = try id(type + "_MIXED_COLLECTION")
            let wrong = try id(type + "_WRONG_COLLECTION")
            let matching = try id(type + "_MIXED_MEMBER")
            let nonmatching = try id(type + "_NONMATCHING_MEMBER")
            let tail = try id(type + "_COLLECTION_TAIL")
            openGenre()
            XCTAssertTrue(card(genuine).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(mixed).exists)
            XCTAssertFalse(card(wrong).exists || card(otherBox).exists || card(outside).exists || card(nonmatching).exists)
            let before = try await receipt()
            let start = before.collectionPages.filter { $0.parent == parent && $0.genre == genre && $0.types == kind + ",BoxSet" }
            XCTAssertEqual(start.map(\.offset), [0])
            tap(card(mixed))
            XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(matching).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(card(nonmatching).exists)
            let members = try await receipt().collectionMembers.dropFirst(before.collectionMembers.count)
                .filter { $0.parent == mixed }
            XCTAssertEqual(members.count, 1)
            XCTAssertTrue(members.allSatisfy { $0.authorized && $0.status == 200 && $0.genre == genre && $0.types == kind &&
                $0.recursive == "false" && $0.ids == [matching] })
            back(detail)
            XCTAssertTrue(listing.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(mixed).isHittable, app.debugDescription)
            let returned = try await receipt().collectionPages.filter { $0.parent == parent && $0.genre == genre && $0.types == kind + ",BoxSet" }
            XCTAssertEqual(returned, start)
            scrollTo(loadMore, in: app)
            tap(loadMore)
            XCTAssertTrue(card(tail).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(loadMore.exists)
            let pages = try await receipt().collectionPages.filter { $0.parent == parent && $0.genre == genre && $0.types == kind + ",BoxSet" }
            XCTAssertEqual(pages.map(\.offset), [0, 60])
            XCTAssertEqual(pages.map(\.count), [60, 3])
            XCTAssertEqual(pages.flatMap(\.boxes), [genuine, mixed])
            XCTAssertTrue(pages.allSatisfy { $0.total == 63 && $0.authorized && $0.role == "owner" })
            back(listing)
            back(index)
        }

        func switchViewer(_ name: String) {
            openTab("Settings")
            let switcher = app.buttons["Switch or Add Account"].firstMatch
            scrollTo(switcher, in: app)
            tap(switcher)
            tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch)
        }
        let movieTitle = try id("NEWEST")
        switchViewer(try id("DECADE_PEER_NAME"))
        let peerMovie = openLibrary(movieLibrary, name: "Metadata Archive")
        openGenre()
        XCTAssertTrue(card(movieTitle).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(try id("MOVIE_COLLECTION")).exists)
        back(listing)
        back(index)
        back(peerMovie)
        switchViewer(try id("USER"))

        let movie = openLibrary(movieLibrary, name: "Metadata Archive")
        openGenre()
        XCTAssertTrue(card(movieTitle).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(try id("MOVIE_COLLECTION")).exists)
        back(listing)
        back(index)
        tap(options)
        tap(app.buttons["catalog.library.group-collections"].firstMatch)
        try await verify(movieLibrary, kind: "Movie", fixture: "MOVIE", otherBox: id("SERIES_COLLECTION"))
        back(movie)
        let series = openLibrary(seriesLibrary, name: "Series Archive")
        try await verify(seriesLibrary, kind: "Series", fixture: "SERIES", otherBox: id("MOVIE_COLLECTION"))
        back(series)

    }

    @MainActor
    func testStockIPhoneJellyfinLibraryCollectionDefaultIsProfileScoped() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard fixture["MOONFIN_IPHONE_LIBRARY_COLLECTION_DEFAULT"] == "1" else {
            throw XCTSkip("Run the stock iPhone Library Collection default fixture.")
        }
        func id(_ key: String) throws -> String { try XCTUnwrap(fixture[prefix + key]) }
        let owner = try id("USER")
        let peer = try id("DECADE_PEER_NAME")
        let movies = try id("OWNED")
        let series = try id("SERIES")
        let movieBox = try id("MOVIE_COLLECTION")
        let seriesBox = try id("SERIES_COLLECTION")
        let movie = try id("NEWEST")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let collectionDefault = app.switches["settings.library.group-collections"].firstMatch
        let options = app.buttons["catalog.view-options"].firstMatch
        let movieBar = app.navigationBars["Metadata Archive"]
        let seriesBar = app.navigationBars["Series Archive"]
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func openLibrary(_ id: String, bar: XCUIElement) {
            tap(libraries)
            tap(app.buttons["catalog.library." + id].firstMatch)
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        }
        func back(_ bar: XCUIElement) { tap(bar.buttons["BackButton"]) }
        func switchViewer(_ name: String) {
            tap(settings)
            let picker = app.buttons["Switch or Add Account"].firstMatch
            for _ in 0..<6 where !picker.isHittable { app.swipeDown() }
            tap(picker)
            tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch)
        }

        tap(settings)
        let finder = app.searchFields["Search settings"].firstMatch
        tap(finder)
        finder.typeText("Group Items into Collections")
        tap(app.buttons["settings.search.result.library-group-collections"].firstMatch)
        let preferencesBar = app.navigationBars["Libraries"]
        XCTAssertTrue(preferencesBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(collectionDefault.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(collectionDefault.value as? String, "0")
        let control = collectionDefault.switches.firstMatch
        if control.exists { tap(control) }
        else { collectionDefault.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(collectionDefault.value as? String, "1", app.debugDescription)
        back(preferencesBar)

        openLibrary(movies, bar: movieBar)
        XCTAssertTrue(card(movieBox).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movie).exists || card(seriesBox).exists)
        tap(options)
        tap(app.buttons["catalog.library.group-collections"].firstMatch)
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movieBox).exists)
        back(movieBar)

        openLibrary(series, bar: seriesBar)
        XCTAssertTrue(card(seriesBox).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movieBox).exists)
        back(seriesBar)

        switchViewer(peer)
        openLibrary(movies, bar: movieBar)
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movieBox).exists)
        back(movieBar)
        tap(settings)
        scrollTo(collectionDefault, in: app)
        XCTAssertEqual(collectionDefault.value as? String, "0")

        switchViewer(owner)
        openLibrary(movies, bar: movieBar)
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movieBox).exists)
        tap(options)
        tap(app.buttons["catalog.library.group-collections-default"].firstMatch)
        XCTAssertTrue(card(movieBox).waitForExistence(timeout: 8), app.debugDescription)
        tap(options)
        tap(app.buttons["Folder View"].firstMatch)
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movieBox).exists)
    }

    @MainActor
    func testStockIPhoneJellyfinFlatLibraryCollections() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard let url = environment[prefix + "URL"].flatMap(URL.init(string:)), url.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"], environment[prefix + "MOVIE_COLLECTION"] != nil else {
            throw XCTSkip("Run the stock iPhone Library Collections fixture.")
        }
        func id(_ suffix: String) throws -> String { try XCTUnwrap(environment[prefix + suffix]) }
        let movieLibrary = try id("OWNED")
        let seriesLibrary = try id("SERIES")
        let movieBox = try id("MOVIE_COLLECTION")
        let seriesBox = try id("SERIES_COLLECTION")
        let movieMember = try id("NEWEST")
        let seriesMember = try id("SERIES_NEWEST")
        let outsideBox = try id("OUTSIDE_COLLECTION")
        continueAfterFailure = false

        struct Receipt: Decodable {
            struct Page: Decodable, Equatable {
                let parent: String
                let offset: Int
                let count: Int
                let total: Int?
                let status: Int
                let authorized: Bool
                let collapse: String
                let types: String
                let recursive: String
                let boxes: [String]
            }
            struct Detail: Decodable {
                let item: String
                let role: String?
                let authorized: Bool
                let status: Int
            }
            struct Members: Decodable {
                let parent: String
                let status: Int
                let authorized: Bool
                let ids: [String]
            }
            struct Event: Decodable {}
            let collectionPages: [Page]
            let details: [Detail]
            let collectionMembers: [Members]
            let writes: [String]
            let transport: [Event]
        }
        func read() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ message: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var value = try await read()
            while !ready(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                value = try await read()
            }
            XCTAssertTrue(ready(value), message)
            return value
        }
        func collapsed(_ parent: String, offsets: [Int]) async throws -> [Receipt.Page] {
            let receipt = try await received("Jellyfin must return the exact occupied collection cursor.") {
                $0.collectionPages.filter { $0.parent == parent && $0.collapse == "true" }.count >= offsets.count
            }
            let pages = receipt.collectionPages.filter { $0.parent == parent && $0.collapse == "true" }
            XCTAssertEqual(pages.map(\.offset), offsets)
            let type = parent == movieLibrary ? "Movie,BoxSet" : "Series,BoxSet"
            XCTAssertTrue(pages.allSatisfy { $0.authorized && $0.status == 200 && $0.recursive == "true" &&
                $0.types == type && $0.total == 61 })
            XCTAssertEqual(pages.map(\.count), Array([60, 1].prefix(offsets.count)))
            XCTAssertEqual(pages.flatMap(\.boxes), [parent == movieLibrary ? movieBox : seriesBox])
            return pages
        }

        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let options = app.buttons["catalog.view-options"].firstMatch
        let collections = app.buttons["catalog.library.group-collections"].firstMatch
        let group = app.buttons["catalog.library.group"].firstMatch
        let category = app.buttons["catalog.library.category"].firstMatch
        let details = app.navigationBars["Details"]
        let loadMore = app.buttons["Load More"].firstMatch
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func back(_ bar: XCUIElement) { tap(bar.buttons["BackButton"]) }
        func chooseCollections() {
            tap(options)
            tap(collections)
        }
        func verifyLibrary(_ name: String, parent: String, collection: String, member: String,
                           otherCollection: String, members: [String], tail: String, verifiesGrouping: Bool) async throws {
            let bar = app.navigationBars[name]
            tap(app.buttons["catalog.library." + parent])
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(member).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(card(collection).exists)
            _ = try await received("The exact flat library begins with uncollapsed titles.") {
                $0.collectionPages.contains { $0.parent == parent && $0.offset == 0 && $0.collapse == "false" &&
                    $0.recursive == "true" && $0.total == 62 && $0.authorized && $0.boxes.isEmpty }
            }

            if verifiesGrouping {
                tap(options)
                tap(group)
                tap(app.buttons["Decade (Year)"].firstMatch)
                XCTAssertTrue(category.waitForExistence(timeout: 8), app.debugDescription)
            }
            chooseCollections()
            XCTAssertTrue(card(collection).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(card(member).exists || card(otherCollection).exists || card(outsideBox).exists || category.exists)
            let before = try await collapsed(parent, offsets: [0])
            tap(card(collection))
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await received("Details must use the exact authorized Collection and member links.") {
                $0.details.contains { $0.item == collection && $0.authorized && $0.role == "owner" && $0.status == 200 } &&
                    $0.collectionMembers.contains { $0.parent == collection && $0.authorized && $0.status == 200 &&
                        Set($0.ids) == Set(members) }
            }
            back(details)
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(collection).isHittable, app.debugDescription)
            let returned = try await collapsed(parent, offsets: [0])
            XCTAssertEqual(returned, before)

            scrollTo(loadMore, in: app)
            tap(loadMore)
            _ = try await collapsed(parent, offsets: [0, 60])
            XCTAssertTrue(card(tail).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(loadMore.exists)

            chooseCollections()
            if verifiesGrouping {
                XCTAssertTrue(category.waitForExistence(timeout: 8), app.debugDescription)
                tap(options)
                tap(app.buttons["Folder View"].firstMatch)
                XCTAssertTrue(category.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertFalse(card(collection).exists)
                _ = try await received("Folder View keeps a direct uncollapsed cursor.") {
                    $0.collectionPages.contains { $0.parent == parent && $0.recursive == "false" &&
                        $0.collapse == "false" && $0.authorized }
                }
                tap(options)
                XCTAssertFalse(collections.exists)
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.75)).tap()
            } else {
                XCTAssertTrue(card(member).waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertFalse(card(collection).exists)
            }
            back(bar)
        }

        tap(app.tabBars.buttons["Libraries"].firstMatch)
        try await verifyLibrary("Metadata Archive", parent: movieLibrary, collection: movieBox, member: movieMember,
                                otherCollection: seriesBox, members: [movieMember, id("MIDDLE")],
                                tail: id("MOVIE_COLLECTION_TAIL"), verifiesGrouping: true)
        try await verifyLibrary("Series Archive", parent: seriesLibrary, collection: seriesBox, member: seriesMember,
                                otherCollection: movieBox, members: [seriesMember, id("SERIES_LATE")],
                                tail: id("SERIES_COLLECTION_TAIL"), verifiesGrouping: false)

        let final = try await read()
        XCTAssertTrue(final.transport.isEmpty && final.writes.isEmpty)
    }

    @MainActor
    func testStockIPhoneJellyfinGenreLibraryPickerKeepsExactScopedResults() async throws {
        try await verifyStockIPhoneJellyfinGenreLibraryPicker(fromHome: false)
    }

    @MainActor
    func testStockIPhoneJellyfinHomeGenreUsesItsAuthorizedLibraryPicker() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_IPHONE_HOME_GENRE_LIBRARY_FILTER"] == "1" else {
            throw XCTSkip("Run the stock iPhone Home Genre library filter fixture.")
        }
        try await verifyStockIPhoneJellyfinGenreLibraryPicker(fromHome: true)
    }

    @MainActor
    private func verifyStockIPhoneJellyfinGenreLibraryPicker(fromHome: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard let url = environment[prefix + "URL"].flatMap(URL.init(string:)), url.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"], let movieLibrary = environment[prefix + "OWNED"],
              let seriesLibrary = environment[prefix + "SERIES"], let genre = environment[prefix + "MOVIE_GENRE"],
              let movie = environment[prefix + "NEWEST"], let series = environment[prefix + "SERIES_NEWEST"] else {
            throw XCTSkip("Run the disposable stock iPhone Genre Library filter fixture and hosted seed.")
        }
        continueAfterFailure = false

        struct Receipt: Decodable {
            struct Page: Decodable, Equatable {
                let parent: String?
                let genre: String
                let types: String
                let authorized: Bool
                let offset: Int
                let fields: String
            }
            struct Reply: Decodable {
                let parent: String?
                let offset: Int
                let status: Int
            }
            struct Detail: Decodable {
                let item: String
                let role: String?
                let authorized: Bool
                let status: Int
            }
            struct Transport: Decodable {}
            struct HomeRead: Decodable { let authorized: Bool }
            let homeGenres: [HomeRead]?
            let homeLibraryViews: [HomeRead]?
            let genrePages: [Page]
            let genreReplies: [Reply]
            let heldGenrePages: [ReplyMarker]
            let details: [Detail]
            let writes: [String]
            let transport: [Transport]

            struct ReplyMarker: Decodable { let parent: String }
        }
        func read(_ route: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = route == "release" ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func awaitReceipt(_ message: String, when ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var state = try await read()
            while !ready(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await read()
            }
            XCTAssertTrue(ready(state), message)
            return state
        }
        func pages(_ parent: String?, _ offsets: [Int]) async throws -> [Receipt.Page] {
            let state = try await awaitReceipt("The chosen library must supply its own exact genre cursor.") {
                $0.genrePages.filter { $0.parent == parent }.count >= offsets.count
            }
            let scoped = state.genrePages.filter { $0.parent == parent }
            XCTAssertEqual(scoped.map(\.offset), offsets)
            let type = parent == movieLibrary ? "Movie" : parent == seriesLibrary ? "Series" : "Movie,Series"
            XCTAssertTrue(scoped.allSatisfy { page in
                page.authorized && page.genre == genre && page.types == type &&
                    page.fields.split(separator: ",").contains("Studios") == (parent != nil)
            })
            return scoped
        }

        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let scope = app.buttons["catalog.genre.library-filter"].firstMatch
        let options = app.buttons["catalog.view-options"].firstMatch
        let group = app.buttons["catalog.library.group"].firstMatch
        let category = app.buttons["catalog.library.category"].firstMatch
        let genreBar = app.navigationBars["Showcase"]
        let details = app.navigationBars["Details"]
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func grouped(_ section: String, _ id: String) -> XCUIElement {
            app.buttons["catalog.library.\(section).item.\(id)"].firstMatch
        }
        func chooseLibrary(_ name: String) {
            tap(scope)
            tap(app.buttons[name].firstMatch)
            XCTAssertEqual(scope.label, name)
        }
        func groupBy(_ name: String) {
            tap(options)
            tap(group)
            tap(app.buttons[name].firstMatch)
        }
        func chooseCategory(_ name: String) {
            if category.label != name {
                tap(category)
                tap(app.buttons[name].firstMatch)
            }
            XCTAssertEqual(category.label, name)
        }

        let homeGenre = app.buttons["Showcase"].firstMatch
        var homeLibraryReads: Int?
        if fromHome {
            tap(app.tabBars.buttons["Home"].firstMatch)
            let shelf = app.scrollViews["Genres"].firstMatch
            XCTAssertTrue(shelf.waitForExistence(timeout: 14), app.debugDescription)
            scrollTo(shelf, in: app)
            for _ in 0..<4 where !homeGenre.isHittable { shelf.swipeLeft() }
            let before = try await awaitReceipt("Home must already have its authorized Genre shelf and Library views.") {
                $0.homeGenres?.isEmpty == false && $0.homeLibraryViews?.isEmpty == false
            }
            XCTAssertTrue(before.homeGenres?.allSatisfy(\.authorized) == true)
            XCTAssertTrue(before.homeLibraryViews?.allSatisfy(\.authorized) == true)
            XCTAssertTrue(before.genrePages.isEmpty)
            homeLibraryReads = before.homeLibraryViews?.count
            tap(homeGenre)
        } else {
            tap(app.tabBars.buttons["Libraries"].firstMatch)
            let allGenres = app.buttons["catalog.genres.all"].firstMatch
            for _ in 0..<4 where !allGenres.isHittable { app.swipeUp() }
            tap(allGenres)
            XCTAssertTrue(app.navigationBars["Genres"].waitForExistence(timeout: 8), app.debugDescription)
            tap(app.buttons["genre." + genre].firstMatch)
        }
        XCTAssertTrue(genreBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(scope.waitForExistence(timeout: 6), "Local Jellyfin Genre needs its native Library picker.")
        XCTAssertEqual(scope.label, "All Libraries")
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card(series).exists, app.debugDescription)
        _ = try await pages(nil, [0])

        chooseLibrary("Metadata Archive")
        _ = try await awaitReceipt("The first exact Movie page must still be held.") {
            $0.heldGenrePages.map(\.parent) == [movieLibrary] && !$0.genreReplies.contains { $0.parent == movieLibrary }
        }
        chooseLibrary("Series Archive")
        XCTAssertTrue(card(series).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(movie).exists)
        _ = try await read("release")
        _ = try await awaitReceipt("The older Movie request should finish on stock Jellyfin.") {
            $0.genreReplies.contains { $0.parent == movieLibrary && $0.offset == 0 && $0.status == 200 }
        }
        XCTAssertTrue(card(series).isHittable)
        XCTAssertFalse(card(movie).exists, "Releasing the old Movie cursor must not replace Series results.")

        groupBy("Studio")
        _ = try await pages(seriesLibrary, [0, 60])
        chooseCategory("Warner Bros.")
        let exact = grouped("studio.Warner Bros.", series)
        XCTAssertTrue(exact.waitForExistence(timeout: 8), app.debugDescription)
        tap(exact)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await awaitReceipt("The exact selected Series must open under the owning viewer.") {
            $0.details.contains { $0.item == series && $0.role == "owner" && $0.authorized && $0.status == 200 }
        }
        tap(details.buttons["BackButton"])
        XCTAssertTrue(genreBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(scope.label, "Series Archive")
        XCTAssertEqual(category.label, "Warner Bros.")
        XCTAssertTrue(exact.isHittable)
        _ = try await pages(seriesLibrary, [0, 60])

        chooseLibrary("Metadata Archive")
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(series).exists)
        XCTAssertFalse(category.exists, "A Movie library begins with its own saved grouping.")
        groupBy("Decade (Year)")
        _ = try await pages(movieLibrary, [0, 0, 60])
        XCTAssertTrue(grouped("decade.2010", movie).waitForExistence(timeout: 8), app.debugDescription)

        chooseLibrary("All Libraries")
        XCTAssertTrue(card(movie).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card(series).exists)
        XCTAssertFalse(category.exists, "All Libraries keeps its existing untyped presentation.")
        _ = try await pages(nil, [0, 0])

        chooseLibrary("Series Archive")
        XCTAssertTrue(grouped("studio.A24", series).waitForExistence(timeout: 8), app.debugDescription)
        _ = try await pages(seriesLibrary, [0, 60, 0, 60])
        let final = try await read()
        XCTAssertTrue(final.genrePages.allSatisfy(\.authorized))
        XCTAssertTrue(final.transport.isEmpty && final.writes.isEmpty)
        if fromHome {
            XCTAssertEqual(final.homeLibraryViews?.count, homeLibraryReads, "The destination reuses the existing Home Library views.")
            XCTAssertTrue(final.homeGenres?.allSatisfy(\.authorized) == true)
            tap(genreBar.buttons["BackButton"])
            XCTAssertTrue(homeGenre.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(homeGenre.isHittable, app.debugDescription)
            XCTAssertFalse(scope.exists)
        }
    }


    @MainActor
    func testStockIPhoneJellyfinGroupsMoviesAndSeriesInsideTheirLibraryGenres() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard let url = environment[prefix + "URL"].flatMap(URL.init(string:)), url.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"], environment[prefix + "MOVIE_GENRE"] != nil,
              environment[prefix + "SERIES_GENRE"] != nil else {
            throw XCTSkip("Run the disposable stock iPhone Jellyfin library genre grouping fixture and hosted seed.")
        }
        continueAfterFailure = false
        func id(_ key: String) throws -> String { try XCTUnwrap(environment[prefix + key]) }

        struct Receipt: Decodable {
            struct Page: Decodable, Equatable {
                let parent: String?
                let genre: String
                let types: String?
                let recursive: String?
                let authorized: Bool
                let offset: Int
                let fields: String
            }
            struct Detail: Decodable {
                let item: String
                let role: String?
                let authorized: Bool
                let status: Int
            }
            struct Transport: Decodable {}
            let genrePages: [Page]
            let details: [Detail]
            let transport: [Transport]
            let writes: [String]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func pages(in parent: String, genre: String, type: String, count: Int) async throws -> [Receipt.Page] {
            let deadline = ContinuousClock.now + .seconds(12)
            var scoped = try await receipt().genrePages.filter { $0.parent == parent }
            while scoped.count < count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                scoped = try await receipt().genrePages.filter { $0.parent == parent }
            }
            XCTAssertEqual(scoped.map(\.offset), Array(repeating: [0, 60], count: count / 2).flatMap { $0 })
            XCTAssertTrue(scoped.allSatisfy { $0.authorized && $0.genre == genre && $0.recursive == "true" && $0.types == type
                && Set($0.fields.split(separator: ",")).isSuperset(of: ["Genres", "Studios"]) })
            return scoped
        }

        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let options = app.buttons["catalog.view-options"].firstMatch
        let group = app.buttons["catalog.library.group"].firstMatch
        let category = app.buttons["catalog.library.category"].firstMatch
        let genres = app.buttons["catalog.genres"].firstMatch
        let details = app.navigationBars["Details"]
        let listing = app.navigationBars["Showcase"]
        let genreIndex = app.navigationBars["Genres"]
        func plainCard(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func groupedCard(_ category: String, _ id: String) -> XCUIElement {
            app.buttons["catalog.library.\(category).item.\(id)"].firstMatch
        }
        func openGenre(_ id: String) {
            tap(genres)
            XCTAssertTrue(genreIndex.waitForExistence(timeout: 10), app.debugDescription)
            tap(app.buttons["genre." + id].firstMatch)
            XCTAssertTrue(listing.waitForExistence(timeout: 10), app.debugDescription)
        }
        func groupBy(_ choice: String) {
            tap(options)
            XCTAssertTrue(group.waitForExistence(timeout: 6), "A typed Jellyfin library Genre needs Group By.")
            tap(group)
            tap(app.buttons[choice].firstMatch)
        }
        func showCategory(_ title: String) {
            if category.label == title { return }
            tap(category)
            tap(app.buttons[title].firstMatch)
            XCTAssertEqual(category.label, title)
        }
        func verifyLibrary(_ parent: String, genre: String, type: String, library: String,
                           item: String, title: String, excluded: String, tail: String, rating: String) async throws {
            let parentBar = app.navigationBars[library]
            tap(app.buttons["catalog.library." + parent].firstMatch)
            XCTAssertTrue(parentBar.waitForExistence(timeout: 10), app.debugDescription)
            openGenre(genre)
            XCTAssertTrue(plainCard(item).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(plainCard(excluded).exists)
            XCTAssertFalse(category.exists)
            groupBy("Genres")
            let initial = try await pages(in: parent, genre: genre, type: type, count: 2)
            XCTAssertTrue(groupedCard("genre.Action", item).waitForExistence(timeout: 8), app.debugDescription)
            showCategory("Comedy")
            let exact = groupedCard("genre.Comedy", item)
            XCTAssertTrue(exact.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(groupedCard("genre.Action", item).exists)
            XCTAssertTrue(groupedCard("genre.Comedy", tail).exists, app.debugDescription)
            tap(exact)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts[title].exists)
            let deadline = ContinuousClock.now + .seconds(8)
            func openedExactTitle() async throws -> Bool {
                try await receipt().details.contains { $0.item == item && $0.role == "owner" &&
                    $0.authorized && $0.status == 200 }
            }
            var opened = try await openedExactTitle()
            while !opened, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                opened = try await openedExactTitle()
            }
            XCTAssertTrue(opened, "The exact selected genre card must load its authorized Details.")
            tap(details.buttons["BackButton"])
            XCTAssertTrue(listing.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(category.label, "Comedy")
            XCTAssertTrue(exact.isHittable)
            let returned = try await pages(in: parent, genre: genre, type: type, count: 2)
            XCTAssertEqual(returned, initial, "Back should reuse the exact genre page and occurrence.")

            groupBy("Parental Rating")
            XCTAssertTrue(groupedCard("rating." + rating, item).waitForExistence(timeout: 8), app.debugDescription)
            groupBy("Decade (Year)")
            XCTAssertTrue(groupedCard("decade.2010", item).waitForExistence(timeout: 8), app.debugDescription)
            showCategory("1990s")
            XCTAssertTrue(groupedCard("decade.1990", tail).exists)
            groupBy("Studio")
            XCTAssertTrue(groupedCard("studio.A24", item).waitForExistence(timeout: 8), app.debugDescription)
            showCategory("Warner Bros.")
            XCTAssertTrue(groupedCard("studio.Warner Bros.", item).exists)

            tap(listing.buttons["BackButton"])
            XCTAssertTrue(genreIndex.waitForExistence(timeout: 8), app.debugDescription)
            tap(genreIndex.buttons["BackButton"])
            XCTAssertTrue(parentBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(plainCard(item).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(category.exists, "The parent library has its own saved grouping.")
            openGenre(genre)
            XCTAssertTrue(groupedCard("studio.A24", item).waitForExistence(timeout: 8), app.debugDescription)
            _ = try await pages(in: parent, genre: genre, type: type, count: 4)
            tap(listing.buttons["BackButton"])
            tap(genreIndex.buttons["BackButton"])
            tap(parentBar.buttons["BackButton"])
        }

        tap(app.tabBars.buttons["Libraries"].firstMatch)
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8))
        let movie = try id("NEWEST")
        let series = try id("SERIES_NEWEST")
        try await verifyLibrary(id("OWNED"), genre: id("MOVIE_GENRE"), type: "Movie", library: "Metadata Archive",
                                item: movie, title: "AA New Tide", excluded: id("UNKNOWN"), tail: id("RESUME"), rating: "G")
        try await verifyLibrary(id("SERIES"), genre: id("SERIES_GENRE"), type: "Series", library: "Series Archive",
                                item: series, title: "AA Group Series", excluded: id("SERIES_UNKNOWN"), tail: id("SERIES_LATE"), rating: "TV-G")
        let report = try await receipt()
        XCTAssertTrue(report.genrePages.allSatisfy(\.authorized))
        XCTAssertTrue(report.transport.isEmpty && report.writes.isEmpty)
        XCTAssertEqual(Set(report.details.filter { $0.role == "owner" && $0.authorized && $0.status == 200 }.map(\.item)),
                       [movie, series])
    }
    // library_browse_group_by_test.dart covers scoped preferences, duplicate memberships, and all Movie/Series categories.
    @MainActor
    func testStockIPhoneJellyfinGroupsMoviesAndSeriesAndReturnsToTheExactCategory() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard let address = fixture[prefix + "URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = fixture[prefix + "KEY"], let movieID = fixture[prefix + "OWNED"],
              let seriesID = fixture[prefix + "SERIES"], let peer = fixture[prefix + "DECADE_PEER_NAME"],
              let viewer = fixture[prefix + "USER"] else {
            throw XCTSkip("Run the disposable stock iPhone Jellyfin library grouping fixture and hosted seed.")
        }
        continueAfterFailure = false
        func id(_ name: String) throws -> String { try XCTUnwrap(fixture[prefix + name]) }
        struct Receipt: Decodable {
            struct Page: Decodable, Equatable {
                let parent: String
                let role: String?
                let authorized: Bool
                let offset: Int
                let recursive: String
                let types: String
                let fields: String
            }
            struct Transport: Decodable {}
            let pages: [Page]
            let transport: [Transport]
            let writes: [String]
            let serverSearches: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func loadedSecondPage(in parent: String) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(10)
            while !state.pages.contains(where: { $0.parent == parent && $0.offset == 60 }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(state.pages.contains { $0.parent == parent && $0.offset == 60 })
            return state
        }
        let app = XCUIApplication()
        app.launch()
        let options = app.buttons["catalog.view-options"].firstMatch
        let group = app.buttons["catalog.library.group"].firstMatch
        let category = app.buttons["catalog.library.category"].firstMatch
        let details = app.navigationBars["Details"]
        func openTab(_ title: String) {
            let button = app.tabBars.buttons[title].firstMatch
            for _ in 0..<4 where !button.isHittable { app.swipeDown() }
            tap(button)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), app.debugDescription)
        }
        func openLibrary(_ id: String, named title: String) -> XCUIElement {
            tap(app.buttons["catalog.library.\(id)"].firstMatch)
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 10), app.debugDescription)
            return bar
        }
        func chooseGrouping(_ title: String) {
            tap(options)
            XCTAssertTrue(group.waitForExistence(timeout: 8), "View Options must expose Group By for this flat library.")
            tap(group)
            tap(app.buttons[title].firstMatch)
        }
        func chooseCategory(_ title: String) {
            tap(category)
            tap(app.buttons[title].firstMatch)
            XCTAssertEqual(category.label, title)
        }
        func plainCard(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func groupedCard(_ category: String, _ item: String) -> XCUIElement {
            app.buttons["catalog.library.\(category).item.\(item)"].firstMatch
        }
        func openFromSecondCategory(_ item: String, title: String, library: XCUIElement) async throws {
            let first = groupedCard("genre.Action", item)
            let second = groupedCard("genre.Comedy", item)
            XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
            chooseCategory("Comedy")
            XCTAssertTrue(second.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(first.exists)
            let before = try await receipt()
            tap(second)
            XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.staticTexts[title].exists)
            tap(details.buttons["BackButton"])
            XCTAssertTrue(library.waitForExistence(timeout: 8))
            XCTAssertEqual(category.label, "Comedy")
            XCTAssertTrue(second.isHittable, app.debugDescription)
            XCTAssertFalse(first.exists)
            let after = try await receipt()
            XCTAssertEqual(after.pages, before.pages, "Returning to the selected occurrence should reuse the authorized pages.")
        }
        func switchViewer(_ name: String) {
            openTab("Settings")
            let accountPicker = app.buttons["Switch or Add Account"]
            for _ in 0..<6 where !accountPicker.isHittable { app.swipeUp() }
            tap(accountPicker)
            let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            tap(button)
            openTab("Libraries")
        }
        openTab("Libraries")
        let movieBar = openLibrary(movieID, named: "Metadata Archive")
        let movie = try id("NEWEST")
        let missingMovie = try id("UNKNOWN")
        XCTAssertTrue(plainCard(movie).waitForExistence(timeout: 8))
        XCTAssertFalse(category.exists)
        chooseGrouping("Genres")
        let moviePages = try await loadedSecondPage(in: "owned")
        XCTAssertEqual(moviePages.pages.filter { $0.parent == "owned" }.map(\.offset), [0, 60])
        try await openFromSecondCategory(movie, title: "AA New Tide", library: movieBar)
        XCTAssertTrue(groupedCard("genre.Comedy", try id("RESUME")).exists)
        chooseCategory("Other")
        XCTAssertTrue(groupedCard("genre.Other", missingMovie).waitForExistence(timeout: 8))
        chooseGrouping("Parental Rating")
        XCTAssertTrue(groupedCard("rating.G", movie).waitForExistence(timeout: 8))
        chooseCategory("Unrated")
        XCTAssertTrue(groupedCard("rating.Unrated", missingMovie).waitForExistence(timeout: 8))
        chooseGrouping("Decade (Year)")
        XCTAssertTrue(groupedCard("decade.2010", movie).waitForExistence(timeout: 8))
        chooseCategory("1990s")
        XCTAssertTrue(groupedCard("decade.1990", try id("RESUME")).waitForExistence(timeout: 8))
        chooseGrouping("Studio")
        XCTAssertTrue(groupedCard("studio.A24", movie).waitForExistence(timeout: 8))
        chooseCategory("Warner Bros.")
        XCTAssertTrue(groupedCard("studio.Warner Bros.", movie).waitForExistence(timeout: 8))
        tap(options)
        tap(app.buttons["Folder View"].firstMatch)
        XCTAssertTrue(plainCard(try id("FOLDER")).waitForExistence(timeout: 8))
        XCTAssertFalse(category.exists)
        tap(options)
        XCTAssertFalse(group.exists)
        tap(app.buttons["Folder View"].firstMatch)
        XCTAssertTrue(groupedCard("studio.A24", movie).waitForExistence(timeout: 8))
        tap(movieBar.buttons["BackButton"])

        let showsBar = openLibrary(seriesID, named: "Series Archive")
        let show = try id("SERIES_NEWEST")
        let missingShow = try id("SERIES_UNKNOWN")
        XCTAssertTrue(plainCard(show).waitForExistence(timeout: 8))
        XCTAssertFalse(category.exists)
        chooseGrouping("Genres")
        let seriesPages = try await loadedSecondPage(in: "series")
        XCTAssertEqual(seriesPages.pages.filter { $0.parent == "series" }.map(\.offset), [0, 60])
        try await openFromSecondCategory(show, title: "AA Group Series", library: showsBar)
        XCTAssertTrue(groupedCard("genre.Comedy", try id("SERIES_LATE")).exists)
        chooseGrouping("Parental Rating")
        XCTAssertTrue(groupedCard("rating.TV-G", show).waitForExistence(timeout: 8))
        chooseCategory("Unrated")
        XCTAssertTrue(groupedCard("rating.Unrated", missingShow).waitForExistence(timeout: 8))
        chooseGrouping("Studio")
        XCTAssertTrue(groupedCard("studio.A24", show).waitForExistence(timeout: 8))
        chooseCategory("Warner Bros.")
        XCTAssertTrue(groupedCard("studio.Warner Bros.", show).waitForExistence(timeout: 8))
        chooseGrouping("Decade (Year)")
        XCTAssertTrue(groupedCard("decade.2010", show).waitForExistence(timeout: 8))
        tap(showsBar.buttons["BackButton"])
        let originalMovieBar = openLibrary(movieID, named: "Metadata Archive")
        XCTAssertTrue(groupedCard("studio.A24", movie).waitForExistence(timeout: 8))
        tap(originalMovieBar.buttons["BackButton"])
        app.terminate()
        app.launch()
        openTab("Libraries")
        let reopenedShows = openLibrary(seriesID, named: "Series Archive")
        XCTAssertTrue(groupedCard("decade.2010", show).waitForExistence(timeout: 8))
        tap(reopenedShows.buttons["BackButton"])
        switchViewer(peer)
        let peerMovies = openLibrary(movieID, named: "Metadata Archive")
        XCTAssertTrue(plainCard(movie).waitForExistence(timeout: 8))
        XCTAssertFalse(category.exists)
        tap(peerMovies.buttons["BackButton"])
        switchViewer(viewer)
        _ = openLibrary(movieID, named: "Metadata Archive")
        XCTAssertTrue(groupedCard("studio.A24", movie).waitForExistence(timeout: 8))
        chooseGrouping("None")
        XCTAssertTrue(plainCard(movie).waitForExistence(timeout: 8))
        XCTAssertFalse(category.exists)

        let final = try await receipt()
        XCTAssertTrue(final.pages.allSatisfy { $0.authorized && ["owned", "series"].contains($0.parent) })
        XCTAssertEqual(final.pages.filter { $0.role == "peer" }.map(\.offset), [0])
        for page in final.pages where page.recursive == "true" {
            XCTAssertEqual(page.types, page.parent == "owned" ? "Movie" : "Series")
            XCTAssertTrue(Set(page.fields.split(separator: ",")).isSuperset(of: ["Genres", "Studios"]))
        }
        XCTAssertTrue(final.pages.filter { $0.recursive == "false" }.allSatisfy { !$0.fields.contains("Studios") })
        XCTAssertTrue(final.transport.isEmpty)
        XCTAssertTrue(final.writes.isEmpty && final.serverSearches == 0)
    }

    // test/data/viewmodels/library_browse_random_paging_test.dart
    @MainActor
    func testStockJellyfinIPhoneLibraryRandomUsesRawPagesAndRestoresExactTitle() async throws {
        struct Stock: Decodable {
            let movie: String
            let series: String
            let movies: [String: String]
            let shows: [String: String]
            let excluded: String
            let denied: String
        }
        struct Receipt: Decodable {
            struct Window: Decodable, Equatable {
                let parent: String
                let type: String
                let years: String
                let offset: Int
                let limit: Int
                let total: Int
                let direction: String
                let recursive: Bool
                let collapsed: Bool
                let ids: [String]
            }
            let randomWindows: [Window]
            let details: [String]
            let wrongViewer: Int
            let serverSearches: Int
            let writes: [String]
            let playback: [String]
        }
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_LIBRARY_RANDOM_"
        guard let origin = env[prefix + "URL"], let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"],
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin iPhone Library Random fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func window(_ index: Int, parent: String, offset: Int, type: String, years: String) async throws -> Receipt.Window {
            let deadline = ContinuousClock.now + .seconds(10)
            var loaded = try await receipt()
            while loaded.randomWindows.count <= index && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                loaded = try await receipt()
            }
            XCTAssertEqual(loaded.randomWindows.count, index + 1)
            let next = try XCTUnwrap(loaded.randomWindows.last)
            XCTAssertEqual(next.parent, parent)
            XCTAssertEqual(next.type, type)
            XCTAssertEqual(next.years, years)
            XCTAssertEqual(next.offset, offset)
            XCTAssertEqual(next.limit, 60)
            XCTAssertEqual(next.direction, "Ascending")
            XCTAssertTrue(next.recursive && !next.collapsed)
            return next
        }

        continueAfterFailure = false
        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        defer { app.terminate() }
        let options = app.buttons["catalog.view-options"].firstMatch
        let alphabet = app.buttons["catalog.alphabet.jump"].firstMatch
        let more = app.buttons["Load More"].firstMatch
        let search = app.searchFields.firstMatch
        let movies = app.navigationBars["Owned Archive"].firstMatch
        let shows = app.navigationBars["Search TV Titles"].firstMatch
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func open(_ id: String, heading: XCUIElement) {
            tap(app.buttons["catalog.library." + id].firstMatch)
            XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
        }
        func chooseRandom() {
            tap(options)
            tap(app.buttons["Sort By"].firstMatch)
            tap(app.buttons["Random"].firstMatch)
        }
        func expectFirstRow(_ ordered: [String]) {
            let ids = Array(ordered.prefix(3))
            let tiles = ids.map(card)
            for tile in tiles { XCTAssertTrue(tile.waitForExistence(timeout: 8), app.debugDescription) }
            let firstRow = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                zip(tiles, tiles.dropFirst()).allSatisfy { left, right in
                    left.frame.midX < right.frame.midX && abs(left.frame.midY - right.frame.midY) < 20
                }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [firstRow], timeout: 8), .completed, app.debugDescription)
        }
        func loadMore() {
            for _ in 0..<22 where !more.isHittable { app.swipeUp() }
            XCTAssertTrue(more.isHittable, app.debugDescription)
            tap(more)
        }
        func find(_ id: String, replacing: Bool = false) throws -> String {
            let name = try XCTUnwrap(stock.movies[id])
            for _ in 0..<22 where !search.isHittable { app.swipeDown() }
            if replacing {
                tap(search.buttons["Clear text"].firstMatch)
            } else {
                tap(search)
            }
            search.typeText(name)
            XCTAssertEqual(search.value as? String, name)
            XCTAssertTrue(card(id).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(app.buttons.matching(identifier: "catalog.item." + id).count, 1)
            return name
        }

        open(stock.movie, heading: movies)
        tap(options)
        tap(app.buttons["Show Alphabet"].firstMatch)
        XCTAssertTrue(alphabet.waitForExistence(timeout: 8), app.debugDescription)
        tap(options)
        tap(app.buttons["Years"].firstMatch)
        tap(app.buttons["2025"].firstMatch)
        chooseRandom()
        let first = try await window(0, parent: stock.movie, offset: 0, type: "Movie", years: "2025")
        XCTAssertEqual(first.ids.count, 60)
        XCTAssertEqual(first.total, stock.movies.count)
        XCTAssertTrue(alphabet.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFirstRow(first.ids)

        loadMore()
        let second = try await window(1, parent: stock.movie, offset: 60, type: "Movie", years: "2025")
        XCTAssertEqual(second.ids.count, 60)
        let repeated = try XCTUnwrap(second.ids.first { first.ids.contains($0) })
        let late = try XCTUnwrap(second.ids.first { !first.ids.contains($0) })
        loadMore()
        let final = try await window(2, parent: stock.movie, offset: 120, type: "Movie", years: "2025")
        XCTAssertEqual(final.ids.count, 2)
        XCTAssertTrue(more.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(stock.excluded).exists || card(stock.denied).exists)

        _ = try find(repeated)
        let lateQuery = try find(late, replacing: true)
        tap(card(late))
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let exact = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", lateQuery
        )).firstMatch
        XCTAssertTrue(exact.waitForExistence(timeout: 8), app.debugDescription)
        tap(details.buttons["BackButton"].firstMatch)
        XCTAssertTrue(movies.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(search.value as? String, lateQuery)
        XCTAssertTrue(card(late).waitForExistence(timeout: 8), app.debugDescription)
        let returned = try await receipt()
        XCTAssertEqual(returned.randomWindows, [first, second, final])
        XCTAssertEqual(Set(returned.details), [late])
        XCTAssertTrue(returned.writes.isEmpty && returned.playback.isEmpty)
        if !movies.buttons["BackButton"].firstMatch.exists {
            let close = movies.buttons["Close"].firstMatch
            if close.exists { tap(close) } else {
                let cancel = app.buttons["Cancel"].firstMatch
                if cancel.exists { tap(cancel) }
            }
        }
        tap(movies.buttons["BackButton"].firstMatch)

        open(stock.series, heading: shows)
        let startingShows = try await receipt()
        XCTAssertEqual(startingShows.randomWindows, [first, second, final])
        chooseRandom()
        let series = try await window(3, parent: stock.series, offset: 0, type: "Series", years: "")
        XCTAssertEqual(Set(series.ids), Set(stock.shows.keys))
        expectFirstRow(series.ids)
        tap(shows.buttons["BackButton"].firstMatch)

        open(stock.movie, heading: movies)
        let reopened = try await window(4, parent: stock.movie, offset: 0, type: "Movie", years: "2025")
        expectFirstRow(reopened.ids)
        let last = try await receipt()
        XCTAssertEqual(last.randomWindows, [first, second, final, series, reopened])
        XCTAssertEqual(last.wrongViewer, 0)
        XCTAssertEqual(last.serverSearches, 0)
        XCTAssertTrue(last.writes.isEmpty && last.playback.isEmpty)
    }

    // test/data/viewmodels/library_browse_search_test.dart
    @MainActor
    func testStockJellyfinBrowseSearchKeepsTheExactLibraryPagesAndQueryOnBack() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"],
              let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let library = environment["MOONFIN_BROWSE_SEARCH_OWNED"],
              let first = environment["MOONFIN_BROWSE_SEARCH_FIRST"],
              let early = environment["MOONFIN_BROWSE_SEARCH_EARLY"],
              let late = environment["MOONFIN_BROWSE_SEARCH_LATE"],
              let decoy = environment["MOONFIN_BROWSE_SEARCH_DECOY"] else {
            throw XCTSkip("Run the owned stock Jellyfin library browse search fixture.")
        }
        continueAfterFailure = false

        func receipt(_ action: String = "state") async throws -> BrowseSearchReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(BrowseSearchReceipt.self, from: data)
        }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        let ownedLibrary = app.buttons["catalog.library." + library].firstMatch
        tap(ownedLibrary)
        XCTAssertTrue(app.navigationBars["Owned Archive"].waitForExistence(timeout: 8))
        let firstCard = app.buttons["catalog.item." + first].firstMatch
        let earlyCard = app.buttons["catalog.item." + early].firstMatch
        let lateCard = app.buttons["catalog.item." + late].firstMatch
        let decoyCard = app.buttons["catalog.item." + decoy].firstMatch
        XCTAssertTrue(firstCard.waitForExistence(timeout: 10))
        let initial = try await receipt()
        XCTAssertEqual(initial.pages.map(\.offset), [0])
        XCTAssertEqual(initial.wrongViewer, 0)

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 7), "Search belongs inside the current library browse screen.")
        tap(search)
        search.typeText("CANCO")
        XCTAssertTrue(earlyCard.waitForExistence(timeout: 8), "The first page matches display titles without case or accent sensitivity.")
        XCTAssertFalse(firstCard.exists)
        let deadline = ContinuousClock.now + .seconds(9)
        var reading = try await receipt()
        while reading.heldPages == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            reading = try await receipt()
        }
        XCTAssertGreaterThan(reading.heldPages, 0, "The active search must page past the original 60 records.")

        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "CANCO".count) + "alias")
        _ = try await receipt("release")
        XCTAssertTrue(lateCard.waitForExistence(timeout: 10), "The later page matches the folded stock SortName.")
        XCTAssertFalse(earlyCard.exists, "A late page cannot restore the previous query’s results.")
        XCTAssertFalse(firstCard.exists)
        XCTAssertFalse(decoyCard.exists)

        tap(lateCard)
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 9), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Late Archive Feature"].exists)
        tap(details.buttons["BackButton"].firstMatch)
        XCTAssertTrue(app.navigationBars["Owned Archive"].waitForExistence(timeout: 8))
        XCTAssertTrue(lateCard.waitForExistence(timeout: 8), "One Back restores the same scoped result list.")
        XCTAssertEqual(search.value as? String, "alias")
        XCTAssertFalse(earlyCard.exists)
        XCTAssertFalse(decoyCard.exists)

        tap(search)
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "alias".count))
        XCTAssertTrue(firstCard.waitForExistence(timeout: 8), "Clearing the query restores the already loaded browse list.")
        let final = try await receipt()
        XCTAssertEqual(Set(final.pages.map(\.offset)), Set([0, 60]))
        XCTAssertEqual(final.pages.filter { $0.offset == 0 }.count, 1, "Clearing and Back must reuse the original browse page.")
        XCTAssertTrue(final.pages.allSatisfy { $0.limit == 60 && $0.sort == "SortName" && $0.direction == "Ascending" })
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.outsidePages, 0)
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // test/data/viewmodels/library_browse_folder_sort_test.dart
    @MainActor
    func testStockJellyfinFolderShowsDirectoriesBeforePagedMediaAndPreservesParentSearch() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"],
              let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let library = environment["MOONFIN_BROWSE_SEARCH_FOLDER_LIBRARY"],
              let folder = environment["MOONFIN_BROWSE_SEARCH_FOLDER_TARGET"],
              let nested = environment["MOONFIN_BROWSE_SEARCH_FOLDER_NESTED"],
              let other = environment["MOONFIN_BROWSE_SEARCH_FOLDER_OTHER"],
              let first = environment["MOONFIN_BROWSE_SEARCH_FOLDER_FIRST"],
              let last = environment["MOONFIN_BROWSE_SEARCH_FOLDER_LAST"],
              let inside = environment["MOONFIN_BROWSE_SEARCH_FOLDER_INSIDE"] else {
            throw XCTSkip("Run the owned stock Jellyfin folder browse fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> FolderBrowseReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(FolderBrowseReceipt.self, from: data)
        }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        tap(app.buttons["catalog.library." + library].firstMatch)
        let libraryBar = app.navigationBars["Field Library"]
        XCTAssertTrue(libraryBar.waitForExistence(timeout: 8))
        tap(app.buttons["catalog.view-options"])
        let date = app.buttons["Date Added"]
        if !date.exists { tap(app.buttons["Sort By"]) }
        tap(date)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Field Notes")
        let target = app.buttons["catalog.item." + folder].firstMatch
        tap(target)
        let folderBar = app.navigationBars["Field Notes"]
        XCTAssertTrue(folderBar.waitForExistence(timeout: 8), "A plain folder opens its own browse page.")
        let directory = app.buttons["catalog.item." + nested].firstMatch
        let firstMedia = app.buttons["catalog.item." + first].firstMatch
        XCTAssertTrue(directory.waitForExistence(timeout: 10))
        XCTAssertTrue(firstMedia.waitForExistence(timeout: 8))
        XCTAssertLessThan(directory.frame.midY, firstMedia.frame.midY)

        tap(directory)
        let nestedBar = app.navigationBars["Zulu Workbook"]
        XCTAssertTrue(nestedBar.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["catalog.item." + inside].waitForExistence(timeout: 8))
        tap(nestedBar.buttons["BackButton"])
        XCTAssertTrue(directory.waitForExistence(timeout: 8))

        let loadMore = app.buttons["Load More"].firstMatch
        scrollTo(loadMore, in: app)
        tap(loadMore)
        let lastMedia = app.buttons["catalog.item." + last].firstMatch
        scrollTo(lastMedia, in: app)
        XCTAssertTrue(lastMedia.waitForExistence(timeout: 8), "The second page adds the 61st direct media item.")
        tap(folderBar.buttons["BackButton"])
        XCTAssertTrue(libraryBar.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "Field Notes")
        XCTAssertTrue(target.exists)
        XCTAssertFalse(app.buttons["catalog.item." + other].exists)

        let final = try await receipt()
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertTrue(final.pages.contains { $0.parent == "library" && $0.sortby == "DateCreated,SortName" && $0.sortorder == "Descending" })
        XCTAssertFalse(final.pages.contains { $0.parent == "other" })
        let folderPages = final.pages.filter { ["target", "nested"].contains($0.parent) }
        let directoryTypes = Set(["Folder", "CollectionFolder", "UserView", "PhotoAlbum"])
        XCTAssertTrue(folderPages.allSatisfy { $0.recursive == "false" && $0.sortby == "SortName" && $0.sortorder == "Ascending" })
        let targetMedia = folderPages.filter { $0.parent == "target" && !$0.excludeitemtypes.isEmpty }
        XCTAssertEqual(targetMedia.map(\.startindex), ["0", "60"])
        XCTAssertTrue(targetMedia.allSatisfy { $0.limit == "60" && Set($0.excludeitemtypes.components(separatedBy: ",")) == directoryTypes })
        let targetDirectories = folderPages.filter { $0.parent == "target" && !$0.includeitemtypes.isEmpty }
        XCTAssertEqual(targetDirectories.count, 1)
        XCTAssertEqual(Set(targetDirectories.first?.includeitemtypes.components(separatedBy: ",") ?? []), directoryTypes)
        let nestedMedia = folderPages.filter { $0.parent == "nested" && !$0.excludeitemtypes.isEmpty }
        XCTAssertEqual(nestedMedia.map(\.startindex), ["0"])
        XCTAssertEqual(folderPages.filter { $0.parent == "nested" && !$0.includeitemtypes.isEmpty }.count, 1)
    }

    // test/data/viewmodels/library_browse_folder_sort_test.dart
    @MainActor
    func testStockJellyfinFolderViewDefaultsAndRemembersTheExactLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"],
              let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let mixed = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_MIXED_LIBRARY"],
              let mixedFolder = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_MIXED_FOLDER"],
              let mixedTitle = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_MIXED_TITLE"],
              let home = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_HOME_LIBRARY"],
              let homeFolder = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_HOME_FOLDER"],
              let homeTitle = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_HOME_TITLE"],
              let movie = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_LIBRARY"],
              let movieFolder = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_FOLDER"],
              let movieTitle = environment["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_TITLE"] else {
            throw XCTSkip("Run the owned stock Jellyfin Folder View fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> FolderBrowseReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(FolderBrowseReceipt.self, from: data)
        }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func enter(_ id: String, _ title: String) -> XCUIElement {
            tap(app.buttons["catalog.library." + id].firstMatch)
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 8))
            return bar
        }
        func toggleFolders() {
            tap(app.buttons["catalog.view-options"])
            tap(app.buttons["Folder View"].firstMatch)
        }
        func assertFolderFirst(_ folder: String, before title: String) {
            let ids = ["catalog.item." + folder, "catalog.item." + title]
            XCTAssertTrue(card(folder).waitForExistence(timeout: 8))
            XCTAssertTrue(card(title).waitForExistence(timeout: 8))
            let rows = app.buttons.matching(NSPredicate(format: "identifier IN %@", ids))
            XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), ids, "A new folder view places directories before alphabetic media.")
        }

        let mixedBar = enter(mixed, "Mixed Archive")
        assertFolderFirst(mixedFolder, before: mixedTitle)
        toggleFolders()
        XCTAssertTrue(card(mixedTitle).waitForExistence(timeout: 8))
        XCTAssertTrue(card(mixedFolder).waitForNonExistence(timeout: 8))
        tap(mixedBar.buttons["BackButton"])
        _ = enter(mixed, "Mixed Archive")
        XCTAssertTrue(card(mixedTitle).waitForExistence(timeout: 8))
        XCTAssertFalse(card(mixedFolder).exists, "Reopening the selected mixed library restores its flat choice.")
        tap(mixedBar.buttons["BackButton"])

        let homeBar = enter(home, "Home Archive")
        assertFolderFirst(homeFolder, before: homeTitle)
        tap(homeBar.buttons["BackButton"])

        let movieBar = enter(movie, "Movie Archive")
        XCTAssertTrue(card(movieTitle).waitForExistence(timeout: 8), "Flat movies include titles within folders.")
        XCTAssertFalse(card(movieFolder).exists)
        toggleFolders()
        XCTAssertTrue(card(movieFolder).waitForExistence(timeout: 8))
        XCTAssertFalse(card(movieTitle).exists)

        tap(app.buttons["catalog.view-options"])
        let date = app.buttons["Date Added"]
        if !date.exists { tap(app.buttons["Sort By"]) }
        tap(date)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Workprints")
        tap(card(movieFolder))
        let child = app.navigationBars["Zulu Workprints"]
        XCTAssertTrue(child.waitForExistence(timeout: 8))
        XCTAssertTrue(card(movieTitle).waitForExistence(timeout: 8))
        tap(child.buttons["BackButton"])
        XCTAssertTrue(movieBar.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "Workprints")
        XCTAssertTrue(card(movieFolder).exists)
        if movieBar.buttons["Close"].exists { tap(movieBar.buttons["Close"]) }
        tap(movieBar.buttons["BackButton"])
        _ = enter(movie, "Movie Archive")
        XCTAssertTrue(card(movieFolder).waitForExistence(timeout: 8), "The movie choice survives closing the library.")

        let final = try await receipt()
        let directories = "Folder,CollectionFolder,UserView,PhotoAlbum"
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.wrongViewer, 0)
        func root(_ key: String) -> [FolderBrowseReceipt.Page] { final.pages.filter { $0.parent == key } }
        for key in ["mixed_library", "home_library", "movie_library"] {
            let pages = root(key)
            XCTAssertTrue(pages.contains { $0.recursive == "false" && $0.includeitemtypes == directories && $0.sortby == "SortName" })
            XCTAssertTrue(pages.contains { $0.recursive == "false" && $0.excludeitemtypes == directories && $0.limit == "60" })
            XCTAssertTrue(pages.allSatisfy { $0.collapseboxsetitems == "false" })
        }
        let mixedFlat = root("mixed_library").filter { $0.recursive == "true" }
        XCTAssertGreaterThanOrEqual(mixedFlat.count, 2)
        XCTAssertTrue(mixedFlat.allSatisfy { $0.excludeitemtypes == directories && $0.includeitemtypes.isEmpty })
        XCTAssertTrue(root("home_library").allSatisfy { $0.recursive == "false" })
        XCTAssertTrue(root("movie_library").contains {
            $0.recursive == "true" && $0.includeitemtypes == "Movie" && $0.excludeitemtypes == "BoxSet"
        })
        XCTAssertTrue(root("movie_library").contains {
            $0.recursive == "false" && $0.sortby == "DateCreated,SortName" && $0.sortorder == "Descending"
                && $0.includeitemtypes.isEmpty && $0.excludeitemtypes.isEmpty
        })
        XCTAssertFalse(root("movie_folder").isEmpty)
    }

    // test/data/viewmodels/library_browse_filters_test.dart
    @MainActor
    func testStockJellyfinIPhoneLibraryActivitySortPreservesScopeAndBack() async throws {
        struct Stock: Decodable {
            struct Library: Decodable {
                let id: String
                let title: String
                let ids: [String: String]
                let orders: [String: [String]]
            }
            let libraries: [String: Library]
            let denied: String
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let parent: String
                let itemType: String
                let sort: String
                let direction: String
                let favorite: Bool
                let recursive: Bool
                let collapses: Bool
                let ids: [String]
            }
            let pages: [Page]
            let details: [String]
            let wrongViewer: Int
            let writes: [String]
            let playback: [String]
        }

        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_LIBRARY_ACTIVITY_SORT_"
        guard let origin = env[prefix + "URL"], let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"],
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"] else {
            throw XCTSkip("Run the ordinary stock Jellyfin iPhone Library activity sort fixture.")
        }
        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        let movies = try XCTUnwrap(stock.libraries["Movie"])
        let shows = try XCTUnwrap(stock.libraries["Series"])

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        defer { app.terminate() }
        let options = app.buttons["catalog.view-options"].firstMatch
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }

        func open(_ library: Stock.Library) throws {
            tap(app.buttons["catalog.library." + library.id].firstMatch)
            XCTAssertTrue(app.navigationBars[library.title].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(try XCTUnwrap(library.ids["A Archive"])).waitForExistence(timeout: 8), app.debugDescription)
        }

        func favorites(_ library: Stock.Library) throws {
            tap(options)
            tap(app.buttons["Favorites Only"].firstMatch)
            let excluded = card(try XCTUnwrap(library.ids["Unfavorited Archive"]))
            XCTAssertTrue(excluded.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func choose(_ title: String, direction: String, dateAvailable: Bool) {
            tap(options)
            tap(app.buttons["Sort By"].firstMatch)
            XCTAssertEqual(app.buttons["Date Episode Added"].firstMatch.exists, dateAvailable, app.debugDescription)
            tap(app.buttons[title].firstMatch)
            tap(app.buttons[direction].firstMatch)
        }

        func order(_ ids: [String], in library: Stock.Library) throws {
            let cards = ids.map(card)
            for tile in cards { XCTAssertTrue(tile.waitForExistence(timeout: 8), app.debugDescription) }
            let expected = ids.map { "catalog.item." + $0 }
            let layout = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                cards.sorted {
                    let left = $0.frame
                    let right = $1.frame
                    return abs(left.midY - right.midY) < 20 ? left.midX < right.midX : left.midY < right.midY
                }.map(\.identifier) == expected
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [layout], timeout: 8), .completed, app.debugDescription)
            XCTAssertFalse(card(try XCTUnwrap(library.ids["Unfavorited Archive"])).exists)
            XCTAssertFalse(card(stock.denied).exists)
        }

        func verify(_ library: Stock.Library, type: String, key: String, direction: String) async throws {
            let prefixCount = try await receipt().pages.count
            let date = key == "DateLastContentAdded,SortName"
            let descending = direction == "Descending"
            let label = date ? (descending ? "Most Recent First" : "Oldest First") : (descending ? "Highest First" : "Lowest First")
            choose(date ? "Date Episode Added" : "Play Count", direction: label, dateAvailable: type == "Series")
            var loaded = try await receipt()
            let deadline = ContinuousClock.now + .seconds(8)
            while loaded.pages.count <= prefixCount && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                loaded = try await receipt()
            }
            let reads = loaded.pages.dropFirst(prefixCount)
            XCTAssertEqual(reads.count, 1)
            let query = try XCTUnwrap(reads.first)
            XCTAssertEqual(query.parent, library.id)
            XCTAssertEqual(query.itemType, type)
            XCTAssertEqual(query.sort, key)
            XCTAssertEqual(query.direction, direction)
            XCTAssertTrue(query.favorite && query.recursive && !query.collapses)
            let expected = try XCTUnwrap(library.orders[key + ":" + direction])
            XCTAssertEqual(query.ids, expected)
            try order(expected, in: library)
        }

        func detailsAndBack(_ library: Stock.Library, expected: [String]) async throws {
            let baseline = try await receipt()
            let id = try XCTUnwrap(library.ids["B Archive"])
            tap(card(id))
            let details = app.navigationBars["Details"].firstMatch
            XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
            let title = app.staticTexts.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", "B Archive"
            )).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            tap(details.buttons["BackButton"].firstMatch)
            XCTAssertTrue(app.navigationBars[library.title].waitForExistence(timeout: 8), app.debugDescription)
            try order(expected, in: library)
            let after = try await receipt()
            XCTAssertEqual(after.pages.count, baseline.pages.count)
            XCTAssertTrue(after.details.contains(id))
        }

        try open(movies)
        try favorites(movies)
        try await verify(movies, type: "Movie", key: "PlayCount,SortName", direction: "Ascending")
        try await verify(movies, type: "Movie", key: "PlayCount,SortName", direction: "Descending")
        let savedMovies = try XCTUnwrap(movies.orders["PlayCount,SortName:Descending"])
        try await detailsAndBack(movies, expected: savedMovies)
        tap(app.navigationBars[movies.title].buttons["BackButton"].firstMatch)

        try open(shows)
        let startingShows = try await receipt()
        let initial = try XCTUnwrap(startingShows.pages.last)
        XCTAssertEqual(initial.parent, shows.id)
        XCTAssertEqual(initial.sort, "SortName")
        XCTAssertFalse(initial.favorite)
        try favorites(shows)
        try await verify(shows, type: "Series", key: "PlayCount,SortName", direction: "Ascending")
        try await verify(shows, type: "Series", key: "PlayCount,SortName", direction: "Descending")
        try await verify(shows, type: "Series", key: "DateLastContentAdded,SortName", direction: "Ascending")
        try await verify(shows, type: "Series", key: "DateLastContentAdded,SortName", direction: "Descending")
        let savedShows = try XCTUnwrap(shows.orders["DateLastContentAdded,SortName:Descending"])
        try await detailsAndBack(shows, expected: savedShows)
        tap(app.navigationBars[shows.title].buttons["BackButton"].firstMatch)

        try open(movies)
        try order(savedMovies, in: movies)
        let reopened = try await receipt()
        XCTAssertEqual(reopened.pages.last?.sort, "PlayCount,SortName")
        XCTAssertEqual(reopened.pages.last?.direction, "Descending")
        XCTAssertTrue(reopened.pages.last?.favorite == true)
        XCTAssertEqual(reopened.wrongViewer, 0)
        XCTAssertTrue(reopened.writes.isEmpty && reopened.playback.isEmpty)
    }

    @MainActor
    func testStockJellyfinIPadMovieFolderViewKeepsExactLibraryAndBack() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let origin = environment[prefix + "URL"], let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"], environment[prefix + "SEEDED_IPAD"] == "1" else {
            throw XCTSkip("Run the owned stock Jellyfin iPad Movie Folder View fixture.")
        }
        func id(_ name: String) throws -> String { try XCTUnwrap(environment[prefix + "PREFERENCE_" + name]) }
        let movieLibrary = try id("MOVIE_LIBRARY")
        let folderID = try id("MOVIE_FOLDER")
        let movieID = try id("MOVIE_TITLE")
        let rootID = try id("MOVIE_ROOT_TITLE")
        let otherLibrary = try id("PEER_MOVIE_LIBRARY")
        let otherFolderID = try id("PEER_MOVIE_FOLDER")
        let otherMovieID = try id("PEER_MOVIE_TITLE")

        struct Receipt: Decodable {
            let pages: [FolderBrowseReceipt.Page]
            let details: [String]
            let activityRequests: [String]
            let wrongViewer: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        device.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO"]
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }
        func until(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let wait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 12), .completed, app.debugDescription, file: file, line: line)
        }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func enter(_ id: String, _ title: String) -> XCUIElement {
            tap(app.buttons["catalog.library." + id].firstMatch)
            let bar = app.navigationBars[title].firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
            return bar
        }
        func toggleFolderView() {
            let options = app.buttons["catalog.view-options"].firstMatch
            if !options.exists { tap(app.buttons["OverflowBarButtonItem"].firstMatch) }
            tap(options.exists ? options : app.buttons["View Options"].firstMatch)
            tap(app.buttons["Folder View"].firstMatch)
        }

        until { app.navigationBars["Home"].exists }
        tap(app.buttons["rectangle.stack"].firstMatch)

        let library = enter(movieLibrary, "Movie Archive")
        let folder = card(folderID)
        let movie = card(movieID)
        let root = card(rootID)
        let otherFolder = card(otherFolderID)
        let otherMovie = card(otherMovieID)
        until { movie.isHittable && root.isHittable && !folder.exists && !otherMovie.exists }
        toggleFolderView()
        until { folder.isHittable && root.isHittable && !movie.exists && !otherFolder.exists }
        let rootRows = app.buttons.matching(NSPredicate(format: "identifier IN %@", [folder.identifier, root.identifier]))
        XCTAssertEqual(rootRows.allElementsBoundByIndex.map(\.identifier), [folder.identifier, root.identifier])
        tap(folder)
        let child = app.navigationBars["Zulu Workprints"].firstMatch
        until { child.exists && movie.isHittable && !root.exists && !otherMovie.exists }
        func openMovieAndReturn() {
            movie.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
            let details = app.navigationBars["Details"].firstMatch
            until { details.exists && app.staticTexts["A Film Study"].firstMatch.exists }
            tap(details.buttons["BackButton"].firstMatch)
            until { child.exists && movie.isHittable && !root.exists && !otherMovie.exists }
        }
        let narrow = app.frame
        XCTAssertLessThan(narrow.width, narrow.height)
        openMovieAndReturn()
        let beforeRotation = try await receipt()
        XCTAssertEqual(Set(beforeRotation.details), [movieID])

        device.orientation = .landscapeLeft
        until { app.frame.width > narrow.width && child.exists && movie.isHittable && !root.exists && !otherMovie.exists }
        print("iPad Movie Folder View portrait \(narrow), landscape \(app.frame), child \(movie.frame)")
        openMovieAndReturn()
        tap(child.buttons["BackButton"].firstMatch)
        until { library.exists && folder.isHittable && root.isHittable && !movie.exists }
        tap(library.buttons["BackButton"].firstMatch)

        let peer = enter(otherLibrary, "Peer Movie Archive")
        until { otherMovie.isHittable && !otherFolder.exists && !folder.exists && !movie.exists }
        tap(peer.buttons["BackButton"].firstMatch)
        _ = enter(movieLibrary, "Movie Archive")
        until { folder.isHittable && !movie.exists && !otherMovie.exists }
        toggleFolderView()
        until { library.exists && root.isHittable && movie.isHittable && !folder.exists && !otherMovie.exists }

        let final = try await receipt()
        func pages(_ parent: String) -> [FolderBrowseReceipt.Page] { final.pages.filter { $0.parent == parent } }
        let movies = pages("movie_library")
        let sibling = pages("peer_movie_library")
        let children = pages("movie_folder")
        let directories = "Folder,CollectionFolder,UserView,PhotoAlbum"
        XCTAssertEqual(Set(final.details.dropFirst(beforeRotation.details.count)), [movieID])
        XCTAssertTrue(final.activityRequests.isEmpty)
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertEqual(movies.first?.recursive, "true")
        XCTAssertEqual(movies.last?.recursive, "true")
        XCTAssertTrue(movies.filter { $0.recursive == "true" }.allSatisfy {
            $0.includeitemtypes == "Movie" && $0.excludeitemtypes == "BoxSet" && $0.sortby == "SortName"
        })
        XCTAssertTrue(movies.contains { $0.recursive == "false" && $0.includeitemtypes == directories })
        XCTAssertTrue(movies.contains { $0.recursive == "false" && $0.excludeitemtypes == directories && $0.limit == "60" })
        XCTAssertFalse(sibling.isEmpty)
        XCTAssertTrue(sibling.allSatisfy { $0.recursive == "true" && $0.sortby == "SortName" && $0.includeitemtypes == "Movie" })
        XCTAssertTrue(children.contains { $0.recursive == "false" && $0.includeitemtypes == directories })
        XCTAssertTrue(children.contains { $0.recursive == "false" && $0.excludeitemtypes == directories && $0.limit == "60" })
        XCTAssertTrue(pages("peer_movie_folder").isEmpty)
    }

    @MainActor
    func testStockJellyfinClearFiltersRestoresOnlyTheSelectedLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"],
              let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let library = environment["MOONFIN_BROWSE_SEARCH_CLEAR_SELECTED"],
              let watched = environment["MOONFIN_BROWSE_SEARCH_CLEAR_WATCHED"],
              let tagged = environment["MOONFIN_BROWSE_SEARCH_CLEAR_TAGGED"],
              let plain = environment["MOONFIN_BROWSE_SEARCH_CLEAR_PLAIN"],
              let tag = environment["MOONFIN_BROWSE_SEARCH_CLEAR_TAG"] else {
            throw XCTSkip("Run the owned stock Jellyfin Clear Filters fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> ClearFiltersReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(ClearFiltersReceipt.self, from: data)
        }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        let selectedLibrary = app.buttons["catalog.library." + library].firstMatch
        let bar = app.navigationBars["Filter Archive"]
        let options = app.buttons["catalog.view-options"]
        let watchedTitle = app.buttons["catalog.item." + watched].firstMatch
        let taggedTitle = app.buttons["catalog.item." + tagged].firstMatch
        let plainTitle = app.buttons["catalog.item." + plain].firstMatch
        tap(selectedLibrary)
        XCTAssertTrue(bar.waitForExistence(timeout: 8))
        XCTAssertTrue(plainTitle.waitForExistence(timeout: 8))
        tap(options)
        let date = app.buttons["Date Added"]
        if !date.exists { tap(app.buttons["Sort By"]) }
        tap(date)

        tap(options)
        let played = app.buttons["Played"]
        if !played.exists { tap(app.buttons["Filter"]) }
        tap(played)
        XCTAssertTrue(taggedTitle.waitForNonExistence(timeout: 8))
        XCTAssertTrue(watchedTitle.waitForExistence(timeout: 8))

        tap(options)
        tap(app.buttons["Video"])
        tap(app.buttons["Features"])
        tap(app.buttons["Subtitles"])
        XCTAssertTrue(watchedTitle.waitForExistence(timeout: 8))

        tap(options)
        tap(app.buttons["Tags"])
        tap(app.buttons[tag])
        XCTAssertTrue(app.staticTexts["No Titles"].waitForExistence(timeout: 8))
        XCTAssertFalse(watchedTitle.exists)
        let before = try await receipt()
        let combined = try XCTUnwrap(before.pages.last)
        XCTAssertEqual(combined.filters, "IsPlayed")
        XCTAssertEqual(combined.hassubtitles, "true")
        XCTAssertEqual(combined.tags, tag)

        tap(options)
        let clear = app.buttons["Clear Filters"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "A single Clear Filters action is available for the empty combination.")
        tap(clear)
        XCTAssertTrue(watchedTitle.waitForExistence(timeout: 8))
        XCTAssertTrue(taggedTitle.waitForExistence(timeout: 8))
        XCTAssertTrue(plainTitle.waitForExistence(timeout: 8))
        let after = try await receipt()
        let reset = Array(after.pages.dropFirst(before.pages.count))
        XCTAssertEqual(reset.count, 1, "One action issues one unfiltered page request.")
        XCTAssertEqual(reset.first?.parent, "selected")
        XCTAssertEqual(reset.first?.sortby, "DateCreated,SortName")
        XCTAssertEqual(reset.first?.sortorder, "Descending")
        XCTAssertEqual(reset.first?.recursive, "true")
        XCTAssertTrue(reset.allSatisfy(\.isUnfiltered))

        tap(bar.buttons["BackButton"])
        tap(selectedLibrary)
        XCTAssertTrue(watchedTitle.waitForExistence(timeout: 8))
        XCTAssertTrue(plainTitle.waitForExistence(timeout: 8))
        tap(options)
        XCTAssertFalse(clear.exists, "The cleared filters stay cleared when the library reopens.")
        let reopened = try await receipt()
        XCTAssertTrue(reopened.pages.last?.isUnfiltered == true)
        XCTAssertEqual(reopened.pages.last?.sortby, "DateCreated,SortName")
        XCTAssertEqual(reopened.wrongViewer, 0)
        XCTAssertEqual(reopened.serverSearches, 0)
        XCTAssertTrue(reopened.pages.allSatisfy { $0.parent == "selected" })
    }

    @MainActor
    func testStockJellyfinIPadLibraryAlphabetScrubsExactFilteredPagesAndReturns() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let origin = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"],
              let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let library = environment["MOONFIN_BROWSE_SEARCH_OWNED"],
              let firstID = environment["MOONFIN_BROWSE_SEARCH_FIRST"],
              let lateID = environment["MOONFIN_BROWSE_SEARCH_LATE"],
              let excludedID = environment["MOONFIN_BROWSE_SEARCH_EXCLUDED"],
              let outsideID = environment["MOONFIN_BROWSE_SEARCH_DECOY"] else {
            throw XCTSkip("Run the stock Jellyfin iPad alphabet fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let startindex: String
                let limit: String
                let sortby: String
                let sortorder: String
                let years: String?
            }
            let letterPages: [Page]
            let details: [String]
            let activityRequests: [String]
            let outsidePages: Int
            let wrongViewer: Int
        }
        struct ContentSize: Decodable { let size: String }

        continueAfterFailure = false
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        device.orientation = .portrait
        let seeded = environment["MOONFIN_BROWSE_SEARCH_SEEDED_IPAD"] == "1"
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO"]
        if !seeded { app.launchArguments += ["-startupAccountBehavior", "chooseEveryTime"] }
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let wait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 15), .completed, app.debugDescription, file: file, line: line)
        }
        func fixture<Value: Decodable>(_ route: String, method: String = "GET", as type: Value.Type) async throws -> Value {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(type, from: data)
        }
        func sort(_ title: String) {
            let options = app.buttons["catalog.view-options"].firstMatch
            if !options.exists { tap(app.buttons["OverflowBarButtonItem"].firstMatch) }
            tap(options.exists ? options : app.buttons["View Options"].firstMatch)
            if !app.buttons[title].firstMatch.exists { tap(app.buttons["Sort By"].firstMatch) }
            tap(app.buttons[title].firstMatch)
        }

        if !seeded {
            for (field, value) in [(app.textFields["login.address"], origin), (app.textFields["login.username"], username),
                                   (app.secureTextFields["login.password"], password)] {
                scrollTo(field, in: app)
                tap(field)
                field.typeText(value)
            }
            let signIn = app.buttons["login.signIn"]
            scrollTo(signIn, in: app)
            tap(signIn)
            until { app.navigationBars["Home"].exists }
            let notNow = app.buttons["Not Now"].firstMatch
            if notNow.waitForExistence(timeout: 4) {
                tap(notNow)
                XCTAssertTrue(notNow.waitForNonExistence(timeout: 8), app.debugDescription)
            }
        } else {
            until { app.navigationBars["Home"].exists }
        }
        tap(app.buttons["rectangle.stack"].firstMatch)
        tap(app.buttons["catalog.library." + library].firstMatch)

        let bar = app.navigationBars["Owned Archive"]
        let options = app.buttons["catalog.view-options"].firstMatch
        let first = app.buttons["catalog.item." + firstID].firstMatch
        let selected = app.buttons["catalog.item." + lateID].firstMatch
        let excluded = app.buttons["catalog.item." + excludedID].firstMatch
        let outside = app.buttons["catalog.item." + outsideID].firstMatch
        let start = app.buttons["catalog.alphabet.rail.A"].firstMatch
        let end = app.buttons["catalog.alphabet.rail.Z"].firstMatch
        let jump = app.buttons["catalog.alphabet.jump"].firstMatch
        let center = CGVector(dx: 0.5, dy: 0.5)
        until { bar.exists && first.isHittable }
        XCTAssertFalse(start.exists || end.exists || selected.exists)
        tap(options)
        tap(app.buttons["Years"].firstMatch)
        tap(app.buttons["2025"].firstMatch)
        until { first.isHittable }
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && bar.exists && first.isHittable }
        tap(options)
        tap(app.buttons["Show Alphabet"].firstMatch)
        until { start.isHittable && end.isHittable && first.isHittable }
        XCTAssertLessThan(first.frame.maxX, start.frame.minX)
        let wide = app.frame
        print("iPad alphabet wide viewport \(wide), A \(start.frame), Z \(end.frame)")
        let before = try await fixture("state", as: Receipt.self)
        XCTAssertEqual(before.letterPages.last?.years, "2025")
        XCTAssertFalse(before.letterPages.contains { $0.startindex == "120" })
        XCTAssertFalse(selected.exists || excluded.exists || outside.exists)
        start.coordinate(withNormalizedOffset: center).press(forDuration: 0.12,
            thenDragTo: end.coordinate(withNormalizedOffset: center))
        until { selected.isHittable && !excluded.exists && !outside.exists }
        XCTAssertEqual(selected.label, "Late Archive Feature")
        let afterScrub = try await fixture("state", as: Receipt.self)
        let scrubPages = afterScrub.letterPages.dropFirst(before.letterPages.count)
        XCTAssertTrue(Set(scrubPages.map(\.startindex)).isSuperset(of: ["60", "120"]))
        XCTAssertTrue(scrubPages.allSatisfy {
            $0.limit == "60" && $0.sortby == "SortName" && $0.sortorder == "Ascending" && $0.years == "2025"
        })
        XCTAssertEqual(afterScrub.details, before.details)
        let neighbor = app.buttons["Zulu Neighbor"].firstMatch
        XCTAssertTrue(neighbor.isHittable, app.debugDescription)
        print("iPad alphabet selected tile \(selected.frame), adjacent tile \(neighbor.frame)")

        tap(selected)
        let details = app.navigationBars["Details"]
        until { details.exists && app.staticTexts["Late Archive Feature"].firstMatch.exists }
        tap(details.buttons["BackButton"].firstMatch)
        until { bar.exists && selected.isHittable && end.isHittable }

        device.orientation = .portrait
        until { app.frame.width < wide.width && start.isHittable && end.isHittable }
        print("iPad alphabet narrow viewport \(app.frame), A \(start.frame), Z \(end.frame)")
        tap(start)
        until { first.isHittable }
        tap(end)
        until { selected.isHittable && !excluded.exists && !outside.exists }
        let afterNarrow = try await fixture("state", as: Receipt.self)
        XCTAssertEqual(afterNarrow.letterPages.count, afterScrub.letterPages.count,
                       "The narrow jumps must use the already authorized pages.")

        let larger = try await fixture("content-size/larger", method: "POST", as: ContentSize.self)
        XCTAssertEqual(larger.size, "accessibility-extra-extra-extra-large")
        until { !start.exists && !end.exists }
        if !jump.exists { tap(bar.buttons["OverflowBarButtonItem"].firstMatch) }
        tap(jump.exists ? jump : app.buttons["Jump to Letter"].firstMatch)
        tap(app.buttons["catalog.alphabet.pick.Z"].firstMatch)
        until { bar.exists && selected.isHittable }
        let standard = try await fixture("content-size/standard", method: "POST", as: ContentSize.self)
        XCTAssertEqual(standard.size, "large")
        until { start.isHittable && end.isHittable }
        sort("Date Added")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.item.")).firstMatch
        until { !start.exists && !end.exists && !jump.exists && cards.exists }

        let final = try await fixture("state", as: Receipt.self)
        XCTAssertEqual(Set(final.details.dropFirst(afterScrub.details.count)), [lateID])
        XCTAssertEqual(final.outsidePages, 0)
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.activityRequests.isEmpty)
        XCTAssertEqual(final.letterPages.last?.years, "2025")
        XCTAssertEqual(final.letterPages.last?.sortby, "DateCreated,SortName")
    }

    private struct ClearFiltersReceipt: Decodable {
        struct Page: Decodable {
            let parent: String
            let sortby: String
            let sortorder: String
            let recursive: String
            let filters: String
            let hassubtitles: String
            let tags: String

            var isUnfiltered: Bool { filters.isEmpty && hassubtitles.isEmpty && tags.isEmpty }
        }

        let pages: [Page]
        let wrongViewer: Int
        let serverSearches: Int
    }

    // The ordinary playlist track action in Flutter's item_detail_screen.dart.
    @MainActor
    func testStockJellyfinPlaylistDetailsRemovesOnlyTheConfirmedEntry() async throws {
        try await verifyStockPlaylistRemoval(fromPersonalDirectory: false)
    }

    @MainActor
    func testStockJellyfinIPhoneMovesOnlyTheExactOwnedPlaylistOccurrence() async throws {
        struct Stock: Decodable {
            let target: [String]
            let stale: [String]
            let repeated: [String]
            let restricted: [String]
        }
        struct Receipt: Decodable {
            struct Move: Decodable {
                let index: Int
                let entry: String
                let status: Int
                let authorized: Bool
                let order: [[String]]
            }
            let moves: [Move]
            let staleChanged: Bool
            let unexpectedWrites: [String]
            let playbackRequests: Int
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_IPHONE_PLAYLIST_MOVE_"
        guard let origin = environment[prefix + "URL"], let url = URL(string: origin), url.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let username = environment[prefix + "USER"],
              let password = environment[prefix + "PASSWORD"], let raw = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run the disposable stock iPhone playlist movement fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        func control(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        defer { app.terminate() }
        let playlists = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH %@)",
                                                          "Playlists", "catalog.library.")).firstMatch
        scrollTo(playlists, in: app)
        tap(playlists)
        let directory = app.navigationBars["Playlists"]
        let details = app.navigationBars["Details"]
        let more = app.buttons["detail.moreActions"].firstMatch
        let up = app.buttons["Move Up"].firstMatch
        let down = app.buttons["Move Down"].firstMatch
        func detailsRow(_ entry: String) -> XCUIElement {
            app.buttons["detail.playlist.entry.actions." + entry].firstMatch
        }
        func editorRow(_ index: Int, _ entry: String) -> XCUIElement {
            app.buttons["library-list.edit.row.\(index).\(entry)"].firstMatch
        }
        func rowTitle(_ index: Int) -> XCUIElement {
            app.buttons["detail.playlist.track.\(index)"].firstMatch
        }
        func openDetails(_ name: String) {
            XCTAssertTrue(directory.waitForExistence(timeout: 8), app.debugDescription)
            let entry = app.buttons[name].firstMatch
            scrollTo(entry, in: app)
            tap(entry)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        }
        func openEditor(_ name: String) {
            scrollTo(more, in: app)
            tap(more)
            tap(app.buttons["Edit Playlist"].firstMatch)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func closeEditor(_ name: String) {
            tap(app.navigationBars[name].buttons["Done"].firstMatch)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        }
        func returnToDirectory() {
            tap(details.buttons["BackButton"])
            XCTAssertTrue(directory.waitForExistence(timeout: 8), app.debugDescription)
        }
        func openRow(_ row: XCUIElement) {
            scrollTo(row, in: app)
            tap(row)
        }
        func dismissMenu(on bar: XCUIElement, action: XCUIElement) {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.5)).tap()
            XCTAssertTrue(action.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        let stale = "Changed Queue"
        openDetails(stale)
        openEditor(stale)
        openRow(editorRow(0, stock.stale[0]))
        XCTAssertTrue(down.waitForExistence(timeout: 8) && down.isEnabled, app.debugDescription)
        let changed = try await control("change-order")
        XCTAssertTrue(changed.staleChanged && changed.moves.isEmpty)
        tap(down)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await control()
        XCTAssertTrue(refused.moves.isEmpty && refused.unexpectedWrites.isEmpty)
        closeEditor(stale)
        returnToDirectory()

        let target = "Evening Queue"
        let entry = stock.target[2]
        openDetails(target)
        openRow(detailsRow(entry))
        XCTAssertTrue(up.waitForExistence(timeout: 8) && up.isEnabled, app.debugDescription)
        dismissMenu(on: details, action: up)
        let cancelled = try await control()
        XCTAssertTrue(cancelled.moves.isEmpty)
        openRow(detailsRow(entry))
        tap(up)
        XCTAssertTrue(rowTitle(1).wait(for: \.label, toEqual: "Twice Featured", timeout: 8), app.debugDescription)
        XCTAssertEqual(rowTitle(2).label, "Between Features")
        let raised = try await control()
        XCTAssertEqual(raised.moves.map(\.index), [1])
        XCTAssertEqual(raised.moves.first?.order.map { $0[1] }, [stock.target[0], entry, stock.target[1]])

        openEditor(target)
        openRow(editorRow(1, entry))
        XCTAssertTrue(down.waitForExistence(timeout: 8) && down.isEnabled, app.debugDescription)
        tap(down)
        XCTAssertTrue(editorRow(2, entry).waitForExistence(timeout: 8), app.debugDescription)
        closeEditor(target)
        XCTAssertTrue(rowTitle(1).wait(for: \.label, toEqual: "Between Features", timeout: 8), app.debugDescription)
        returnToDirectory()

        let duplicate = "Repeated Media Queue"
        openDetails(duplicate)
        XCTAssertTrue(rowTitle(2).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(stock.repeated[0], stock.repeated[2])
        XCTAssertFalse(detailsRow(stock.repeated[2]).exists)
        openEditor(duplicate)
        openRow(editorRow(2, stock.repeated[2]))
        XCTAssertTrue(up.waitForExistence(timeout: 8) && !up.isEnabled, app.debugDescription)
        dismissMenu(on: app.navigationBars[duplicate], action: up)
        closeEditor(duplicate)
        returnToDirectory()

        openDetails("Restricted Queue")
        openRow(detailsRow(stock.restricted[1]))
        XCTAssertTrue(up.waitForExistence(timeout: 8) && !up.isEnabled, app.debugDescription)
        dismissMenu(on: details, action: up)
        returnToDirectory()
        let final = try await control()
        XCTAssertEqual(final.moves.map(\.index), [1, 2])
        XCTAssertEqual(final.moves.last?.order.map { $0[1] }, stock.target)
        XCTAssertTrue(final.moves.allSatisfy { $0.entry == entry && $0.status == 204 && $0.authorized })
        XCTAssertTrue(final.unexpectedWrites.isEmpty && final.playbackRequests == 0)
    }

    @MainActor
    func testStockJellyfinIPhoneDragsOnlyTheExactOwnedPlaylistOccurrence() async throws {
        struct Stock: Decodable {
            let target: [String]
            let stale: [String]
            let repeated: [String]
            let restricted: [String]
        }
        struct Receipt: Decodable {
            struct Move: Decodable {
                let index: Int
                let entry: String
                let status: Int
                let authorized: Bool
                let order: [[String]]
            }
            let moves: [Move]
            let staleChanged: Bool
            let unexpectedWrites: [String]
            let playbackRequests: Int
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_IPHONE_PLAYLIST_MOVE_"
        guard let origin = environment[prefix + "URL"], let url = URL(string: origin), url.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let username = environment[prefix + "USER"],
              let password = environment[prefix + "PASSWORD"], let raw = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run the disposable stock iPhone playlist drag fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        func control(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        defer { app.terminate() }
        let playlists = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH %@)",
                                                          "Playlists", "catalog.library.")).firstMatch
        scrollTo(playlists, in: app)
        tap(playlists)
        let directory = app.navigationBars["Playlists"]
        let details = app.navigationBars["Details"]
        let direct = app.buttons["detail.playlist.reorder"].firstMatch
        let editorReorder = app.buttons["library-list.edit.reorder"].firstMatch
        let more = app.buttons["detail.moreActions"].firstMatch
        let refresh = app.buttons["Refresh"].firstMatch
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Reorder "))
        func rowID(_ index: Int, _ entry: String) -> String { "library-list.edit.row.\(index).\(entry)" }
        func editorRow(_ index: Int, _ entry: String) -> XCUIElement { app.buttons[rowID(index, entry)].firstMatch }
        func playlistRow(_ index: Int) -> XCUIElement { app.buttons["detail.playlist.track.\(index)"].firstMatch }
        func enterDetails(_ name: String) {
            XCTAssertTrue(directory.waitForExistence(timeout: 8), app.debugDescription)
            let entry = app.buttons[name].firstMatch
            scrollTo(entry, in: app)
            tap(entry)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        }
        func openDrag(_ name: String) {
            scrollTo(direct, in: app)
            tap(direct)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(editorReorder.wait(for: \.label, toEqual: "Done Reordering", timeout: 8), app.debugDescription)
        }
        func openEdit(_ name: String) {
            scrollTo(more, in: app)
            tap(more)
            tap(app.buttons["Edit Playlist"].firstMatch)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func closeEditor(_ name: String) {
            tap(app.navigationBars[name].buttons["Done"].firstMatch)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        }
        func returnToDirectory() {
            tap(details.buttons["BackButton"])
            XCTAssertTrue(directory.waitForExistence(timeout: 8), app.debugDescription)
        }
        func dragFirst(after last: Int, entries: [String]) {
            let first = app.cells.containing(.button, identifier: rowID(0, entries[0])).firstMatch
            let target = app.cells.containing(.button, identifier: rowID(last, entries[last])).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 8) && target.waitForExistence(timeout: 8), app.debugDescription)
            let handle = first.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Reorder ")).firstMatch
            let source = handle.exists ? handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                : first.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
            let destination = target.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.91))
            source.press(forDuration: 0.2, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        func confirmNoDrag(_ name: String, entry: String) {
            XCTAssertTrue(playlistRow(0).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(direct.exists, app.debugDescription)
            openEdit(name)
            XCTAssertTrue(editorRow(0, entry).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(editorReorder.exists || handles.firstMatch.exists, app.debugDescription)
            closeEditor(name)
        }

        let stale = "Changed Queue"
        enterDetails(stale)
        openDrag(stale)
        let changed = try await control("change-order")
        XCTAssertTrue(changed.staleChanged && changed.moves.isEmpty)
        dragFirst(after: 1, entries: stock.stale)
        XCTAssertTrue(refresh.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(editorRow(0, stock.stale[0]).exists, app.debugDescription)
        XCTAssertTrue(editorRow(1, stock.stale[1]).exists, app.debugDescription)
        let refused = try await control()
        XCTAssertTrue(refused.moves.isEmpty && refused.unexpectedWrites.isEmpty)
        tap(refresh)
        XCTAssertTrue(editorRow(0, stock.stale[1]).waitForExistence(timeout: 8), app.debugDescription)
        closeEditor(stale)
        returnToDirectory()

        let target = "Evening Queue"
        enterDetails(target)
        openDrag(target)
        dragFirst(after: 2, entries: stock.target)
        XCTAssertTrue(editorRow(2, stock.target[0]).waitForExistence(timeout: 8), app.debugDescription)
        let moved = try await control()
        XCTAssertEqual(moved.moves.map(\.index), [2])
        XCTAssertEqual(moved.moves.first?.entry, stock.target[0])
        XCTAssertEqual(moved.moves.first?.order.map { $0[1] }, [stock.target[1], stock.target[2], stock.target[0]])
        closeEditor(target)
        XCTAssertTrue(playlistRow(0).wait(for: \.label, toEqual: "Between Features", timeout: 8), app.debugDescription)
        XCTAssertEqual(playlistRow(2).label, "Twice Featured")

        let filter = app.buttons["detail.playlist.filter"].firstMatch
        scrollTo(filter, in: app)
        tap(filter)
        tap(app.buttons["playlist-view.status.unplayed"].firstMatch)
        tap(app.buttons["Apply"].firstMatch)
        XCTAssertTrue(app.staticTexts["detail.playlist.count"].wait(for: \.label, toEqual: "3 of 3", timeout: 8), app.debugDescription)
        confirmNoDrag(target, entry: stock.target[1])
        returnToDirectory()

        let repeated = "Repeated Media Queue"
        enterDetails(repeated)
        XCTAssertEqual(stock.repeated[0], stock.repeated[2])
        confirmNoDrag(repeated, entry: stock.repeated[0])
        returnToDirectory()

        let restricted = "Restricted Queue"
        enterDetails(restricted)
        confirmNoDrag(restricted, entry: stock.restricted[0])
        returnToDirectory()

        let final = try await control()
        XCTAssertEqual(final.moves.count, 1)
        XCTAssertEqual(final.moves.first?.status, 204)
        XCTAssertEqual(final.moves.first?.authorized, true)
        XCTAssertTrue(final.unexpectedWrites.isEmpty && final.playbackRequests == 0)
    }

    @MainActor
    func testStockJellyfinIPhoneRenamesOnlyTheOwnedPrivatePlaylist() async throws {
        struct Receipt: Decodable {
            struct Write: Decodable { let name: String; let status: Int; let authorized: Bool }
            let writes: [Write]
            let rejectedReadback: Bool
            let stalePublic: Bool
            let unexpectedWrites: [String]
            let playbackRequests: Int
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_PLAYLIST_RENAME_"
        guard let origin = environment[prefix + "URL"], let url = URL(string: origin), url.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let username = environment[prefix + "USER"],
              let password = environment[prefix + "PASSWORD"] else {
            throw XCTSkip("Run the disposable stock iPhone private playlist rename fixture.")
        }
        func control(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        defer { app.terminate() }
        let playlists = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH %@)",
                                                          "Playlists", "catalog.library.")).firstMatch
        scrollTo(playlists, in: app)
        tap(playlists)
        let directory = app.navigationBars["Playlists"]
        let details = app.navigationBars["Details"]
        let more = app.buttons["detail.moreActions"].firstMatch
        let rename = app.buttons["detail.playlist.rename"].firstMatch
        let sheet = app.navigationBars["Rename Playlist"]
        let field = app.textFields["playlist-rename.name"].firstMatch
        let save = app.buttons["playlist-rename.save"].firstMatch
        let previous = "B Rename Queue"
        let newName = "B Verified Queue"
        func title(_ name: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", name)).firstMatch
        }
        func openDetails(_ name: String) {
            XCTAssertTrue(directory.waitForExistence(timeout: 8), app.debugDescription)
            let entry = app.buttons[name].firstMatch
            scrollTo(entry, in: app)
            tap(entry)
            XCTAssertTrue(title(name).waitForExistence(timeout: 8) && details.exists, app.debugDescription)
        }
        func openRename(_ existing: String) {
            scrollTo(more, in: app)
            tap(more)
            XCTAssertTrue(rename.waitForExistence(timeout: 8), app.debugDescription)
            tap(rename)
            XCTAssertTrue(sheet.waitForExistence(timeout: 8) && field.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(field.value as? String, existing)
            XCTAssertFalse(save.isEnabled)
        }
        func enterName(_ name: String) {
            tap(field)
            let text = field.value as? String ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count) + name)
        }
        func dismissRename() {
            tap(sheet.buttons["Cancel"])
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && details.exists, app.debugDescription)
        }

        openDetails("A Changed Rename Queue")
        openRename("A Changed Rename Queue")
        enterName("Unauthorised Rename")
        let changed = try await control("make-stale-public")
        XCTAssertTrue(changed.stalePublic)
        tap(save)
        XCTAssertTrue(app.staticTexts["This account doesn’t have permission for that action."].firstMatch
            .waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await control()
        XCTAssertTrue(refused.writes.isEmpty && refused.unexpectedWrites.isEmpty)
        dismissRename()
        XCTAssertTrue(title("A Changed Rename Queue").exists)
        tap(details.buttons["BackButton"])

        openDetails(previous)
        openRename(previous)
        enterName(" ")
        XCTAssertFalse(save.isEnabled)
        enterName("Discard This Rename")
        XCTAssertTrue(save.isEnabled)
        dismissRename()
        XCTAssertTrue(title(previous).exists)
        let cancelled = try await control()
        XCTAssertTrue(cancelled.writes.isEmpty)

        openRename(previous)
        enterName(" \(newName) ")
        tap(save)
        XCTAssertTrue(app.buttons["Verify Rename"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        let interrupted = try await control()
        XCTAssertTrue(interrupted.rejectedReadback)
        XCTAssertEqual(interrupted.writes.map(\.name), [newName])
        XCTAssertFalse(field.isEnabled)
        tap(save)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title(newName).waitForExistence(timeout: 8) && details.exists, app.debugDescription)
        tap(details.buttons["BackButton"])
        XCTAssertTrue(directory.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons[newName].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons[previous].exists)
        let verified = try await control()
        XCTAssertEqual(verified.writes.map(\.name), [newName])
        XCTAssertTrue(verified.writes.allSatisfy { $0.authorized && $0.status == 204 })
        XCTAssertTrue(verified.unexpectedWrites.isEmpty && verified.playbackRequests == 0)
    }

    @MainActor
    func testStockJellyfinPersonalPlaylistsOpenDetailsAndReturnToTheDirectory() async throws {
        try await verifyStockPlaylistRemoval(fromPersonalDirectory: true)
    }

    @MainActor
    func testStockJellyfinEditPlaylistRejectsAmbiguousAndChangedEntries() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOONFIN_PLAYLIST_REMOVAL_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_PLAYLIST_REMOVAL_KEY"],
              let username = environment["MOONFIN_PLAYLIST_REMOVAL_USER"],
              let password = environment["MOONFIN_PLAYLIST_REMOVAL_PASSWORD"],
              let selected = environment["MOONFIN_PLAYLIST_REMOVAL_SECOND"] else {
            throw XCTSkip("Run the owned stock Jellyfin Edit Playlist fixture.")
        }
        continueAfterFailure = false
        func receipt(_ action: String = "state") async throws -> PlaylistRemovalReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(PlaylistRemovalReceipt.self, from: data)
        }
        struct StockChange: Decodable { let changed: Bool }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        let playlists = app.buttons.matching(NSPredicate(
            format: "label == %@ AND NOT (identifier BEGINSWITH %@)", "Playlists", "catalog.library."
        )).firstMatch
        scrollTo(playlists, in: app)
        tap(playlists)
        let directory = app.navigationBars["Playlists"]
        let details = app.navigationBars["Details"]
        let entryActions = app.buttons.matching(NSPredicate(
            format: "label == %@ AND NOT (identifier BEGINSWITH %@)",
            "Manage Twice Featured", "detail.playlist.entry.actions."
        ))
        XCTAssertTrue(directory.waitForExistence(timeout: 8))

        func openEditor(_ name: String) {
            tap(app.buttons[name].firstMatch)
            XCTAssertTrue(details.waitForExistence(timeout: 8))
            tap(app.buttons["detail.moreActions"].firstMatch)
            tap(app.buttons["Edit Playlist"].firstMatch)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
            XCTAssertTrue(entryActions.firstMatch.waitForExistence(timeout: 8))
        }
        func closeEditor() {
            tap(app.buttons["Done"].firstMatch)
            XCTAssertTrue(details.waitForExistence(timeout: 8))
            tap(details.buttons["BackButton"])
            XCTAssertTrue(directory.waitForExistence(timeout: 8))
        }
        func dismissPopover() {
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists, cancel.isHittable {
                tap(cancel)
            } else {
                let dismissal = app.otherElements["PopoverDismissRegion"].firstMatch
                XCTAssertTrue(dismissal.waitForExistence(timeout: 5))
                dismissal.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.25)).tap()
            }
        }
        func chooseRemoval(at index: Int, playlist: String) {
            tap(entryActions.element(boundBy: index))
            tap(app.buttons["Remove from Playlist"].firstMatch)
            XCTAssertTrue(app.staticTexts["Remove Twice Featured from " + playlist + "?"].waitForExistence(timeout: 6))
        }

        openEditor("Repeated Media Queue")
        XCTAssertEqual(entryActions.count, 2)
        tap(entryActions.element(boundBy: 1))
        XCTAssertTrue(app.buttons["Move Up"].firstMatch.waitForExistence(timeout: 5),
                      "Move actions keep their existing presentation.")
        let ambiguousRemoval = app.buttons["Remove from Playlist"].firstMatch
        if ambiguousRemoval.exists, ambiguousRemoval.isEnabled {
            tap(ambiguousRemoval)
            tap(app.buttons["Remove"].firstMatch)
            let deadline = ContinuousClock.now + .seconds(6)
            var observed = try await receipt()
            while observed.unexpectedWrites == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                observed = try await receipt()
            }
            XCTAssertEqual(observed.unexpectedWrites, 0, "An ambiguous stock playlist key must never reach DELETE.")
        } else {
            let title = app.navigationBars["Repeated Media Queue"]
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["Move Up"].firstMatch.waitForNonExistence(timeout: 5))
        }
        XCTAssertEqual(entryActions.count, 2)
        closeEditor()

        openEditor("Changed Queue")
        XCTAssertEqual(entryActions.count, 1)
        chooseRemoval(at: 0, playlist: "Changed Queue")
        let beforeChange = try await receipt()
        var change = URLRequest(url: url.appending(path: "fixture/change-playlist"))
        change.httpMethod = "POST"
        change.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
        let (changeData, changeResponse) = try await URLSession.shared.data(for: change)
        XCTAssertEqual((changeResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(try JSONDecoder().decode(StockChange.self, from: changeData).changed)
        tap(app.buttons["Remove"].firstMatch)
        XCTAssertTrue(entryActions.element(boundBy: 1).waitForExistence(timeout: 10),
                      "The changed playlist shows its two rows after the read, without a DELETE.")
        let afterChange = try await receipt()
        XCTAssertTrue(afterChange.changedStock)
        XCTAssertGreaterThan(afterChange.staleReads, beforeChange.staleReads)
        XCTAssertEqual(afterChange.unexpectedWrites, 0)
        XCTAssertTrue(afterChange.confirmedEntries.isEmpty)
        closeEditor()

        openEditor("Evening Queue")
        XCTAssertEqual(entryActions.count, 2)
        chooseRemoval(at: 1, playlist: "Evening Queue")
        dismissPopover()
        XCTAssertTrue(app.staticTexts["Remove Twice Featured from Evening Queue?"].waitForNonExistence(timeout: 6))
        XCTAssertEqual(entryActions.count, 2)
        let canceled = try await receipt()
        XCTAssertTrue(canceled.confirmedEntries.isEmpty)
        XCTAssertEqual(canceled.unexpectedWrites, 0)
        closeEditor()

        openEditor("Evening Queue")
        XCTAssertEqual(entryActions.count, 2)
        chooseRemoval(at: 1, playlist: "Evening Queue")
        tap(app.buttons["Remove"].firstMatch)
        XCTAssertTrue(entryActions.element(boundBy: 1).waitForNonExistence(timeout: 12))
        XCTAssertEqual(entryActions.count, 1)
        closeEditor()

        openEditor("Evening Queue")
        XCTAssertEqual(entryActions.count, 1)
        let final = try await receipt()
        XCTAssertEqual(final.confirmedEntries, [selected])
        XCTAssertEqual(final.unexpectedWrites, 0)
        XCTAssertEqual(final.wrongViewerReads, 0)
        XCTAssertEqual(final.playbackRequests, 0)
    }

    @MainActor
    private func verifyStockPlaylistRemoval(fromPersonalDirectory: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let origin = environment["MOONFIN_PLAYLIST_REMOVAL_URL"],
              let url = URL(string: origin), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_PLAYLIST_REMOVAL_KEY"],
              let username = environment["MOONFIN_PLAYLIST_REMOVAL_USER"],
              let password = environment["MOONFIN_PLAYLIST_REMOVAL_PASSWORD"],
              let first = environment["MOONFIN_PLAYLIST_REMOVAL_FIRST"],
              let second = environment["MOONFIN_PLAYLIST_REMOVAL_SECOND"],
              let middle = environment["MOONFIN_PLAYLIST_REMOVAL_MIDDLE"],
              let ambiguous = environment["MOONFIN_PLAYLIST_REMOVAL_AMBIGUOUS"],
              let ambiguousMiddle = environment["MOONFIN_PLAYLIST_REMOVAL_AMBIGUOUS_MIDDLE"] else {
            throw XCTSkip("Run the owned stock Jellyfin playlist-entry removal fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> PlaylistRemovalReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(PlaylistRemovalReceipt.self, from: data)
        }

        let app = openStockBrowseLibraries(origin: origin, username: username, password: password)
        let directoryPredicate = fromPersonalDirectory ? "NOT (identifier BEGINSWITH %@)" : "identifier BEGINSWITH %@"
        let playlists = app.buttons.matching(NSPredicate(
            format: "label == %@ AND " + directoryPredicate, "Playlists", "catalog.library."
        )).firstMatch
        scrollTo(playlists, in: app)
        tap(playlists)
        let directory = app.navigationBars["Playlists"]
        let eveningQueue = app.buttons["Evening Queue"].firstMatch
        if fromPersonalDirectory {
            XCTAssertTrue(directory.waitForExistence(timeout: 8))
            XCTAssertTrue(eveningQueue.waitForExistence(timeout: 8))
            let listed = try await receipt()
            XCTAssertGreaterThanOrEqual(listed.directoryReads, 1)
            XCTAssertEqual(listed.targetReads, 0)
            XCTAssertTrue(listed.confirmedEntries.isEmpty)
            XCTAssertEqual(listed.playbackRequests, 0)
        }
        tap(eveningQueue)
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), "Playlist Details opens above its directory.")
        let repeated = app.buttons.matching(NSPredicate(format: "label == %@", "Twice Featured"))
        scrollTo(repeated.firstMatch, in: app)
        XCTAssertTrue(repeated.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(repeated.count, 2, "Playlist Details shows both same-name entries.")
        let browsed = try await receipt()
        XCTAssertGreaterThanOrEqual(browsed.targetReads, 1)
        XCTAssertTrue(browsed.confirmedEntries.isEmpty)
        XCTAssertEqual(browsed.unexpectedWrites, 0)
        XCTAssertEqual(browsed.playbackRequests, 0)

        if fromPersonalDirectory {
            tap(details.buttons["BackButton"])
            XCTAssertTrue(directory.waitForExistence(timeout: 8), "One Back returns to the same personal Playlists directory.")
            XCTAssertTrue(eveningQueue.waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons["Keep This List"].firstMatch.exists)
            XCTAssertFalse(repeated.firstMatch.exists)
            let returned = try await receipt()
            XCTAssertTrue(returned.confirmedEntries.isEmpty)
            XCTAssertEqual(returned.unexpectedWrites, 0)
            XCTAssertEqual(returned.playbackRequests, 0)
            tap(eveningQueue)
            XCTAssertTrue(details.waitForExistence(timeout: 8))
            XCTAssertTrue(repeated.firstMatch.waitForExistence(timeout: 8))
        }

        let action = app.buttons["detail.playlist.entry.actions." + second].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 6), "The exact playlist occurrence has its own management action in Details.")
        func chooseRemoval() {
            scrollTo(action, in: app)
            tap(action)
            tap(app.buttons["Remove from Playlist"].firstMatch)
        }

        chooseRemoval()
        let confirmation = app.staticTexts["Remove Twice Featured from Evening Queue?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 6))
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists {
            tap(cancel)
        } else {
            let dismissal = app.otherElements["PopoverDismissRegion"].firstMatch
            XCTAssertTrue(dismissal.waitForExistence(timeout: 5))
            dismissal.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.28)).tap()
        }
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 6))
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        let dismissed = try await receipt()
        XCTAssertTrue(dismissed.confirmedEntries.isEmpty)
        XCTAssertEqual(dismissed.unexpectedWrites, 0)
        XCTAssertEqual(repeated.count, 2)

        chooseRemoval()
        tap(app.buttons["Remove"].firstMatch)
        XCTAssertTrue(action.waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.buttons["detail.playlist.entry.actions." + first].firstMatch.exists)
        XCTAssertTrue(app.buttons["detail.playlist.entry.actions." + middle].firstMatch.exists)
        XCTAssertEqual(repeated.count, 1)
        tap(details.buttons["BackButton"])
        let ambiguousPlaylist = app.buttons["Repeated Media Queue"].firstMatch
        if fromPersonalDirectory {
            XCTAssertTrue(directory.waitForExistence(timeout: 8))
            scrollTo(ambiguousPlaylist, in: app)
        } else if !ambiguousPlaylist.isHittable {
            let shelfCard = app.buttons["Keep This List"].firstMatch
            scrollTo(shelfCard, in: app)
            shelfCard.swipeLeft()
        }
        tap(ambiguousPlaylist)
        scrollTo(repeated.firstMatch, in: app)
        XCTAssertTrue(repeated.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(repeated.count, 2)
        XCTAssertFalse(app.buttons["detail.playlist.entry.actions." + ambiguous].exists)
        XCTAssertTrue(app.buttons["detail.playlist.entry.actions." + ambiguousMiddle].firstMatch.exists)
        let removed = try await receipt()
        XCTAssertEqual(removed.confirmedEntries, [second])
        XCTAssertGreaterThanOrEqual(removed.ambiguousReads, 1)
        XCTAssertEqual(removed.unexpectedWrites, 0)
        XCTAssertEqual(removed.wrongViewerReads, 0)
        XCTAssertEqual(removed.playbackRequests, 0)
    }

    private struct PlaylistRemovalReceipt: Decodable {
        let directoryReads: Int
        let targetReads: Int
        let ambiguousReads: Int
        let confirmedEntries: [String]
        let unexpectedWrites: Int
        let wrongViewerReads: Int
        let playbackRequests: Int
        let staleReads: Int
        let changedStock: Bool
    }

    @MainActor
    func testStockJellyfinIPhoneImportsAndPublishesOnlyTheOwnedGlobalPeopleSort() async throws {
        struct Stock: Decodable {
            struct Credit: Decodable { let id: String; let name: String }
            let person: String
            let origin: String
            let library: String
            let authorized: [Credit]
        }
        struct Receipt: Decodable {
            let attempts: Int
            let published: Int
            let raced: Bool
            let lostReceipt: Bool
            let globalOrder: String?
            let localConsumer: String?
            let desktopConsumer: String?
            let tvOverride: String?
            let peerUnchanged: Bool
            let unrelatedPreserved: Bool
            let wrongScope: Int
            let unexpectedWrites: Int
            let writes: [String]
            let playback: [String]
        }
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_PEOPLE_SORT_SYNC_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USERNAME"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let configuration = env[prefix + "STOCK"] else {
            throw XCTSkip("Run with the installed Moonbase iPhone People sort fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(configuration.utf8))
        let byTitle = Dictionary(uniqueKeysWithValues: stock.authorized.map { ($0.name, $0.id) })
        continueAfterFailure = false
        let app = openStockBrowseLibraries(origin: address, username: username, password: password)
        defer { app.terminate() }

        func activate(_ element: XCUIElement) {
            scrollTo(element, in: app)
            tap(element)
        }
        func control(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func assertOrder(_ names: [String]) throws {
            let cards = try names.map { name in
                app.buttons["detail.person.credit." + (try XCTUnwrap(byTitle[name]))].firstMatch
            }
            for card in cards { XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription) }
            XCTAssertTrue(zip(cards, cards.dropFirst()).allSatisfy { left, right in left.frame.midX < right.frame.midX },
                          app.debugDescription)
        }
        let sortMenu = app.buttons["detail.person.creditSort"].firstMatch
        let syncMenu = app.buttons["detail.person.sortSync"].firstMatch
        let syncSheet = app.navigationBars["People Sort Sync"].firstMatch
        let importChoice = app.buttons["person-sort-sync.import"].firstMatch
        let publish = app.buttons["person-sort-sync.publish"].firstMatch
        let verify = app.buttons["person-sort-sync.verify"].firstMatch
        let publishAlert = app.alerts["Publish People Sort?"].firstMatch
        let error = app.alerts["Couldn’t Sync People Sort"].firstMatch
        func openSync() {
            activate(sortMenu)
            tap(syncMenu)
            XCTAssertTrue(syncSheet.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(importChoice.waitForExistence(timeout: 8), app.debugDescription)
        }
        func closeSync() {
            tap(syncSheet.buttons["Done"].firstMatch)
            XCTAssertTrue(syncSheet.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func reviewPublish() {
            tap(publish)
            XCTAssertTrue(publishAlert.waitForExistence(timeout: 8), app.debugDescription)
        }
        func dismissError() {
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            tap(error.buttons["OK"].firstMatch)
        }

        activate(app.buttons["catalog.library." + stock.library].firstMatch)
        activate(app.buttons["catalog.item." + stock.origin].firstMatch)
        activate(app.buttons["catalog.item." + stock.person].firstMatch)
        XCTAssertTrue(app.staticTexts["Morgan Reference"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        scrollTo(sortMenu, in: app)
        try assertOrder(["Amber Credits", "Brisk Credits", "Cinder Credits"])
        openSync()
        tap(importChoice)
        XCTAssertTrue(app.staticTexts["Moonbase has no shared People sort."].waitForExistence(timeout: 8), app.debugDescription)
        let missing = try await control()
        XCTAssertNil(missing.globalOrder)
        XCTAssertEqual(missing.attempts, 0)

        let incoming = try await control("incoming")
        XCTAssertEqual(incoming.globalOrder, "releaseDateDesc")
        XCTAssertEqual(incoming.localConsumer, "releaseDateDesc")
        XCTAssertEqual(incoming.tvOverride, "alphabetical")
        tap(importChoice)
        XCTAssertTrue(app.staticTexts["People sort imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        closeSync()
        try assertOrder(["Brisk Credits", "Cinder Credits", "Amber Credits"])
        activate(sortMenu)
        tap(app.buttons["Release Order (Ascending)"].firstMatch)
        try assertOrder(["Amber Credits", "Cinder Credits", "Brisk Credits"])

        openSync()
        reviewPublish()
        tap(publishAlert.buttons["Cancel"].firstMatch)
        let cancelled = try await control()
        XCTAssertEqual(cancelled.attempts, 0)
        reviewPublish()
        let changed = try await control("race")
        XCTAssertTrue(changed.raced)
        tap(publishAlert.buttons["Publish"].firstMatch)
        dismissError()
        XCTAssertFalse(verify.exists)
        let refused = try await control()
        XCTAssertEqual(refused.attempts, 0)
        XCTAssertEqual(refused.globalOrder, "releaseDateDesc")

        reviewPublish()
        tap(publishAlert.buttons["Publish"].firstMatch)
        dismissError()
        XCTAssertTrue(verify.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(publish.exists)
        let accepted = try await control()
        XCTAssertTrue(accepted.lostReceipt)
        XCTAssertEqual(accepted.attempts, 1)
        XCTAssertEqual(accepted.published, 1)
        tap(verify)
        XCTAssertTrue(app.staticTexts["People sort verified on Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(verify.exists)
        tap(publish)
        XCTAssertTrue(app.staticTexts["Moonbase People sort is already up to date."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(publishAlert.exists)
        let final = try await control()
        XCTAssertEqual(final.attempts, 1)
        XCTAssertEqual(final.published, 1)
        XCTAssertEqual(final.globalOrder, "releaseDateAsc")
        XCTAssertEqual(final.localConsumer, "releaseDateAsc")
        XCTAssertEqual(final.desktopConsumer, "releaseDateAsc")
        XCTAssertEqual(final.tvOverride, "alphabetical")
        XCTAssertTrue(final.peerUnchanged && final.unrelatedPreserved)
        XCTAssertEqual(final.wrongScope, 0)
        XCTAssertEqual(final.unexpectedWrites, 0)
        XCTAssertTrue(final.writes.isEmpty && final.playback.isEmpty)
        closeSync()
        try assertOrder(["Amber Credits", "Cinder Credits", "Brisk Credits"])
    }

    // The pinned Person filmography uses the exact locally credited Person and separate media sections.
    @MainActor
    func testStockJellyfinPersonFilmographyGroupsAndSortsExactAuthorizedCredits() async throws {
        struct Stock: Decodable {
            struct Credit: Decodable { let id: String; let name: String; let type: String; let roles: [String] }
            let person: String
            let other: String
            let origin: String
            let library: String
            let authorized: [Credit]
        }
        struct Receipt: Decodable {
            struct Page: Decodable { let query: [String: String]; let status: Int; let authorized: Bool }
            let filmography: [Page]
            let scopeReads: [String]
            let detailIDs: [String]
            let wrongScope: Int
            let writes: [String]
            let playback: [String]
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_PERSON_FILMOGRAPHY_URL"], let origin = URL(string: address),
              origin.host == "127.0.0.1", let username = env["MOONFIN_PERSON_FILMOGRAPHY_USERNAME"],
              let password = env["MOONFIN_PERSON_FILMOGRAPHY_PASSWORD"], let key = env["MOONFIN_PERSON_FILMOGRAPHY_KEY"],
              let configuration = env["MOONFIN_PERSON_FILMOGRAPHY_STOCK"] else {
            throw XCTSkip("Run the signed stock Jellyfin Person filmography integration.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(configuration.utf8))
        let byTitle = Dictionary(uniqueKeysWithValues: stock.authorized.map { ($0.name, $0) })
        continueAfterFailure = false
        let app = openStockBrowseLibraries(origin: address, username: username, password: password)
        defer { app.terminate() }

        func reveal(_ element: XCUIElement) {
            for _ in 0..<7 where !element.exists || !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
        }
        func activate(_ element: XCUIElement) {
            reveal(element)
            element.tap()
        }
        func card(_ title: String) throws -> XCUIElement {
            app.buttons["detail.person.credit." + (try XCTUnwrap(byTitle[title]?.id))].firstMatch
        }
        func choose(_ label: String, from menu: String) {
            activate(app.buttons[menu].firstMatch)
            let option = app.buttons[label].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            option.tap()
        }
        func order(_ names: [String]) throws {
            let cards = try names.map(card)
            for element in cards { XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription) }
            XCTAssertTrue(zip(cards, cards.dropFirst()).allSatisfy { left, right in left.frame.midX < right.frame.midX },
                          app.debugDescription)
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        activate(app.buttons["catalog.library." + stock.library].firstMatch)
        activate(app.buttons["catalog.item." + stock.origin].firstMatch)
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        activate(app.buttons["catalog.item." + stock.person].firstMatch)
        XCTAssertTrue(app.staticTexts["Morgan Reference"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        reveal(app.buttons["detail.person.creditType"].firstMatch)

        let alphabetical = ["Amber Credits", "Brisk Credits", "Cinder Credits"]
        try order(alphabetical)
        XCTAssertTrue(app.staticTexts["Archive Guide"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Other Role"].exists)
        XCTAssertFalse(app.buttons["Forbidden Credits"].exists)
        XCTAssertFalse(try card("Beacon Series").exists)
        let loaded = try await receipt()
        XCTAssertEqual(loaded.filmography.count, 1)
        XCTAssertEqual(loaded.scopeReads, ["person", "filmography"], "Require a fresh exact Person before its sole scoped page.")

        choose("Release Order (Descending)", from: "detail.person.creditSort")
        try order(["Brisk Credits", "Cinder Credits", "Amber Credits"])
        choose("Release Order (Ascending)", from: "detail.person.creditSort")
        try order(["Amber Credits", "Cinder Credits", "Brisk Credits"])

        choose("Series", from: "detail.person.creditType")
        XCTAssertTrue(try card("Beacon Series").waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Series Lead"].exists)
        XCTAssertFalse(try card("Amber Credits").exists)
        choose("Music Videos", from: "detail.person.creditType")
        XCTAssertTrue(try card("Echo Music Video").waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Lead Performer"].exists)
        choose("Guest Appearances", from: "detail.person.creditType")
        XCTAssertTrue(try card("Guest Visit Episode").waitForExistence(timeout: 8))
        XCTAssertFalse(try card("Regular Episode").exists)
        XCTAssertTrue(app.staticTexts["Episode Guest"].exists)
        try activate(card("Guest Visit Episode"))
        let plot = app.staticTexts["The exact episode Guest Visit Episode."].firstMatch
        XCTAssertTrue(plot.waitForExistence(timeout: 8), app.debugDescription)
        details.buttons["BackButton"].tap()
        XCTAssertTrue(app.staticTexts["Morgan Reference"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(try card("Guest Visit Episode").waitForExistence(timeout: 8))
        XCTAssertFalse(try card("Beacon Series").exists)
        choose("Movies", from: "detail.person.creditType")
        try order(["Amber Credits", "Cinder Credits", "Brisk Credits"])

        let final = try await receipt()
        let page = try XCTUnwrap(final.filmography.first)
        XCTAssertEqual(final.filmography.count, 1, "Sorting, changing category and Back reuse the current authorized snapshot.")
        XCTAssertEqual(final.scopeReads, loaded.scopeReads, "Back reuses the same verified Person and ordered results.")
        XCTAssertTrue(page.authorized)
        XCTAssertEqual(page.status, 200)
        XCTAssertEqual(page.query["personids"], stock.person)
        XCTAssertEqual(Set(page.query["includeitemtypes"]?.split(separator: ",").map(String.init) ?? []),
                       Set(["Movie", "Series", "MusicVideo", "Episode"]))
        XCTAssertEqual(page.query["sortby"], "PremiereDate")
        XCTAssertEqual(page.query["sortorder"], "Descending")
        XCTAssertEqual(page.query["limit"], "100")
        XCTAssertEqual(page.query["recursive"], "true")
        XCTAssertTrue(page.query["fields"]?.split(separator: ",").contains("People") == true)
        XCTAssertTrue(final.detailIDs.contains(stock.person))
        XCTAssertTrue(final.detailIDs.contains(try XCTUnwrap(byTitle["Guest Visit Episode"]?.id)))
        XCTAssertFalse(final.detailIDs.contains(stock.other))
        XCTAssertEqual(final.wrongScope, 0)
        XCTAssertTrue(final.writes.isEmpty)
        XCTAssertTrue(final.playback.isEmpty)
    }

    @MainActor
    private func openStockBrowseLibraries(origin: String, username: String, password: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-startupAccountBehavior", "chooseEveryTime", "-mergeOpenServerLibraries", "NO"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], origin), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<8 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<8 where !signIn.isHittable { app.swipeUp() }
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 2) {
            for _ in 0..<3 where skipPasswordSave.exists {
                skipPasswordSave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if skipPasswordSave.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertTrue(skipPasswordSave.waitForNonExistence(timeout: 5))
        }
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 8))
        let libraryBar = app.navigationBars["Libraries"]
        for _ in 0..<3 where !libraryBar.exists {
            libraries.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if libraryBar.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraryBar.exists, app.debugDescription)
        return app
    }

    private struct FolderBrowseReceipt: Decodable {
        struct Page: Decodable {
            let parent: String
            let recursive: String
            let startindex: String
            let limit: String
            let sortby: String
            let sortorder: String
            let includeitemtypes: String
            let excludeitemtypes: String
            let collapseboxsetitems: String
        }

        let pages: [Page]
        let wrongViewer: Int
        let serverSearches: Int
    }

    private struct BrowseSearchReceipt: Decodable {
        struct Page: Decodable {
            let offset: Int
            let limit: Int
            let sort: String
            let direction: String
        }

        let pages: [Page]
        let heldPages: Int
        let outsidePages: Int
        let serverSearches: Int
        let wrongViewer: Int
    }

    @MainActor
    func testGamesCategoryUsesTheActiveAccountDuringFederatedSearch() throws {
        let app = try launchWithTwoOpenServers()
        openSearch(in: app)
        tap(app.buttons["catalog.search.scope"])
        tap(app.buttons["All Open Servers"])
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Arcade Needle")
        XCTAssertTrue(app.buttons["Alpha Arcade Film"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.buttons["Beta Arcade Film"].exists)

        let game = app.buttons["catalog.search.game.beta-arcade.shared"]
        XCTAssertTrue(game.waitForExistence(timeout: 12), app.debugDescription)
        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        tap(categories)
        tap(app.buttons["Games"])
        XCTAssertTrue(game.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.search.game.alpha-arcade.shared"].exists)
        XCTAssertFalse(app.buttons["Alpha Arcade Film"].exists)
        tap(game)
        XCTAssertTrue(app.staticTexts["Beta authenticated game detail"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Alpha game detail"].exists)
    }

    @MainActor
    func testClassicAndPremiereKeepAuthenticatedPersonalRatingAvailable() throws {
        try verifyAuthenticatedRating(in: [("classic", "Classic"), ("premiere", "Premiere")], showsExtras: false)
    }

    @MainActor
    func testModernAndFrostKeepAuthenticatedRatingsFavoritesAndExtras() throws {
        try verifyAuthenticatedRating(in: [("modern", "Modern"), ("frost", "Frost")], showsExtras: true)
    }

    // Flutter QuickLookFrame recomputes its placement without opening another title route.
    @MainActor
    func testStockJellyfinIPadSearchMovieQuickLookAdaptsAcrossRotation() async throws {
        let env = ProcessInfo.processInfo.environment
        let profile = "MOONFIN_IPAD_SEARCH_QUICK_LOOK_"
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let rawURL = env[profile + "URL"], let url = URL(string: rawURL), url.host() == "127.0.0.1",
              let key = env[profile + "KEY"], let raw = env[profile + "STOCK"],
              let username = env[profile + "USERNAME"], let password = env[profile + "PASSWORD"] else {
            throw XCTSkip("Run the stock Jellyfin Search Quick Look fixture on the dedicated iPad.")
        }
        struct Stock: Decodable {
            let term: String
            let movie: String
            let series: String
            let synopsis: String
        }
        struct Receipt: Decodable {
            let exactTitleAnswers: Int
            let details: [String]
            let unexpectedWrites: [String]
            let invalid: [String]
            let playbackRequests: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        device.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 12), .completed, app.debugDescription, file: file, line: line)
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func record(_ label: String, panel: XCUIElement) {
            let text = "\(label) app: \(app.frame), panel: \(panel.frame)"
            print(text)
            let attachment = XCTAttachment(string: text)
            attachment.name = label
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        for (field, value) in [(app.textFields["login.address"], rawURL), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            scrollTo(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        scrollTo(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.textFields["login.address"].waitForNonExistence(timeout: 12))
        let notNow = app.sheets["Save Password?"].buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) { tap(notNow) }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        tap(app.cells["gearshape"].firstMatch)
        let style = app.descendants(matching: .any)["settings.detailStyle"].firstMatch
        scrollTo(style, in: app)
        tap(style)
        let quickLookStyle = app.buttons["settings.detailStyle.style.quickLook"]
        scrollTo(quickLookStyle, in: app)
        tap(quickLookStyle)
        tap(app.cells["magnifyingglass"].firstMatch)
        let searchBar = app.navigationBars["Search"]
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText(stock.term)
        let result = app.buttons["catalog.item." + stock.movie].firstMatch
        let otherResult = app.buttons["catalog.item." + stock.series].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(otherResult.waitForExistence(timeout: 10), app.debugDescription)
        dismissSearchKeyboard(in: app)
        tapSearchCategory("Movies", in: app)
        let category = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        XCTAssertEqual(category.value as? String, "Movies")
        XCTAssertFalse(otherResult.exists)
        let before = try await receipt()
        XCTAssertGreaterThan(before.exactTitleAnswers, 0)

        let drawer = app.descendants(matching: .any)["detail.quickLook.drawer"].firstMatch
        let sheet = app.descendants(matching: .any)["detail.quickLook.sheet"].firstMatch
        let synopsis = app.staticTexts[stock.synopsis].firstMatch
        let full = app.buttons["detail.quickLook.fullDetails"].firstMatch
        let details = app.navigationBars["Details"]
        tap(result)
        until { drawer.exists && full.isHittable && synopsis.exists }
        XCTAssertFalse(sheet.exists || details.exists || result.isHittable)
        XCTAssertEqual(drawer.frame.maxX, app.frame.maxX, accuracy: 2)
        XCTAssertEqual(drawer.frame.width, min(620, max(420, app.frame.width * 0.5)), accuracy: 2)
        record("IPad Quick Look landscape", panel: drawer)

        device.orientation = .portrait
        until { app.frame.width < app.frame.height && sheet.exists && !drawer.exists && full.isHittable && synopsis.exists }
        XCTAssertFalse(details.exists || result.isHittable)
        record("IPad Quick Look portrait", panel: sheet)
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && drawer.exists && !sheet.exists && full.isHittable && synopsis.exists }
        XCTAssertFalse(details.exists || result.isHittable)
        XCTAssertEqual(drawer.frame.maxX, app.frame.maxX, accuracy: 2)
        record("IPad Quick Look landscape restored", panel: drawer)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.55)).tap()
        until { !drawer.exists && result.isHittable && searchBar.exists }
        XCTAssertEqual(field.value as? String, stock.term)
        XCTAssertEqual(category.value as? String, "Movies")
        XCTAssertFalse(otherResult.exists)

        tap(result)
        until { drawer.exists && synopsis.exists }
        device.orientation = .portrait
        until { app.frame.width < app.frame.height && sheet.exists && !drawer.exists && full.isHittable && synopsis.exists }
        tap(full)
        until { details.exists && !sheet.exists && !drawer.exists }
        XCTAssertTrue(app.staticTexts["Quartz Aperture"].exists || synopsis.exists)
        tap(details.buttons["BackButton"].firstMatch)
        until { searchBar.exists && result.exists && !sheet.exists && !drawer.exists }
        XCTAssertEqual(field.value as? String, stock.term)
        XCTAssertEqual(category.value as? String, "Movies")
        XCTAssertFalse(otherResult.exists)

        let final = try await receipt()
        let opened = final.details.dropFirst(before.details.count)
        XCTAssertFalse(opened.isEmpty)
        XCTAssertEqual(Set(opened), [stock.movie])
        XCTAssertTrue(final.invalid.isEmpty)
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
        XCTAssertTrue(final.playbackRequests.isEmpty)
    }

    // The pinned QuickLookFrame recomputes its placement for Series and Episode Details too.
    @MainActor
    func testStockJellyfinIPadSearchTVTitleQuickLookAdaptsAcrossRotation() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_IPAD_SEARCH_QUICK_LOOK_"
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let rawURL = environment[prefix + "URL"], let url = URL(string: rawURL), url.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"], let raw = environment[prefix + "STOCK"],
              let username = environment[prefix + "USERNAME"], let password = environment[prefix + "PASSWORD"] else {
            throw XCTSkip("Run the stock Jellyfin Series and Episode Quick Look fixture on the dedicated iPad.")
        }
        struct Stock: Decodable {
            let term: String
            let movie: String
            let series: String
            let episode: String?
            let season: String?
            let seriesTitle: String?
            let episodeTitle: String?
        }
        struct Receipt: Decodable {
            let exactTitleAnswers: Int
            let details: [String]
            let unexpectedWrites: [String]
            let invalid: [String]
            let playbackRequests: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        guard let episode = stock.episode, let season = stock.season,
              let seriesTitle = stock.seriesTitle, let episodeTitle = stock.episodeTitle else {
            throw XCTSkip("Select the --ipad-tv-quick-look fixture mode.")
        }
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        device.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 12), .completed, app.debugDescription, file: file, line: line)
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], rawURL), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            scrollTo(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        scrollTo(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.textFields["login.address"].waitForNonExistence(timeout: 12), app.debugDescription)
        let notNow = app.sheets["Save Password?"].buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) { tap(notNow) }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        tap(app.cells["gearshape"].firstMatch)
        let style = app.descendants(matching: .any)["settings.detailStyle"].firstMatch
        scrollTo(style, in: app)
        tap(style)
        let quickLookStyle = app.buttons["settings.detailStyle.style.quickLook"]
        scrollTo(quickLookStyle, in: app)
        tap(quickLookStyle)
        tap(app.cells["magnifyingglass"].firstMatch)
        let search = app.navigationBars["Search"]
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText(stock.term)

        let series = app.buttons["catalog.item." + stock.series].firstMatch
        let leaf = app.buttons["catalog.item." + episode].firstMatch
        let movie = app.buttons["catalog.item." + stock.movie].firstMatch
        until { series.exists && leaf.exists && movie.exists }
        dismissSearchKeyboard(in: app)
        let before = try await receipt()
        XCTAssertGreaterThan(before.exactTitleAnswers, 0)
        let category = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        let drawer = app.descendants(matching: .any)["detail.quickLook.drawer"].firstMatch
        let sheet = app.descendants(matching: .any)["detail.quickLook.sheet"].firstMatch
        let close = app.buttons["detail.quickLook.close"].firstMatch
        let full = app.buttons["detail.quickLook.fullDetails"].firstMatch
        let details = app.navigationBars["Details"].firstMatch

        func expectSearch(_ result: XCUIElement, category expected: String) {
            until { search.exists && result.isHittable && !sheet.exists && !drawer.exists && !details.exists }
            XCTAssertEqual(field.value as? String, stock.term)
            XCTAssertEqual(category.value as? String, expected)
            XCTAssertFalse(movie.exists, "The same category must also omit the unrelated movie.")
        }
        func expectPreview(_ result: XCUIElement, title: String, wide: Bool) {
            let panel = wide ? drawer : sheet
            let other = wide ? sheet : drawer
            until {
                (wide ? app.frame.width > app.frame.height : app.frame.width < app.frame.height)
                    && panel.exists && !other.exists && full.isHittable && close.isHittable
                    && panel.staticTexts[title].firstMatch.exists
            }
            XCTAssertFalse(details.exists || result.isHittable)
            if wide {
                XCTAssertEqual(panel.frame.maxX, app.frame.maxX, accuracy: 2)
                XCTAssertEqual(panel.frame.width, min(620, max(420, app.frame.width * 0.5)), accuracy: 2)
            }
            print("iPad Quick Look \(title) \(wide ? "drawer" : "sheet") app \(app.frame) panel \(panel.frame)")
        }
        func openDetails(_ result: XCUIElement, title: String, category selected: String) {
            tap(full)
            until { details.exists && !sheet.exists && !drawer.exists && app.staticTexts[title].firstMatch.exists }
            tap(details.buttons["BackButton"].firstMatch)
            expectSearch(result, category: selected)
        }

        tapSearchCategory("TV Shows", in: app)
        expectSearch(series, category: "TV Shows")
        XCTAssertFalse(leaf.exists)
        tap(series)
        expectPreview(series, title: seriesTitle, wide: true)
        device.orientation = .portrait
        expectPreview(series, title: seriesTitle, wide: false)
        tap(close)
        expectSearch(series, category: "TV Shows")
        tap(series)
        expectPreview(series, title: seriesTitle, wide: false)
        device.orientation = .landscapeLeft
        expectPreview(series, title: seriesTitle, wide: true)
        openDetails(series, title: seriesTitle, category: "TV Shows")
        XCTAssertFalse(leaf.exists)

        tapSearchCategory("Episodes", in: app)
        expectSearch(leaf, category: "Episodes")
        XCTAssertFalse(series.exists)
        device.orientation = .portrait
        until { app.frame.width < app.frame.height && leaf.isHittable }
        tap(leaf)
        expectPreview(leaf, title: episodeTitle, wide: false)
        device.orientation = .landscapeLeft
        expectPreview(leaf, title: episodeTitle, wide: true)
        tap(close)
        expectSearch(leaf, category: "Episodes")
        tap(leaf)
        expectPreview(leaf, title: episodeTitle, wide: true)
        device.orientation = .portrait
        expectPreview(leaf, title: episodeTitle, wide: false)
        openDetails(leaf, title: episodeTitle, category: "Episodes")
        XCTAssertFalse(series.exists)

        let final = try await receipt()
        let IDs = Set(final.details.dropFirst(before.details.count))
        XCTAssertTrue(IDs.contains(stock.series) && IDs.contains(episode))
        XCTAssertTrue(IDs.isSubset(of: [stock.series, episode, season]))
        XCTAssertTrue(final.invalid.isEmpty)
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
        XCTAssertTrue(final.playbackRequests.isEmpty)
    }

    @MainActor
    func testSpotlightAndQuickLookKeepAuthenticatedRatingsAndFavorites() throws {
        try verifyAuthenticatedRating(in: [("spotlight", "Spotlight"), ("quickLook", "Quick Look")], showsExtras: true)
    }

    @MainActor
    private func verifyAuthenticatedRating(in styles: [(id: String, name: String)], showsExtras: Bool) throws {
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)

        for (style, name) in styles {
            let settings = app.tabBars.buttons["Settings"]
            for _ in 0..<4 where !settings.isHittable { app.swipeDown() }
            tap(settings)
            let choice = app.buttons["settings.detailStyle.style.\(style)"]
            if !choice.exists {
                let setting = app.descendants(matching: .any)["settings.detailStyle"].firstMatch
                for _ in 0..<8 where !setting.isHittable { app.swipeUp() }
                tap(setting)
            }
            tap(choice)

            tap(app.tabBars.buttons["Search"])
            let detail = app.descendants(matching: .any)["detail.style.\(style)"].firstMatch
            let field = app.searchFields.firstMatch
            tap(field)
            if (field.value as? String) != "Alien" { field.typeText("Alien") }
            tap(app.buttons["Scope Alien"])
            XCTAssertTrue(detail.waitForExistence(timeout: 10), name)
            let rating = app.buttons["detail.personal-rating"]
            for _ in 0..<5 where !rating.isHittable { app.swipeUp() }
            if style == styles.first?.id {
                tap(rating)
                tap(app.buttons["Like"])
                XCTAssertEqual(rating.value as? String, "Liked")
            } else {
                XCTAssertEqual(rating.value as? String, "Liked")
                tap(rating)
                tap(app.buttons["Clear Rating"])
                XCTAssertEqual(rating.value as? String, "Unrated")
            }
            XCTAssertEqual(app.buttons["detail.favorite"].label, "Remove from Favorites")
            if showsExtras && style == "spotlight" {
                let extras = app.buttons["detail.spotlight.card.extras"]
                for _ in 0..<5 where !extras.isHittable { app.swipeUp() }
                tap(extras)
                XCTAssertTrue(app.buttons["Authenticated Making Of"].waitForExistence(timeout: 10))
                tap(app.buttons["detail.spotlight.close"])
            } else if showsExtras && style != "quickLook" {
                let extras = app.buttons["detail.tabs.extras"]
                for _ in 0..<5 where !extras.isHittable { app.swipeUp() }
                tap(extras)
                XCTAssertTrue(extras.isSelected)
                XCTAssertTrue(app.buttons["Authenticated Making Of"].waitForExistence(timeout: 10))
            }
            if style == styles.first?.id {
                tap(app.navigationBars["Details"].buttons.firstMatch)
                let keyboard = app.keyboards.firstMatch
                if keyboard.exists {
                    let cancelSearch = app.buttons["Cancel"].firstMatch
                    if cancelSearch.isHittable { cancelSearch.tap() }
                    else { tap(keyboard.buttons["Search"]) }
                    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), app.debugDescription)
                }
            }
        }
    }

    @MainActor
    func testPersonalRatingKeepsFavoritesAndRollsBackARejectedChange() throws {
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alien")
        tap(app.buttons["Scope Alien"])
        let rate = app.buttons["detail.personal-rating"]
        for _ in 0..<4 where !rate.isHittable { app.swipeUp() }
        tap(rate)
        tap(app.buttons["Like"])
        XCTAssertTrue(rate.waitForExistence(timeout: 10))
        XCTAssertEqual(rate.value as? String, "Liked")
        XCTAssertEqual(app.buttons["detail.favorite"].label, "Remove from Favorites")

        tap(rate)
        tap(app.buttons["Dislike"])
        XCTAssertTrue(app.staticTexts["Couldn’t Save Rating"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["OK"])
        tap(app.buttons["Done"])
        XCTAssertEqual(rate.value as? String, "Liked")

        tap(rate)
        tap(app.buttons["Clear Rating"])
        XCTAssertTrue(rate.waitForExistence(timeout: 10))
        XCTAssertEqual(rate.value as? String, "Unrated")
        XCTAssertEqual(app.buttons["detail.favorite"].label, "Remove from Favorites")
    }

    @MainActor
    func testTitleDetailFindsAuthenticatedTrailerAndKeepsExistingServerTrailer() throws {
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alien")
        tap(app.buttons["Scope Alien"])
        let chooser = app.buttons["detail.trailer-chooser"]
        for _ in 0..<4 where !chooser.isHittable { app.swipeUp() }
        tap(chooser)
        XCTAssertTrue(app.buttons["Online Trailer"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["Done"])
        tap(app.navigationBars["Details"].buttons.firstMatch)

        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Alien".count) + "Linked")
        tap(app.buttons["Linked Feature"])
        for _ in 0..<4 where !chooser.isHittable { app.swipeUp() }
        tap(chooser)
        XCTAssertTrue(app.buttons["Server Preview"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Online Trailer"].exists)
    }

    // lib/ui/widgets/merged_copy_picker.dart presents per-server media and activity before opening a copy.
    @MainActor
    func testStockIPhoneJellyfinSearchCopyPickerShowsExactAuthorizedMetadata() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_LINKED_SEARCH_"
        guard let origin = environment[prefix + "ORIGIN_URL"].flatMap(URL.init(string:)), origin.host() == "127.0.0.1",
              let owner = environment[prefix + "OWNER_URL"].flatMap(URL.init(string:)), owner.host() == "127.0.0.1",
              origin.port != owner.port, let key = environment[prefix + "KEY"],
              let originPassword = environment[prefix + "ORIGIN_PASSWORD"], let ownerPassword = environment[prefix + "OWNER_PASSWORD"],
              let raw = environment[prefix + "COPY_FACTS"] else {
            throw XCTSkip("Run the two ordinary stock Jellyfin Search copy-metadata fixtures.")
        }
        struct Fact: Decodable {
            let item: String
            let watched: Bool
            let percentage: Int?
            let video: String?
            let audio: String?
            let size: Int64?
        }
        struct Receipt: Decodable {
            struct Preview: Decodable, Equatable {
                let item: String
                let fields: String
                let status: Int
            }
            let previews: [Preview]
            let details: [String]
            let heldPreviews: Int
            let wrongViewer: Int
            let writes: Int
            let playback: Int
        }
        let facts = try JSONDecoder().decode([String: [String: Fact]].self, from: Data(raw.utf8))
        let originMovie = try XCTUnwrap(facts["origin"]?["Movie"])
        let ownerMovie = try XCTUnwrap(facts["owner"]?["Movie"])
        let originSeries = try XCTUnwrap(facts["origin"]?["Series"])
        let ownerSeries = try XCTUnwrap(facts["owner"]?["Series"])

        func request(_ server: URL, action: String = "state") async throws -> Data {
            var request = URLRequest(url: server.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, action == "state" ? 200 : 204)
            return data
        }
        func receipt(_ server: URL) async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: request(server))
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "YES", "-searchOtherOpenServers", "YES"]
        app.launch()
        defer { app.terminate() }

        func openTab(_ name: String) {
            let passwordPrompt = app.sheets["Save Password?"].buttons["Not Now"]
            if passwordPrompt.waitForExistence(timeout: 5) {
                passwordPrompt.tap()
                XCTAssertTrue(passwordPrompt.waitForNonExistence(timeout: 8), app.debugDescription)
            }
            let button = tab(name, in: app)
            let bar = app.navigationBars[name]
            for _ in 0..<4 where !button.isHittable { app.swipeDown() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !bar.waitForExistence(timeout: 3) {
                XCUIDevice.shared.press(.home)
                app.activate()
                tap(button)
            }
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        }

        signIn(on: owner, with: app, password: ownerPassword)
        openTab("Settings")
        let accounts = app.buttons["Switch or Add Account"]
        scrollTo(accounts, in: app)
        tap(accounts)
        signIn(on: origin, with: app, password: originPassword)
        openTab("Search")
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Orbit\n")
        let movie = app.buttons["Orbit Movie Here"]
        let series = app.buttons["Orbit Series Here"]
        let chooser = app.navigationBars["Select Server"]
        let originChoice = app.buttons["Open on Origin Search"]
        let ownerChoice = app.buttons["Open on Owner Search"]
        let details = app.navigationBars["Details"]
        func show(_ card: XCUIElement) {
            tap(card)
            XCTAssertTrue(chooser.waitForExistence(timeout: 8), app.debugDescription)
        }
        func close() {
            tap(chooser.buttons["Cancel"])
            XCTAssertTrue(chooser.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func formattedSize(_ bytes: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        func expectInfo(_ row: XCUIElement, _ expected: [String], excluding exclusions: [String] = []) {
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard row.exists, let value = row.value as? String else { return false }
                return expected.allSatisfy(value.contains) && !exclusions.contains(where: value.contains)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 9), .completed, app.debugDescription)
        }
        let originVideo = try XCTUnwrap(originMovie.video)
        let originAudio = try XCTUnwrap(originMovie.audio)
        let originSize = try XCTUnwrap(originMovie.size)
        let ownerVideo = try XCTUnwrap(ownerMovie.video)
        let ownerAudio = try XCTUnwrap(ownerMovie.audio)
        let ownerSize = try XCTUnwrap(ownerMovie.size)
        let ownerProgress = try XCTUnwrap(ownerMovie.percentage)

        tapSearchCategory("Movies", in: app)
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        let initialOrigin = try await receipt(origin)
        let initialOwner = try await receipt(owner)
        XCTAssertTrue(initialOrigin.previews.isEmpty && initialOwner.previews.isEmpty)
        show(movie)
        expectInfo(originChoice, [originVideo, originAudio, formattedSize(originSize), "Watched"], excluding: [ownerAudio])
        expectInfo(ownerChoice, [ownerVideo, ownerAudio, formattedSize(ownerSize), "\(ownerProgress)%", "Completed"], excluding: [originAudio])
        let firstOrigin = try await receipt(origin)
        let firstOwner = try await receipt(owner)
        XCTAssertTrue(firstOrigin.details.isEmpty && firstOwner.details.isEmpty)
        XCTAssertEqual(firstOrigin.previews, [.init(item: originMovie.item, fields: "MediaSources", status: 200)])
        XCTAssertEqual(firstOwner.previews, [.init(item: ownerMovie.item, fields: "MediaSources", status: 200)])
        close()

        show(movie)
        var held = try await receipt(owner)
        let deadline = ContinuousClock.now + .seconds(7)
        while held.heldPreviews == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(125))
            held = try await receipt(owner)
        }
        XCTAssertEqual(held.heldPreviews, 1)
        close()
        tapSearchCategory("TV Shows", in: app)
        show(series)
        _ = try await request(owner, action: "release-preview")
        expectInfo(ownerChoice, ["Watched"], excluding: [ownerVideo, ownerAudio, "Completed"])
        let seriesOrigin = try await receipt(origin)
        let seriesOwner = try await receipt(owner)
        XCTAssertTrue(seriesOrigin.previews.contains(.init(item: originSeries.item, fields: "MediaSources", status: 200)))
        XCTAssertTrue(seriesOwner.previews.contains(.init(item: ownerSeries.item, fields: "MediaSources", status: 200)))
        let originSeriesValue = originChoice.value as? String ?? ""
        XCTAssertFalse(originSeriesValue.contains(originVideo) || originSeriesValue.contains(originAudio) || originSeriesValue.contains("Watched"))
        XCTAssertTrue(seriesOrigin.details.isEmpty && seriesOwner.details.isEmpty)

        tap(ownerChoice)
        XCTAssertTrue(chooser.waitForNonExistence(timeout: 8), app.debugDescription)
        let gate = app.buttons["Open on Owner Search"]
        XCTAssertTrue(gate.waitForExistence(timeout: 8), app.debugDescription)
        let dismiss = app.otherElements["PopoverDismissRegion"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 8), app.debugDescription)
        dismiss.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.48)).tap()
        XCTAssertTrue(gate.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(series.exists && !details.exists)
        let declined = try await receipt(owner)
        XCTAssertTrue(declined.details.isEmpty)

        tapSearchCategory("Movies", in: app)
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await request(owner, action: "revoke-movies")
        show(movie)
        expectInfo(originChoice, [originVideo, originAudio, "Watched"])
        expectInfo(ownerChoice, ["Unavailable"], excluding: [ownerVideo, ownerAudio, "Completed"])
        let refused = try await receipt(owner)
        XCTAssertTrue(refused.previews.contains(.init(item: ownerMovie.item, fields: "MediaSources", status: 404)))
        XCTAssertTrue(refused.details.isEmpty)
        tap(originChoice)
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Orbit Movie Here"].exists)
        tap(details.buttons["BackButton"])
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(field.value as? String, "Orbit")
        let endedOrigin = try await receipt(origin)
        let endedOwner = try await receipt(owner)
        XCTAssertEqual(Set(endedOrigin.details), [originMovie.item])
        XCTAssertTrue(endedOwner.details.isEmpty)
        for state in [endedOrigin, endedOwner] {
            XCTAssertEqual(state.wrongViewer, 0)
            XCTAssertEqual(state.playback, 0)
            XCTAssertEqual(state.writes, 0)
        }
    }

    // The pinned global Search folds exact title copies only when its merged Library preference is active.
    @MainActor
    func testStockIPhoneJellyfinSearchChoosesOneExactMergedMovieOrSeriesCopy() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_LINKED_SEARCH_"
        guard let here = fixture[prefix + "ORIGIN_URL"].flatMap(URL.init(string:)), here.host() == "127.0.0.1",
              let there = fixture[prefix + "OWNER_URL"].flatMap(URL.init(string:)), there.host() == "127.0.0.1",
              let herePassword = fixture[prefix + "ORIGIN_PASSWORD"], let therePassword = fixture[prefix + "OWNER_PASSWORD"],
              let key = fixture[prefix + "KEY"], let movieID = fixture[prefix + "MOVIE"], let seriesID = fixture[prefix + "SERIES"] else {
            throw XCTSkip("Run with two disposable ordinary stock Jellyfin Search profiles.")
        }

        struct Receipt: Decodable {
            struct Search: Decodable, Equatable {
                let term: String
                let parent: String?
                let fields: [String]
            }
            let searches: [Search]
            let details: [String]
            let wrongViewer: Int
            let writes: Int
            let playback: Int
        }
        func receipt(_ server: URL) async throws -> Receipt {
            var request = URLRequest(url: server.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = launchChooser()
        defer { app.terminate() }
        signIn(on: there, with: app, password: therePassword)
        func openTab(_ name: String) {
            let button = tab(name, in: app)
            let bar = app.navigationBars[name]
            for _ in 0..<4 where !button.isHittable { app.swipeDown() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !bar.waitForExistence(timeout: 3) {
                XCUIDevice.shared.press(.home)
                app.activate()
                tap(button)
            }
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        }
        openTab("Settings")
        let switchAccount = app.buttons["Switch or Add Account"]
        scrollTo(switchAccount, in: app)
        tap(switchAccount)
        signIn(on: here, with: app, password: herePassword)

        func card(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        }
        let field = app.searchFields.firstMatch
        let scope = app.buttons["catalog.search.scope"]
        let category = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        let details = app.navigationBars["Details"]
        let chooser = app.navigationBars["Select Server"]
        let hereChoice = app.buttons["Open on Origin Search"]
        let thereChoice = app.buttons["Open on Owner Search"]
        let term = "Orbit"

        func enterQuery() {
            if field.value as? String != term {
                tap(field)
                field.typeText(term + "\n")
            }
        }
        func closeSearchEditor() {
            let close = app.navigationBars["Search"].buttons["Close"]
            if close.exists {
                tap(close)
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            }
        }
        func selectScope(_ title: String) {
            // The active iPhone Search editor replaces the navigation toolbar.
            closeSearchEditor()
            XCTAssertTrue(scope.waitForExistence(timeout: 8), app.debugDescription)
            tap(scope)
            tap(app.buttons[title].firstMatch)
            enterQuery()
        }
        func selectCategory(_ title: String) {
            tap(category)
            tap(app.buttons[title].firstMatch)
        }

        openTab("Search")
        enterQuery()
        XCTAssertTrue(card("Orbit Movie Here").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(card("Orbit Movie There").exists)
        selectScope("All Open Servers")
        XCTAssertTrue(card("Orbit Movie There").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(card("Orbit Movie Here").exists)
        selectScope("Current Server")
        XCTAssertTrue(card("Orbit Movie There").waitForNonExistence(timeout: 10), app.debugDescription)
        let unmergedOwner = try await receipt(there)
        XCTAssertTrue(unmergedOwner.searches.contains { $0.term == term && !$0.fields.contains("ProviderIds") })

        closeSearchEditor()
        openTab("Libraries")
        tap(app.buttons["catalog.libraries.scope"])
        tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        openTab("Search")
        enterQuery()
        XCTAssertTrue(card("Orbit Movie Here").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(card("Orbit Movie There").exists)
        selectScope("All Open Servers")
        selectCategory("Movies")
        let pair = card("Orbit Movie Here")
        XCTAssertTrue(pair.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(card("Orbit Movie There").exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Orbit Same Name")).count, 2)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Orbit No Catalog Match G71")).count, 2)
        XCTAssertFalse(card("Orbit Denied").exists)

        let initialHere = try await receipt(here)
        let initialThere = try await receipt(there)
        for state in [initialHere, initialThere] {
            XCTAssertTrue(state.searches.contains { $0.term == term && $0.parent == nil && $0.fields.contains("ProviderIds") })
        }
        tap(pair)
        XCTAssertTrue(chooser.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hereChoice.exists && thereChoice.exists)
        tap(chooser.buttons["Cancel"])
        XCTAssertTrue(chooser.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(pair.exists)
        let canceledHere = try await receipt(here)
        let canceledThere = try await receipt(there)
        XCTAssertEqual(canceledHere.details, initialHere.details)
        XCTAssertEqual(canceledThere.details, initialThere.details)

        tap(pair)
        tap(hereChoice)
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Orbit Movie Here"].exists)
        XCTAssertFalse(app.staticTexts["Orbit Movie There"].exists)
        tap(details.buttons["BackButton"])
        XCTAssertTrue(pair.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(field.value as? String, term)
        XCTAssertEqual(category.value as? String, "Movies")
        let afterLocal = try await receipt(here)
        let stillOwner = try await receipt(there)
        XCTAssertEqual(Set(afterLocal.details), [movieID])
        XCTAssertEqual(stillOwner.details, canceledThere.details)
        // Search may refresh on reappearance. Any refresh must preserve the exact authorized query.
        for (current, before) in [(afterLocal, initialHere), (stillOwner, initialThere)] {
            XCTAssertTrue(current.searches.starts(with: before.searches))
            let refreshed = current.searches.dropFirst(before.searches.count)
            XCTAssertLessThanOrEqual(refreshed.count, 1)
            XCTAssertTrue(refreshed.allSatisfy { $0 == before.searches.last })
        }

        selectCategory("TV Shows")
        let series = card("Orbit Series Here")
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card("Orbit Series There").exists)
        tap(series)
        tap(thereChoice)
        XCTAssertTrue(chooser.waitForNonExistence(timeout: 8), app.debugDescription)
        let confirmation = app.buttons["Open on Owner Search"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let dismissPopup = app.otherElements["PopoverDismissRegion"]
        XCTAssertTrue(dismissPopup.waitForExistence(timeout: 8), app.debugDescription)
        dismissPopup.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        let declined = try await receipt(there)
        XCTAssertEqual(declined.details, canceledThere.details)
        XCTAssertFalse(details.exists)

        tap(series)
        tap(thereChoice)
        XCTAssertTrue(chooser.waitForNonExistence(timeout: 8), app.debugDescription)
        tap(confirmation)
        XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Orbit Series There"].exists)
        XCTAssertFalse(app.staticTexts["Orbit Series Here"].exists)
        let endedHere = try await receipt(here)
        let endedThere = try await receipt(there)
        XCTAssertEqual(Set(endedHere.details), [movieID])
        XCTAssertEqual(Set(endedThere.details), [seriesID])
        for state in [endedHere, endedThere] {
            XCTAssertEqual(state.wrongViewer, 0)
            XCTAssertEqual(state.writes, 0)
            XCTAssertEqual(state.playback, 0)
        }
    }

    // The pinned merged browse groupings operate on the same authorized, deduplicated result set as flat browse.
    @MainActor
    func testStockIPhoneLinkedJellyfinGroupsMoviesAndSeriesByTheOwningProfile() async throws {
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_LINKED_GROUPS_"
        guard let originAddress = fixture[prefix + "ORIGIN_URL"], let origin = URL(string: originAddress), origin.host() == "127.0.0.1",
              let ownerAddress = fixture[prefix + "OWNER_URL"], let owner = URL(string: ownerAddress), owner.host() == "127.0.0.1",
              let originPassword = fixture[prefix + "ORIGIN_PASSWORD"], let ownerPassword = fixture[prefix + "OWNER_PASSWORD"],
              let key = fixture[prefix + "KEY"] else {
            throw XCTSkip("Run the disposable linked Jellyfin Movie and Series grouping fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable, Equatable {
                let kind: String
                let offset: Int
                let authorized: Bool
                let fields: String
                let recursive: String
                let type: String
            }
            let pages: [Page]
            let disallowed: Int
            let transport: Int
            let writes: Int
        }
        func receipt(_ server: URL) async throws -> Receipt {
            var request = URLRequest(url: server.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func loadedBothCursors(_ kind: String) async throws {
            let deadline = ContinuousClock.now + .seconds(18)
            for server in [origin, owner] {
                var state = try await receipt(server)
                while !state.pages.contains(where: { $0.kind == kind && $0.offset == 60 }), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(180))
                    state = try await receipt(server)
                }
                let pages = state.pages.filter { $0.kind == kind }
                XCTAssertEqual(pages.map(\.offset), [0, 60])
                XCTAssertTrue(pages.allSatisfy { $0.authorized && $0.type == (kind == "movies" ? "Movie" : "Series") && $0.recursive == "true"
                    && Set($0.fields.split(separator: ",")).isSuperset(of: ["Genres", "Studios"]) })
            }
        }

        let app = launchChooser()
        signIn(on: owner, with: app, password: ownerPassword)
        func openTab(_ title: String) {
            let button = tab(title, in: app)
            let bar = app.navigationBars[title]
            for _ in 0..<4 where !button.isHittable { app.swipeDown() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !bar.waitForExistence(timeout: 3) {
                XCUIDevice.shared.press(.home)
                app.activate()
                tap(button)
            }
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        }
        func openSettingsAccounts() {
            openTab("Settings")
            let switchButton = app.buttons["Switch or Add Account"]
            scrollTo(switchButton, in: app)
            tap(switchButton)
        }
        openSettingsAccounts()
        signIn(on: origin, with: app, password: originPassword)
        let category = app.buttons["catalog.library.category"].firstMatch
        let actions = app.buttons["catalog.merged.view-options"]
        let group = app.buttons["catalog.library.group"].firstMatch
        let mergedMovies = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        let mergedSeries = app.descendants(matching: .any)["catalog.merged-library.tvshows"].firstMatch
        func goToLibraries() {
            openTab("Libraries")
        }
        func toggleMerge() {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        func openMerged(_ row: XCUIElement, _ name: String) -> XCUIElement {
            tap(row)
            let bar = app.navigationBars[name]
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
            return bar
        }
        func groupBy(_ name: String) {
            tap(actions)
            tap(group)
            tap(app.buttons[name].firstMatch)
        }
        func selectCategory(_ name: String) {
            if category.label == name { return }
            tap(category)
            tap(app.buttons[name].firstMatch)
            XCTAssertEqual(category.label, name)
        }
        func card(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
        func expectPair(_ kind: String) {
            let originCard = card("AA Origin \(kind)")
            let ownerCard = card("AA Owner \(kind)")
            XCTAssertTrue(originCard.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(ownerCard.exists, app.debugDescription)
            if category.exists { XCTAssertNotEqual(originCard.identifier, ownerCard.identifier) }
        }
        func belongingTo(_ serverName: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", serverName)).firstMatch
        }

        goToLibraries()
        if !mergedMovies.waitForExistence(timeout: 3) { toggleMerge() }
        let movieBar = openMerged(mergedMovies, "Movies")
        expectPair("Movie")
        XCTAssertFalse(category.exists)
        groupBy("Genres")
        try await loadedBothCursors("movies")
        expectPair("Movie")
        selectCategory("Comedy")
        expectPair("Movie")
        groupBy("Parental Rating")
        selectCategory("G")
        XCTAssertTrue(card("AA Origin Movie").exists)
        XCTAssertFalse(card("AA Owner Movie").exists)
        selectCategory("R")
        XCTAssertTrue(card("AA Owner Movie").exists)
        groupBy("Decade (Year)")
        selectCategory("2010s")
        expectPair("Movie")
        groupBy("Studio")
        selectCategory("Warner Bros.")
        expectPair("Movie")
        tap(movieBar.buttons["BackButton"])

        let seriesBar = openMerged(mergedSeries, "TV Shows")
        expectPair("Series")
        XCTAssertFalse(category.exists)
        groupBy("Parental Rating")
        try await loadedBothCursors("tvshows")
        selectCategory("TV-G")
        XCTAssertTrue(card("AA Origin Series").exists)
        XCTAssertFalse(card("AA Owner Series").exists)
        selectCategory("TV-MA")
        XCTAssertTrue(card("AA Owner Series").exists)
        groupBy("Decade (Year)")
        selectCategory("2010s")
        expectPair("Series")
        groupBy("Studio")
        selectCategory("Warner Bros.")
        expectPair("Series")
        groupBy("Genres")
        selectCategory("Comedy")
        expectPair("Series")

        let before = try await receipt(origin)
        tap(card("AA Origin Series"))
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["AA Origin Series"].exists)
        tap(details.buttons["BackButton"])
        XCTAssertTrue(seriesBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(category.label, "Comedy")
        expectPair("Series")
        let returned = try await receipt(origin)
        XCTAssertEqual(returned.pages, before.pages)

        tap(card("AA Owner Series"))
        tap(app.buttons["Open on Owner Group"])
        XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["AA Owner Series"].exists)
        XCTAssertFalse(app.staticTexts["AA Origin Series"].exists)
        tap(details.buttons["BackButton"])
        let ownerSeries = openMerged(mergedSeries, "TV Shows")
        expectPair("Series")
        XCTAssertFalse(category.exists, "The linked owning profile starts with its own flat preference.")
        tap(ownerSeries.buttons["BackButton"])
        openSettingsAccounts()
        tap(belongingTo("Origin Group"))
        goToLibraries()
        toggleMerge()
        XCTAssertTrue(mergedMovies.waitForNonExistence(timeout: 8))
        toggleMerge()
        let restoredMovies = openMerged(mergedMovies, "Movies")
        XCTAssertTrue(category.waitForExistence(timeout: 8))
        XCTAssertEqual(category.label, "A24")
        tap(restoredMovies.buttons["BackButton"])
        _ = openMerged(mergedSeries, "TV Shows")
        XCTAssertTrue(category.waitForExistence(timeout: 8))
        XCTAssertEqual(category.label, "Action")
        expectPair("Series")

        for server in [origin, owner] {
            let state = try await receipt(server)
            XCTAssertTrue(state.pages.allSatisfy(\.authorized))
            XCTAssertEqual(state.disallowed, 0)
            XCTAssertEqual(state.transport, 0)
            XCTAssertEqual(state.writes, 0)
        }
    }

    @MainActor
    func testMergedLibraryYearsComeFromBothAuthorizedSourcesAndCanBeCombined() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        XCTAssertTrue(app.buttons["Alpha Alien"].waitForExistence(timeout: 10), app.debugDescription)
        let options = app.buttons["catalog.merged.view-options"]
        for year in ["2019", "2026"] {
            tap(options)
            if !app.buttons[year].firstMatch.exists { tap(app.buttons["Years"].firstMatch) }
            tap(app.buttons[year].firstMatch)
        }
        XCTAssertTrue(app.buttons["Alpha 2019 Movie"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Beta 2026 Movie"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Alpha Alien"].exists)
    }

    @MainActor
    func testMergedContentRatingsComeFromAuthorizedLibrariesAndCombineWithYears() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_CONTENT_RATINGS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local Content Ratings fixture.")
        }
        let app = try launchWithTwoOpenServers()
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha PG Movie"]
        let beta = app.buttons["Beta R Movie"]
        let removed = app.buttons["Alpha G Movie"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertTrue(removed.exists)

        for rating in ["PG", "R"] {
            showMergedLibraryFilter("Content Ratings", choice: rating, in: app)
            tap(app.buttons[rating].firstMatch)
        }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertFalse(removed.exists)

        showMergedLibraryFilter("Years", choice: "2019", in: app)
        tap(app.buttons["2019"].firstMatch)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 10))
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(removed.exists)
    }

    @MainActor
    func testMergedAudioAndSubtitleLanguagesUseProviderValuesAlongsideYearsAndRatings() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_LANGUAGE_FACETS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local language filters fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha English and Spanish"]
        let beta = app.buttons["Beta English and Spanish"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)

        for (group, choice) in [("Content Ratings", "PG"), ("Years", "2019"),
                                ("Audio Language", "English"), ("Subtitle Language", "Spanish")] {
            showMergedLibraryFilter(group, choice: choice, in: app)
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        for filtered in ["Alpha Japanese Audio", "Alpha French Subtitles", "Alpha Newer Dialogue", "Beta Mature Dialogue"] {
            XCTAssertFalse(app.buttons[filtered].exists, filtered)
        }
    }

    @MainActor
    func testMergedCatalogTagsUseLegacyAndModernProvidersAndKeepLanguageSelection() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_TAG_FACETS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local Tags fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha English and Spanish"]
        let beta = app.buttons["Beta English and Spanish"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)

        let options = app.buttons["catalog.merged.view-options"]
        for (group, choice) in [("Audio Language", "English"), ("Tags", "Classic, Restored"), ("Tags", "Festival")] {
            tap(options)
            if !app.buttons[choice].firstMatch.exists { tap(app.buttons[group].firstMatch) }
            if group == "Tags" { XCTAssertFalse(app.buttons["Ignored Modern Alpha"].exists) }
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        for filtered in ["Alpha Japanese Audio", "Alpha French Subtitles", "Alpha Newer Dialogue", "Beta Mature Dialogue"] {
            XCTAssertFalse(app.buttons[filtered].exists, filtered)
        }
    }

    @MainActor
    func testMergedGenreSelectionsCombineWithTagsAndAudio() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_GENRE_FACETS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local merged Genres fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha English and Spanish"]
        let beta = app.buttons["Beta English and Spanish"]
        let outsideGenres = app.buttons["Alpha Unselected Genre"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)

        let options = app.buttons["catalog.merged.view-options"]
        for (group, choice) in [("Audio Language", "English"), ("Tags", "Classic, Restored"), ("Tags", "Festival"),
                                ("Genres", "Action, Adventure"), ("Genres", "Drama")] {
            if choice == "Action, Adventure" { XCTAssertTrue(outsideGenres.waitForExistence(timeout: 10), app.debugDescription) }
            tap(options)
            if !app.buttons[choice].firstMatch.exists { tap(app.buttons[group].firstMatch) }
            if group == "Genres" { XCTAssertFalse(app.buttons["Ignored Modern Genre"].exists) }
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertFalse(outsideGenres.exists)
        XCTAssertFalse(app.buttons["Alpha Japanese Audio"].exists)
        XCTAssertFalse(app.buttons["Alpha French Subtitles"].exists)
    }

    @MainActor
    func testMergedVideoQualityUsesBothProvidersAndRestoresResultsWhenHDAndSDCancel() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_VIDEO_QUALITY_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the two-provider video quality fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha English and Spanish"]
        let beta = app.buttons["Beta English and Spanish"]
        let standard = app.buttons["Alpha Unselected Genre"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)

        let options = app.buttons["catalog.merged.view-options"]
        for (group, choice) in [("Audio Language", "English"), ("Tags", "Classic, Restored"), ("Tags", "Festival")] {
            tap(options)
            if !app.buttons[choice].firstMatch.exists { tap(app.buttons[group].firstMatch) }
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(standard.waitForExistence(timeout: 10), app.debugDescription)
        showMergedLibraryFilter("Quality", choice: "HD", in: app)
        XCTAssertTrue(app.buttons["SD"].firstMatch.exists)
        XCTAssertTrue(app.buttons["3D"].firstMatch.exists)
        XCTAssertFalse(app.buttons["4K"].firstMatch.exists)
        tap(app.buttons["HD"].firstMatch)
        XCTAssertTrue(standard.waitForNonExistence(timeout: 10))
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertFalse(standard.exists)

        showMergedLibraryFilter("Quality", choice: "SD", in: app)
        tap(app.buttons["SD"].firstMatch)
        XCTAssertTrue(standard.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertFalse(app.buttons["Alpha Japanese Audio"].exists)
        XCTAssertFalse(app.buttons["Alpha French Subtitles"].exists)
    }

    @MainActor
    func testMergedVideoFeaturesComposeWithQualityAndAudioOnJellyfinAndEmby() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_VIDEO_FEATURES_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the two-provider video Features fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha English and Spanish"]
        let beta = app.buttons["Beta English and Spanish"]
        let withoutTrailer = app.buttons["Alpha Subtitles Without Trailer"]
        let withoutSubtitles = app.buttons["Beta Trailer Without Subtitles"]
        let withoutThemeSong = app.buttons["Alpha Trailer Without Theme Song"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)

        for (group, choice) in [("Audio Language", "English"), ("Quality", "HD"), ("Features", "Subtitles"),
                                ("Features", "Trailers"), ("Features", "Theme Songs")] {
            if group == "Features", choice == "Subtitles" {
                XCTAssertTrue(withoutTrailer.waitForExistence(timeout: 10), app.debugDescription)
            }
            showMergedLibraryFilter(group, choice: choice, in: app)
            if group == "Features" {
                XCTAssertTrue(app.buttons["Extras"].firstMatch.exists)
                XCTAssertTrue(app.buttons["Theme Videos"].firstMatch.exists)
            }
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertFalse(withoutSubtitles.exists)
        XCTAssertFalse(withoutTrailer.exists)
        XCTAssertFalse(withoutThemeSong.exists)
        XCTAssertFalse(app.buttons["Alpha Unselected Genre"].exists)
        XCTAssertFalse(app.buttons["Alpha Japanese Audio"].exists)
    }

    @MainActor
    func testMergedVideoSourcesPreserveFeaturesQualityAndAudioAcrossJellyfinAndEmby() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_VIDEO_SOURCES_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the two-provider DVD, Blu-ray and ISO fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alpha = app.buttons["Alpha English and Spanish"]
        let beta = app.buttons["Beta English and Spanish"]
        let iso = app.buttons["Alpha ISO Copy"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)

        for (group, choice) in [("Audio Language", "English"), ("Quality", "HD"), ("Features", "Subtitles"),
                                ("Source", "DVD"), ("Source", "Blu-ray")] {
            if choice == "DVD" { XCTAssertTrue(iso.waitForExistence(timeout: 10), app.debugDescription) }
            showMergedLibraryFilter(group, choice: choice, in: app)
            if group == "Source" { XCTAssertTrue(app.buttons["ISO"].firstMatch.exists) }
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertFalse(iso.exists)
        XCTAssertFalse(app.buttons["Alpha Unselected Genre"].exists)
        XCTAssertFalse(app.buttons["Alpha Japanese Audio"].exists)
        XCTAssertFalse(app.buttons["Beta Trailer Without Subtitles"].exists)
    }

    @MainActor
    func testMergedSeriesStatusKeepsHDAndOmitsUnreleasedForEmby() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_SERIES_STATUS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the Jellyfin and Emby series status fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.tvshows"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alphaContinuing = app.buttons["Alpha Continuing HD"]
        let betaContinuing = app.buttons["Beta Continuing HD"]
        let alphaEnded = app.buttons["Alpha Ended HD"]
        let betaEnded = app.buttons["Beta Ended HD"]
        let standard = app.buttons["Alpha Continuing SD"]
        XCTAssertTrue(standard.waitForExistence(timeout: 10), app.debugDescription)

        showMergedLibraryFilter("Quality", choice: "HD", in: app)
        tap(app.buttons["HD"].firstMatch)
        showMergedLibraryFilter("Series Status", choice: "Continuing", in: app)
        XCTAssertFalse(app.buttons["Unreleased"].firstMatch.exists)
        tap(app.buttons["Continuing"].firstMatch)
        XCTAssertTrue(alphaContinuing.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaContinuing.exists)
        XCTAssertFalse(standard.exists)
        XCTAssertFalse(alphaEnded.exists)

        showMergedLibraryFilter("Series Status", choice: "Ended", in: app)
        tap(app.buttons["Ended"].firstMatch)
        XCTAssertTrue(alphaEnded.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaEnded.exists)
        XCTAssertFalse(alphaContinuing.exists)
        XCTAssertFalse(betaContinuing.exists)
        XCTAssertFalse(standard.exists)
    }

    @MainActor
    func testMergedMyRatingComposesWithUnplayedAndRestoresTheProfilePreference() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_MY_RATING_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the authenticated Like and Dislike fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let alphaLiked = app.buttons["Alpha Liked Unplayed"]
        let betaLiked = app.buttons["Beta Liked Unplayed"]
        let alphaDisliked = app.buttons["Alpha Disliked Unplayed"]
        let betaDisliked = app.buttons["Beta Disliked Unplayed"]
        let played = app.buttons["Alpha Liked Played"]
        let unrated = app.buttons["Beta Unrated Unplayed"]
        XCTAssertTrue(alphaLiked.waitForExistence(timeout: 10), app.debugDescription)

        for (group, choice) in [("Filter", "Unplayed"), ("Content Ratings", "PG"), ("My Rating", "Like")] {
            showMergedLibraryFilter(group, choice: choice, in: app)
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(alphaLiked.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaLiked.exists)
        XCTAssertFalse(played.exists)
        XCTAssertFalse(unrated.exists)
        XCTAssertFalse(alphaDisliked.exists)

        showMergedLibraryFilter("My Rating", choice: "Dislike", in: app)
        tap(app.buttons["Dislike"].firstMatch)
        XCTAssertTrue(alphaDisliked.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaDisliked.exists)
        XCTAssertFalse(alphaLiked.exists)

        tap(app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch)
        tap(merged)
        XCTAssertTrue(alphaDisliked.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaDisliked.exists)
        XCTAssertFalse(alphaLiked.exists)
        XCTAssertFalse(played.exists)
        XCTAssertFalse(unrated.exists)
    }

    @MainActor
    func testMergedLastPlayedSortKeepsCrossProviderTiesAndRestoresTheDirection() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_LAST_PLAYED_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the authenticated Last Played fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let recent = app.buttons["catalog.item.alpha-alpha-most-recent"]
        let alphaTie = app.buttons["catalog.item.alpha-alpha-equal-play"]
        let betaTie = app.buttons["catalog.item.beta-beta-equal-play"]
        let alphaUnplayed = app.buttons["catalog.item.alpha-alpha-unplayed"]
        let betaUnplayed = app.buttons["catalog.item.beta-beta-unplayed"]
        XCTAssertTrue(recent.waitForExistence(timeout: 10), app.debugDescription)

        showMergedLibraryFilter("View As", choice: "List", in: app)
        tap(app.buttons["List"].firstMatch)
        let options = app.buttons["catalog.merged.view-options"]
        for choice in ["Most Recent First", "Oldest First"] {
            tap(options)
            if !app.buttons[choice].firstMatch.exists {
                if !app.buttons["Last Played"].firstMatch.exists { tap(app.buttons["Sort By"].firstMatch) }
                tap(app.buttons["Last Played"].firstMatch)
            }
            tap(app.buttons[choice].firstMatch)
            if choice == "Most Recent First" {
                XCTAssertTrue(recent.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(alphaTie.exists)
                XCTAssertTrue(betaTie.exists)
                XCTAssertLessThan(recent.frame.midY, alphaTie.frame.midY)
                XCTAssertLessThan(alphaTie.frame.midY, betaTie.frame.midY)
            } else {
                XCTAssertTrue(alphaUnplayed.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(betaUnplayed.exists)
                XCTAssertLessThan(alphaUnplayed.frame.midY, betaUnplayed.frame.midY)
            }
        }

        tap(app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch)
        tap(merged)
        XCTAssertTrue(alphaUnplayed.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaUnplayed.exists)
        XCTAssertLessThan(alphaUnplayed.frame.midY, betaUnplayed.frame.midY)
    }

    @MainActor
    func testMergedRuntimeSortOrdersEqualLengthsAndRestoresSavedDirection() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_RUNTIME_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the authenticated Runtime fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let longest = app.buttons["catalog.item.alpha-alpha-longest-runtime"]
        let alphaTie = app.buttons["catalog.item.alpha-alpha-equal-runtime"]
        let betaTie = app.buttons["catalog.item.beta-beta-equal-runtime"]
        let alphaMissing = app.buttons["catalog.item.alpha-alpha-missing-runtime"]
        let betaMissing = app.buttons["catalog.item.beta-beta-missing-runtime"]
        let zero = app.buttons["catalog.item.beta-beta-zero-runtime"]
        XCTAssertTrue(longest.waitForExistence(timeout: 10), app.debugDescription)

        showMergedLibraryFilter("View As", choice: "List", in: app)
        tap(app.buttons["List"].firstMatch)
        let options = app.buttons["catalog.merged.view-options"]
        for choice in ["Longest First", "Shortest First"] {
            tap(options)
            if !app.buttons[choice].firstMatch.exists {
                if !app.buttons["Runtime"].firstMatch.exists { tap(app.buttons["Sort By"].firstMatch) }
                tap(app.buttons["Runtime"].firstMatch)
            }
            tap(app.buttons[choice].firstMatch)
            if choice == "Longest First" {
                XCTAssertTrue(longest.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(alphaTie.exists)
                XCTAssertTrue(betaTie.exists)
                XCTAssertLessThan(longest.frame.midY, alphaTie.frame.midY)
                XCTAssertLessThan(alphaTie.frame.midY, betaTie.frame.midY)
            } else {
                XCTAssertTrue(alphaMissing.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(betaMissing.exists)
                XCTAssertTrue(zero.exists)
                XCTAssertLessThan(alphaMissing.frame.midY, betaMissing.frame.midY)
                XCTAssertLessThan(betaMissing.frame.midY, zero.frame.midY)
            }
        }

        tap(app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch)
        tap(merged)
        XCTAssertTrue(alphaMissing.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaMissing.exists)
        XCTAssertLessThan(alphaMissing.frame.midY, betaMissing.frame.midY)
    }

    @MainActor
    func testMergedCriticSortOrdersEqualScoresAndRestoresSavedDirection() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_CRITIC_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the authenticated Critic Rating fixture.")
        }
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true, betaServerType: "Emby")
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        let highest = app.buttons["catalog.item.alpha-alpha-highest-critic"]
        let alphaTie = app.buttons["catalog.item.alpha-alpha-equal-critic"]
        let betaTie = app.buttons["catalog.item.beta-beta-equal-critic"]
        let alphaMissing = app.buttons["catalog.item.alpha-alpha-missing-critic"]
        let betaMissing = app.buttons["catalog.item.beta-beta-missing-critic"]
        let zero = app.buttons["catalog.item.beta-beta-zero-critic"]
        XCTAssertTrue(highest.waitForExistence(timeout: 10), app.debugDescription)

        showMergedLibraryFilter("View As", choice: "List", in: app)
        tap(app.buttons["List"].firstMatch)
        let options = app.buttons["catalog.merged.view-options"]
        for choice in ["Highest First", "Lowest First"] {
            tap(options)
            if !app.buttons[choice].firstMatch.exists {
                if !app.buttons["Critic Rating"].firstMatch.exists { tap(app.buttons["Sort By"].firstMatch) }
                tap(app.buttons["Critic Rating"].firstMatch)
            }
            tap(app.buttons[choice].firstMatch)
            if choice == "Highest First" {
                XCTAssertTrue(highest.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(alphaTie.exists)
                XCTAssertTrue(betaTie.exists)
                XCTAssertLessThan(highest.frame.midY, alphaTie.frame.midY)
                XCTAssertLessThan(alphaTie.frame.midY, betaTie.frame.midY)
            } else {
                XCTAssertTrue(alphaMissing.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(betaMissing.exists)
                XCTAssertTrue(zero.exists)
                XCTAssertLessThan(alphaMissing.frame.midY, betaMissing.frame.midY)
                XCTAssertLessThan(betaMissing.frame.midY, zero.frame.midY)
            }
        }

        tap(app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch)
        tap(merged)
        XCTAssertTrue(alphaMissing.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(betaMissing.exists)
        XCTAssertLessThan(alphaMissing.frame.midY, betaMissing.frame.midY)
    }

    @MainActor
    func testLibraryAlphabetJumpsThroughAuthenticatedTitlePages() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIBRARY_ALPHABET_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local library alphabet fixture.")
        }
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        tap(tab("Libraries", in: app))
        tap(app.buttons["catalog.library.movies"])

        let first = app.buttons["catalog.item.alphabet-symbol"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        let later = app.buttons["catalog.item.alphabet-accent"]
        XCTAssertFalse(later.exists)
        let options = app.buttons["catalog.view-options"]
        let jump = app.buttons["catalog.alphabet.jump"]
        XCTAssertFalse(jump.exists)
        tap(options)
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)

        let scrub = app.buttons["catalog.alphabet.rail.Z"]
        if UIDevice.current.userInterfaceIdiom == .phone {
            tap(scrub)
        } else {
            XCTAssertFalse(scrub.exists)
            tap(jump)
            let letter = app.buttons["catalog.alphabet.pick.Z"]
            XCTAssertTrue(letter.waitForExistence(timeout: 8) && letter.isHittable, app.debugDescription)
            letter.tap()
        }
        XCTAssertTrue(later.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(later.isHittable, app.debugDescription)
        XCTAssertEqual(later.label, "A Later Film")

        tap(jump)
        tap(app.buttons["catalog.alphabet.pick.#"])
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(first.isHittable, app.debugDescription)

        if UIDevice.current.userInterfaceIdiom == .phone {
            let from = app.buttons["catalog.alphabet.rail.A"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let to = scrub.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to)
            let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in later.isHittable }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [revealed], timeout: 8), .completed, app.debugDescription)
        }

        tap(options)
        let dateAdded = app.buttons["Date Added"].firstMatch
        if !dateAdded.exists { tap(app.buttons["Sort By"].firstMatch) }
        tap(dateAdded)
        XCTAssertTrue(app.buttons["catalog.item.alphabet-newest"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(scrub.exists)
        XCTAssertFalse(later.exists)
    }

    @MainActor
    private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let compact = app.tabBars.buttons[name]
        return compact.exists ? compact : app.buttons[name].firstMatch
    }

    @MainActor
    func testLibraryFavoriteAndInProgressFiltersCombineAcrossPages() throws {
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        tap(app.buttons["catalog.library.movies"])
        XCTAssertTrue(app.buttons["Scope Alien"].waitForExistence(timeout: 10), app.debugDescription)

        let options = app.buttons["catalog.view-options"]
        tap(options)
        let inProgress = app.buttons["In Progress"].firstMatch
        if !inProgress.exists { tap(app.buttons["Filter"].firstMatch) }
        tap(inProgress)
        XCTAssertTrue(app.buttons["In Progress Only"].waitForExistence(timeout: 10), app.debugDescription)

        tap(options)
        tap(app.buttons["Favorites Only"].firstMatch)
        XCTAssertTrue(app.buttons["Favorite in Progress First"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["In Progress Only"].exists)
        tap(app.buttons["Load More"])
        XCTAssertTrue(app.buttons["Favorite in Progress Third"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.combined-2").count, 1)
    }

    @MainActor
    func testTitleStudiosBrowseOnlyTheOpenedTitlesAuthenticatedServer() throws {
        try requireTitleStudioFixture()
        let app = try launchWithTwoOpenServers()
        openSearch(in: app)
        tap(app.buttons["catalog.search.scope"])
        tap(app.buttons["All Open Servers"])
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alien")
        openAlphaTitle(in: app)

        let studio = app.buttons["Orion & Sons"]
        scrollTo(studio, in: app)
        tap(studio)
        XCTAssertTrue(app.navigationBars["Orion & Sons"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Alpha Studio First"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Beta Studio First"].exists)
        tap(app.buttons["Load More"])
        XCTAssertTrue(app.buttons["Alpha Studio Third"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.title-studio-film-2").count, 1)
    }

    @MainActor
    func testModernAndSpotlightStudioLinksKeepTheirNativePresentation() throws {
        try requireTitleStudioFixture()
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("scope"), with: app, password: nil)

        for style in ["modern", "spotlight"] {
            selectStudioTab("Settings", in: app)
            let choice = app.buttons["settings.detailStyle.style.\(style)"]
            if !choice.exists {
                let styleSetting = app.descendants(matching: .any)["settings.detailStyle"].firstMatch
                scrollTo(styleSetting, in: app)
                tap(styleSetting)
            }
            tap(choice)
            tap(app.navigationBars["Detail Style"].buttons.firstMatch)
            openTitleStudioSearch(in: app)
            let field = app.searchFields.firstMatch
            tap(field)
            if (field.value as? String) != "Alien" { field.typeText("Alien") }
            tap(app.buttons["Scope Alien"])
            XCTAssertTrue(app.staticTexts["detail.style.\(style)"].waitForExistence(timeout: 10), app.debugDescription)
            let identifier = style == "modern" ? "detail.tabs.studios" : "detail.spotlight.card.studios"
            let section = app.buttons[identifier]
            scrollTo(section, in: app)
            tap(section)
            let studio = app.buttons["Orion & Sons"]
            XCTAssertTrue(studio.waitForExistence(timeout: 10), app.debugDescription)
            tap(studio)
            XCTAssertTrue(app.navigationBars["Orion & Sons"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.buttons["Scope Studio First"].waitForExistence(timeout: 10), app.debugDescription)
            if style == "modern" {
                tap(app.navigationBars["Orion & Sons"].buttons.firstMatch)
                tap(app.navigationBars["Details"].buttons.firstMatch)
                let keyboard = app.keyboards.firstMatch
                if keyboard.exists {
                    let searchBar = app.navigationBars["Search"]
                    let close = searchBar.buttons["Close"]
                    let cancel = searchBar.buttons["Cancel"]
                    if close.isHittable { close.tap() }
                    else if cancel.isHittable { cancel.tap() }
                    else { tap(keyboard.buttons["Search"]) }
                    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), app.debugDescription)
                }
            }
        }
    }

    @MainActor
    private func openTitleStudioSearch(in app: XCUIApplication) {
        let tab = app.tabBars.buttons["Search"].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        XCTAssertTrue(tab.isHittable, app.debugDescription)
        let field = app.searchFields.firstMatch
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !field.waitForExistence(timeout: 3) {
            XCUIDevice.shared.press(.home)
            app.activate()
            tap(tab)
        }
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
    }

    private func requireTitleStudioFixture() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TITLE_STUDIOS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the title studio fixture enabled.")
        }
    }

    @MainActor
    func testServerLibraryNavigationCanRestoreHideAndReorderWithoutChangingRecents() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIBRARY_NAVIGATION_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local navigation library settings fixture.")
        }
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        selectStudioTab("Libraries", in: app)

        let primary = app.buttons["catalog.library.primary"]
        let secondary = app.buttons["catalog.library.secondary"]
        let archive = app.buttons["catalog.library.archive"]
        let settings = app.buttons["catalog.libraries.navigation-settings"]
        XCTAssertTrue(primary.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(primary.frame.minY, secondary.frame.minY)
        XCTAssertFalse(archive.exists)

        tap(settings)
        let primarySwitch = app.switches["library.navigation.primary"].firstMatch
        let archiveSwitch = app.switches["library.navigation.archive"].firstMatch
        XCTAssertTrue(primarySwitch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(primarySwitch.value as? String, "1")
        XCTAssertEqual(archiveSwitch.value as? String, "0")
        tap(app.buttons["library.navigation.order.secondary"])
        tap(app.buttons["Move Up"])
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let row = app.switches["library.navigation.secondary"].firstMatch
            return row.isEnabled && row.frame.minY < primarySwitch.frame.minY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 12), .completed, app.debugDescription)
        tap(app.buttons["library.navigation.order.archive"])
        tap(app.buttons["Move Up"])
        let refused = app.alerts["Couldn’t Save Library Navigation"]
        XCTAssertTrue(refused.waitForExistence(timeout: 10), app.debugDescription)
        tap(refused.buttons["OK"])
        XCTAssertLessThan(primarySwitch.frame.minY, archiveSwitch.frame.minY)
        tap(app.navigationBars["Library Navigation"].buttons.firstMatch)
        XCTAssertTrue(secondary.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(secondary.frame.minY, primary.frame.minY)

        tap(settings)
        XCTAssertTrue(primarySwitch.waitForExistence(timeout: 10))
        setNavigationLibrary(primarySwitch, visible: false, in: app)
        setNavigationLibrary(archiveSwitch, visible: true, in: app)
        tap(app.navigationBars["Library Navigation"].buttons.firstMatch)
        XCTAssertTrue(archive.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(primary.exists)
        XCTAssertLessThan(secondary.frame.minY, archive.frame.minY)

        selectStudioTab("Home", in: app)
        let stillRecent = app.buttons["Primary Cinema Recently Added"].firstMatch
        scrollTo(stillRecent, in: app)
        XCTAssertTrue(stillRecent.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["Secondary Cinema Recently Added"].exists)
    }

    @MainActor
    private func setNavigationLibrary(_ toggle: XCUIElement, visible: Bool, in app: XCUIApplication) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ AND enabled == YES", visible ? "1" : "0"),
                                               object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 12), .completed, app.debugDescription)
    }

    @MainActor
    func testServerLibraryVisibilityAppliesToBothRecentShelves() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LATEST_VISIBILITY_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local Latest library visibility fixture.")
        }
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)

        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        setRecentShelfSwitch("home.row.builtin:recentlyReleased", in: app)
        let settings = app.buttons["home.recent-libraries.settings"]
        for _ in 0..<8 where !settings.isHittable { app.swipeDown() }
        tap(settings)

        let primary = app.switches["home.recent-library.primary"].firstMatch
        let secondary = app.switches["home.recent-library.secondary"].firstMatch
        let archive = app.switches["home.recent-library.archive"].firstMatch
        XCTAssertTrue(primary.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(primary.value as? String, "1")
        XCTAssertEqual(secondary.value as? String, "1")
        XCTAssertEqual(archive.value as? String, "1")
        XCTAssertFalse(app.switches["home.recent-library.playlists"].exists)

        primary.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: primary)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 12), .completed, app.debugDescription)
        tap(app.navigationBars["Libraries in Recent Shelves"].buttons.firstMatch)
        tap(app.buttons["Done"])

        let remaining = app.buttons["Secondary Cinema Recently Released"].firstMatch
        scrollTo(remaining, in: app)
        XCTAssertTrue(remaining.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Primary Cinema Recently Added"].exists)
        XCTAssertFalse(app.buttons["Primary Cinema Recently Released"].exists)
        let hiddenRelease = app.buttons["Hidden Archive Recently Released"].firstMatch
        scrollTo(hiddenRelease, in: app)
        XCTAssertTrue(hiddenRelease.isHittable, app.debugDescription)
        selectStudioTab("Libraries", in: app)
        XCTAssertTrue(app.buttons["catalog.library.primary"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.library.archive"].exists)
    }

    @MainActor
    func testHomeStudiosKeepSourceArtworkAndGateForeignTitleBrowse() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_HOME_STUDIOS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the Home Studio fixture enabled.")
        }
        let app = try launchWithTwoOpenServers()
        selectStudioTab("Libraries", in: app)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        selectStudioTab("Home", in: app)

        let alpha = app.buttons["Orion Studio on Alpha Fixture"]
        let beta = app.buttons["Orion Studio on Beta Fixture"]
        XCTAssertFalse(alpha.exists)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        setRecentShelfSwitch("home.row.builtin:studios", in: app)
        tap(app.buttons["Done"])
        scrollTo(alpha, in: app)
        XCTAssertTrue(alpha.isHittable, app.debugDescription)
        XCTAssertTrue(beta.exists, app.debugDescription)

        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.buttons["Alpha Studio First"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.navigationBars["Orion Studio"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Alpha Studio First"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Beta Studio First"].exists)
        tap(app.buttons["Load More"])
        XCTAssertTrue(app.buttons["Alpha Studio Third"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.studio-film-2").count, 1)
    }

    @MainActor
    private func selectStudioTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        XCTAssertTrue(tab.isHittable, app.debugDescription)
        let destination = app.navigationBars[name]
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !destination.waitForExistence(timeout: 3) {
            XCUIDevice.shared.press(.home)
            app.activate()
            tap(tab)
        }
        XCTAssertTrue(destination.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testSeasonalSuggestionsRecheckAccessAndRequestTheExactMovie() async throws {
        let environment = ProcessInfo.processInfo.environment
        let legacyIMDb = environment["MOONFIN_SEASONAL_LEGACY_IMDB_FIXTURE"] == "1"
        guard legacyIMDb || environment["MOONFIN_SEASONAL_SUGGESTIONS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the Seasonal suggestion fixture enabled.")
        }
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSeasonalSettings(in: app)
        chooseSeasonalCountry("Canada", in: app)
        setRecentShelfSwitch("home.seasonal.all-year", in: app)
        backToHomeEditor(in: app)
        setRecentShelfSwitch("home.row.builtin:seasonal", in: app)
        tap(app.buttons["Done"])

        let owned = app.buttons["catalog.item.owned-seasonal"]
        let suggestion = app.buttons[legacyIMDb ? "home.seasonal.suggestion.tt7654321" : "home.seasonal.suggestion.730"]
        scrollTo(owned, in: app)
        XCTAssertTrue(owned.isHittable, app.debugDescription)
        XCTAssertFalse(suggestion.exists)
        let initial = try await seasonalFixtureState(at: fixture)
        XCTAssertTrue(initial.details.isEmpty)
        XCTAssertTrue(initial.requests.isEmpty)
        XCTAssertTrue(initial.searches.isEmpty)

        try await setSeasonalFixtureSeerrAccess(true, at: fixture)
        relaunchSeasonalHome(in: app)
        scrollTo(suggestion, in: app)
        XCTAssertTrue(suggestion.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["Wrong External Title"].exists)
        XCTAssertFalse(app.buttons["Invalid IMDb"].exists)

        try await setSeasonalFixtureSeerrAccess(false, at: fixture)
        tap(suggestion)
        XCTAssertTrue(app.staticTexts["Seerr Access Required"].waitForExistence(timeout: 10), app.debugDescription)
        let revoked = try await seasonalFixtureState(at: fixture)
        XCTAssertTrue(revoked.details.isEmpty)
        XCTAssertTrue(revoked.requests.isEmpty)
        XCTAssertTrue(revoked.searches.isEmpty)
        tap(app.navigationBars["Seasonal Request Film"].buttons.firstMatch)
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 8))
        XCTAssertTrue(owned.exists, app.debugDescription)

        if legacyIMDb {
            try await setSeasonalFixtureSeerrAccess(true, at: fixture, blocked: true)
            relaunchSeasonalHome(in: app)
            scrollTo(suggestion, in: app)
            tap(suggestion)
            XCTAssertTrue(app.staticTexts["Title Unavailable"].waitForExistence(timeout: 10), app.debugDescription)
            let blocked = try await seasonalFixtureState(at: fixture)
            XCTAssertEqual(blocked.searches, ["tt7654321"])
            XCTAssertTrue(blocked.details.isEmpty)
            XCTAssertTrue(blocked.requests.isEmpty)
        }
        try await setSeasonalFixtureSeerrAccess(true, at: fixture)
        relaunchSeasonalHome(in: app)
        scrollTo(suggestion, in: app)
        tap(suggestion)
        XCTAssertTrue(app.staticTexts["Exact Seasonal Seerr Details"].waitForExistence(timeout: 10), app.debugDescription)
        let request = app.buttons["seerr.request.hd"]
        scrollTo(request, in: app)
        tap(request)
        let send = app.buttons["seerr.request.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), app.debugDescription)
        tap(send)
        XCTAssertTrue(app.descendants(matching: .any)["seerr.request.sent"].firstMatch.waitForExistence(timeout: 8),
                      app.debugDescription)
        let posted = try await seasonalFixtureState(at: fixture)
        XCTAssertEqual(Set(posted.details), ["730"])
        XCTAssertEqual(posted.requests, [730])
        XCTAssertEqual(posted.searches, legacyIMDb ? ["tt7654321", "tt7654321", "Seasonal Request Film"] : [])
    }

    private struct SeasonalFixtureState: Decodable {
        let details: [String]
        let requests: [Int]
        let searches: [String]
    }

    private func seasonalFixtureState(at fixture: URL) async throws -> SeasonalFixtureState {
        let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("seasonal-fixture/state"))
        return try JSONDecoder().decode(SeasonalFixtureState.self, from: data)
    }

    private func setSeasonalFixtureSeerrAccess(_ allowed: Bool, at fixture: URL, blocked: Bool = false) async throws {
        var request = URLRequest(url: fixture.appendingPathComponent("seasonal-fixture/access"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["authenticated": allowed, "blocked": blocked])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    @MainActor
    private func relaunchSeasonalHome(in app: XCUIApplication) {
        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    func testSeasonalHomeUsesCalendarCountryAndOpensAnExactOwnedTitle() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEASONAL_HOME_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the Seasonal Home fixture enabled.")
        }
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        let heading = app.staticTexts["Christmas Movies"]
        let owned = app.buttons["catalog.item.owned-seasonal"]
        XCTAssertFalse(heading.exists)

        openSeasonalSettings(in: app)
        chooseSeasonalCountry("Canada", in: app)
        backToHomeEditor(in: app)
        setRecentShelfSwitch("home.row.builtin:seasonal", in: app)
        tap(app.buttons["Done"])
        XCTAssertFalse(heading.exists)

        openSeasonalSettings(in: app)
        setRecentShelfSwitch("home.seasonal.all-year", in: app)
        backToHomeEditor(in: app)
        tap(app.buttons["Done"])
        scrollTo(owned, in: app)
        XCTAssertTrue(heading.exists, app.debugDescription)
        XCTAssertTrue(owned.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["Duplicate Seasonal Film"].exists)
        XCTAssertFalse(app.buttons["Wrong External Title"].exists)

        openSeasonalSettings(in: app)
        let christmas = app.switches["home.seasonal.holiday.christmas"].firstMatch
        scrollTo(christmas, in: app)
        XCTAssertTrue(christmas.isHittable, app.debugDescription)
        christmas.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(christmas.value as? String, "0")
        backToHomeEditor(in: app)
        tap(app.buttons["Done"])
        XCTAssertTrue(heading.waitForNonExistence(timeout: 8))

        openSeasonalSettings(in: app)
        chooseSeasonalCountry("Other", in: app)
        setRecentShelfSwitch("home.seasonal.holiday.christmas", in: app)
        backToHomeEditor(in: app)
        tap(app.buttons["Done"])
        XCTAssertTrue(heading.waitForNonExistence(timeout: 8))

        openSeasonalSettings(in: app)
        chooseSeasonalCountry("Canada", in: app)
        backToHomeEditor(in: app)
        tap(app.buttons["Done"])
        if !owned.isHittable { app.swipeDown() }
        scrollTo(owned, in: app)
        tap(owned)
        XCTAssertTrue(app.staticTexts["Exact Seasonal Library Details"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func openSeasonalSettings(in app: XCUIApplication) {
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let settings = app.buttons["home.seasonal.settings"].firstMatch
        let viewport = app.frame.insetBy(dx: 20, dy: 145)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.78))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.41))
        for _ in 0..<14 {
            if settings.exists {
                let frame = settings.frame
                if viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) { break }
            }
            start.press(forDuration: 0.09, thenDragTo: end)
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Seasonal Row"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func chooseSeasonalCountry(_ country: String, in app: XCUIApplication) {
        tap(app.buttons["home.seasonal.country"])
        tap(app.buttons[country])
    }

    @MainActor
    private func backToHomeEditor(in app: XCUIApplication) {
        tap(app.navigationBars["Seasonal Row"].buttons.firstMatch)
    }

    @MainActor
    func testRecentlyReleasedShelvesAreOptInAndGroupByPremiereDate() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_RECENTLY_RELEASED_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the Recently Released fixture enabled.")
        }
        let fixture = try fixtureURL()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        XCTAssertFalse(app.staticTexts["Recently Released in Scope Movies"].exists)

        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let seriesType = app.buttons["home.recently-released.series-type"]
        scrollTo(seriesType, in: app)
        tap(seriesType)
        tap(app.buttons["Episodes"])
        setRecentShelfSwitch("home.row.builtin:recentlyReleased", in: app)
        tap(app.buttons["Done"])

        let perLibrary = app.staticTexts["Recently Released in Premiere Cinema"]
        scrollTo(perLibrary, in: app)
        XCTAssertTrue(perLibrary.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Scope Watched Premiere"].exists, app.debugDescription)
        let television = app.buttons["Scope Show With New Episode"]
        scrollTo(television, in: app)
        XCTAssertTrue(television.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Episode Date"].exists)

        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        setRecentShelfSwitch("home.federated-latest.group", in: app)
        setRecentShelfSwitch("home.federated-latest.hide-watched", in: app)
        tap(app.buttons["Done"])

        let grouped = app.staticTexts["Recently Released in Movies"]
        if !grouped.isHittable { app.swipeDown() }
        scrollTo(grouped, in: app)
        XCTAssertTrue(grouped.exists, app.debugDescription)
        XCTAssertFalse(perLibrary.exists)
        XCTAssertFalse(app.buttons["Scope Watched Premiere"].exists)
        let newer = app.buttons["Scope November Premiere"]
        let older = app.buttons["Scope Older Release"]
        XCTAssertTrue(newer.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(older.exists, app.debugDescription)
        XCTAssertLessThan(newer.frame.minX, older.frame.minX)
    }

    @MainActor
    private func setRecentShelfSwitch(_ identifier: String, in app: XCUIApplication) {
        let toggle = app.switches[identifier].firstMatch
        scrollTo(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        if toggle.value as? String == "0" {
            let control = toggle.switches.firstMatch
            if control.exists { control.tap() }
            else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        XCTAssertEqual(toggle.value as? String, "1", app.debugDescription)
    }

    @MainActor
    func testHomeGenreArtworkUsesStoredAndRepresentativeImagesFromTheRightServers() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_HOME_GENRE_ARTWORK_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the Home genre artwork fixture enabled.")
        }
        let fixture = try fixtureURL()
        let app = try launchWithTwoOpenServers()
        enableMergedHomeGenres(in: app)

        let alpha = app.buttons["Adventure on Alpha Fixture"]
        for _ in 0..<9 where !alpha.isHittable { app.swipeUp() }
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Adventure on Beta Fixture"].exists)
        XCTAssertFalse(app.buttons["Empty on Alpha Fixture"].exists)

        let expected: Set<String> = ["alpha:sample:adventure", "alpha:sample:no-art", "beta:sample:no-art",
                                     "alpha:image:alpha-sample", "beta:image:beta-stored"]
        var requests = Set<String>()
        for _ in 0..<24 {
            let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("genre-artwork-requests"))
            requests = Set(try JSONDecoder().decode([String].self, from: data))
            if requests == expected { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(requests, expected)
        let artwork = XCTAttachment(screenshot: app.screenshot())
        artwork.name = "Stored and representative Home genre artworks"
        artwork.lifetime = .keepAlways
        add(artwork)

        let fallback = app.buttons["Without Artwork on Beta Fixture"]
        let shelf = app.scrollViews["Genres"].firstMatch
        for _ in 0..<4 where !fallback.isHittable { shelf.swipeLeft() }
        tap(fallback)
        XCTAssertTrue(app.navigationBars["Without Artwork"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testFederatedGenresKeepSourceCopiesAndGateForeignGenreBeforeBrowsing() throws {
        let app = try launchWithTwoOpenServers()
        enableMergedHomeGenres(in: app)

        let alpha = app.buttons["Adventure on Alpha Fixture"]
        let beta = app.buttons["Adventure on Beta Fixture"]
        for _ in 0..<9 where !alpha.isHittable { app.swipeUp() }
        XCTAssertTrue(beta.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Empty on Alpha Fixture"].exists)
        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.buttons["Alpha Adventure First"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.buttons["Alpha Adventure First"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["Beta Adventure First"].exists)
        tap(app.buttons["Load More"])
        XCTAssertTrue(app.buttons["Alpha Adventure Third"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.adventure-2").count, 1)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    }

    @MainActor
    func testFederatedLatestContinuationAndSeeAllUseTheSourceLibraryAfterPIN() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(app.buttons.matching(identifier: "house").firstMatch)
        let browse = app.buttons["See All in Alpha Movies"]
        for _ in 0..<6 where !browse.isHittable { app.swipeUp() }
        XCTAssertTrue(browse.waitForExistence(timeout: 12), app.debugDescription)

        let shelf = app.scrollViews["Latest in Alpha Movies (Alpha Fixture)"]
        let load = app.buttons["Load more in Alpha Movies"]
        tap(load)
        let later = app.buttons["catalog.item.alpha-recent-16"]
        for _ in 0..<8 where !later.exists { shelf.swipeLeft() }
        XCTAssertTrue(later.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(load.exists)

        tap(browse)
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.buttons["Alpha Library First Page"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.buttons["Alpha Library First Page"].waitForExistence(timeout: 12), app.debugDescription)

        let options = app.buttons["catalog.view-options"]
        for (choice, section) in [("Date Added", "Sort By"), ("Unplayed", "Filter")] {
            tap(options)
            if !app.buttons[choice].firstMatch.exists { tap(app.buttons[section].firstMatch) }
            tap(app.buttons[choice].firstMatch)
        }
        XCTAssertTrue(app.buttons["Alpha Filtered First"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["Load More"])
        XCTAssertTrue(app.buttons["Alpha Filtered Third"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.filtered-2").count, 1)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    }

    @MainActor
    func testFederatedLatestGroupsCopiesAndOpensTheSelectedProfileAfterPIN() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(app.buttons.matching(identifier: "house").firstMatch)
        let alphaShelf = app.staticTexts["Latest in Alpha Movies (Alpha Fixture)"]
        for _ in 0..<6 where !alphaShelf.isHittable { app.swipeUp() }
        XCTAssertTrue(alphaShelf.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Latest in Excluded Shelf (Alpha Fixture)"].exists)

        let options = app.buttons["home.options"]
        for _ in 0..<5 where !options.isHittable { app.swipeDown() }
        tap(options)
        tap(app.buttons["Edit Home"])
        let group = app.switches["home.federated-latest.group"]
        tap(group.switches.firstMatch.exists ? group.switches.firstMatch : group)
        tap(app.buttons["Done"])

        let beta = app.buttons["catalog.item.beta-latest"]
        for _ in 0..<6 where !beta.isHittable { app.swipeUp() }
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Latest in Movies"].exists)
        XCTAssertFalse(app.buttons["Alpha Latest Copy"].exists)
        beta.press(forDuration: 1)
        tap(app.buttons["Open on Alpha Fixture"])
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.staticTexts["Alpha Latest Details"].waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    func testMergedNextUpUsesSourceRecencyAndOpensTheForeignEpisodeOnHomeAfterPIN() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(app.buttons.matching(identifier: "house").firstMatch)
        let alpha = app.buttons["Alpha Next Episode"]
        let beta = app.buttons["Beta Next Episode"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !alpha.isHittable { app.swipeUp() }
        XCTAssertTrue(beta.exists, app.debugDescription)
        XCTAssertLessThan(alpha.frame.minX, beta.frame.minX)
        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])

        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.staticTexts["Alpha Next Details"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.staticTexts["Alpha Next Details"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    }

    @MainActor
    func testMergedContinueWatchingPreservesBothProgressCopiesAndGatesTheSourceProfile() throws {
        let app = try launchWithTwoOpenServers()
        let home = app.buttons.matching(identifier: "house").firstMatch
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(home)
        XCTAssertTrue(app.buttons["Beta Resume Film"].waitForExistence(timeout: 10), app.debugDescription)
        let alpha = app.buttons["Alpha Resume Film"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Alpha Old Duplicate"].exists)
        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])

        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.staticTexts["Alpha Resume Details"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.staticTexts["Alpha Resume Details"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Beta Resume Details"].exists)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    }

    @MainActor
    func testCombinesContinueWatchingAndNextUpAtTheResumePosition() throws {
        let fixture = try combinedHomeActivityFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"]
        XCTAssertTrue(resumeHeading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(nextHeading.exists, app.debugDescription)
        XCTAssertLessThan(resumeHeading.frame.minY, nextHeading.frame.minY)

        setCombinedHomeActivity(true, in: app)
        let mergedHeading = app.staticTexts["Continue Watching & Next Up"]
        XCTAssertTrue(mergedHeading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(nextHeading.exists)
        let next = app.buttons["Newest Next Episode"]
        let continuing = app.buttons["Resume Copy"]
        XCTAssertTrue(next.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(continuing.exists, app.debugDescription)
        XCTAssertLessThan(next.frame.minX, continuing.frame.minX)
        XCTAssertFalse(app.buttons["Duplicate Next Up Copy"].exists)
        for _ in 0..<5 where !next.isHittable { app.swipeUp() }
        tap(next)
        XCTAssertTrue(app.staticTexts["Exact Combined Next Episode Details"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.navigationBars.firstMatch.buttons["BackButton"].firstMatch)
        XCTAssertTrue(mergedHeading.waitForExistence(timeout: 10), app.debugDescription)

        setCombinedHomeActivity(false, in: app)
        XCTAssertTrue(resumeHeading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(nextHeading.exists, app.debugDescription)
        XCTAssertLessThan(resumeHeading.frame.minY, nextHeading.frame.minY)
        XCTAssertFalse(mergedHeading.exists)
    }

    @MainActor
    func testCombinedHomeActivityKeepsNextUpWhenResumeFails() throws {
        let fixture = try combinedHomeActivityFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("seerr"), with: app, password: nil)
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"]
        XCTAssertTrue(nextHeading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["catalog.shelf.heading.builtin:resume"].exists)
        setCombinedHomeActivity(true, in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching & Next Up"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(nextHeading.exists)
        let next = app.buttons["Surviving Next Episode"]
        for _ in 0..<5 where !next.isHittable { app.swipeUp() }
        tap(next)
        XCTAssertTrue(app.staticTexts["Exact Surviving Episode Details"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testCombinedHomeActivityPreservesBothServerCopiesAndRequiresTheSourcePIN() throws {
        _ = try combinedHomeActivityFixture()
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(app.buttons.matching(identifier: "house").firstMatch)
        setCombinedHomeActivity(true, in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching & Next Up"].waitForExistence(timeout: 10), app.debugDescription)
        let alpha = app.buttons["Alpha Next Episode"]
        let beta = app.buttons["Beta Next Episode"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.exists, app.debugDescription)
        for _ in 0..<5 where !alpha.isHittable { app.swipeUp() }
        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.staticTexts["Alpha Next Details"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.staticTexts["Alpha Next Details"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Beta Next Details"].exists)
    }

    @MainActor
    func testFederatedHomeActivityPlaysOnlyTheConfirmedServerTitle() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_FEDERATED_ACTIVITY_PLAYBACK"] == "1" else {
            throw XCTSkip("Run with the authenticated federated Home activity playback fixture.")
        }
        let fixture = try fixtureURL()
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(app.buttons.matching(identifier: "house").firstMatch)
        XCTAssertTrue(app.buttons["Alpha Resume Film"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.buttons["Beta Resume Film"].exists)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"].firstMatch)
        let action = app.descendants(matching: .any)["home.activity.default-action"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8), "Merged servers should still offer the Home card Default Action.")
        tap(action)
        tap(app.buttons["Play immediately"].firstMatch)
        tap(app.buttons["Done"])

        let close = app.playerCloseControl
        let resume = app.buttons["Alpha Resume Film"]
        for _ in 0..<4 where !resume.isHittable { app.swipeUp() }
        resume.press(forDuration: 0.85)
        tap(app.buttons["home.activity.open-details"])
        let detailsConfirmation = app.buttons["Open on Alpha Fixture"]
        XCTAssertTrue(detailsConfirmation.waitForExistence(timeout: 8), app.debugDescription)
        let dismissPopup = app.otherElements["PopoverDismissRegion"].firstMatch
        XCTAssertTrue(dismissPopup.waitForExistence(timeout: 8), app.debugDescription)
        dismissPopup.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
        XCTAssertTrue(detailsConfirmation.waitForNonExistence(timeout: 8))
        XCTAssertFalse(close.exists)

        tap(resume)
        tap(app.buttons["Play on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8), app.debugDescription)
        tap(app.navigationBars["Unlock Profile"].buttons["Cancel"].firstMatch)
        XCTAssertTrue(pin.waitForNonExistence(timeout: 8))
        let canceled = try await federatedActivityReceipt(fixture)
        XCTAssertTrue(canceled.starts.isEmpty)
        XCTAssertTrue(canceled.streams.isEmpty)
        XCTAssertFalse(close.exists)

        tap(resume)
        XCTAssertFalse(close.exists)
        tap(app.buttons["Play on Alpha Fixture"])
        tap(pin)
        XCTAssertFalse(close.exists)
        let locked = try await federatedActivityReceipt(fixture)
        XCTAssertTrue(locked.starts.isEmpty)
        XCTAssertTrue(locked.streams.isEmpty)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        let played = try await federatedActivityReceipt(fixture, waitingFor: "alpha:resume-shared")
        XCTAssertEqual(played.starts.keys.sorted(), ["alpha:resume-shared"])
        XCTAssertEqual(Double(try XCTUnwrap(played.starts["alpha:resume-shared"])), 170_000_000, accuracy: 2_000_000)
        XCTAssertEqual(played.startCounts, ["alpha:resume-shared": 1])
        XCTAssertEqual(Set(played.streams), ["alpha:resume-shared"])
        XCTAssertTrue(played.unexpected.isEmpty)
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        tap(close)
        XCTAssertTrue(app.staticTexts["Alpha Resume Details"].waitForExistence(timeout: 8), app.debugDescription)

        tap(app.navigationBars["Details"].buttons["BackButton"].firstMatch)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"].firstMatch)
        tap(action)
        tap(app.buttons["Play immediately"].firstMatch)
        tap(app.buttons["Done"])
        let denied = app.buttons["Beta Next Episode"]
        for _ in 0..<7 where !denied.isHittable { app.swipeUp() }
        tap(denied)
        tap(app.buttons["Play on Beta Fixture"])
        XCTAssertTrue(app.alerts["Media Details"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(close.exists)
        let final = try await federatedActivityReceipt(fixture)
        XCTAssertEqual(Set(final.deniedDetails), ["beta:next-shared"])
        XCTAssertEqual(final.starts, played.starts)
        XCTAssertEqual(final.startCounts, played.startCounts)
        XCTAssertEqual(Set(final.streams), ["alpha:resume-shared"])
        XCTAssertTrue(final.unexpected.isEmpty)
    }

    @MainActor
    func testFederatedContinueListeningOpensTheCurrentBookmarkOnlyOnItsAuthorizedOrigin() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_FEDERATED_LISTENING"] == "1" else {
            throw XCTSkip("Run with the signed two-origin Continue Listening fixture.")
        }
        let fixture = try fixtureURL()
        let app = try launchWithTwoOpenServers(usingPublicProfiles: true)

        func state() async throws -> FederatedListeningReceipt {
            let (data, response) = try await URLSession.shared.data(from: fixture.appending(path: "federated-listening/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(FederatedListeningReceipt.self, from: data)
        }

        func enableListening() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"].firstMatch)
            let listening = app.switches["home.row.builtin:resumeAudio"]
            let collection = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
            let form = collection.exists ? collection.frame : app.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = form.minX + form.width * 0.6 - app.frame.minX
            let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
            for _ in 0..<15 {
                if listening.exists, form.insetBy(dx: 12, dy: 30).contains(CGPoint(x: listening.frame.midX, y: listening.frame.midY)) { break }
                lower.press(forDuration: 0.08, thenDragTo: upper)
            }
            XCTAssertTrue(listening.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(listening.value as? String, "0", app.debugDescription)
            for _ in 0..<3 where listening.value as? String != "1" {
                listening.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(listening.value as? String, "1", app.debugDescription)
            tap(app.navigationBars["Edit Home"].buttons["Done"])
        }

        tap(tab("Libraries", in: app))
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            let scope = app.buttons["catalog.libraries.scope"]
            if scope.exists {
                tap(scope)
            } else {
                let overflow = app.navigationBars["Libraries"].buttons["TopOverflowBarButtonItem"]
                tap(overflow)
                let merge = app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch
                if !merge.exists {
                    tap(app.descendants(matching: .any)["Library Scope"].firstMatch)
                }
            }
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(tab("Home", in: app))
        enableListening()
        let row = app.descendants(matching: .any)["home.federated-listening"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        let alpha = app.buttons["Alpha Listening Track"].firstMatch
        let beta = app.buttons["Beta Listening Track"].firstMatch
        XCTAssertTrue(alpha.exists, app.debugDescription)
        XCTAssertTrue(beta.exists, app.debugDescription)
        XCTAssertLessThan(alpha.frame.minX, beta.frame.minX)
        let loaded = try await state()
        XCTAssertEqual(Set(loaded.audioOrigins), ["alpha", "beta"])
        XCTAssertTrue(loaded.starts.isEmpty)
        XCTAssertTrue(loaded.details.isEmpty)

        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8), app.debugDescription)
        tap(app.navigationBars["Unlock Profile"].buttons["Cancel"].firstMatch)
        XCTAssertTrue(pin.waitForNonExistence(timeout: 8))
        let cancelled = try await state()
        XCTAssertTrue(cancelled.starts.isEmpty)
        XCTAssertTrue(cancelled.details.isEmpty)

        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])
        tap(pin)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        let resume = app.buttons["detail.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Alpha Fresh Track"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(resume.label.contains("Resume"))
        let beforePlay = try await state()
        XCTAssertEqual(Set(beforePlay.details), ["alpha:shared-audio"])
        XCTAssertTrue(beforePlay.starts.isEmpty)
        XCTAssertTrue(beforePlay.streams.isEmpty)

        tap(resume)
        XCTAssertTrue(app.staticTexts["playback.audio.title"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(app.staticTexts["playback.audio.title"].label, "Alpha Fresh Track")
        var playing = try await state()
        for _ in 0..<30 where playing.starts.isEmpty || playing.streams.isEmpty {
            try await Task.sleep(for: .milliseconds(200))
            playing = try await state()
        }
        XCTAssertEqual(playing.starts, [.init(origin: "alpha", item: "shared-audio", ticks: 210_000_000)])
        XCTAssertEqual(Set(playing.streams), ["alpha:shared-audio"])
        tap(app.playerCloseControl)

        tap(app.navigationBars["Details"].buttons["BackButton"].firstMatch)
        enableListening()
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        let refused = app.buttons["Beta Refused Track"].firstMatch
        XCTAssertTrue(refused.exists, app.debugDescription)
        if !refused.isHittable { row.swipeLeft() }
        tap(refused)
        tap(app.buttons["Open on Beta Fixture"])
        XCTAssertTrue(app.alerts["Couldn’t Open Title"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(resume.exists)
        let final = try await state()
        XCTAssertEqual(final.denied, ["beta:refused-audio"])
        XCTAssertEqual(final.starts, playing.starts)
        XCTAssertEqual(Set(final.streams), ["alpha:shared-audio"])
        XCTAssertTrue(final.unexpected.isEmpty)
    }

    private struct FederatedListeningReceipt: Decodable {
        struct Start: Codable, Equatable {
            let origin: String
            let item: String
            let ticks: Int64
        }

        let audioOrigins: [String]
        let details: [String]
        let starts: [Start]
        let streams: [String]
        let denied: [String]
        let unexpected: [String]
    }

    private struct FederatedActivityReceipt: Decodable {
        let starts: [String: Int64]
        let startCounts: [String: Int]
        let streams: [String]
        let deniedDetails: [String]
        let unexpected: [String]
    }

    private func federatedActivityReceipt(_ fixture: URL, waitingFor item: String? = nil) async throws -> FederatedActivityReceipt {
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            let (data, response) = try await URLSession.shared.data(from: fixture.appending(path: "federated-activity/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(FederatedActivityReceipt.self, from: data)
            if item == nil || item.flatMap({ receipt.starts[$0] }) != nil { return receipt }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw NSError(domain: "Federated Home activity fixture", code: 1)
    }

    @MainActor
    func testSavedHomeNextUpCutoffMigratesExistingProfilesAndResetsTheLayout() async throws {
        let fixture = try homeNextUpCutoffFixture()
        let app: XCUIApplication
        if ProcessInfo.processInfo.environment["MOONFIN_HOME_NEXT_UP_CUTOFF_SEED_LEGACY"] == "1" {
            app = launchChooser()
            signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        } else {
            continueAfterFailure = false
            app = XCUIApplication()
            app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                                   "-alwaysAuthenticateSavedProfiles", "NO"]
            app.launch()
        }
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-unlimited"].waitForExistence(timeout: 12), app.debugDescription)
        _ = try await nextUpCutoffReceipt(fixture) { receipt in
            guard let initial = receipt.initialNextUp(on: "scope") else { return false }
            return initial.cutoff == nil && initial.user == "fixture"
        }
        let picker = openHomeNextUpCutoff(in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 8), "Edit Home needs the Jellyfin Next Up history cutoff.")
        chooseHomeNextUp("30 days", picker: picker, in: app)
        tap(app.buttons["Done"])
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-30"].waitForExistence(timeout: 12), app.debugDescription)
        let changed = try await nextUpCutoffReceipt(fixture) { $0.initialNextUp(on: "scope")?.within(days: 30) == true }
        XCTAssertEqual(changed.initialNextUp(on: "scope")?.user, "fixture")

        _ = openHomeNextUpCutoff(in: app)
        let restore = app.buttons["Restore Default Home"]
        scrollTo(restore, in: app)
        tap(restore)
        tap(app.buttons["Done"])
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-365"].waitForExistence(timeout: 12), app.debugDescription)
        _ = try await nextUpCutoffReceipt(fixture) { $0.initialNextUp(on: "scope")?.within(days: 365) == true }
    }

    @MainActor
    func testNewHomeNextUpCutoffKeepsOneBoundaryAcrossPagesAndRetiresTheOldWindow() async throws {
        let fixture = try homeNextUpCutoffFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("seerr"), with: app, password: nil)
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-365"].waitForExistence(timeout: 12), app.debugDescription)
        _ = try await nextUpCutoffReceipt(fixture) { $0.initialNextUp(on: "seerr")?.within(days: 365) == true }

        let picker = openHomeNextUpCutoff(in: app)
        chooseHomeNextUp("30 days", picker: picker, in: app)
        tap(app.buttons["Done"])
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-30"].waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await nextUpCutoffReceipt(fixture) { $0.initialNextUp(on: "seerr")?.within(days: 30) == true }
        let boundary = try XCTUnwrap(initial.initialNextUp(on: "seerr")?.cutoff)
        setCombinedHomeActivity(true, in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching & Next Up"].waitForExistence(timeout: 10), app.debugDescription)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("next-up-cutoff/hold"))
        tap(app.buttons["home.activity.loadMore"])
        let queued = try await nextUpCutoffReceipt(fixture) { $0.held }
        let page = try XCTUnwrap(queued.requests.last { $0.server == "seerr" && $0.path == "/Shows/NextUp" && $0.offset == 18 })
        XCTAssertEqual(page.cutoff, boundary)
        XCTAssertEqual(page.user, "fixture")
        XCTAssertTrue(queued.requests.filter { $0.path == "/UserItems/Resume" }.allSatisfy { $0.cutoff == nil })

        let unlimitedPicker = openHomeNextUpCutoff(in: app)
        chooseHomeNextUp("No limit", picker: unlimitedPicker, in: app)
        tap(app.buttons["Done"])
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-unlimited"].waitForExistence(timeout: 12), app.debugDescription)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("next-up-cutoff/release"))
        let final = try await nextUpCutoffReceipt(fixture) { $0.finished }
        XCTAssertTrue(app.buttons["catalog.item.cutoff-next-unlimited"].exists)
        XCTAssertFalse(app.buttons["catalog.item.cutoff-next-retired"].exists)
        XCTAssertEqual(final.initialNextUp(on: "seerr")?.user, "fixture")
        XCTAssertNil(final.initialNextUp(on: "seerr")?.cutoff)
    }

    @MainActor
    private func openHomeNextUpCutoff(in app: XCUIApplication) -> XCUIElement {
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 10), app.debugDescription)
        return app.descendants(matching: .any)["home.activity.next-up-cutoff"].firstMatch
    }

    @MainActor
    private func chooseHomeNextUp(_ label: String, picker: XCUIElement, in app: XCUIApplication) {
        tap(picker)
        tap(app.buttons[label].firstMatch)
    }

    private struct NextUpCutoffReceipt: Decodable {
        struct Request: Decodable {
            let server: String
            let path: String
            let offset: Int
            let cutoff: String?
            let recordedAt: Double
            let user: String?

            func within(days: Int) -> Bool {
                guard let cutoff, cutoff.hasSuffix("Z"),
                      let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: cutoff.contains(".")).parse(cutoff) else { return false }
                return abs(recordedAt - date.timeIntervalSince1970 - Double(days * 86_400)) < 8
            }
        }

        let requests: [Request]
        let held: Bool
        let finished: Bool

        func initialNextUp(on server: String) -> Request? {
            requests.last { $0.server == server && $0.path == "/Shows/NextUp" && $0.offset == 0 }
        }
    }

    private func homeNextUpCutoffFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_HOME_NEXT_UP_CUTOFF_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the opt-in Jellyfin Next Up cutoff fixture.")
        }
        return try fixtureURL()
    }

    private func nextUpCutoffReceipt(_ fixture: URL, until condition: (NextUpCutoffReceipt) -> Bool) async throws -> NextUpCutoffReceipt {
        let url = fixture.appendingPathComponent("next-up-cutoff/state")
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(NextUpCutoffReceipt.self, from: data)
            if condition(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Next Up cutoff fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Expected authenticated Next Up boundary never arrived."])
    }

    @MainActor
    func testCombinedHomeActivityPagesIndependentlyAndRetainsDisplayedOrder() async throws {
        let fixture = try homeActivityPagingFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        setCombinedHomeActivity(true, in: app)
        let first = app.buttons["catalog.item.paging-resume-start"]
        let following = app.buttons["catalog.item.paging-next-start"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(following.exists, app.debugDescription)
        XCTAssertLessThan(first.frame.minX, following.frame.minX)
        let more = app.buttons["home.activity.loadMore"]
        XCTAssertTrue(more.waitForExistence(timeout: 8), "The combined shelf needs a native paging control.")
        let originalX = first.frame.minX
        tap(more)
        let firstPage = try await waitForHomeActivityPaging(at: fixture) {
            $0.requests.filter { $0.server == "scope" }.count == 2
        }
        XCTAssertEqual(Set(firstPage.requests.filter { $0.server == "scope" }), [
            .init(server: "scope", source: "resume", offset: 18, status: 200),
            .init(server: "scope", source: "next", offset: 18, status: 503),
        ])
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: more)
        await fulfillment(of: [ready], timeout: 10)
        XCTAssertEqual(first.frame.minX, originalX, accuracy: 1)
        XCTAssertLessThan(first.frame.minX, following.frame.minX)

        tap(more)
        let retried = try await waitForHomeActivityPaging(at: fixture) {
            $0.requests.filter { $0.server == "scope" }.count == 3
        }
        XCTAssertEqual(retried.requests.last(where: { $0.server == "scope" }),
                       .init(server: "scope", source: "next", offset: 18, status: 200))
        XCTAssertTrue(more.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(first.frame.minX, originalX, accuracy: 1)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.paging-next-start").count, 1)
        let shelf = try XCTUnwrap(app.scrollViews.containing(.button, identifier: "catalog.item.paging-resume-start")
            .allElementsBoundByIndex.last)
        let later = app.buttons["catalog.item.paging-next-later"]
        let prior = app.buttons["catalog.item.paging-resume-later"]
        let viewport = shelf.frame.intersection(app.frame)
        XCTAssertFalse(viewport.isEmpty, app.debugDescription)
        let appOrigin = app.coordinate(withNormalizedOffset: .zero)
        let start = appOrigin.withOffset(CGVector(dx: viewport.maxX - app.frame.minX - 30, dy: viewport.midY - app.frame.minY))
        let end = appOrigin.withOffset(CGVector(dx: viewport.minX - app.frame.minX + 30, dy: viewport.midY - app.frame.minY))
        for _ in 0..<6 {
            if later.exists {
                let frame = later.frame
                if viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) { break }
            }
            start.press(forDuration: 0.06, thenDragTo: end)
        }
        XCTAssertLessThan(prior.frame.minX, later.frame.minX)
        tap(later)
        XCTAssertTrue(app.staticTexts["Exact Paged Episode Details"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testCombinedHomeActivityDropsTheHeldPageWhenRestoringSeparateRows() async throws {
        let fixture = try homeActivityPagingFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("seerr"), with: app, password: nil)
        setCombinedHomeActivity(true, in: app)
        let more = app.buttons["home.activity.loadMore"]
        tap(more)
        _ = try await waitForHomeActivityPaging(at: fixture) { $0.held }
        setCombinedHomeActivity(false, in: app)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("activity-paging/release"))
        XCTAssertTrue(app.staticTexts["catalog.shelf.heading.builtin:next"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.item.paging-retired"].waitForExistence(timeout: 3))
        XCTAssertFalse(more.exists)
    }

    private struct HomeActivityPagingReceipt: Decodable {
        struct Request: Decodable, Hashable {
            let server: String
            let source: String
            let offset: Int
            let status: Int
        }

        let requests: [Request]
        let held: Bool
    }

    private func homeActivityPagingFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_HOME_ACTIVITY_PAGING_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the native Home activity paging fixture.")
        }
        return try fixtureURL()
    }

    private func waitForHomeActivityPaging(at fixture: URL,
                                             until condition: (HomeActivityPagingReceipt) -> Bool) async throws -> HomeActivityPagingReceipt {
        let url = fixture.appendingPathComponent("activity-paging/state")
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(HomeActivityPagingReceipt.self, from: data)
            if condition(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Home activity paging fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Expected paging request never arrived."])
    }

    private func combinedHomeActivityFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_COMBINED_HOME_ACTIVITY_FIXTURE"] == "1" else {
            throw XCTSkip("Run this opt-in test with the combined Home activity fixture.")
        }
        return try fixtureURL()
    }

    @MainActor
    private func setCombinedHomeActivity(_ enabled: Bool, in app: XCUIApplication) {
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 10), app.debugDescription)
        let preference = app.switches["home.activity.merge"]
        let exists = preference.waitForExistence(timeout: 8)
        XCTAssertTrue(exists, "Edit Home needs the Merge Continue Watching and Next Up switch.")
        guard exists else { return }
        let value = enabled ? "1" : "0"
        if preference.value as? String != value {
            preference.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: preference)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed, app.debugDescription)
        tap(app.buttons["Done"])
    }

    @MainActor
    func testStudioPrefixSearchUsesTheAuthenticatedCatalogStudioFilter() throws {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("seerr"), with: app, password: nil)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        XCTAssertTrue(app.buttons["catalog.library.books"].waitForExistence(timeout: 8), app.debugDescription)
        openSearch(in: app)

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("STUDIO:Moonfin Studio")
        XCTAssertTrue(app.buttons["Movie by Moonfin Studio"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Requests"].exists)
        XCTAssertFalse(app.staticTexts["People"].exists)
        XCTAssertFalse(app.staticTexts["Channels"].exists)
    }

    @MainActor
    func testOrdinarySingleWordSearchSeparatesRequestsAndOpensTheAuthenticatedSeerrTitle() throws {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("seerr"), with: app, password: nil)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        XCTAssertTrue(app.buttons["catalog.library.books"].waitForExistence(timeout: 8), app.debugDescription)
        openSearch(in: app)

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Arrival")
        XCTAssertTrue(app.buttons["Arrival Library Film"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Arrival Actor"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Arrival Channel"].waitForExistence(timeout: 10))
        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        tap(categories)
        tap(app.buttons["Requests"])
        XCTAssertFalse(app.buttons["Arrival Library Film"].exists)
        XCTAssertFalse(app.buttons["Arrival Blocklisted"].exists)
        let result = app.buttons["catalog.search.seerr.movie:4242"]
        tap(result)
        XCTAssertTrue(app.staticTexts["Authenticated request details"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testReadingRoomSearchScopesBothBookTypesAndRestoresGlobalPeopleAndChannels() throws {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("scope"), with: app, password: nil)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        XCTAssertTrue(app.buttons["catalog.library.books"].waitForExistence(timeout: 8), app.debugDescription)
        openSearch(in: app)
        let libraryScope = app.buttons["catalog.search.library-scope"]
        tap(libraryScope)
        tap(app.buttons["Scope Reading Room"])

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Orion")
        XCTAssertTrue(app.buttons["Orion Local Book"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Orion Local Audiobook"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Orion Global Film"].exists)
        XCTAssertFalse(app.buttons["Orion Person"].exists)
        XCTAssertFalse(app.buttons["Orion Broadcast"].exists)

        tap(libraryScope)
        tap(app.buttons["All Libraries"])
        XCTAssertTrue(app.buttons["Orion Global Film"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Orion Person"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Orion Broadcast"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Orion Local Book"].exists)
    }

    @MainActor
    func testSearchesTwoOpenServersAndUsesTheForeignProfilesPINBeforeShowingItsTitle() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.tabBars.buttons["Search"])
        tap(app.buttons["catalog.search.scope"])
        tap(app.buttons["All Open Servers"])

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alien")
        openAlphaTitle(in: app)
    }

    @MainActor
    func testMergedLibraryAlphabetCancelsAStalePageAndOpensTheReachableProvider() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_MERGED_LIBRARY_ALPHABET_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local merged-library alphabet fixture.")
        }
        let fixture = try fixtureURL()
        let app = try launchWithTwoOpenServers()
        tap(tab("Libraries", in: app))
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        XCTAssertTrue(app.staticTexts["Some servers couldn’t be browsed."].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["catalog.item.merged-before-0"].exists)
        let result = app.buttons["catalog.item.shared"]
        XCTAssertFalse(result.exists)

        let options = app.buttons["catalog.merged.view-options"]
        let scrub = app.buttons["catalog.alphabet.rail.Z"]
        XCTAssertFalse(scrub.exists)
        tap(options)
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)
        tap(scrub)

        let pending = fixture.appendingPathComponent("merged-alphabet/pending")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        var fetched = false
        while clock.now < deadline {
            let (data, _) = try await URLSession.shared.data(from: pending)
            fetched = try JSONDecoder().decode(Bool.self, from: data)
            if fetched { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(fetched, "The alphabet jump must page using the reachable provider.")

        tap(options)
        tap(app.buttons["Favorites Only"].firstMatch)
        let favorite = app.buttons["catalog.item.merged-favorite"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 10), app.debugDescription)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("merged-alphabet/release"))
        XCTAssertFalse(result.exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["Alpha Feature Details"].exists)

        tap(options)
        tap(app.buttons["Favorites Only"].firstMatch)
        XCTAssertTrue(app.buttons["catalog.item.merged-before-0"].waitForExistence(timeout: 10), app.debugDescription)
        tap(scrub)
        XCTAssertTrue(result.waitForExistence(timeout: 12) && result.isHittable, app.debugDescription)
        XCTAssertEqual(result.label, "A Later Film")
        tap(result)
        tap(app.buttons["Open on Alpha Fixture"])
        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.staticTexts["Alpha Feature Details"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])
        XCTAssertTrue(app.staticTexts["Alpha Feature Details"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Beta Feature Details"].exists)
        XCTAssertTrue(tab("Libraries", in: app).isSelected)
    }

    @MainActor
    func testMergedMovieLibraryUsesBothServersAndKeepsTheLibrariesTabWhenOpeningATitle() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.tabBars.buttons["Libraries"])
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        openAlphaTitle(in: app)
        XCTAssertTrue(app.tabBars.buttons["Libraries"].isSelected)
    }

    @MainActor
    func testPeopleArrivingLateKeepsTheSelectedMovieCategoryAndChannelNamesAreSearchable() async throws {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("alpha"), with: app)
        tap(app.tabBars.buttons["Search"])

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alice")
        XCTAssertTrue(app.buttons["Alice Film"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Alice Actor"].exists)

        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        tap(categories)
        tap(app.buttons["Movies"])
        XCTAssertFalse(app.buttons["Alice Show"].exists)

        _ = try await URLSession.shared.data(from: url.appendingPathComponent("release-people"))
        tap(categories)
        XCTAssertTrue(app.buttons["People"].waitForExistence(timeout: 10))
        XCTAssertEqual(categories.value as? String, "Movies")
        tap(app.buttons["All Results"])
        XCTAssertTrue(app.buttons["Alice Actor"].waitForExistence(timeout: 10))

        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Alice".count) + "tele CULT")
        XCTAssertTrue(app.buttons["Télé Culture"].waitForExistence(timeout: 10))
    }


    // test/data/repositories/search_repository_groups_test.dart
    @MainActor
    func testJellyfinGlobalSearchRecoversGroupsFromAnEpisodeHeavyPage() async throws {
        let fixture = try jellyfinSearchGroupsFixture()
        let previous = try await searchGroupRequests(at: fixture, term: "atlas needle").count
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Atlas Needle")

        let recovered = app.buttons["catalog.item.group-movie-recovered"]
        XCTAssertTrue(recovered.waitForExistence(timeout: 12), "The full page should not hide a matching movie.")
        tapSearchCategory("Movies", in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.group-movie-primary").count, 1)
        XCTAssertTrue(recovered.exists)
        tapSearchCategory("TV Shows", in: app)
        XCTAssertTrue(app.buttons["catalog.item.group-series"].exists)
        tapSearchCategory("Collections", in: app)
        XCTAssertTrue(app.buttons["catalog.item.group-collection"].exists)
        tapSearchCategory("Programs", in: app)
        XCTAssertTrue(app.buttons["catalog.item.group-program"].exists)
        tapSearchCategory("Movies", in: app)
        tap(recovered)
        XCTAssertTrue(app.staticTexts["Recovered Movie Details"].waitForExistence(timeout: 10), app.debugDescription)

        let requests = try await searchGroupRequests(at: fixture, term: "atlas needle").dropFirst(previous)
        XCTAssertEqual(requests.filter { $0.shape == "initial" }.count, 1)
        XCTAssertFalse(requests.contains { $0.types == "Episode" })
        XCTAssertTrue(requests.contains { $0.types == "Folder,CollectionFolder,UserView" && $0.shape == "refill" })
        XCTAssertTrue(requests.allSatisfy { $0.server == "scope" })
    }

    @MainActor
    func testJellyfinGlobalSearchDoesNotRefillShortOrScopedResults() async throws {
        let fixture = try jellyfinSearchGroupsFixture()
        let shortPrevious = try await searchGroupRequests(at: fixture, term: "short needle").count
        let scopedPrevious = try await searchGroupRequests(at: fixture, term: "scoped needle").count
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        XCTAssertTrue(app.buttons["catalog.library.books"].waitForExistence(timeout: 8), app.debugDescription)
        openSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Short Needle")
        XCTAssertTrue(app.buttons["catalog.item.group-short"].waitForExistence(timeout: 10))
        let short = try await searchGroupRequests(at: fixture, term: "short needle").dropFirst(shortPrevious)
        XCTAssertEqual(short.map(\.shape), ["initial"])

        tap(app.buttons["catalog.search.library-scope"])
        tap(app.buttons["Scope Reading Room"])
        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Short Needle".count) + "Scoped Needle")
        XCTAssertTrue(app.buttons["catalog.item.group-book-0"].waitForExistence(timeout: 10))
        tapSearchCategory("Audiobooks", in: app)
        XCTAssertTrue(app.buttons["catalog.item.group-audiobook"].waitForExistence(timeout: 10), app.debugDescription)
        let scoped = try await searchGroupRequests(at: fixture, term: "scoped needle").dropFirst(scopedPrevious)
        XCTAssertEqual(scoped.map(\.shape).sorted(), ["scoped", "scoped"])
        XCTAssertEqual(scoped.compactMap(\.types).sorted(), ["AudioBook", "Book"])
    }

    @MainActor
    func testJellyfinGlobalSearchIgnoresARefillForAnEarlierQuery() async throws {
        let fixture = try jellyfinSearchGroupsFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Stale Needle")
        try await waitForJellyfinSearchRefill("stale", at: fixture)

        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Stale Needle".count) + "Fresh Needle")
        let current = app.buttons["catalog.item.group-fresh"]
        XCTAssertTrue(current.waitForExistence(timeout: 10), app.debugDescription)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("group-search/release/stale"))
        XCTAssertFalse(app.buttons["catalog.item.group-delayed"].waitForExistence(timeout: 2))
        XCTAssertTrue(current.exists)
    }

    @MainActor
    func testJellyfinGlobalSearchIgnoresARefillFromThePreviousProfile() async throws {
        let fixture = try jellyfinSearchGroupsFixture()
        let previous = try await searchGroupRequests(at: fixture, term: "profile needle").count
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Profile Needle")
        try await waitForJellyfinSearchRefill("profile", at: fixture)
        if app.keyboards.firstMatch.exists {
            tap(app.keyboards.buttons["Search"])
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let settings = app.tabBars.buttons["Settings"].firstMatch
        for _ in 0..<4 where !settings.isHittable { app.swipeDown() }
        XCTAssertTrue(settings.isHittable, app.debugDescription)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["Switch or Add Account"])
        signIn(on: fixture.appendingPathComponent("beta"), with: app, password: nil)
        openSearch(in: app)
        let currentField = app.searchFields.firstMatch
        tap(currentField)
        currentField.typeText("Profile Needle")
        let current = app.buttons["catalog.item.group-new-profile"]
        XCTAssertTrue(current.waitForExistence(timeout: 10), app.debugDescription)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("group-search/release/profile"))
        XCTAssertFalse(app.buttons["catalog.item.group-delayed"].waitForExistence(timeout: 2))
        XCTAssertTrue(current.exists)
        let requests = try await searchGroupRequests(at: fixture, term: "profile needle").dropFirst(previous)
        XCTAssertEqual(requests.filter { $0.server == "beta" }.map(\.shape), ["initial"])
    }

    private struct SearchGroupRequest: Decodable {
        let server: String
        let term: String
        let shape: String
        let types: String?
    }

    private func jellyfinSearchGroupsFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_SEARCH_GROUPS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local Jellyfin search groups fixture.")
        }
        return try fixtureURL()
    }

    private func searchGroupRequests(at fixture: URL, term: String) async throws -> [SearchGroupRequest] {
        let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("group-search/requests"))
        return try JSONDecoder().decode([SearchGroupRequest].self, from: data).filter { $0.term == term }
    }

    private func waitForJellyfinSearchRefill(_ key: String, at fixture: URL) async throws {
        let url = fixture.appendingPathComponent("group-search/pending/\(key)")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            let (data, _) = try await URLSession.shared.data(from: url)
            if try JSONDecoder().decode(Bool.self, from: data) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The Jellyfin Movie refill did not start.")
    }

    @MainActor
    private func tapSearchCategory(_ category: String, in app: XCUIApplication) {
        tap(app.descendants(matching: .any)["catalog.search.category"].firstMatch)
        tap(app.buttons[category].firstMatch)
    }


    // Flutter SearchScreen keeps a manual category when a different result group arrives late.
    // test/ui/screens/search/search_late_people_test.dart
    @MainActor
    func testDiscoverPushesRequestsFirstSearchAndPreservesItsInlineSearchOnBack() async throws {
        let fixture = try requestsFirstFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("seerr"), with: app, password: nil)
        openDiscover(in: app)
        XCTAssertTrue(app.buttons["seerr.discovery.search-libraries"].waitForExistence(timeout: 8),
                      "Discover needs the authorized global Search shortcut.")
        let discoverSearch = app.searchFields.firstMatch
        if !discoverSearch.exists { app.swipeDown() }
        tap(discoverSearch)
        discoverSearch.typeText("Discover Needle")
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:5500"].waitForExistence(timeout: 10), app.debugDescription)
        dismissSearchKeyboard(in: app)

        pushRequestsFirstSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Request Needle")
        XCTAssertTrue(app.buttons["Request Library Movie"].waitForExistence(timeout: 10), app.debugDescription)
        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        XCTAssertEqual(categories.value as? String, "All Results")
        XCTAssertFalse(app.buttons["catalog.search.seerr.movie:5511"].exists)
        try await waitForRequestsFirstSearch("request", at: fixture)
        try await releaseRequestsFirstSearch("request", at: fixture)

        let title = app.buttons["catalog.search.seerr.movie:5511"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(categories.value as? String, "Requests")
        XCTAssertFalse(app.buttons["Request Library Movie"].exists)
        tap(title)
        XCTAssertTrue(app.staticTexts["Authenticated Requests-first Details"].waitForExistence(timeout: 10), app.debugDescription)
        let receipt = try await requestsFirstReceipt(at: fixture)
        XCTAssertEqual(receipt.detailReads, ["movie/5511"])
        XCTAssertTrue(receipt.mutations.isEmpty)

        tap(app.navigationBars.firstMatch.buttons["BackButton"].firstMatch)
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 10), app.debugDescription)
        let searchBar = app.navigationBars["Search"]
        let searchBack = searchBar.buttons["BackButton"].firstMatch
        if !searchBack.exists {
            let close = searchBar.buttons["Close"]
            tap(close.isHittable ? close : searchBar.buttons["Cancel"])
        }
        tap(searchBack)
        XCTAssertTrue(app.navigationBars["Discover"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Discover Needle")
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:5500"].exists)
    }

    @MainActor
    func testRequestsFirstSearchKeepsAManualCategoryUntilTheNextTerm() async throws {
        let fixture = try requestsFirstFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("seerr"), with: app, password: nil)
        openDiscover(in: app)
        pushRequestsFirstSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Manual Needle")
        XCTAssertTrue(app.buttons["Manual Library Movie"].waitForExistence(timeout: 10), app.debugDescription)
        try await waitForRequestsFirstSearch("manual", at: fixture)
        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        tapSearchCategory("Movies", in: app)
        try await releaseRequestsFirstSearch("manual", at: fixture)
        tap(categories)
        XCTAssertTrue(app.buttons["Requests"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(categories.value as? String, "Movies")
        tap(app.buttons["Movies"].firstMatch)
        XCTAssertFalse(app.buttons["catalog.search.seerr.movie:5512"].exists)
        XCTAssertTrue(app.buttons["Manual Library Movie"].exists)

        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Manual Needle".count) + "Fresh Request")
        XCTAssertTrue(app.buttons["catalog.search.seerr.movie:5513"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(categories.value as? String, "Requests")
    }

    @MainActor
    func testRequestsFirstSearchOmitsTheShortcutForSignedOutDiscovery() throws {
        let fixture = try requestsFirstFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("signedout"), with: app, password: nil)
        openDiscover(in: app)
        XCTAssertTrue(app.staticTexts["Sign In to Seerr"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.discovery.search-libraries"].exists)
    }

    @MainActor
    func testRequestsFirstSearchIgnoresAResponseFromThePreviousProfile() async throws {
        let fixture = try requestsFirstFixture()
        let app = launchChooser()
        signIn(on: fixture.appendingPathComponent("seerr"), with: app, password: nil)
        openDiscover(in: app)
        pushRequestsFirstSearch(in: app)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Stale Request")
        XCTAssertTrue(app.buttons["Stale Library Movie"].waitForExistence(timeout: 10), app.debugDescription)
        try await waitForRequestsFirstSearch("stale", at: fixture)
        dismissSearchKeyboard(in: app)

        let settings = app.tabBars.buttons["Settings"].firstMatch
        for _ in 0..<4 where !settings.isHittable { app.swipeDown() }
        XCTAssertTrue(settings.isHittable, app.debugDescription)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["Switch or Add Account"])
        signIn(on: fixture.appendingPathComponent("scope"), with: app, password: nil)
        openSearch(in: app)
        let currentField = app.searchFields.firstMatch
        tap(currentField)
        currentField.typeText("Stale Request")
        let currentMovie = app.buttons["Current Profile Library Movie"].firstMatch
        XCTAssertTrue(currentMovie.waitForExistence(timeout: 10), app.debugDescription)

        try await releaseRequestsFirstSearch("stale", at: fixture)
        XCTAssertFalse(app.buttons["catalog.search.seerr.movie:5514"].waitForExistence(timeout: 2))
        XCTAssertTrue(currentMovie.exists)
        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        XCTAssertEqual(categories.value as? String, "All Results")
        let receipt = try await requestsFirstReceipt(at: fixture)
        XCTAssertEqual(receipt.searches.filter { $0.term == "Stale Request" }.map(\.server), ["seerr"])
        XCTAssertTrue(receipt.mutations.isEmpty)
    }

    private struct RequestsFirstReceipt: Decodable {
        struct Entry: Decodable {
            let term: String
            let server: String
        }

        let searches: [Entry]
        let detailReads: [String]
        let mutations: [String]
    }

    private func requestsFirstFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_REQUESTS_FIRST_SEARCH_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local Requests-first Search fixture.")
        }
        return try fixtureURL()
    }

    private func requestsFirstReceipt(at fixture: URL) async throws -> RequestsFirstReceipt {
        let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("requests-first/receipt"))
        return try JSONDecoder().decode(RequestsFirstReceipt.self, from: data)
    }

    private func waitForRequestsFirstSearch(_ key: String, at fixture: URL) async throws {
        let url = fixture.appendingPathComponent("requests-first/pending/\(key)")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            let (data, _) = try await URLSession.shared.data(from: url)
            if try JSONDecoder().decode(Bool.self, from: data) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The authorized Seerr search did not reach the fixture.")
    }

    private func releaseRequestsFirstSearch(_ key: String, at fixture: URL) async throws {
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("requests-first/release/\(key)"))
    }

    @MainActor
    private func openDiscover(in app: XCUIApplication) {
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        tap(app.buttons["catalog.seerr"].firstMatch)
        XCTAssertTrue(app.navigationBars["Discover"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func pushRequestsFirstSearch(in app: XCUIApplication) {
        let action = app.buttons["seerr.discovery.search-libraries"]
        XCTAssertTrue(action.waitForExistence(timeout: 8), "Discover needs the authorized global Search shortcut.")
        tap(action)
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.tabBars.buttons["Libraries"].isSelected)
    }

    @MainActor
    private func dismissSearchKeyboard(in app: XCUIApplication) {
        if app.keyboards.firstMatch.exists {
            tap(app.keyboards.buttons["Search"])
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        }
    }

    @MainActor
    private func enableMergedHomeGenres(in app: XCUIApplication) {
        tap(app.buttons.matching(identifier: "rectangle.stack").firstMatch)
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(app.buttons.matching(identifier: "house").firstMatch)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let toggle = app.switches["home.row.builtin:genres"].firstMatch
        scrollTo(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        if toggle.value as? String == "0" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        XCTAssertEqual(toggle.value as? String, "1", app.debugDescription)
        tap(app.buttons["Done"])
    }

    @MainActor
    private func showMergedLibraryFilter(_ group: String, choice: String, in app: XCUIApplication) {
        tap(app.buttons["catalog.merged.view-options"])
        if app.buttons[choice].firstMatch.exists { return }
        if ["Quality", "Features", "Source", "Series Status"].contains(group), !app.buttons[group].firstMatch.exists {
            tap(app.buttons["Video"].firstMatch)
        }
        if ["Content Ratings", "My Rating"].contains(group), !app.buttons[group].firstMatch.exists {
            tap(app.buttons["Ratings"].firstMatch)
        }
        tap(app.buttons[group].firstMatch)
    }

    @MainActor
    private func launchWithTwoOpenServers(usingPublicProfiles: Bool = false,
                                          betaServerType: String? = nil) throws -> XCUIApplication {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("alpha"), with: app, usingPublicProfiles: usingPublicProfiles)
        let settings = tab("Settings", in: app)
        for _ in 0..<4 where !settings.isHittable { app.swipeDown() }
        XCTAssertTrue(settings.isHittable, app.debugDescription)
        let settingsBar = app.navigationBars["Settings"]
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !settingsBar.waitForExistence(timeout: 3) {
            XCUIDevice.shared.press(.home)
            app.activate()
            tap(settings)
        }
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["Switch or Add Account"])
        signIn(on: url.appendingPathComponent("beta"), with: app, usingPublicProfiles: usingPublicProfiles,
               serverType: betaServerType)
        return app
    }

    private func fixtureURL() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FEDERATED_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local multi-server search fixture.")
        }
        return url
    }

    @MainActor
    private func launchChooser() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()

        return app
    }

    @MainActor
    private func openAlphaTitle(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Beta Alien")).firstMatch
            .waitForExistence(timeout: 12))
        let alpha = app.buttons.matching(NSPredicate(format: "label == %@", "Alpha Alien")).firstMatch
        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])

        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.staticTexts["Alpha Feature Details"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])

        XCTAssertTrue(app.staticTexts["Alpha Feature Details"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        XCTAssertFalse(app.staticTexts["Beta Feature Details"].exists)
    }

    @MainActor
    private func signIn(on address: URL, with app: XCUIApplication, password: String? = "fixture-password",
                        usingPublicProfiles: Bool = false, serverType: String? = nil) {
        let addressField = app.textFields["login.address"]
        scrollTo(addressField, in: app)
        if let serverType {
            let type = app.buttons["login.type"]
            scrollTo(type, in: app)
            tap(type)
            tap(app.buttons[serverType].firstMatch)
            scrollTo(addressField, in: app)
        }
        tap(addressField)
        addressField.typeText(address.absoluteString)
        if usingPublicProfiles {
            XCTAssertEqual(addressField.value as? String, address.absoluteString)
            let browse = app.buttons["login.publicProfiles"]
            scrollTo(browse, in: app, aboveKeyboard: true)
            tap(browse)
            let profile = app.buttons["fixture-viewer"]
            if !profile.waitForExistence(timeout: 3) {
                scrollTo(browse, in: app, aboveKeyboard: true)
                browse.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
            }
            let accountForm = app.collectionViews.containing(.textField, identifier: "login.address").firstMatch
            if !profile.isHittable, accountForm.exists {
                let start = accountForm.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.86))
                let end = accountForm.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.50))
                for _ in 0..<4 where !profile.isHittable {
                    start.press(forDuration: 0.05, thenDragTo: end)
                }
            }
            XCTAssertTrue(profile.waitForExistence(timeout: 10), app.debugDescription)
            tap(profile)
            if address.lastPathComponent == "alpha" {
                let pin = app.secureTextFields["profilePIN.verify"]
                tap(pin)
                pin.typeText("4821")
                tap(app.buttons["Unlock"])
            }
        } else {
            let username = app.textFields["login.username"]
            scrollTo(username, in: app)
            tap(username)
            username.typeText("fixture-viewer")
            if let password {
                let field = app.secureTextFields["login.password"]
                scrollTo(field, in: app)
                tap(field)
                field.typeText(password)
            }
            let signIn = app.buttons["login.signIn"]
            scrollTo(signIn, in: app)
            tap(signIn)
        }
        XCTAssertTrue(addressField.waitForNonExistence(timeout: 12))
        if password != nil && !usingPublicProfiles {
            let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
            if postponePasswordSave.waitForExistence(timeout: 3) { postponePasswordSave.tap() }
        }
        XCTAssertTrue(tab("Home", in: app).waitForExistence(timeout: 12))
    }

    @MainActor
    private func openSearch(in app: XCUIApplication) {
        let tab = app.buttons.matching(identifier: "magnifyingglass").firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        if !tab.isHittable { app.swipeDown() }
        XCTAssertTrue(tab.isHittable, app.debugDescription)
        tab.tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, aboveKeyboard: Bool = false) {
        for _ in 0..<18 {
            let keyboard = app.keyboards.firstMatch
            if aboveKeyboard, keyboard.exists {
                let window = app.frame
                let keyboardTop = keyboard.frame.minY
                if element.exists, element.isHittable, element.frame.midY < keyboardTop - 12 { return }
                let startY = max(0.35, (keyboardTop - window.minY - 40) / window.height)
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: startY))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.25))
                start.press(forDuration: 0.05, thenDragTo: end)
            } else {
                if element.exists, element.isHittable { return }
                app.swipeUp()
            }
        }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Expected \(element)")
        element.tap()
    }
}
#endif

#if os(tvOS)
final class FederatedSearchUITests: XCTestCase {
    // Pinned merged Browse supports the same four flat Movie and Series groupings as local Browse.
    @MainActor
    func testStockAppleTVLinkedJellyfinGroupsMoviesAndSeriesByTheOwningProfile() async throws {
        try await verifyStockAppleTVLinkedLibrary()
    }

    @MainActor
    func testStockAppleTVLinkedJellyfinDetailsReturnsToOwnerLibrariesImmediately() async throws {
        try await verifyStockAppleTVLinkedLibrary(detailsBack: .immediate)
    }

    @MainActor
    func testStockAppleTVLinkedJellyfinDetailsReturnsToOwnerLibrariesAfterSettling() async throws {
        try await verifyStockAppleTVLinkedLibrary(detailsBack: .settled)
    }

    private enum DetailsBack { case immediate, settled }

    @MainActor
    private func verifyStockAppleTVLinkedLibrary(detailsBack: DetailsBack? = nil) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_LINKED_GROUPS_"
        guard let origin = environment[prefix + "ORIGIN_URL"].flatMap(URL.init(string:)),
              let owner = environment[prefix + "OWNER_URL"].flatMap(URL.init(string:)),
              origin.host == "127.0.0.1", owner.host == "127.0.0.1", origin.port != owner.port,
              let key = environment[prefix + "KEY"],
              let movieID = environment[prefix + "ORIGIN_MOVIE"], let seriesID = environment[prefix + "ORIGIN_SERIES"] else {
            throw XCTSkip("Run the two disposable stock Jellyfin Apple TV linked library fixtures and hosted seed.")
        }
        XCTAssertEqual(movieID, environment[prefix + "OWNER_MOVIE"])
        XCTAssertEqual(seriesID, environment[prefix + "OWNER_SERIES"])
        continueAfterFailure = false

        struct Receipt: Decodable {
            struct Page: Decodable, Equatable {
                let kind: String
                let offset: Int
                let authorized: Bool
                let fields: String
                let recursive: String
                let type: String
            }
            struct Detail: Decodable, Equatable {
                let item: String
                let authorized: Bool
                let status: Int
            }
            let pages: [Page]
            let details: [Detail]
            let disallowed: Int
            let transport: Int
            let writes: Int
        }
        func receipt(_ server: URL) async throws -> Receipt {
            var request = URLRequest(url: server.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ server: URL, when ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var state = try await receipt(server)
            while !ready(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt(server)
            }
            XCTAssertTrue(ready(state), "Expected the exact authorized stock Jellyfin receipt.")
            return state
        }
        func expectBothCursors(_ kind: String, type: String) async throws {
            for server in [origin, owner] {
                let state = try await received(server) { $0.pages.contains { $0.kind == kind && $0.offset == 60 } }
                let pages = state.pages.filter { $0.kind == kind }
                XCTAssertEqual(pages.map(\.offset), [0, 60])
                XCTAssertTrue(pages.allSatisfy { $0.authorized && $0.type == type && $0.recursive == "true" &&
                    Set($0.fields.split(separator: ",")).isSuperset(of: ["Genres", "Studios"]) })
            }
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        let home = element("Home")
        let libraries = element("Libraries")
        let search = element("Search")
        let settings = element("Settings")
        let viewOptions = element("catalog.merged.view-options")
        let group = element("Group By")
        let details = app.navigationBars["Details"]
        func focusContains(_ match: (any XCUIElementSnapshot) -> Bool) -> Bool {
            guard let snapshot = try? app.snapshot() else { return false }
            func contains(_ item: any XCUIElementSnapshot) -> Bool {
                match(item) || item.children.contains(where: contains)
            }
            var pending: [(any XCUIElementSnapshot, (any XCUIElementSnapshot)?)] = [(snapshot, nil)]
            while let (item, focusContainer) = pending.popLast() {
                let container = [.cell, .button].contains(item.elementType) ? item : focusContainer
                if item.hasFocus && (contains(item) || (container.map(contains) ?? false)) { return true }
                pending.append(contentsOf: item.children.map { ($0, container) })
            }
            return false
        }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists else { return false }
            if target.hasFocus || target.otherElements.allElementsBoundByAccessibilityElement.contains(where: { $0.exists && $0.hasFocus }) {
                return true
            }
            let identifier = target.identifier
            return !identifier.isEmpty && focusContains { $0.identifier == identifier }
        }
        func menuFocused(_ title: String) -> Bool { focusContains { $0.label == title || $0.identifier == title } }
        func focusTab(_ target: XCUIElement) {
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
            let tabs = [home, libraries, settings, search]
            let position = tabs.firstIndex(of: target) ?? 0
            for _ in 0..<8 where !tabs.contains(where: focused) { remote.press(.up) }
            for _ in 0..<5 where !focused(target) {
                remote.press((tabs.firstIndex(where: focused) ?? 0) > position ? .left : .right)
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }
        func switchViewer(to server: String) {
            focusTab(settings)
            let chooser = element("Switch or Add Account")
            if !chooser.waitForExistence(timeout: 2) { remote.press(.select) }
            for _ in 0..<18 where !menuFocused("Switch or Add Account") { remote.press(.down) }
            XCTAssertTrue(menuFocused("Switch or Add Account"), app.debugDescription)
            remote.press(.select)
            let profile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", server)).firstMatch
            XCTAssertTrue(profile.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !focusContains({ $0.label.contains(server) }) { remote.press(.down) }
            for _ in 0..<8 where !focusContains({ $0.label.contains(server) }) { remote.press(.up) }
            XCTAssertTrue(focusContains { $0.label.contains(server) }, app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(profile.waitForNonExistence(timeout: 10), app.debugDescription)
        }
        func openMerged(_ kind: String) {
            let entry = element("catalog.merged-library." + kind)
            focusTab(libraries)
            if !entry.waitForExistence(timeout: 3) { remote.press(.select) }
            XCTAssertTrue(entry.waitForExistence(timeout: 18), app.debugDescription)
            for _ in 0..<7 where !focused(entry) { remote.press(.down) }
            for _ in 0..<7 where !focused(entry) { remote.press(.up) }
            XCTAssertTrue(focused(entry), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(viewOptions.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(element("catalog.merged.search").exists, app.debugDescription)
        }
        func groupBy(_ title: String) {
            for _ in 0..<12 where !focused(viewOptions) {
                if focused(libraries) { remote.press(.down) }
                else if focused(element("catalog.alphabet.jump")) || focused(element("catalog.merged.search")) { remote.press(.left) }
                else { remote.press(.up) }
            }
            XCTAssertTrue(focused(viewOptions), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(group.waitForExistence(timeout: 5),
                          "View Options needs Group By on all-Jellyfin linked Movie and Series libraries.")
            for _ in 0..<9 where !menuFocused("Group By") { remote.press(.down) }
            XCTAssertTrue(menuFocused("Group By"), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(element(title).waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<7 where !menuFocused(title) { remote.press(.down) }
            for _ in 0..<7 where !menuFocused(title) { remote.press(.up) }
            XCTAssertTrue(menuFocused(title), app.debugDescription)
            remote.press(.select)
            let sort = element("Sort By")
            if !sort.waitForNonExistence(timeout: 1) { remote.press(.menu) }
            XCTAssertTrue(sort.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func card(_ section: String, id: String, title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@ AND label BEGINSWITH %@",
                "catalog.merged." + section + ".owner.", ".item." + id, title)).firstMatch
        }
        func expectRail(_ section: String) {
            let heading = app.staticTexts["catalog.merged." + section].firstMatch
            if !heading.waitForExistence(timeout: 3) {
                for _ in 0..<8 where !heading.exists { remote.press(.down) }
            }
            XCTAssertTrue(heading.exists, app.debugDescription)
        }
        func expectPair(_ kind: String, id: String, section: String) {
            expectRail(section)
            let local = card(section, id: id, title: "AA Origin " + kind)
            let foreign = card(section, id: id, title: "AA Owner " + kind)
            XCTAssertTrue(local.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(foreign.exists, app.debugDescription)
            XCTAssertNotEqual(local.identifier, foreign.identifier)
        }
        func leaveMerged() {
            remote.press(.menu)
            XCTAssertTrue(viewOptions.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func confirmOwnerDetails() async throws {
            let ownerBefore = try await receipt(owner)
            remote.press(.select)
            let openOwner = element("Open on Owner Group")
            XCTAssertTrue(openOwner.waitForExistence(timeout: 10), app.debugDescription)
            let waitingForApproval = try await receipt(owner)
            XCTAssertEqual(waitingForApproval.details, ownerBefore.details)
            for _ in 0..<6 where !menuFocused("Open on Owner Group") { remote.press(.down) }
            for _ in 0..<6 where !menuFocused("Open on Owner Group") { remote.press(.up) }
            XCTAssertTrue(menuFocused("Open on Owner Group"), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(app.staticTexts["AA Owner Series"].exists, app.debugDescription)
            XCTAssertFalse(app.staticTexts["AA Origin Series"].exists, app.debugDescription)
            _ = try await received(owner) {
                $0.details.dropFirst(ownerBefore.details.count).contains { $0.item == seriesID && $0.authorized && $0.status == 200 }
            }
        }
        func expectReadOnlyTraffic() async throws {
            for server in [origin, owner] {
                let state = try await receipt(server)
                XCTAssertEqual(state.disallowed, 0)
                XCTAssertEqual(state.transport, 0)
                XCTAssertEqual(state.writes, 0)
                XCTAssertTrue(state.details.allSatisfy { $0.authorized && $0.status == 200 })
            }
        }

        if let detailsBack {
            switchViewer(to: "Origin Group")
            openMerged("tvshows")
            groupBy("Genres")
            expectPair("Series", id: seriesID, section: "genre.Comedy")
            let primary = card("genre.Comedy", id: seriesID, title: "AA Origin Series")
            let linked = card("genre.Comedy", id: seriesID, title: "AA Owner Series")
            for _ in 0..<8 where !focused(primary) && !focused(linked) { remote.press(.down) }
            if focused(primary) { remote.press(linked.frame.minX > primary.frame.minX ? .right : .left) }
            XCTAssertTrue(focused(linked), app.debugDescription)
            try await confirmOwnerDetails()
            if detailsBack == .settled { try await Task.sleep(for: .seconds(3)) }
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8),
                          "One Siri Remote Menu press must leave the signed-in owner's Details. \(app.debugDescription)")
            XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(viewOptions.exists, "Back must stop at the owning profile's Libraries root.")

            let localSeries = element("Owned Series")
            XCTAssertTrue(localSeries.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<12 where !focused(localSeries) { remote.press(.down) }
            for _ in 0..<12 where !focused(localSeries) { remote.press(.up) }
            XCTAssertTrue(focused(localSeries), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(app.buttons["AA Owner Series"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons["AA Origin Series"].exists, "Back must keep the authorized owner active.")
            try await expectReadOnlyTraffic()
            return
        }

        switchViewer(to: "Origin Group")
        openMerged("movies")
        groupBy("Genres")
        try await expectBothCursors("movies", type: "Movie")
        expectPair("Movie", id: movieID, section: "genre.Action")
        expectPair("Movie", id: movieID, section: "genre.Comedy")
        groupBy("Parental Rating")
        expectRail("rating.G")
        XCTAssertTrue(card("rating.G", id: movieID, title: "AA Origin Movie").exists, app.debugDescription)
        expectRail("rating.R")
        XCTAssertTrue(card("rating.R", id: movieID, title: "AA Owner Movie").exists, app.debugDescription)
        groupBy("Decade (Year)")
        expectPair("Movie", id: movieID, section: "decade.2010")
        groupBy("Studio")
        expectPair("Movie", id: movieID, section: "studio.A24")
        expectPair("Movie", id: movieID, section: "studio.Warner Bros.")
        leaveMerged()

        openMerged("tvshows")
        XCTAssertFalse(app.staticTexts["catalog.merged.studio.A24"].exists, "Movies and Series keep separate grouping preferences.")
        groupBy("Parental Rating")
        try await expectBothCursors("tvshows", type: "Series")
        expectRail("rating.TV-G")
        XCTAssertTrue(card("rating.TV-G", id: seriesID, title: "AA Origin Series").exists, app.debugDescription)
        expectRail("rating.TV-MA")
        XCTAssertTrue(card("rating.TV-MA", id: seriesID, title: "AA Owner Series").exists, app.debugDescription)
        groupBy("Decade (Year)")
        expectPair("Series", id: seriesID, section: "decade.2010")
        groupBy("Studio")
        expectPair("Series", id: seriesID, section: "studio.A24")
        groupBy("Genres")
        expectPair("Series", id: seriesID, section: "genre.Action")
        expectPair("Series", id: seriesID, section: "genre.Comedy")

        leaveMerged()
        switchViewer(to: "Owner Group")
        openMerged("tvshows")
        XCTAssertTrue(app.buttons["AA Owner Series"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["catalog.merged.genre.Action"].exists, "The owning viewer starts with its own flat preference.")
        leaveMerged()

        switchViewer(to: "Origin Group")
        openMerged("movies")
        expectPair("Movie", id: movieID, section: "studio.A24")
        leaveMerged()
        openMerged("tvshows")
        expectPair("Series", id: seriesID, section: "genre.Action")
        expectPair("Series", id: seriesID, section: "genre.Comedy")

        let first = card("genre.Action", id: seriesID, title: "AA Origin Series")
        let exact = card("genre.Comedy", id: seriesID, title: "AA Origin Series")
        let foreign = card("genre.Comedy", id: seriesID, title: "AA Owner Series")
        for _ in 0..<7 where !focused(exact) && !focused(foreign) { remote.press(.down) }
        if focused(foreign) { remote.press(exact.frame.minX > foreign.frame.minX ? .right : .left) }
        XCTAssertTrue(focused(exact), app.debugDescription)
        XCTAssertFalse(focused(first), app.debugDescription)
        let before = try await receipt(origin)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["AA Origin Series"].exists, app.debugDescription)
        _ = try await received(origin) {
            $0.details.dropFirst(before.details.count).contains { $0.item == seriesID && $0.authorized && $0.status == 200 }
        }
        remote.press(.menu)
        XCTAssertTrue(viewOptions.waitForExistence(timeout: 10), app.debugDescription)
        let focusDeadline = ContinuousClock.now + .seconds(8)
        while !focused(exact), ContinuousClock.now < focusDeadline { try await Task.sleep(for: .milliseconds(120)) }
        XCTAssertTrue(focused(exact), app.debugDescription)
        XCTAssertFalse(focused(first), app.debugDescription)
        let returned = try await receipt(origin)
        XCTAssertEqual(returned.pages, before.pages)

        remote.press(foreign.frame.minX > exact.frame.minX ? .right : .left)
        XCTAssertTrue(focused(foreign), app.debugDescription)
        try await confirmOwnerDetails()
        try await expectReadOnlyTraffic()
    }
}
#endif
