import Foundation
import XCTest
@testable import MoonfinNative

final class NativeSearchSectionsTests: XCTestCase {
    // lib/ui/widgets/merged_copy_picker.dart uses the exact viewer's first media source.
    func testJellyfinSearchCopyMetadataUsesTheExactAuthorizedViewerAndFirstSource() throws {
        let source = ServerSession(baseURL: URL(string: "https://titles.example.test/jellyfin")!, serverName: "Search",
                                   kind: .jellyfin, userID: "exact-viewer", userName: "Viewer", token: "fixture", deviceID: "native")
        let movie = NativeSearchSections.Match(item: MediaItem(id: "movie", name: "Movie", type: "Movie"), session: source)
        let series = NativeSearchSections.Match(item: MediaItem(id: "series", name: "Series", type: "Series"), session: source)
        let request = try JellyfinSearchCopySummary.request(for: movie)
        let url = try XCTUnwrap(request.url)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(url.path, "/jellyfin/Users/exact-viewer/Items/movie")
        XCTAssertEqual(query, [URLQueryItem(name: "Fields", value: "MediaSources")])
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.timeoutInterval, 4)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), source.authorization)

        let stockMovie = Data(#"""
            {"Id":"movie","Type":"Movie","ProductionYear":2024,"UserData":{"Played":false,"PlayedPercentage":24.5},
             "MediaSources":[{"Size":9872,"MediaStreams":[
                 {"Type":"Video","Index":0,"DisplayTitle":"240p H264 SDR"},
                 {"Type":"Audio","Index":1,"DisplayTitle":"AAC - Mono - Default"},
                 {"Type":"Audio","Index":2,"DisplayTitle":"secondary audio"}
               ]},{"Size":999999,"MediaStreams":[{"Type":"Video","Index":0,"DisplayTitle":"different edition"}]}]}
            """#.utf8)
        let metadata = try JellyfinSearchCopySummary.decode(stockMovie, for: movie)
        XCTAssertEqual(metadata.video, "240p H264 SDR")
        XCTAssertEqual(metadata.audio, "AAC - Mono - Default")
        XCTAssertEqual(metadata.size, 9872)
        XCTAssertEqual(metadata.activity, .progress(25))
        XCTAssertThrowsError(try JellyfinSearchCopySummary.decode(stockMovie, for: series))
        let wrongType = Data(#"{"Id":"movie","Type":"Series","UserData":{"Played":true}}"#.utf8)
        XCTAssertThrowsError(try JellyfinSearchCopySummary.decode(wrongType, for: movie))
        let unsupported = NativeSearchSections.Match(item: MediaItem(id: "episode", name: "Episode", type: "Episode"), session: source)
        XCTAssertThrowsError(try JellyfinSearchCopySummary.request(for: unsupported))

        let watchedSeries = Data(#"{"Id":"series","Type":"Series","UserData":{"Played":true,"PlayedPercentage":100}}"#.utf8)
        let status = try JellyfinSearchCopySummary.decode(watchedSeries, for: series)
        XCTAssertNil(status.video)
        XCTAssertNil(status.audio)
        XCTAssertNil(status.size)
        XCTAssertEqual(status.activity, .watched)
        let unplayed = Data(#"{"Id":"series","Type":"Series","UserData":{"Played":false,"PlayedPercentage":0}}"#.utf8)
        XCTAssertNil(try JellyfinSearchCopySummary.decode(unplayed, for: series).activity)
    }

    // test/viewmodels/search_view_model_multi_server_test.dart
    func testJellyfinMergedSearchRequiresSameTypeProviderIdentityAndDistinctSources() {
        func session(_ name: String, kind: ServerKind = .jellyfin) -> ServerSession {
            ServerSession(baseURL: URL(string: "https://\(name).example.test")!, serverName: name, kind: kind,
                          userID: name, userName: name, token: "fixture", deviceID: "native")
        }
        func title(_ id: String, _ type: String, _ providerIDs: [String: String], _ source: ServerSession) -> NativeSearchSections.Match {
            .init(item: MediaItem(id: id, name: "Same name", type: type, providerIDs: providerIDs), session: source)
        }
        let here = session("here")
        let there = session("there")
        let third = session("third", kind: .emby)
        let movie = title("movie", "Movie", ["Tmdb": " 3012 "], here)
        let linkedMovie = title("movie-remote", "Movie", ["TMDB": "3012"], there)
        let series = title("series", "Series", ["TMDB": "3012"], here)
        let linkedSeries = title("series", "Series", ["tmdb": "3012"], there)
        let sameLocalID = title("control", "Movie", ["Tmdb": "11"], here)
        let sameForeignID = title("control", "Movie", ["Tmdb": "12"], there)
        let placeholder = title("empty", "Movie", ["Tmdb": "0"], here)
        let anonymous = title("empty", "Movie", ["Tmdb": "0"], there)
        let foreignProvider = title("emby", "Movie", ["Tmdb": "3012"], third)
        let sameSourceEdition = title("second-edition", "Movie", ["Tmdb": "3012"], here)
        let results = [movie, linkedMovie, series, linkedSeries, sameLocalID, sameForeignID,
                       placeholder, anonymous, foreignProvider]
        let raw = NativeSearchSections.groups(titles: results, people: [], channels: [])
        XCTAssertEqual(raw.first?.matches, [movie, linkedMovie, sameLocalID, sameForeignID, placeholder, anonymous, foreignProvider])
        XCTAssertTrue(raw.allSatisfy { $0.copiesByResult.isEmpty })

        let folded = NativeSearchSections.groups(titles: results, people: [], channels: [], foldLinkedJellyfinTitles: true)
        XCTAssertEqual(folded.map(\.category), [.movies, .shows])
        XCTAssertEqual(folded[0].matches, [movie, sameLocalID, sameForeignID, placeholder, anonymous, foreignProvider])
        XCTAssertEqual(folded[0].copiesByResult, [movie.id: [movie, linkedMovie]])
        XCTAssertEqual(folded[1].matches, [series])
        XCTAssertEqual(folded[1].copiesByResult, [series.id: [series, linkedSeries]])

        let ambiguous = NativeSearchSections.groups(titles: [movie, sameSourceEdition, linkedMovie], people: [], channels: [],
                                                   foldLinkedJellyfinTitles: true)
        XCTAssertEqual(ambiguous.first?.matches, [movie, sameSourceEdition, linkedMovie])
        XCTAssertTrue(ambiguous.first?.copiesByResult.isEmpty == true)
    }

    func testJellyfinMergedSearchRequestsProviderIDsOnlyWhenOptedIn() throws {
        let session = ServerSession(baseURL: URL(string: "https://movies.example.test")!, serverName: "Movies",
                                    kind: .jellyfin, userID: "exact-viewer", userName: "Viewer", token: "fixture", deviceID: "native")
        let server = MediaServer(session: session)
        for page in [JellyfinGlobalSearch.Page.initial, .refill(["Series"])] {
            let standard = try XCTUnwrap(server.request(for: .jellyfinSearch(.title("Orbit"), page: page)).url)
            let merged = try XCTUnwrap(server.request(for: .jellyfinSearch(.title("Orbit"), page: page,
                                                                          includingSeriesProgress: true,
                                                                          includingProviderIDs: true)).url)
            XCTAssertEqual(merged.path, "/Users/exact-viewer/Items")
            let query = try XCTUnwrap(URLComponents(url: merged, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query.first { $0.name == "SearchTerm" }?.value, "Orbit")
            XCTAssertEqual(query.first { $0.name == "Limit" }?.value, String(page.limit))
            XCTAssertEqual(query.first { $0.name == "IncludeItemTypes" }?.value, page.includedTypes)
            XCTAssertEqual(query.first { $0.name == "ExcludeItemTypes" }?.value, page.excludedTypes)
            XCTAssertEqual(Set(query.first { $0.name == "Fields" }?.value?.split(separator: ",").map(String.init) ?? []),
                           ["Overview", "Genres", "RecursiveItemCount", "ProviderIds"])
            XCTAssertFalse(standard.absoluteString.contains("ProviderIds"))
        }
    }

    // test/ui/widgets/focus/context_action_play_test.dart
    func testIPhoneSearchTVTitleContextUsesExactProfileAndSupportedResultType() throws {
        func session(_ kind: ServerKind, _ user: String) -> ServerSession {
            ServerSession(baseURL: URL(string: "https://titles.example.test")!, serverName: "TV Titles",
                          kind: kind, userID: user, userName: user, token: "fixture", deviceID: "native")
        }
        func item(_ type: String, count: Int? = nil, unplayed: Int? = nil, position: Int64? = nil,
                  played: Bool = false, virtual: Bool = false) throws -> MediaItem {
            var json: [String: Any] = ["Id": type, "Name": type, "Type": type, "IsVirtualItem": virtual]
            json["RecursiveItemCount"] = count
            var userData: [String: Any] = ["Played": played]
            userData["UnplayedItemCount"] = unplayed
            userData["PlaybackPositionTicks"] = position
            json["UserData"] = userData
            return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let active = session(.jellyfin, "viewer")
        let other = session(.jellyfin, "other")
        let policy = KidsModePolicy(enabled: false)
        typealias Match = NativeSearchSections.Match
        let fresh = try item("Series", count: 3, unplayed: 3)
        let continuing = try item("Series", count: 3, unplayed: 2)
        let completed = try item("Series", count: 3, unplayed: 0, played: true)
        let bookmarked = try item("Episode", position: 230_000_000)
        let virtual = try item("Episode", virtual: true)
        for allowed in [fresh, continuing, completed, bookmarked] {
            let local = Match(item: allowed, session: active)
            XCTAssertTrue(local.offersTVTitleContextPlayback(active: active, catalog: active, policy: policy))
            XCTAssertFalse(local.offersTVTitleContextPlayback(active: other, catalog: active, policy: policy))
            XCTAssertFalse(local.offersTVTitleContextPlayback(active: active, catalog: other, policy: policy))
            XCTAssertFalse(local.offersTVTitleContextPlayback(active: active, catalog: active, policy: .init(enabled: true)))
        }
        for unsupported in [try item("Season"), try item("Movie"), try item("Person"), virtual] {
            XCTAssertFalse(Match(item: unsupported, session: active)
                .offersTVTitleContextPlayback(active: active, catalog: active, policy: policy))
        }
        for provider in [ServerKind.emby, .plex] {
            let account = session(provider, "viewer")
            XCTAssertFalse(Match(item: continuing, session: account)
                .offersTVTitleContextPlayback(active: account, catalog: account, policy: policy))
        }
        XCTAssertTrue(Match.hasTVTitlePlaybackProgress(for: continuing))
        XCTAssertTrue(Match.hasTVTitlePlaybackProgress(for: bookmarked))
        XCTAssertFalse(Match.hasTVTitlePlaybackProgress(for: fresh))
        XCTAssertFalse(Match.hasTVTitlePlaybackProgress(for: completed))
    }

    // test/ui/widgets/focus/context_action_play_test.dart
    func testMovieSearchPlaybackUsesOnlyTheActiveLocalJellyfinProfile() {
        func session(_ kind: ServerKind, user: String) -> ServerSession {
            ServerSession(baseURL: URL(string: "https://movies.example.test")!, serverName: "Movies",
                          kind: kind, userID: user, userName: user, token: "fixture", deviceID: "native")
        }
        let active = session(.jellyfin, user: "viewer")
        let peer = session(.jellyfin, user: "peer")
        let movie = MediaItem(id: "movie", name: "Movie", type: "Movie")
        let person = MediaItem(id: "person", name: "Person", type: "Person")
        let unlocked = KidsModePolicy(enabled: false)
        let local = NativeSearchSections.Match(item: movie, session: active)
        XCTAssertTrue(local.offersMovieContextPlayback(active: active, catalog: active, policy: unlocked))
        XCTAssertFalse(local.offersMovieContextPlayback(active: peer, catalog: active, policy: unlocked))
        XCTAssertFalse(local.offersMovieContextPlayback(active: active, catalog: peer, policy: unlocked))
        XCTAssertFalse(local.offersMovieContextPlayback(active: active, catalog: active, policy: .init(enabled: true)))
        XCTAssertFalse(NativeSearchSections.Match(item: person, session: active)
            .offersMovieContextPlayback(active: active, catalog: active, policy: unlocked))
        XCTAssertFalse(NativeSearchSections.Match(item: movie, session: nil)
            .offersMovieContextPlayback(active: nil, catalog: nil, policy: unlocked))
        for kind in ServerKind.allCases where kind != .jellyfin {
            let provider = session(kind, user: "viewer")
            XCTAssertFalse(NativeSearchSections.Match(item: movie, session: provider)
                .offersMovieContextPlayback(active: provider, catalog: provider, policy: unlocked))
        }
    }

    // test/ui/screens/search/search_late_people_test.dart
    @MainActor
    func testTitlesArriveWhilePeopleArePendingAndAnExistingCategoryStaysVisible() async {
        let first = expectation(description: "Primary results were published before People completed")
        let gate = AsyncStream<Void>.makeStream()
        let alice = match("alice", "Alice", "Person")
        let movie = match("movie", "Alice in Wonderland", "Movie")
        let series = match("series", "Alice", "Series")
        var received: [NativeSearchSections.Phase: NativeSearchSections.Response] = [:]
        let operation = Task {
            await NativeSearchSections().run(phases: [.titles, .people]) { phase in
                if phase == .people {
                    for await _ in gate.stream { break }
                    return .init(matches: [alice])
                }
                return .init(matches: [movie, series])
            } publish: { phase, result in
                guard case let .success(response) = result else { return }
                received[phase] = response
                if phase == .titles { first.fulfill() }
            }
        }
        await fulfillment(of: [first], timeout: 3)

        XCTAssertNil(received[.people])
        XCTAssertEqual(NativeSearchSections.groups(titles: received[.titles]?.matches ?? [], people: [], channels: [])
            .map(\.category), [.movies, .shows])
        let selection = NativeSearchSections.Category.shows
        gate.continuation.finish()
        await operation.value

        let groups = NativeSearchSections.groups(titles: received[.titles]?.matches ?? [],
                                                 people: received[.people]?.matches ?? [], channels: [])
        XCTAssertEqual(groups.map(\.category), [.movies, .shows, .people])
        XCTAssertEqual(groups.first(where: { $0.category == selection })?.matches, [series])
    }

    @MainActor
    func testPeopleAndChannelFailureCannotReplaceExistingTitles() async {
        let movie = match("movie", "Alice in Wonderland", "Movie")
        var published: [NativeSearchSections.Phase: Result<NativeSearchSections.Response, Error>] = [:]
        await NativeSearchSections().run(phases: [.titles, .people, .channels]) { phase in
            guard phase == .titles else { throw URLError(.notConnectedToInternet) }
            return .init(matches: [movie])
        } publish: { phase, result in
            published[phase] = result
        }
        XCTAssertEqual(try published[.titles]?.get().matches, [movie])
        XCTAssertThrowsError(try published[.people]?.get())
        XCTAssertThrowsError(try published[.channels]?.get())
    }

    func testNativePersonEndpointUsesTheSignedInUserAndPlexParsesRoleDirectories() throws {
        let profile = ServerSession(baseURL: URL(string: "https://moovies.example.test/jellyfin")!, serverName: "Movies",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "native")
        let request = try MediaServer(session: profile).request(for: .peopleSearch("Carrie Fisher"))
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/jellyfin/Persons")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first(where: { $0.name == "UserId" })?.value, "viewer")
        XCTAssertEqual(query?.first(where: { $0.name == "SearchTerm" })?.value, "Carrie Fisher")
        let data = Data(#"{"MediaContainer":{"Hub":[{"type":"movie","Metadata":[{"ratingKey":"1","title":"Movie","type":"movie"}]},{"type":"actor","Directory":[{"id":13,"tag":"Carrie Fisher","thumb":"/people/13/photo"}]},{"type":"director","Directory":[{"id":14,"tag":"Carrie Fisher"}]}]}}"#.utf8)
        let people = try PlexCatalog.decodePage(data, endpoint: .peopleSearch("Carrie Fisher")).items
        XCTAssertEqual(people.map(\.id), ["plex-person:13"])
        XCTAssertEqual(people.map(\.type), ["Person"])
    }

    func testChannelSearchNormalizesAccentsWithoutShowingProgramsInChannelCategory() {
        let channel = match("channel", "Télé Culture", "TvChannel")
        let program = match("program", "Culture Tonight", "Program")
        let all = [channel, program]
        XCTAssertEqual(NativeSearchSections.channelMatches("tele CULT", in: all), [channel])
        XCTAssertTrue(NativeSearchSections.channelMatches("studio:tele", in: all).isEmpty)
        let groups = NativeSearchSections.groups(titles: [program], people: [], channels: [channel])
        XCTAssertEqual(groups.map(\.category), [.programs, .channels])
    }

    private func match(_ id: String, _ name: String, _ type: String) -> NativeSearchSections.Match {
        NativeSearchSections.Match(item: MediaItem(id: id, name: name, type: type), session: nil)
    }
}
