import Foundation
import XCTest
@testable import MoonfinNative

final class SeasonalHomeTests: XCTestCase {
    // test/util/seasonal_country_test.dart
    func testCountryPrefersTheExplicitChoiceAndAllowsMoonbaseToChooseItsDefault() {
        XCTAssertEqual(SeasonalHomePreferences().countryParameter(deviceRegion: "us"), "US")
        XCTAssertEqual(SeasonalHomePreferences().countryParameter(deviceRegion: "CA"), "CA")
        XCTAssertNil(SeasonalHomePreferences().countryParameter(deviceRegion: "419"))
        XCTAssertNil(SeasonalHomePreferences().countryParameter(deviceRegion: nil))
        XCTAssertEqual(SeasonalHomePreferences(country: "other").countryParameter(deviceRegion: "US"), "ZZ")
        XCTAssertEqual(SeasonalHomePreferences(country: " ca ").countryParameter(deviceRegion: "US"), "CA")
        XCTAssertEqual(SeasonalHomePreferences(country: "MY").countryParameter(deviceRegion: nil), "MY")
        XCTAssertNil(SeasonalHomePreferences(country: "everywhere").countryParameter(deviceRegion: "US"))
        XCTAssertNil(SeasonalHomePreferences(country: "ß").countryParameter(deviceRegion: "US"))
    }

