import Foundation
import XCTest
@testable import MoonfinNative

final class TitlePersonalRatingTests: XCTestCase {
    func testJellyfinMutatesOnlyTheSignedInUsersPersonalRating() throws {
        let client = TitlePersonalRatingClient(server: server(.jellyfin))
        let thumb = try client.request(itemID: "item-1", change: .thumb(false))
        XCTAssertEqual(thumb.httpMethod, "POST")
        XCTAssertEqual(thumb.url?.path, "/jellyfin/UserItems/item-1/Rating")
        XCTAssertEqual(try query(thumb), ["Likes": "false"])
        XCTAssertNil(thumb.httpBody)
        XCTAssertTrue(thumb.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)

        let score = try client.request(itemID: "item-1", change: .score(7.5))
        XCTAssertEqual(score.url?.path, "/jellyfin/UserItems/item-1/UserData")
        XCTAssertEqual(score.httpMethod, "POST")
        XCTAssertEqual(try JSONDecoder().decode([String: Double].self, from: XCTUnwrap(score.httpBody)), ["Rating": 7.5])

        let clear = try client.request(itemID: "item-1", change: .clear)
        XCTAssertEqual(clear.url?.path, "/jellyfin/UserItems/item-1/Rating")
        XCTAssertEqual(clear.httpMethod, "DELETE")
        XCTAssertThrowsError(try client.request(itemID: "item-1", change: .score(.nan)))
        XCTAssertThrowsError(try client.request(itemID: "item-1", change: .score(11)))
        XCTAssertThrowsError(try TitlePersonalRatingClient(server: server(.plex)).request(itemID: "1", change: .clear))
    }

    func testEmbyUsesAuthenticatedMoonbaseAndDecodesOnlyTheCallingUsersRatingRecords() throws {
        let client = TitlePersonalRatingClient(server: server(.emby))
        let read = try client.ratingsRequest()
        XCTAssertEqual(read.url?.path, "/emby/Moonfin/UserRatings/Mine")
        XCTAssertEqual(read.httpMethod, "GET")
        XCTAssertTrue(read.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
        let edit = try client.request(itemID: "42", change: .score(0))
        XCTAssertEqual(edit.url?.path, "/emby/Moonfin/UserRatings/42")
        XCTAssertEqual(try query(edit), ["Rating": "0.0"])
        XCTAssertNil(edit.httpBody)
        XCTAssertEqual(try client.request(itemID: "42", change: .clear).httpMethod, "DELETE")

        let payload = Data(#"{"Items":[{"ItemId":"42","Rating":7.5,"Likes":true},{"ItemId":"12","Rating":0,"Likes":false},{"ItemId":"13","Rating":50},{}]}"#.utf8)
        let ratings = try TitlePersonalRatingClient.decodeRatings(payload)
        XCTAssertEqual(ratings["42"], .init(score: 7.5, likes: true))
        XCTAssertEqual(ratings["12"], .init(score: 0, likes: false))
        XCTAssertNil(ratings["13"])
    }

    func testRatedZeroIsDistinctFromClearAndStylesAreStoredByProfile() throws {
        let payload = Data(#"{"Id":"one","Name":"Title","Type":"Movie","UserData":{"Rating":0,"Likes":false,"IsFavorite":true,"PlaybackPositionTicks":10}}"#.utf8)
        let item = try JSONDecoder().decode(MediaItem.self, from: payload)
        let rating = TitlePersonalRating(userData: item.userData)
        XCTAssertEqual(rating.score, 0)
        XCTAssertEqual(rating.likes, false)
        XCTAssertTrue(rating.hasRating)
        XCTAssertFalse(TitlePersonalRating().hasRating)
        XCTAssertEqual(TitlePersonalRating(score: 6.5).likes, true)
        XCTAssertTrue(TitlePersonalRating.supports(item: item, kind: .jellyfin, kidsMode: false))
        XCTAssertFalse(TitlePersonalRating.supports(item: item, kind: .jellyfin, kidsMode: true))
        XCTAssertFalse(TitlePersonalRating.supports(item: item, kind: .plex, kidsMode: false))
        XCTAssertFalse(TitlePersonalRating.supports(item: .init(id: "person", name: "Person", type: "Person"), kind: .emby, kidsMode: false))

        var preferences = PersonalRatingPreferences()
        preferences.setStyle(.stars, accountID: "one")
        let restored = PersonalRatingPreferences(data: preferences.data)
        XCTAssertEqual(restored.style(accountID: "one"), .stars)
        XCTAssertEqual(restored.style(accountID: "two"), .thumbs)
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        .init(session: .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: kind.name,
                             kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"))
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let values = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: values.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
