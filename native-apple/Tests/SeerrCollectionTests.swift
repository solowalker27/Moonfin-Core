import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrCollectionTests: XCTestCase {
    func testMovieCollectionReferenceAndAuthenticatedEndpointUseSeerrIdentity() throws {
        let movie = try decode(SeerrTitleDetails.self, """
            {"id":6,"title":"First Film","collection":{"id":701,"name":"Our Films","posterPath":"/collection.jpg"}}
            """)
        XCTAssertEqual(movie.collection?.id, 701)
        XCTAssertEqual(movie.collection?.name, "Our Films")
        XCTAssertNil(try decode(SeerrTitleDetails.self,
            #"{"id":6,"title":"First Film","collection":{"id":0,"name":"Invalid"}}"#).collection)

        let client = SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/moonbox")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "test-token", deviceID: "phone"
        )))
        let request = try client.request(.collection(id: 701))
        XCTAssertEqual(request.url?.path, "/moonbox/Moonfin/Seerr/Api/collection/701")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
        XCTAssertThrowsError(try client.request(.collection(id: 0)))
    }

    #if os(iOS)
    func testJellyfinBoxSetNeedsTypedAuthorizedOverlapBeforeShowingMissingMovies() throws {
        func item(_ id: String, _ type: String, tmdb: Int? = nil) throws -> MediaItem {
            let fields = tmdb.map { #","ProviderIds":{"Tmdb":"\#($0)"}"# } ?? ""
            return try decode(MediaItem.self, #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)"\#(fields)}"#)
        }
        let box = try item("box", "BoxSet", tmdb: 601)
        let first = try item("first", "Movie", tmdb: 1)
        let late = try item("late", "Movie", tmdb: 2)
        let series = try item("series", "Series", tmdb: 3)
        let unrelated = try item("other", "Movie", tmdb: 100)
        let unknown = try item("unknown", "Movie")
        let collection = try decode(SeerrCollection.self, """
            {"id":601,"parts":[
               {"id":2,"title":"Late local member"},
               {"id":1,"title":"First local member"},
               {"id":4,"title":"Confirmed missing movie","mediaInfo":{"status":1}},
               {"id":4,"title":"Duplicate missing movie"},
               {"id":5,"title":"Blocked","mediaInfo":{"status":6}},
               {"id":6,"title":"Hidden adult","adult":true},
               {"id":7,"mediaType":"tv","name":"Wrong kind"},
               {"id":0,"title":"Invalid"}
            ]}
            """)
        let policy = SeerrDiscoverContentPolicy(hidesAdultContent: true)
        let verified = try XCTUnwrap(JellyfinBoxSetMovieMembership(boxSet: box, members: [first, series, late]))
        XCTAssertEqual(verified.collectionID, 601)
        XCTAssertEqual(verified.probeIDs, [1, 2])
        XCTAssertEqual(verified.missingMovies(in: collection, confirmedID: 601, policy: policy).map(\.tmdbID), [4])
        XCTAssertTrue(verified.missingMovies(in: collection, confirmedID: 602, policy: policy).isEmpty)
        XCTAssertTrue(try XCTUnwrap(JellyfinBoxSetMovieMembership(boxSet: box, members: [first, unrelated]))
            .missingMovies(in: collection, confirmedID: 601, policy: policy).isEmpty)
        XCTAssertEqual(try XCTUnwrap(JellyfinBoxSetMovieMembership(boxSet: box, members: [first, series]))
            .missingMovies(in: collection, confirmedID: 601, policy: policy).map(\.tmdbID), [2, 4])
        XCTAssertNil(JellyfinBoxSetMovieMembership(boxSet: box, members: [first, unknown]))
        XCTAssertNil(JellyfinBoxSetMovieMembership(boxSet: box, members: [series]))
        XCTAssertNil(JellyfinBoxSetMovieMembership(boxSet: first, members: [first]))
        let fallback = try XCTUnwrap(JellyfinBoxSetMovieMembership(boxSet: item("unidentified-box", "BoxSet"),
                                                                   members: [first, late]))
        XCTAssertNil(fallback.collectionID)
        XCTAssertEqual(fallback.probeIDs, [1, 2])
    }
    #endif

    // test/data/viewmodels/seerr_collection_requestable_test.dart
    func testDeletedAndUnknownPartsAreEligibleWithinTheirOwnQualityAndBlockedTitlesStayHidden() throws {
        let collection = try decode(SeerrCollection.self, """
            {"id":701,"name":"Our Films","parts":[
             {"id":1,"title":"Deleted","mediaInfo":{"status":7,"status4k":5}},
             {"id":2,"title":"Available","mediaInfo":{"status":5,"status4k":7}},
             {"id":3,"title":"Partial","mediaInfo":{"status":4,"status4k":4}},
             {"id":4,"title":"Missing","mediaInfo":{"status":1,"status4k":2}},
             {"id":5,"title":"Untracked"},
             {"id":6,"title":"Pending","mediaInfo":{"status":2,"status4k":3}},
             {"id":7,"title":"Processing","mediaInfo":{"status":3,"status4k":6}},
             {"id":8,"title":"Blocked","mediaInfo":{"status":6,"status4k":1}},
             {"id":9,"title":"Active while updating","mediaInfo":{"status":1,"requests":[{"status":1}]}},
             {"id":4,"title":"Duplicate"},
             {"id":-10,"title":"Invalid identifier"}
            ]}
            """)
        XCTAssertEqual(collection.visibleParts.map(\.tmdbID), Array(1...9).filter { $0 != 8 })
        XCTAssertEqual(collection.availableCount, 2)

        let policy = SeerrCollectionRequestPolicy(collection: collection, user: try user(permissions: 1056),
                                                  settings: try settings(ultraHD: true), quota: nil)
        XCTAssertEqual(policy.eligibleParts(for: .hd).map(\.tmdbID), [1, 4, 5])
        XCTAssertEqual(policy.eligibleParts(for: .ultraHD).map(\.tmdbID), [2, 5, 9])
    }

    func testSelectionUsesTheFirstEligibleMoviesOnlyWithinActualQuotaAndEntitlement() throws {
        let collection = try decode(SeerrCollection.self, """
            {"id":701,"parts":[{"id":15,"title":"First"},{"id":7,"title":"Second"},
                               {"id":9,"title":"Third"},{"id":4,"title":"In Library","mediaInfo":{"status":5}}]}
            """)
        let quota = try decode(SeerrRequestQuota.self, #"{"movie":{"limit":4,"remaining":2,"restricted":false}}"#)
        let policy = SeerrCollectionRequestPolicy(collection: collection, user: try user(permissions: 262_144),
                                                  settings: try settings(ultraHD: true), quota: quota)
        XCTAssertEqual(policy.defaultSelection(for: .hd), [15, 7])
        XCTAssertEqual(try policy.selection(.hd, selected: [7, 15]), [15, 7])
        XCTAssertThrowsError(try policy.selection(.hd, selected: [7, 9, 15])) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .quotaExceeded)
        }
        XCTAssertThrowsError(try policy.selection(.hd, selected: [4])) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .titleUnavailable)
        }
        XCTAssertThrowsError(try policy.selection(.ultraHD, selected: [15])) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .permission)
        }
        let no4KRoute = SeerrCollectionRequestPolicy(collection: collection, user: try user(permissions: 2048),
                                                     settings: try settings(ultraHD: false), quota: quota)
        XCTAssertTrue(no4KRoute.eligibleParts(for: .ultraHD).isEmpty)
        let no4KProof = SeerrCollectionRequestPolicy(collection: collection, user: try user(permissions: 2),
                                                     settings: nil, quota: quota)
        XCTAssertFalse(no4KProof.permits(.ultraHD))
    }

    @MainActor
    func testSequentialSubmissionCountsDuplicatesContinuesOtherFailuresAndStopsOnQuota() async {
        var submitted: [Int] = []
        var progress: [Int] = []
        let result = await SeerrCollectionSubmission.run([4, 5, 7, 11, 3], progress: { progress.append($0) }) { id in
            submitted.append(id)
            switch id {
            case 4: throw SeerrRequestCreationError.duplicate
            case 5: throw MediaServerError.http(404)
            case 11: throw SeerrRequestCreationError.quotaExceeded
            default: break
            }
        }
        XCTAssertEqual(submitted, [4, 5, 7, 11])
        XCTAssertEqual(progress, [1, 2, 3, 4])
        XCTAssertEqual(result.accepted, [4, 7])
        XCTAssertEqual(result.total, 5)
        XCTAssertEqual(result.firstFailure, MediaServerError.http(404).localizedDescription)
        XCTAssertFalse(result.allAccepted)
    }

    private func user(permissions: Int) throws -> SeerrIssueUser {
        try decode(SeerrIssueUser.self, #"{"id":31,"permissions":\#(permissions)}"#)
    }

    private func settings(ultraHD: Bool) throws -> SeerrPublicSettings {
        try decode(SeerrPublicSettings.self, #"{"movie4kEnabled":\#(ultraHD)}"#)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
