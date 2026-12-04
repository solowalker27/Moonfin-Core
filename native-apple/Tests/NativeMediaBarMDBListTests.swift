import XCTest
@testable import MoonfinNative

final class NativeMediaBarMDBListTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")

    func testLegacyLabelsAndBadgesPreserveOptInAndOrderedDefaults() throws {
        let legacy = Data(#"{"profiles":{"one":"gallery"},"ratingPresentationByProfile":{"one":{"showsLabels":false,"showsBadges":true}}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: legacy)
        var ratings = preferences.ratingPresentation(for: "one")
        XCTAssertFalse(ratings.showsLabels)
        XCTAssertTrue(ratings.showsBadges)
        XCTAssertFalse(ratings.enablesAdditionalRatings)
        XCTAssertEqual(ratings.sources, [.community, .imdb, .tmdb, .critics, .metacritic])

        ratings.enablesAdditionalRatings = true
        ratings.setEnabled(.letterboxd, true)
        ratings.move(.letterboxd, by: -1)
        ratings.setEnabled(.imdb, false)
        let selected = ratings.sources
        XCTAssertNil(ratings.sourceRevision)
        ratings.recordCompanionSave()
        XCTAssertNotNil(ratings.sourceRevision)
        XCTAssertEqual(ratings.sources, selected)
        preferences.setRatingPresentation(ratings, for: "one")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "one"), .gallery)
        XCTAssertEqual(reopened.ratingPresentation(for: "one").sources,
                       [.community, .tmdb, .critics, .letterboxd, .metacritic])
        XCTAssertTrue(reopened.ratingPresentation(for: "one").enablesAdditionalRatings)
        XCTAssertEqual(reopened.ratingPresentation(for: "one").sourceRevision, ratings.sourceRevision)
        XCTAssertNil(reopened.ratingPresentation(for: "two").sourceRevision)
        XCTAssertFalse(reopened.ratingPresentation(for: "two").enablesAdditionalRatings)
    }

    func testAuthorizedIdentityUsesTMDBAndTheExactMovieOrShowType() throws {
        let movie = NativeMediaBarSlide.local(try item(type: "Movie", ids: ["tMdB": "00052", "Imdb": "tt999"]))
        let series = NativeMediaBarSlide.local(try item(type: "Series", ids: ["Tmdb": "52"]))
        let conflicting = NativeMediaBarSlide.local(try item(type: "Movie", ids: ["TMDB": "75", "Tmdb": "52"]))
        let noTMDB = NativeMediaBarSlide.local(try item(type: "Movie", ids: ["Imdb": "tt0000052"]))
        let episode = NativeMediaBarSlide.local(try item(type: "Episode", ids: ["Tmdb": "52"]))
        let outside = try XCTUnwrap(ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Outside","type":"Series","providerIds":{"tmdb":52},"backdropUrl":"/wide.jpg"}]}"#.utf8)).first)
        let external = try XCTUnwrap(NativeMediaBarSlide.fromChart(outside, owned: nil, fallbackBackdrop: nil))
        let movieKey = try XCTUnwrap(MediaBarMDBListClient.Title(movie))
        let showKey = try XCTUnwrap(MediaBarMDBListClient.Title(series))
        XCTAssertNotEqual(movieKey, showKey)
        XCTAssertEqual(MediaBarMDBListClient.Title(external), showKey)
        XCTAssertNil(MediaBarMDBListClient.Title(conflicting))
        XCTAssertNil(MediaBarMDBListClient.Title(noTMDB))
        XCTAssertNil(MediaBarMDBListClient.Title(episode))

        for kind in [ServerKind.jellyfin, .emby] {
            let client = MediaBarMDBListClient(context: try context(kind))
            let request = try client.request(movieKey, profile: .mobile)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "example.test")
            XCTAssertEqual(url.path, "/scope/Moonfin/MdbList/Ratings")
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }),
                           ["type": "movie", "tmdbId": "52", "profile": "mobile"])
            let server = try context(kind).session
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                           "MediaBrowser " + String(server.authorization.split(separator: " ", maxSplits: 1)[1]))
            XCTAssertEqual(try client.request(showKey, profile: .tv).url?.query, "type=show&tmdbId=52&profile=tv")
        }
    }

    func testCompanionDecodingUsesProviderSpecificScaleAndRejectsFailedEnvelope() throws {
        let payload = Data(#"{"success":true,"ratings":[{"source":"IMDb","value":8.6,"score":86},{"source":"popcorn","score":95},{"source":"metacriticuser","value":8.3,"score":83},{"source":"tomatoes","value":74},{"source":"letterboxd","value":4.1},{"source":"rogerebert","value":3.5},{"source":"trakt","value":102},{"source":"tmdb","value":0},{"source":"myanimelist","value":"8.6"},{"source":"made-up","value":8},{"source":"personal","value":10}]}"#.utf8)
        XCTAssertEqual(try MediaBarMDBListClient.decode(payload),
                       [.imdb: 8.6, .audience: 95, .metacriticUser: 83, .critics: 74, .letterboxd: 4.1, .rogerEbert: 3.5])
        XCTAssertThrowsError(try MediaBarMDBListClient.decode(Data(#"{"success":false,"error":"No key","ratings":[{"source":"imdb","value":8.6}]}"#.utf8)))
        XCTAssertThrowsError(try MediaBarMDBListClient.decode(Data(#"{"success":true,"error":"Unavailable","ratings":[]}"#.utf8)))
    }

    func testSelectedOrderAndCoreFallbackPreserveAccurateAccessibleScores() throws {
        let slide = NativeMediaBarSlide.local(try item(type: "Movie", ids: ["Tmdb": "52"]))
        let additional: [NativeMediaBarRatingSource: Double] = [.imdb: 8.6, .critics: 74, .audience: 95, .letterboxd: 4.1]
        var options = NativeMediaBarRatingPreferences(enablesAdditionalRatings: true,
                     sources: [.audience, .critics, .imdb, .community, .letterboxd, .imdb])
        let withAdditional = try XCTUnwrap(NativeMediaBarRatingPresentation(slide: slide, mode: .moonfin,
                                            options: options, additional: additional))
        XCTAssertEqual(withAdditional.accessibilityDescription(locale: locale),
                       "Rotten Tomatoes (Audience), 95%, Critic Rating, 91%, IMDb, 8.6 out of 10, Community Rating, 7.8 out of 10, Letterboxd, 4.1 out of 5")
        let unavailable = try XCTUnwrap(NativeMediaBarRatingPresentation(slide: slide, mode: .moonfin, options: options))
        XCTAssertEqual(unavailable.accessibilityDescription(locale: locale), "Critic Rating, 91%, Community Rating, 7.8 out of 10")

        options.enablesAdditionalRatings = false
        let base = try XCTUnwrap(NativeMediaBarRatingPresentation(slide: slide, mode: .banner,
                                  options: options, additional: additional))
        XCTAssertEqual(base.accessibilityDescription(locale: locale), "Community Rating, 7.8 out of 10, Critic Rating, 91%")
        XCTAssertNil(NativeMediaBarRatingPresentation(slide: slide, mode: .bookshelf, options: options, additional: additional))
    }

    func testSourcePublishingWritesOnlyTheSelectedDeviceMediaBarField() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = MediaBarMDBListClient(context: try context(kind))
            let request = try client.sourceSettingsRequest([.letterboxd, .community], profile: .tv)
            XCTAssertEqual(request.url?.absoluteString, "https://example.test/scope/Moonfin/Settings/Profile/tv")
            XCTAssertEqual(request.httpMethod, "POST")
            let data = try XCTUnwrap(request.httpBody)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["profile", "clientId"])
            XCTAssertEqual(object["profile"] as? [String: [String]],
                           ["mediaBarMdblistRatingSources": ["letterboxd", "stars"]])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
        }
        XCTAssertNoThrow(try MediaBarMDBListClient.validateSourceSettingsReceipt(Data(#"{"Success":true,"Created":false}"#.utf8)))
        XCTAssertThrowsError(try MediaBarMDBListClient.validateSourceSettingsReceipt(Data(#"{"success":false}"#.utf8)))
        XCTAssertFalse(NativeMediaBarRatingPreferences().requestsAdditionalScores)
        XCTAssertFalse(NativeMediaBarRatingPreferences(enablesAdditionalRatings: true, sources: [.community]).requestsAdditionalScores)
        XCTAssertTrue(NativeMediaBarRatingPreferences(enablesAdditionalRatings: true).requestsAdditionalScores)
    }

    func testPlexReadsOnTheApprovedCompanionWithoutChangingGlobalSources() throws {
        let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://plex.example.test")),
                                    serverName: "Plex", kind: .plex, userID: "viewer", userName: "Viewer",
                                    token: "server-token", deviceID: "fixture-device",
                                    plexHome: .init(cloudToken: "cloud-token", serverIdentifier: "fixture-pms"))
        XCTAssertNil(MoonbaseFeatureContext(session: session, companion: nil))
        let endpoint = try PlexMoonbaseEndpoint("https://companion.example.test/scope")
        let client = MediaBarMDBListClient(context: try XCTUnwrap(MoonbaseFeatureContext(session: session, companion: endpoint)))
        let key = try XCTUnwrap(MediaBarMDBListClient.Title(.local(try item(type: "Movie", ids: ["Tmdb": "52"]))))
        let request = try client.request(key, profile: .tv)
        XCTAssertEqual(request.url?.absoluteString, "https://companion.example.test/scope/Moonfin/MdbList/Ratings?type=movie&tmdbId=52&profile=tv")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "server-token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(client.canPublishMediaBarSources)
        XCTAssertThrowsError(try client.sourceSettingsRequest([.letterboxd]))
    }

    private func item(type: String, ids: [String: String]) throws -> MediaItem {
        let data = try JSONSerialization.data(withJSONObject: [
            "Id": "exact-item", "Name": "Example", "Type": type, "ProviderIds": ids,
            "CommunityRating": 7.8, "CriticRating": 91
        ])
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }

    private func context(_ kind: ServerKind) throws -> MoonbaseFeatureContext {
        let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://example.test/scope")),
                                    serverName: "Test Server", kind: kind, userID: "viewer", userName: "Viewer",
                                    token: "fixture-token", deviceID: "fixture-device")
        return try XCTUnwrap(MoonbaseFeatureContext(session: session, companion: nil))
    }
}
