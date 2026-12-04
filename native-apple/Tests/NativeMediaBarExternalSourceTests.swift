import XCTest
@testable import MoonfinNative

final class NativeMediaBarExternalSourceTests: XCTestCase {
    func testChartChoicesStayInProfileAndKeepCollectionAndLibraryChoicesIndependent() {
        var preferences = NativeMediaBarPreferences(data: Data(#"{"profiles":{"viewer":"aya"},"sourcesByProfile":{"viewer":{"collectionIDs":["box"],"libraryIDs":["movies"]}}}"#.utf8))
        var draft = preferences.sourceSettings(for: "viewer") ?? .init()
        XCTAssertEqual(draft.externalChartIDs, [])
        draft.externalChartIDs = ["tmdb_popular_movies"]
        preferences.setSourceSettings(draft, for: "viewer")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "viewer"), .aya)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.collectionIDs, ["box"])
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.libraryIDs, ["movies"])
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.externalChartIDs, ["tmdb_popular_movies"])
        XCTAssertNil(reopened.sourceSettings(for: "other-profile"))
    }

    func testOnlyCurrentApprovedChartsAndRequestedTitleTypesCanEnterThePool() throws {
        let status = try JSONDecoder().decode(ExternalChartsAvailability.self,
            from: Data(#"{"installed":true,"settingsSyncEnabled":true,"tmdbAvailable":true,"mdblistAvailable":false}"#.utf8))
        let settings = NativeMediaBarSourceSettings(content: .movies,
            externalChartIDs: ["tmdb_popular_movies", "mdblist_most_watched_week_movies", "foreign"])
        let approved = NativeMediaBarExternalSources.selectedCharts(from: ExternalChart.catalog, settings: settings,
                                                                   availability: status, kidsMode: .init(enabled: false))
        XCTAssertEqual(approved.map(\.id), ["tmdb_popular_movies"])
        XCTAssertTrue(NativeMediaBarExternalSources.selectedCharts(from: ExternalChart.catalog, settings: settings,
                                                                      availability: status, kidsMode: .init(enabled: true)).isEmpty)
        let pool = try ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Movie","type":"Movie","providerIds":{"tmdb":7},"backdropUrl":"/movie.jpg"},{"name":"Series","type":"Series","providerIds":{"tmdb":8},"backdropUrl":"/series.jpg"}]}"#.utf8))
        XCTAssertEqual(NativeMediaBarExternalSources.eligible(pool, content: settings.content).map(\.title), ["Movie"])
    }

    func testEverySelectedListContributesCandidatesBeforeSampling() throws {
        func rows(_ range: ClosedRange<Int>) throws -> [ExternalChartTitle] {
            let items = range.map { ["name": "Fixture \($0)", "type": "Movie", "providerIds": ["tmdb": $0]] as [String: Any] }
            return try ExternalChartsClient.decode(JSONSerialization.data(withJSONObject: ["success": true, "items": items]))
        }
        let first = try rows(1...24)
        let second = try rows(24...25)
        let candidates = NativeMediaBarExternalSources.candidates([(first, false), (second, true)], content: .movies)
        XCTAssertEqual(candidates.count, 25)
        XCTAssertEqual(candidates.first(where: { $0.title.tmdbID == 24 })?.showsUserRatings, false)
        XCTAssertEqual(candidates.first(where: { $0.title.tmdbID == 25 })?.showsUserRatings, true)
    }

    func testBackdropDecodingAndExactProviderDetailFallbackExcludePosterOnlyTitles() throws {
        let titles = try ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"With Art","type":"Movie","providerIds":{"tmdb":11},"backdropUrl":"/landscape.jpg"},{"name":"Poster Only","type":"Series","providerIds":{"imdb":"tt123"},"posterUrl":"/portrait.jpg","backdropUrl":"https://viewer:secret@fixture.invalid/image.jpg"}]}"#.utf8))
        XCTAssertEqual(titles[0].backdropURL?.absoluteString, "https://image.tmdb.org/t/p/w1280/landscape.jpg")
        XCTAssertNil(titles[1].backdropURL)
        XCTAssertNil(NativeMediaBarSlide.fromChart(titles[1], owned: nil, fallbackBackdrop: nil))

        let session = ServerSession(baseURL: URL(string: "https://fixture.invalid")!, serverName: "Fixture", kind: .jellyfin,
                                    userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
        let client = ExternalChartsClient(server: MediaServer(session: session))
        let request = try XCTUnwrap(client.mediaBarArtworkRequest(for: titles[1]))
        XCTAssertEqual(request.url?.path, "/Moonfin/Tmdb/Details")
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(items.contains(.init(name: "type", value: "tv")))
        XCTAssertTrue(items.contains(.init(name: "imdbId", value: "tt123")))
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture\"") == true)
        XCTAssertNil(try client.mediaBarArtworkRequest(for: titles[0]))
    }

    func testOwnedRouteUsesItsAuthorizedItemAndUnownedRouteKeepsTheExactChartTitle() throws {
        let title = try XCTUnwrap(ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Chart Title","type":"Movie","providerIds":{"tmdb":11},"backdropPath":"/landscape.jpg"}]}"#.utf8)).first)
        let owned = MediaItem(id: "owned-11", name: "Local Title", type: "Movie", providerIDs: ["Tmdb": "11"])
        let local = try XCTUnwrap(NativeMediaBarSlide.fromChart(title, owned: owned, fallbackBackdrop: nil))
        let outside = try XCTUnwrap(NativeMediaBarSlide.fromChart(title, owned: nil, fallbackBackdrop: nil))
        XCTAssertEqual(local.localItem?.id, "owned-11")
        XCTAssertEqual(local.id, "owned-11")
        XCTAssertNil(outside.localItem)
        XCTAssertEqual(outside.chartTitle?.id, title.id)
        XCTAssertNotEqual(outside.id, "owned-11")
        XCTAssertEqual(NativeMediaBarExternalSources.combine(library: [.local(owned)], outside: [outside],
                                                             includesLibrary: false).map(\.id), [outside.id])
        XCTAssertEqual(NativeMediaBarExternalSources.combine(library: [.local(owned)], outside: [local],
                                                             includesLibrary: true).map(\.id), ["owned-11"])
    }
}
