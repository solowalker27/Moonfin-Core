import XCTest
@testable import MoonfinNative

@MainActor
final class AudiobookSavedPlacesTests: XCTestCase {
    func testLocalBookmarksAndNotesSurviveReopeningAndStayWithinTheirAccountAndBook() throws {
        let defaults = try defaults()
        let key = ReaderBookmarkKey(accountID: "jellyfin|viewer", itemID: "book")
        let store = AudiobookSavedPlacesStore(defaults: defaults)
        store.addBookmark(at: 3_500, label: "0:03", for: key, now: date(100))
        store.addBookmark(at: 600, label: "0:00", for: key, now: date(101))
        let note = try XCTUnwrap(store.saveNote("  Opening thought  ", at: 600, for: key, now: date(102)))
        XCTAssertNil(store.saveNote(" \n  ", at: 650, for: key, now: date(103)))
        _ = store.saveNote("Edited", at: 7_000, id: note, for: key, now: date(104))

        let reopened = AudiobookSavedPlacesStore(defaults: defaults)
        XCTAssertEqual(reopened.bookmarks(for: key).map(\.positionMs), [600, 3_500])
        XCTAssertEqual(reopened.notes(for: key), [AudiobookNote(id: note, positionMs: 600, body: "Edited", updatedAt: date(104))])
        XCTAssertTrue(reopened.bookmarks(for: ReaderBookmarkKey(accountID: "jellyfin|guest", itemID: "book")).isEmpty)
        XCTAssertTrue(reopened.notes(for: ReaderBookmarkKey(accountID: key.accountID, itemID: "other")).isEmpty)

        reopened.removeBookmark(at: 600, for: key, now: date(105))
        reopened.removeNote(note, for: key, now: date(106))
        let reopenedAgain = AudiobookSavedPlacesStore(defaults: defaults)
        XCTAssertEqual(reopenedAgain.bookmarks(for: key).map(\.positionMs), [3_500])
        XCTAssertTrue(reopenedAgain.notes(for: key).isEmpty)
    }

