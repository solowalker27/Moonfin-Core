import XCTest
@testable import MoonfinNative

final class NativeMediaBarFilterTests: XCTestCase {
    func testLegacyChoicesKeepTheirSourcesAndGetFlutterDefaults() {
        let stored = Data(#"{"profiles":{"viewer":"gallery"},"sourcesByProfile":{"viewer":{"source":"recentlyReleased","libraryIDs":["movies"],"collectionIDs":["box"],"externalChartIDs":["tmdb_popular_movies"]},"other":{"itemCount":9}}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: stored)
        XCTAssertEqual(NativeMediaBarSourceSettings.ItemCount.allCases.map(\.rawValue), [5, 10, 15, 20, 25, 30])
        XCTAssertEqual(preferences.sourceSettings(for: "viewer")?.itemCount, .ten)
        XCTAssertEqual(preferences.sourceSettings(for: "other")?.itemCount, .ten)
        var settings = preferences.sourceSettings(for: "viewer") ?? .init()
        XCTAssertEqual(settings.excludedGenres, [])
        settings.itemCount = .twentyFive
        settings.excludedGenres = ["Horror", "Science Fiction"]
        preferences.setSourceSettings(settings, for: "viewer")

        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "viewer"), .gallery)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.itemCount, .twentyFive)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.excludedGenres, ["Horror", "Science Fiction"])
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.source, .recentlyReleased)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.libraryIDs, ["movies"])
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.collectionIDs, ["box"])
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.externalChartIDs, ["tmdb_popular_movies"])
        XCTAssertEqual(reopened.sourceSettings(for: "other")?.excludedGenres, [])
    }

    func testLibraryAndCollectionTitlesDropExcludedGenresBeforeApplyingCount() {
        let films = (1...21).map {
            MediaItem(id: "film-\($0)", name: "Film \($0)", type: "Movie",
                      genres: $0.isMultiple(of: 2) ? ["Drama"] : [" Horror "], backdropImageTags: ["art"])
        }
        let allowed = NativeMediaBarSourceSettings.eligibleTitles(in: films, types: ["Movie"],
                                                                  hidesWatched: false, excludedGenres: ["Horror"])
        let firstFive = FeaturedMediaBarSelection.titles(in: allowed, limit: .five)
        XCTAssertEqual(firstFive.map(\.id), ["film-2", "film-4", "film-6", "film-8", "film-10"])
        XCTAssertEqual(FeaturedMediaBarSelection.titles(in: films, limit: .fifteen).count, 15)

        var selection = FeaturedMediaBarSelection()
        selection.select("film-8", from: films)
        XCTAssertEqual(selection.active(in: firstFive)?.id, "film-8")
        XCTAssertTrue(selection.move(.next, in: firstFive, mode: .moonfin))
        XCTAssertEqual(selection.active(in: firstFive)?.id, "film-10")
        XCTAssertTrue(selection.move(.next, in: firstFive, mode: .moonfin))
        XCTAssertEqual(selection.active(in: firstFive)?.id, "film-2")
    }

    func testExternalEligibilityAndFinalMixedCountUseTheSamePolicy() throws {
        let titles = try ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Hidden","type":"Movie","providerIds":{"tmdb":11},"genres":["Horror"],"backdropUrl":"/landscape.jpg"},{"name":"Eligible","type":"Movie","providerIds":{"tmdb":12},"genres":["Drama"],"backdropUrl":"/landscape.jpg"}]}"#.utf8))
        let eligible = NativeMediaBarExternalSources.eligible(titles, content: .movies, excludedGenres: ["Horror"])
        XCTAssertEqual(eligible.map(\.title), ["Eligible"])
        let outside = try XCTUnwrap(NativeMediaBarSlide.fromChart(eligible[0], owned: nil, fallbackBackdrop: nil))
        let local = (1...10).map { NativeMediaBarSlide.local(MediaItem(id: "local-\($0)", name: "Local \($0)", type: "Movie")) }
        XCTAssertEqual(NativeMediaBarExternalSources.combine(library: local, outside: [outside],
                                                             includesLibrary: true, count: .five).count, 5)
        XCTAssertEqual(NativeMediaBarExternalSources.combine(library: local, outside: [],
                                                             includesLibrary: true, count: .five).count, 5)
    }

    func testMissingChartGenresMayRequireAnExactDetailLookupEvenWithArtwork() throws {
        let title = try XCTUnwrap(ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Known Art","type":"Movie","providerIds":{"tmdb":11},"backdropUrl":"/landscape.jpg"}]}"#.utf8)).first)
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.invalid")!,
            serverName: "Fixture", kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test"))
        let chart = ExternalChartsClient(server: server)
        XCTAssertNil(try chart.mediaBarArtworkRequest(for: title))
        let detail = try XCTUnwrap(chart.mediaBarArtworkRequest(for: title, requiresGenres: true))
        let parameters = URLComponents(url: detail.url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(parameters, [.init(name: "type", value: "movie"), .init(name: "tmdbId", value: "11")])
        let decoded = try JSONDecoder().decode(ExternalChartMediaBarDetails.self, from: Data(#"{"genres":["Horror","Drama"]}"#.utf8))
        XCTAssertFalse(NativeMediaBarSourceSettings.includesGenres(decoded.genres, excluding: ["Horror"]))
    }
}