    // test/data/services/plugin_sync_seasonal_plex_test.dart
    func testMoonbaseOwnsTheHolidayClockAndUsesOnlyTheSignedInProviderCredentials() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = SeasonalHomeClient(server: MediaServer(session: session(kind)))
            let request = try client.request(country: "CA", allYear: false)
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Moonfin/Seasonal/Row")
            XCTAssertEqual(try query(request), ["country": "CA"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-\(kind.rawValue)") == true)
            let serverDefault = try client.request(country: nil, allYear: false)
            XCTAssertEqual(try query(serverDefault), [:])
            XCTAssertEqual(try query(client.request(country: "ZZ", allYear: true)), ["country": "ZZ", "allYear": "true"])
        }

        let server = MediaServer(session: session(.plex))
        let endpoint = try PlexMoonbaseEndpoint("https://companion.example.test/prefix")
        let client = SeasonalHomeClient(server: server, companion: endpoint)
        let request = try client.request(country: "US", allYear: true)
        XCTAssertEqual(request.url?.host, "companion.example.test")
        XCTAssertEqual(request.url?.path, "/prefix/Moonfin/Seasonal/Row")
        XCTAssertEqual(try query(request), ["country": "US", "allYear": "true"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-plex")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertThrowsError(try SeasonalHomeClient(server: server).request(country: nil, allYear: false))
    }

    // test/ui/screens/home/seasonal_row_mapping_test.dart
    func testSeasonalMovieUsesTheExactOwnedIDAndKeepsRatingArtworkAndProgress() throws {
        let data = Data(#"""
        {"holiday":"christmas","country":"US","items":[
            {"Id":"owned-local","Name":"Winter Film","Type":"Movie","OfficialRating":"PG",
             "ImageTags":{"Primary":"poster"},"UserData":{"Played":true},"ProviderIds":{"Tmdb":"10719"}},
            {"Id":"owned-local","Name":"Duplicate","Type":"Movie"},
            {"Name":"Missing owned ID","Type":"Movie"},
            {"Id":"person","Name":"Person","Type":"Person"}
        ],"suggestions":[{"id":10719,"name":"External Film","providerIds":{"Tmdb":"10719"}}]}
        """#.utf8)

        for kind in [ServerKind.jellyfin, .emby] {
            let row = try XCTUnwrap(SeasonalHomeClient.decode(data, kind: kind))
            XCTAssertEqual(row.holiday, "christmas")
            XCTAssertEqual(row.title, "Christmas Movies")
            XCTAssertEqual(row.items.map(\.id), ["owned-local"])
            XCTAssertEqual(row.items.first?.officialRating, "PG")
            XCTAssertEqual(row.items.first?.imageTags?["Primary"], "poster")
            XCTAssertEqual(row.items.first?.userData?.played, true)
            XCTAssertEqual(row.items.first?.providerIDs?["Tmdb"], "10719")
            XCTAssertNil(row.visible(hiding: ["christmas"]))
            XCTAssertEqual(row.visible(hiding: ["halloween"])?.items.first?.id, "owned-local")
        }
    }

    func testNoHolidayOrNoValidOwnedItemsHidesTheRowAndUnknownHolidayKeepsTheGenericTitle() throws {
        for body in [
            #"{"holiday":null,"items":[{"Id":"x","Name":"Film","Type":"Movie"}]}"#,
            #"{"holiday":"","items":[{"Id":"x","Name":"Film","Type":"Movie"}]}"#,
            #"{"holiday":"halloween","items":[]}"#,
            #"{"holiday":"halloween","items":[{"Id":"","Name":"Empty ID","Type":"Movie"}]}"#,
            #"{"holiday":"halloween","items":[],"suggestions":[{"name":"External Film","providerIds":{"Imdb":"invalid-id"}}]}"#
        ] {
            XCTAssertNil(try SeasonalHomeClient.decode(Data(body.utf8), kind: .jellyfin))
        }
        let data = Data(#"{"holiday":"future","items":[{"Id":"x","Name":"Film","Type":"Movie"}]}"#.utf8)
        let row = try XCTUnwrap(SeasonalHomeClient.decode(data, kind: .jellyfin))
        XCTAssertEqual(row.title, "Seasonal Row")
        XCTAssertNil(row.visible(hiding: ["future"]))
    }

    func testPlexUsesItsRatingKeyAndArtworkMetadataForOwnedMovies() throws {
        let payload = Data(#"""
        {"holiday":"halloween","items":[
            {"ratingKey":"11","type":"movie","title":"Plex Seasonal Film","year":2019,
             "thumb":"/library/metadata/11/thumb/4","contentRating":"PG"},
            {"Id":"jellyfin-id","Name":"Wrong Shape","Type":"Movie"},
            {"ratingKey":"12","type":"episode","title":"Wrong Type"}
        ]}
        """#.utf8)

        let row = try XCTUnwrap(SeasonalHomeClient.decode(payload, kind: .plex))
        XCTAssertEqual(row.items.map(\.id), ["11"])
        XCTAssertEqual(row.items.first?.name, "Plex Seasonal Film")
        XCTAssertEqual(row.items.first?.officialRating, "PG")
        XCTAssertEqual(row.items.first?.imageTags?["Primary"], "/library/metadata/11/thumb/4")
    }

    func testOptInAndSettingsRemainScopedAndOnlyTheCurrentAuthorizedProfileCanLoad() throws {
        let active = session(.jellyfin), other = session(.emby)
        let context = try XCTUnwrap(MoonbaseFeatureContext(session: active, companion: nil))
        let ready = try JSONDecoder().decode(ExternalChartsAvailability.self, from: Data(#"{"installed":true}"#.utf8))
        let unavailable = try JSONDecoder().decode(ExternalChartsAvailability.self, from: Data(#"{"settingsSyncEnabled":false}"#.utf8))
        let settings = SeasonalHomePreferences(country: "CA", allYear: true, hiddenHolidays: ["christmas"])
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.seasonal, accountID: active.accountID))
        layout.setEnabled(true, row: HomeLayout.seasonal, accountID: active.accountID)
        layout.setSeasonalHomePreferences(settings, accountID: active.accountID)
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.seasonalHomePreferences(accountID: active.accountID), settings)
        XCTAssertEqual(restored.seasonalHomePreferences(accountID: other.accountID), .init())
        XCTAssertFalse(restored.isEnabled(row: HomeLayout.seasonal, accountID: other.accountID))

        let query = try XCTUnwrap(SeasonalHomeQuery(context: context, active: active, availability: ready,
            allowsRows: true, enabled: true, preferences: settings, deviceRegion: "US", revision: 1))
        XCTAssertEqual(query.country, "CA")
        XCTAssertTrue(query.allYear)
        let hiddenChanged = SeasonalHomePreferences(country: "CA", allYear: true, hiddenHolidays: [])
        XCTAssertEqual(query, SeasonalHomeQuery(context: context, active: active, availability: ready,
            allowsRows: true, enabled: true, preferences: hiddenChanged, deviceRegion: "US", revision: 1))
        XCTAssertNil(SeasonalHomeQuery(context: context, active: other, availability: ready, allowsRows: true,
            enabled: true, preferences: settings, deviceRegion: "US", revision: 1))
        XCTAssertNil(SeasonalHomeQuery(context: context, active: active, availability: unavailable, allowsRows: true,
            enabled: true, preferences: settings, deviceRegion: "US", revision: 1))
        XCTAssertNil(SeasonalHomeQuery(context: context, active: active, availability: ready, allowsRows: false,
            enabled: true, preferences: settings, deviceRegion: "US", revision: 1))
        XCTAssertNil(SeasonalHomeQuery(context: context, active: active, availability: ready, allowsRows: true,
            enabled: false, preferences: settings, deviceRegion: "US", revision: 1))
    }

    // test/ui/screens/home/seasonal_row_mapping_test.dart
    func testSeasonalSuggestionsUseExactMovieIdentifiersAndTheExistingDiscoveryPolicy() throws {
        let data = Data(#"""
        {"holiday":"christmas","items":[
            {"Id":"owned","Name":"My Holiday Film","Type":"Movie","ProviderIds":{"TMDB":"91","IMDb":"tt100"}}
        ],"suggestions":[
            {"id":91,"name":"Already Owned by TMDB"},
            {"id":92,"name":"Already Owned by IMDb","providerIds":{"Imdb":"tt100"}},
            {"id":850,"name":"Exact Snow Film","providerIds":{"Tmdb":"730","Imdb":"tt730"},
             "officialRating":"PG","productionYear":2004,"overview":"A close-knit family.", "posterUrl":"/snow.jpg"},
            {"id":"730","name":"Duplicate"},
            {"id":740,"name":"Alternate provider format","posterUrl":"https://image.tmdb.org/t/p/w500/ice.webp"},
            {"id":741,"name":"Unsafe Poster","posterUrl":"https://elsewhere.example.test/t/p/w500/no.jpg"},
            {"id":750,"name":"Adult Fixture","adult":true},
            {"id":751,"name":"Blocked Fixture","mediaInfo":{"status":6}},
            {"id":752,"name":"Wrong Type","type":"tv"},
            {"name":"Unresolved IMDb-only","providerIds":{"Imdb":"tt752"}},
            {"id":753,"name":"Invalid Explicit TMDB","providerIds":{"Tmdb":"tt753"}}
        ]}
        """#.utf8)
        let owner = session(.jellyfin)
        let row = try XCTUnwrap(SeasonalHomeClient.decode(data, kind: .jellyfin))
        XCTAssertEqual(row.items.map(\.id), ["owned"])
        let visible = row.visibleSuggestions(owner: owner, authorized: owner, policy: .init(hidesAdultContent: true))
        XCTAssertEqual(visible.map(\.id), ["730", "740", "741", "tt752"])
        XCTAssertEqual(visible.first?.name, "Exact Snow Film")
        XCTAssertEqual(visible.first?.overview, "A close-knit family.")
        XCTAssertEqual(visible.first?.rating, "PG")
        XCTAssertEqual(visible.first?.year, 2004)
        XCTAssertEqual(visible[0].artwork?.absoluteString, "https://image.tmdb.org/t/p/w500/snow.jpg")
        XCTAssertEqual(visible[1].artwork?.absoluteString, "https://image.tmdb.org/t/p/w500/ice.webp")
        XCTAssertNil(visible[2].artwork)
        XCTAssertEqual(row.visibleSuggestions(owner: owner, authorized: owner, policy: .init(hidesAdultContent: false))
            .map(\.id), ["730", "740", "741", "750", "tt752"])
    }

    func testSuggestionOnlyHolidayRequiresCurrentSameProfileEntitlementWhileOwnedMoviesStaySeparate() throws {
        let data = Data(#"{"holiday":"pride","items":[],"suggestions":[{"id":"70","name":"Seasonal Film"}]}"#.utf8)
        let row = try XCTUnwrap(SeasonalHomeClient.decode(data, kind: .jellyfin))
        let owner = session(.jellyfin)
        let policy = SeerrDiscoverContentPolicy(hidesAdultContent: true)
        XCTAssertTrue(row.items.isEmpty)
        XCTAssertTrue(row.visibleSuggestions(owner: owner, authorized: nil, policy: policy).isEmpty)
        XCTAssertTrue(row.visibleSuggestions(owner: owner, authorized: session(.emby), policy: policy).isEmpty)
        XCTAssertEqual(row.visibleSuggestions(owner: owner, authorized: owner, policy: policy).map(\.id), ["70"])
        XCTAssertNil(row.visible(hiding: ["pride"]))

        let granted = SeerrAccountStatus(enabled: true, authenticated: true, displayName: nil, seerrUserId: 5)
        let denied = SeerrAccountStatus(enabled: true, authenticated: false, displayName: nil, seerrUserId: nil)
        XCTAssertTrue(SeasonalHomeSuggestion.canOpen(status: granted, owner: owner, active: owner, allowsRequests: true))
        XCTAssertFalse(SeasonalHomeSuggestion.canOpen(status: denied, owner: owner, active: owner, allowsRequests: true))
        XCTAssertFalse(SeasonalHomeSuggestion.canOpen(status: nil, owner: owner, active: owner, allowsRequests: true))
        XCTAssertFalse(SeasonalHomeSuggestion.canOpen(status: granted, owner: owner, active: session(.emby), allowsRequests: true))
        XCTAssertFalse(SeasonalHomeSuggestion.canOpen(status: granted, owner: owner, active: owner, allowsRequests: false))
    }

    // test/data/viewmodels/seerr_search_match_test.dart
    @MainActor
    func testLegacyIMDbSearchPrefersTheMovieAndStopsOnAnUnambiguousResult() async throws {
        let candidate = try legacySuggestion(year: nil)
        XCTAssertEqual(candidate.presentationItem.providerIDs, ["Imdb": "tt7654321"])
        var terms: [String] = []
        let result = try await candidate.resolve(policy: .init(hidesAdultContent: true), isCurrent: { true }, search: { term in
            terms.append(term)
            return [.init(tmdbID: 10, kind: .tv, name: "Winter Mystery"),
                    .init(tmdbID: 20, kind: .movie, name: "Winter Mystery")]
        }) { _ in XCTFail("An exact IMDb search for a single movie needs no title fallback."); return nil }
        XCTAssertEqual(terms, ["tt7654321"])
        XCTAssertEqual(result?.id, "movie:20")
    }

    @MainActor
    func testLegacyTitleFallbackRequiresTheExactTitleAndYearOrVerifiedIMDb() async throws {
        var terms: [String] = []
        let sameYear = try movie("""
            {"id":72,"title":"Winter Mystery","mediaType":"movie","releaseDate":"2004-12-01"}
            """)
        let remake = try movie("""
            {"id":73,"title":"Winter Mystery","mediaType":"movie","releaseDate":"2023-12-01"}
            """)
        let candidate = try legacySuggestion(year: 2004)
        let result = try await candidate.resolve(policy: .init(hidesAdultContent: true), isCurrent: { true }, search: { term in
            terms.append(term)
            if term == "tt7654321" { throw MediaServerError.http(400) }
            return [remake, sameYear]
        }) { _ in XCTFail("The exact dated result should resolve without a second identity check."); return nil }
        XCTAssertEqual(terms, ["tt7654321", "Winter Mystery"])
        XCTAssertEqual(result?.tmdbID, 72)

        let undated = try legacySuggestion(year: nil)
        let ambiguous = try await undated.resolve(policy: .init(hidesAdultContent: true), isCurrent: { true }, search: {
            $0 == "tt7654321" ? [] : [remake, sameYear]
        }) { _ in XCTFail("Several same-name films must not be guessed."); return nil }
        XCTAssertNil(ambiguous)
        let wrongID = try movie(#"{"id":72,"title":"Winter Mystery","mediaType":"movie","externalIds":{"imdbId":"tt0000002"}}"#)
        let checked = try await undated.resolve(policy: .init(hidesAdultContent: true), isCurrent: { true }, search: {
            $0 == "tt7654321" ? [] : [sameYear]
        }) { id in
            XCTAssertEqual(id, 72)
            return wrongID
        }
        XCTAssertNil(checked)
    }

    @MainActor
    func testLegacySearchRespectsDenialBlocklistAndRetiredProfileWithoutFallback() async throws {
        let candidate = try legacySuggestion(year: 2004)
        let blocked = try movie(#"{"id":72,"title":"Winter Mystery","mediaType":"movie","mediaInfo":{"status":6}}"#)
        let policy = SeerrDiscoverContentPolicy(hidesAdultContent: true)
        for code in [401, 403] {
            do {
                _ = try await candidate.resolve(policy: policy, isCurrent: { true }, search: { term in
                    XCTAssertEqual(term, "tt7654321")
                    throw MediaServerError.http(code)
                }) { _ in XCTFail("Denied resolution must not load movie details."); return nil }
                XCTFail("Seerr authorization errors must leave the request unavailable.")
            } catch MediaServerError.http(let status) { XCTAssertEqual(status, code) }
        }
        let result = try await candidate.resolve(policy: policy, isCurrent: { true }, search: { term in
            XCTAssertEqual(term, "tt7654321")
            return [blocked]
        }) { _ in XCTFail("Blocked movie must not load details."); return nil }
        XCTAssertNil(result)

        var active = true
        do {
            _ = try await candidate.resolve(policy: policy, isCurrent: { active }, search: { term in
                XCTAssertEqual(term, "tt7654321")
                active = false
                return []
            }) { _ in XCTFail("A retired profile must not resolve a movie."); return nil }
            XCTFail("The prior profile's response should be discarded.")
        } catch is CancellationError {}
    }

    private func movie(_ payload: String) throws -> SeerrTitle {
        try JSONDecoder().decode(SeerrTitle.self, from: Data(payload.utf8))
    }

    private func legacySuggestion(year: Int?) throws -> SeasonalHomeSuggestion {
        var raw: [String: Any] = ["name": "Winter Mystery", "providerIds": ["Imdb": "TT7654321"]]
        raw["productionYear"] = year
        let data = try JSONSerialization.data(withJSONObject: ["holiday": "christmas", "suggestions": [raw]])
        return try XCTUnwrap(SeasonalHomeClient.decode(data, kind: .jellyfin)?.suggestions.first)
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: "Fixture",
              kind: kind, userID: "fixture", userName: "Viewer", token: "fixture-\(kind.rawValue)", deviceID: "phone",
              plexHome: kind == .plex ? .init(cloudToken: "different-cloud-token", serverIdentifier: "pms") : nil)
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: fields.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