    func testExactAuthenticatedRemoteContractForJellyfinAndEmby() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let playback = playback(kind)
            var requests: [URLRequest] = []
            let remote = try XCTUnwrap(AudiobookSavedPlacesClient(playback: playback, transport: { request in
                requests.append(request)
                let json = """
                    {"bookmarks":[{"positionMs":500,"label":"Opening","createdAt":"2026-01-02T03:04:05.123Z"}],
                     "notes":[{"id":"n1","positionMs":800,"body":"Thought","updatedAt":"2026-01-02T03:04:05"}]}
                    """
                return try self.response(json, to: request)
            }))
            let loaded = try await remote.load()
            XCTAssertEqual(loaded?.bookmarks?.first?.positionMs, 500)
            XCTAssertEqual(loaded?.notes?.first?.id, "n1")
            try await remote.saveBookmarks(loaded?.bookmarks ?? [])
            try await remote.saveNotes(loaded?.notes ?? [])
            XCTAssertEqual(requests.compactMap(\.httpMethod), ["GET", "POST", "POST"])
            XCTAssertEqual(requests.compactMap { $0.url?.path }, [
                "/proxy/Moonfin/Bookmarks/book", "/proxy/Moonfin/Bookmarks/book", "/proxy/Moonfin/Bookmarks/book/Notes",
            ])
            XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == playback.authorization })
            let bookmark = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(requests[1].httpBody)) as? [[String: Any]])
            let notes = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(requests[2].httpBody)) as? [[String: Any]])
            XCTAssertEqual(Set(bookmark.first?.keys.map { $0 } ?? []), ["positionMs", "label", "createdAt"])
            XCTAssertEqual(Set(notes.first?.keys.map { $0 } ?? []), ["id", "positionMs", "body", "updatedAt"])
        }
        XCTAssertNil(AudiobookSavedPlacesClient(playback: playback(.plex)))
        XCTAssertNil(AudiobookSavedPlacesClient(playback: playback(.jellyfin, offline: true)))
    }

    func testUnavailableAndLegacyCompanionsDoNotSendUnsupportedWrites() async throws {
        let store = AudiobookSavedPlacesStore(defaults: try defaults())
        let key = ReaderBookmarkKey(accountID: "account", itemID: "book")
        store.addBookmark(at: 3_000, label: "Local", for: key)
        _ = store.saveNote("Device only", at: 3_000, for: key)
        var methods: [String] = []
        let missing = try XCTUnwrap(AudiobookSavedPlacesClient(playback: playback(.jellyfin), transport: { request in
            methods.append(request.httpMethod ?? "")
            return try self.response("{}", status: 404, to: request)
        }))
        await store.synchronize(key, with: missing)
        XCTAssertEqual(methods, ["GET"])
        XCTAssertEqual(store.notes(for: key).map(\.body), ["Device only"])

        methods.removeAll()
        let legacy = try XCTUnwrap(AudiobookSavedPlacesClient(playback: playback(.jellyfin), transport: { request in
            methods.append(request.httpMethod ?? "")
            return try self.response("[]", to: request)
        }))
        await store.synchronize(key, with: legacy)
        XCTAssertEqual(methods, ["GET", "POST"])
        XCTAssertEqual(store.notes(for: key).map(\.body), ["Device only"])
    }

    func testFailedWritesRemainDirtyAndRetryWithoutReplacingUnrelatedRemotePlaces() async throws {
        let defaults = try defaults()
        let key = ReaderBookmarkKey(accountID: "account", itemID: "book")
        let store = AudiobookSavedPlacesStore(defaults: defaults)
        let document = """
            {"bookmarks":[{"positionMs":1000,"label":"Other device","createdAt":"2020-01-01T00:00:00Z"}],
             "notes":[{"id":"remote","positionMs":900,"body":"Another note","updatedAt":"2020-01-01T00:00:00Z"}]}
            """
        store.addBookmark(at: 2_000, label: "Saved offline", for: key)
        _ = store.saveNote("Offline note", at: 2_000, for: key)
        var attempts = 0
        let remote = try XCTUnwrap(AudiobookSavedPlacesClient(playback: playback(.jellyfin), transport: { request in
            if request.httpMethod == "GET" { return try self.response(document, to: request) }
            attempts += 1
            return try self.response("{}", status: attempts <= 2 ? 503 : 200, to: request)
        }))
        await store.synchronize(key, with: remote)
        XCTAssertEqual(attempts, 2)
        let reopened = AudiobookSavedPlacesStore(defaults: defaults)
        XCTAssertEqual(reopened.bookmarks(for: key).map(\.label), ["Other device", "Saved offline"])
        XCTAssertEqual(reopened.notes(for: key).map(\.body), ["Another note", "Offline note"])
        await reopened.synchronize(key, with: remote)
        XCTAssertEqual(attempts, 4)
        await reopened.synchronize(key, with: remote)
        XCTAssertEqual(attempts, 4)
    }

    func testNewerRemoteNotesSurviveOlderEditsAndLocalDeletionIsSent() async throws {
        let key = ReaderBookmarkKey(accountID: "account", itemID: "book")
        let store = AudiobookSavedPlacesStore(defaults: try defaults())
        let first = """
            {"bookmarks":[{"positionMs":1000,"label":"Remove me","createdAt":"1970-01-01T00:00:01Z"}],
             "notes":[{"id":"one","positionMs":2000,"body":"Original","updatedAt":"1970-01-01T00:00:01Z"}]}
            """
        let newer = """
            {"bookmarks":[{"positionMs":1000,"label":"Remove me","createdAt":"1970-01-01T00:00:01Z"}],
             "notes":[{"id":"one","positionMs":2000,"body":"Remote edit","updatedAt":"1970-01-01T00:00:05Z"}]}
            """
        var document = first
        var requests: [URLRequest] = []
        let remote = try XCTUnwrap(AudiobookSavedPlacesClient(playback: playback(.jellyfin), transport: { request in
            requests.append(request)
            return try self.response(document, to: request)
        }))
        await store.synchronize(key, with: remote)
        store.removeBookmark(at: 1_000, for: key, now: date(3))
        _ = store.saveNote("Older local edit", at: 2_000, id: "one", for: key, now: date(4))
        document = newer
        await store.synchronize(key, with: remote)
        XCTAssertTrue(store.bookmarks(for: key).isEmpty)
        XCTAssertEqual(store.notes(for: key).map(\.body), ["Remote edit"])
        XCTAssertEqual(requests.compactMap(\.httpMethod), ["GET", "GET", "POST"])
        XCTAssertEqual(requests.last?.httpBody, Data("[]".utf8))
    }

    func testAnEditDuringAWriteQueuesItsOwnSyncAndTheClientCannotWriteAnotherProfile() async throws {
        let key = ReaderBookmarkKey(accountID: "account", itemID: "book")
        let store = AudiobookSavedPlacesStore(defaults: try defaults())
        let id = try XCTUnwrap(store.saveNote("First", at: 100, for: key, now: date(1)))
        var posted: [String] = []
        var calls = 0
        var serverNotes = Data("[]".utf8)
        let remote = try XCTUnwrap(AudiobookSavedPlacesClient(playback: playback(.jellyfin), transport: { request in
            calls += 1
            if request.httpMethod == "GET" {
                let notes = try XCTUnwrap(String(data: serverNotes, encoding: .utf8))
                return try self.response("{\"notes\":\(notes)}", to: request)
            }
            serverNotes = try XCTUnwrap(request.httpBody)
            let values = try XCTUnwrap(try JSONSerialization.jsonObject(with: serverNotes) as? [[String: Any]])
            posted.append(try XCTUnwrap(values.first?["body"] as? String))
            if posted.count == 1 {
                store.saveNote("Second", at: 100, id: id, for: key, now: self.date(2))
            }
            return try self.response("{}", to: request)
        }))

        await store.synchronize(ReaderBookmarkKey(accountID: "another-account", itemID: "book"), with: remote)
        XCTAssertEqual(calls, 0)
        await store.synchronize(key, with: remote)
        XCTAssertEqual(posted, ["First", "Second"])
        XCTAssertEqual(store.notes(for: key).map(\.body), ["Second"])
    }

    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    private func defaults() throws -> UserDefaults {
        let suite = "AudiobookSavedPlacesTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func playback(_ kind: ServerKind, offline: Bool = false) -> PlaybackRequest {
        let url = URL(string: "https://media.example.test/proxy")!
        let account = ServerSession(baseURL: url, serverName: "Fixture", kind: kind, userID: "viewer",
            userName: "Viewer", token: "test-token", deviceID: "test-device")
        return PlaybackRequest(title: "Book", itemID: "book", serverURL: offline ? nil : url, userID: account.userID,
            authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: false,
            localURL: offline ? URL(fileURLWithPath: "/offline/book.m4a") : nil, isAudio: true, serverKind: kind,
            accountID: "account")
    }

    private func response(_ json: String, status: Int = 200, to request: URLRequest) throws -> (Data, HTTPURLResponse) {
        (Data(json.utf8), try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
            httpVersion: nil, headerFields: nil)))
    }
}
