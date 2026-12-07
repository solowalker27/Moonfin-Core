import Foundation
import XCTest
@testable import MoonfinNative

final class NativeSeerrRequestsFirstTests: XCTestCase {
    // SearchScreen._onViewModelChanged() waits for the request results before picking Requests.
    func testRequestsPreferenceRequiresItsOriginAndAuthorizedResults() throws {
        let session = account("media.example.test")
        let context = try XCTUnwrap(MoonbaseFeatureContext(session: session, companion: nil))
        let origin = SeerrAccountScope(session: session, companion: nil)
        let authorized = SeerrAccountStatus(enabled: true, authenticated: true, displayName: "Fixture Viewer", seerrUserId: 83)
        let query = try XCTUnwrap(NativeSeerrSearch.Query(term: "Request Needle", context: context,
                                                         status: authorized, allowsRequests: true, scopedToLibrary: false))
        XCTAssertTrue(NativeSeerrSearch.prefersRequests(from: origin, for: query, hasResults: true))
        XCTAssertFalse(NativeSeerrSearch.prefersRequests(from: origin, for: query, hasResults: false))
        XCTAssertFalse(NativeSeerrSearch.prefersRequests(from: nil, for: query, hasResults: true))
        XCTAssertFalse(NativeSeerrSearch.prefersRequests(from: origin, for: nil, hasResults: true))

        let unauthorized = SeerrAccountStatus(enabled: true, authenticated: false, displayName: nil, seerrUserId: nil)
        XCTAssertNil(NativeSeerrSearch.Query(term: "Request Needle", context: context,
                                             status: unauthorized, allowsRequests: true, scopedToLibrary: false))
        XCTAssertNil(NativeSeerrSearch.Query(term: "Request Needle", context: context,
                                             status: authorized, allowsRequests: true, scopedToLibrary: true))
    }

    func testRequestsPreferenceCannotFollowADifferentMediaProfileOrCompanion() throws {
        let current = account("media.example.test")
        let other = account("other-media.example.test")
        let origin = SeerrAccountScope(session: current, companion: nil)
        let authorized = SeerrAccountStatus(enabled: true, authenticated: true, displayName: "Fixture Viewer", seerrUserId: 83)
        let foreignContext = try XCTUnwrap(MoonbaseFeatureContext(session: other, companion: nil))
        let foreign = try XCTUnwrap(NativeSeerrSearch.Query(term: "Request Needle", context: foreignContext,
                                                           status: authorized, allowsRequests: true, scopedToLibrary: false))
        XCTAssertFalse(NativeSeerrSearch.prefersRequests(from: origin, for: foreign, hasResults: true))

        let plex = account("plex.example.test", kind: .plex)
        let previous = try PlexMoonbaseEndpoint("https://companion.example.test/previous")
        let currentCompanion = try PlexMoonbaseEndpoint("https://companion.example.test/current")
        let oldOrigin = SeerrAccountScope(session: plex, companion: previous)
        let newOrigin = SeerrAccountScope(session: plex, companion: currentCompanion)
        let plexContext = try XCTUnwrap(MoonbaseFeatureContext(session: plex, companion: currentCompanion))
        let changed = try XCTUnwrap(NativeSeerrSearch.Query(term: "Request Needle", context: plexContext,
                                                           status: authorized, allowsRequests: true, scopedToLibrary: false))
        XCTAssertFalse(NativeSeerrSearch.prefersRequests(from: oldOrigin, for: changed, hasResults: true))
        XCTAssertTrue(NativeSeerrSearch.prefersRequests(from: newOrigin, for: changed, hasResults: true))
    }

    private func account(_ host: String, kind: ServerKind = .jellyfin) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://\(host)/media")!, serverName: "Fixture", kind: kind,
                      userID: "fixture", userName: "Fixture Viewer", token: "fixture-resource", deviceID: "fixture-device")
    }
}
