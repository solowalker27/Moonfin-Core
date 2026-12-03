import Foundation
import XCTest
@testable import MoonfinNative

final class TitleTrailerFallbackTests: XCTestCase {
    func testOnlyEligibleTitlesWithoutAnExistingTrailerUseAnExactProviderID() throws {
        var item = MediaItem(id: "movie", name: "Movie", type: "Movie")
        item.providerIDs = ["TMDB": " 4422 ", "Imdb": "tt1234567"]
        let query = try XCTUnwrap(TitleTrailerFallback.Query(item: item, localTrailers: [], allowsExternalLinks: true))
        XCTAssertEqual(query.kind, .movie)
        XCTAssertEqual(query.provider, .tmdb(4422))

        let extra = try JSONDecoder().decode(MediaItem.self, from: Data(#"{"Id":"local","Name":"Local Preview","Type":"Video","ExtraType":"Trailer"}"#.utf8))
        XCTAssertTrue(extra.isTrailer)
        XCTAssertNil(TitleTrailerFallback.Query(item: item, localTrailers: [extra], allowsExternalLinks: true))
        XCTAssertNil(TitleTrailerFallback.Query(item: item, localTrailers: [], allowsExternalLinks: false))
        item.remoteTrailers = [.init(name: "Server Preview", address: "https://www.youtube.com/watch?v=JtqIas3bYhg")]
        XCTAssertNil(TitleTrailerFallback.Query(item: item, localTrailers: [], allowsExternalLinks: true))
        item.remoteTrailers = [.init(name: "Invalid", address: "javascript:bad")]
        XCTAssertNotNil(TitleTrailerFallback.Query(item: item, localTrailers: [], allowsExternalLinks: true))

        var series = MediaItem(id: "show", name: "Show", type: "Series")
        series.providerIDs = ["Tmdb": "0", "imdb": "TT7654321"]
        XCTAssertEqual(TitleTrailerFallback.Query(item: series, localTrailers: [], allowsExternalLinks: true)?.provider, .imdb("tt7654321"))
        XCTAssertEqual(TitleTrailerFallback.Query(item: series, localTrailers: [], allowsExternalLinks: true)?.kind, .tv)
        series.providerIDs = ["imdb": "tt12/34"]
        XCTAssertNil(TitleTrailerFallback.Query(item: series, localTrailers: [], allowsExternalLinks: true))
    }

    func testAuthenticatedMoonbaseRoutesUseAPlexCompanionAndEmbyUsesMediaBrowserIdentity() throws {
        var movie = MediaItem(id: "one", name: "Film", type: "Movie")
        movie.providerIDs = ["Tmdb": "4422", "Imdb": "tt1234567"]
        let query = try XCTUnwrap(TitleTrailerFallback.Query(item: movie, localTrailers: [], allowsExternalLinks: true))

        for kind in [ServerKind.jellyfin, .emby] {
            let context = try XCTUnwrap(MoonbaseFeatureContext(session: session(kind), companion: nil))
            let request = try TitleTrailerFallback(context: context).request(query)
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Moonfin/Tmdb/Details")
            let parameters = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(parameters, [.init(name: "type", value: "movie"), .init(name: "tmdbId", value: "4422")])
            let auth = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(auth.hasPrefix("MediaBrowser "))
            XCTAssertTrue(auth.contains("Token=\"fixture-token\""))
        }

        let endpoint = try PlexMoonbaseEndpoint("https://moonbase.example.test/bridge")
        let context = try XCTUnwrap(MoonbaseFeatureContext(session: session(.plex), companion: endpoint))
        let request = try TitleTrailerFallback(context: context).request(query)
        XCTAssertEqual(request.url?.host, "moonbase.example.test")
        XCTAssertEqual(request.url?.path, "/bridge/Moonfin/Tmdb/Details")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let plexDetail = try MediaServer(session: context.session).request(for: .detail("42"))
        let detailQuery = URLComponents(url: try XCTUnwrap(plexDetail.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertTrue(detailQuery?.contains(.init(name: "includeGuids", value: "1")) == true)
    }

    func testAcceptsAnActualYouTubeTrailerFromMoonbaseAndKeepsExternalPlaybackProfileScoped() throws {
        let trailer = try XCTUnwrap(TitleTrailerFallback.decode(Data(#"{"trailerUrl":"https://youtu.be/JtqIas3bYhg?t=54"}"#.utf8)))
        XCTAssertEqual(trailer.url?.absoluteString, "https://www.youtube.com/watch?v=JtqIas3bYhg")
        XCTAssertEqual(trailer.remotePresentation(prefersExternal: false), .external(canPlayInline: false))
        XCTAssertNil(try TitleTrailerFallback.decode(Data(#"{"trailerUrl":"https://youtube.example.test/watch?v=JtqIas3bYhg"}"#.utf8)))
        XCTAssertNil(try TitleTrailerFallback.decode(Data(#"{"trailerUrl":"https://www.youtube.com/watch?v=invalid"}"#.utf8)))
        XCTAssertNil(try TitleTrailerFallback.decode(Data(#"{}"#.utf8)))

        let direct = try XCTUnwrap(TrailerChoice.make(local: [], remote: [.init(name: "Preview", address: "https://example.test/file.mp4")]).first)
        XCTAssertEqual(direct.remotePresentation(prefersExternal: false), .inline)
        XCTAssertEqual(direct.remotePresentation(prefersExternal: true), .external(canPlayInline: true))
        var preferences = TrailerPlaybackPreferences()
        preferences.setOpenExternally(true, accountID: "parent")
        let loaded = TrailerPlaybackPreferences(data: preferences.data)
        XCTAssertTrue(loaded.opensExternally(accountID: "parent"))
        XCTAssertFalse(loaded.opensExternally(accountID: "other"))
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone",
              plexHome: kind == .plex ? .init(cloudToken: "cloud-token", serverIdentifier: "pms") : nil)
    }
}
