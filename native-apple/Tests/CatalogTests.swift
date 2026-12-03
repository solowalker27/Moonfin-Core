import Foundation
import XCTest
@testable import MoonfinNative

final class CatalogTests: XCTestCase {
    private func server(kind: ServerKind = .jellyfin, userID: String = "viewer") throws -> MediaServer {
        MediaServer(session: ServerSession(
            baseURL: try XCTUnwrap(URL(string: "https://media.example.test/jellyfin")),
            serverName: "Moonfin Test Server",
            kind: kind,
            userID: userID,
            userName: "Viewer",
            token: "test-token",
            deviceID: "moonfin-test-device"
        ))
    }

    // packages/server_core/test/auth_header_test.dart
    func testNativeAuthorizationCarriesDeviceIdentityAndToken() throws {
        let authorization = try server().session.authorization
        XCTAssertTrue(authorization.hasPrefix("MediaBrowser Client=\"Moonfin\""))
        XCTAssertTrue(authorization.contains("DeviceId=\"moonfin-test-device\""))
        XCTAssertTrue(authorization.contains("Token=\"test-token\""))
    }

    // packages/server_jellyfin/test/jellyfin_items_api_test.dart
    func testDetailsRequestIncludesUserDataAndPreservesProxyPrefix() throws {
        let request = try server().request(for: .detail("movie-id"))
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/jellyfin/Users/viewer/Items/movie-id")
        XCTAssertTrue(queryItems(in: url)["Fields"]?.split(separator: ",").contains("UserData") == true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), try server().session.authorization)
    }

    func testContinueWatchingPagesByOffsetAndUsesMediaTypes() throws {
        let request = try server().request(for: .resume(startIndex: 20))
        let query = queryItems(in: try XCTUnwrap(request.url))
        XCTAssertEqual(query["StartIndex"], "20")
        XCTAssertEqual(query["MediaTypes"], "Video")
        XCTAssertNil(query["IncludeItemTypes"])
    }

    func testNextUpPassesUserAndOnlySendsOffsetForPagedRequests() throws {
        let mediaServer = try server()
        let paged = try XCTUnwrap(mediaServer.request(for: .nextUp(startIndex: 30)).url)
        XCTAssertEqual(paged.path, "/jellyfin/Shows/NextUp")
        XCTAssertEqual(queryItems(in: paged)["UserId"], "viewer")
        XCTAssertEqual(queryItems(in: paged)["StartIndex"], "30")
        let unpaged = try XCTUnwrap(mediaServer.request(for: .nextUp(startIndex: nil)).url)
        XCTAssertNil(queryItems(in: unpaged)["StartIndex"])
    }

    func testLatestUsesUserScopedRouteAndSupportsServerScope() throws {
        let user = try XCTUnwrap(server().request(for: .latest(parentID: "movies")).url)
        XCTAssertEqual(user.path, "/jellyfin/Users/viewer/Items/Latest")
        XCTAssertEqual(queryItems(in: user)["ParentId"], "movies")
        let global = try XCTUnwrap(server(userID: "").request(for: .latest(parentID: nil)).url)
        XCTAssertEqual(global.path, "/jellyfin/Items/Latest")
    }

    func testSeasonsRequestChildCount() throws {
        let url = try XCTUnwrap(server().request(for: .seasons("series-id")).url)
        XCTAssertEqual(url.path, "/jellyfin/Shows/series-id/Seasons")
        XCTAssertEqual(queryItems(in: url)["Fields"], "ChildCount")
    }

    // packages/server_jellyfin/test/jellyfin_user_library_api_test.dart
    func testFavoriteMutationUsesPostToSetAndDeleteToClear() throws {
        let mediaServer = try server()
        let set = try mediaServer.request(for: .favorite("movie-id", enabled: true))
        let clear = try mediaServer.request(for: .favorite("movie-id", enabled: false))
        XCTAssertEqual(set.url?.path, "/jellyfin/UserFavoriteItems/movie-id")
        let emby = try server(kind: .emby).request(for: .favorite("movie-id", enabled: true))
        XCTAssertEqual(emby.url?.path, "/jellyfin/Users/viewer/FavoriteItems/movie-id")
        XCTAssertEqual(set.url, clear.url)
        XCTAssertEqual(set.httpMethod, "POST")
        XCTAssertEqual(clear.httpMethod, "DELETE")
    }

    // packages/server_emby/test/emby_items_api_test.dart
    func testEmbySearchKeepsQueryAndUserScope() throws {
        let url = try XCTUnwrap(server(kind: .emby).request(for: .search("Star & Sea + Sky")).url)
        XCTAssertEqual(url.path, "/jellyfin/Users/viewer/Items")
        XCTAssertEqual(queryItems(in: url)["SearchTerm"], "Star & Sea + Sky")
        XCTAssertEqual(queryItems(in: url)["Recursive"], "true")
    }

    // packages/server_core/test/server_models_test.dart
    func testEpisodeDecodesArtworkSeasonAndPlaybackProgress() throws {
        let json = Data("""
        {"Id":"episode","Name":"Into the Bay","Type":"Episode","SeriesName":"The Coast",
         "IndexNumber":2,"ParentIndexNumber":1,"RunTimeTicks":300000000,"ImageTags":{"Primary":"poster"},
         "UserData":{"PlaybackPositionTicks":150000000,"IsFavorite":true,"Played":false}}
        """.utf8)
        let item = try JSONDecoder().decode(MediaItem.self, from: json)
        XCTAssertEqual(item.id, "episode")
        XCTAssertEqual(item.imageTags?["Primary"], "poster")
        XCTAssertEqual(item.seriesName, "The Coast")
        XCTAssertEqual(item.progress, 0.5)
        XCTAssertEqual(item.userData?.isFavorite, true)
        XCTAssertTrue(item.isPlayable)
    }

    // Music items in test/data/services/row_query_fields_test.dart and server Items APIs.
    func testArtistQueriesItsCatalogAndAlbumTracksKeepDiscOrder() throws {
        let mediaServer = try server()
        let artist = try XCTUnwrap(mediaServer.request(for: .artistItems("artist-id")).url)
        XCTAssertEqual(queryItems(in: artist)["ArtistIds"], "artist-id")
        XCTAssertEqual(queryItems(in: artist)["Recursive"], "true")
        let tracks = try XCTUnwrap(mediaServer.request(for: .albumTracks("album-id")).url)
        XCTAssertEqual(queryItems(in: tracks)["ParentId"], "album-id")
        XCTAssertEqual(queryItems(in: tracks)["SortBy"], "ParentIndexNumber,IndexNumber,SortName")
    }

    func testServerLocalTrailersUseUserScopedRoute() throws {
        let url = try XCTUnwrap(server().request(for: .localTrailers("movie-id")).url)
        XCTAssertEqual(url.path, "/jellyfin/Users/viewer/Items/movie-id/LocalTrailers")
    }

    private func queryItems(in url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.value.map { (item.name, $0) }
        })
    }
}
