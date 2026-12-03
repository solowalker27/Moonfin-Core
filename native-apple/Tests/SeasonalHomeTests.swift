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
            #"{"holiday":"halloween","items":[],"suggestions":[{"id":10719,"name":"External Film"}]}"#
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
