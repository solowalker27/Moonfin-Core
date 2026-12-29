import Foundation
import XCTest
@testable import MoonfinNative

final class NativeSearchSectionsTests: XCTestCase {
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
