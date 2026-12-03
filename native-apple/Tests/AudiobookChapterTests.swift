import AVFoundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AudiobookChapterTests: XCTestCase {
    func testAudioChapterStepsFollowFlutterRestartGraceAndBookBoundaries() {
        let book = PlaybackNavigationMetadata(chapters: [chapter("Opening", 0), chapter("Night Journey", 50), chapter("Arrival", 120)])
        XCTAssertEqual(book.audioChapter(at: 0)?.title, "Opening")
        XCTAssertEqual(book.audioChapter(at: 50)?.title, "Night Journey")
        XCTAssertEqual(book.previousAudioChapter(at: 3.2)?.start, 0)
        XCTAssertEqual(book.previousAudioChapter(at: 53)?.start, 0)
        XCTAssertEqual(book.previousAudioChapter(at: 53.001)?.start, 50)
        XCTAssertEqual(book.nextAudioChapter(after: 55)?.start, 120)
        XCTAssertNil(book.nextAudioChapter(after: 120))
    }

    func testOnlyAudiobooksAndPlausibleAudiobookTracksFetchChaptersForDownloads() throws {
        let raw = Data("""
        [{"Id":"book","Name":"The Route","Type":"AudioBook"},
         {"Id":"part","Name":"Part 1","Type":"Audio","ParentCollectionType":"audiobooks","RunTimeTicks":300000000},
         {"Id":"long","Name":"Story","Type":"Audio","MediaType":"Audio","RunTimeTicks":24000000000},
         {"Id":"music","Name":"Song","Type":"Audio","MediaType":"Audio","RunTimeTicks":1800000000},
         {"Id":"paper","Name":"Story","Type":"Book","CollectionType":"books"}]
        """.utf8)
        let items = try JSONDecoder().decode([MediaItem].self, from: raw)
        XCTAssertEqual(items.filter(\.shouldSaveAudiobookChapters).map(\.id), ["book", "part", "long"])
    }

    func testBothProvidersLoadTheSelectedSourceChaptersThroughAuthenticatedItemDetails() async throws {
        for provider in [ServerKind.jellyfin, .emby] {
            let account = account(provider)
            let client = PlaybackNavigationClient(baseURL: account.baseURL, authorization: account.authorization,
                userID: account.userID, itemID: "audiobook", sourceID: "narration", serverKind: provider,
                transport: { request in
                    let url = try XCTUnwrap(request.url)
                    XCTAssertEqual(url.path, "/proxy/Users/viewer/Items/audiobook")
                    XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                        [URLQueryItem(name: "Fields", value: "Chapters,MediaSources")])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), account.authorization)
                    let payload = Data("""
                        {"Chapters":[{"Name":"Original title","StartPositionTicks":0}],
                         "MediaSources":[{"Id":"narration","Chapters":[{"Name":"Narrator Intro","StartPositionTicks":0},
                            {"Name":"Second Chapter","StartPositionTicks":125000000}]}]}
                        """.utf8)
                    return (payload, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
                })
            let metadata = await client.load(runtime: 60, includePreviews: false)
            XCTAssertEqual(metadata.chapters, [chapter("Narrator Intro", 0), chapter("Second Chapter", 12.5)])
            XCTAssertNil(metadata.previewManifest)
        }
    }

    func testOfflineSavedChaptersTakePrecedenceOverEmbeddedMetadataAndCanBeSelected() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let saved = [chapter("Saved Intro", 0), chapter("Saved Chapter", 8)]
        let request = PlaybackRequest(title: "Downloaded Audiobook", itemID: "fixture", serverURL: nil, userID: "viewer",
            authorization: "", accessToken: "", usesJellyfinEDL: false, runtimeTicks: 180_000_000,
            localURL: media, isAudio: true, offlineChapters: saved)
        let session = NativePlayerSession(request: request, startsPaused: true)
        await session.start()
        defer { session.stop() }
        for _ in 0..<50 where session.currentAudioChapter == nil { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertEqual(session.navigation.chapters, saved)
        XCTAssertEqual(session.currentAudioChapter?.title, "Saved Intro")
        let advanced = await session.skipAudioChapter(forward: true)
        XCTAssertTrue(advanced)
        XCTAssertEqual(session.currentAudioChapter?.title, "Saved Chapter")
        XCTAssertEqual(session.navigationPosition, 8, accuracy: 0.25)
        let beyondEnd = await session.skipAudioChapter(forward: true)
        XCTAssertFalse(beyondEnd)
        let previous = await session.skipAudioChapter(forward: false)
        XCTAssertTrue(previous)
        XCTAssertEqual(session.currentAudioChapter?.title, "Saved Intro")
    }

    func testLegacyOfflineAudioStillReadsEmbeddedChaptersWithoutServerState() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(title: "Embedded Book", itemID: "legacy", serverURL: nil, userID: "viewer", authorization: "",
            accessToken: "", usesJellyfinEDL: false, localURL: media, isAudio: true)
        let session = NativePlayerSession(request: request, startsPaused: true)
        await session.start()
        defer { session.stop() }
        for _ in 0..<50 where session.currentAudioChapter == nil { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(session.navigation.chapters.contains { $0.title == "Chapter Two" })
        XCTAssertNotNil(session.currentAudioChapter)
    }

    #if os(iOS)
    func testBackgroundRecoveryAndRetryKeepChaptersWithTheSavedVersion() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = DownloadTransport()
        let library = DownloadLibrary(folder: folder, background: transport)
        let account = account(.jellyfin)
        let request = try MediaServer(session: account).downloadRequest(for: "audio", mediaSourceID: "narration")
        let saved = [chapter("Opening", 0), chapter("Final Chapter", 42)]
        library.download(itemID: "audio", title: "Story", accountID: account.accountID, request: request, runtimeTicks: 600_000_000,
            mediaType: "AudioBook", mediaSourceID: "narration", chapters: saved + [chapter("Past runtime", 80)])
        let initial = try XCTUnwrap(transport.started.first)

        let recovery = DownloadTransport()
        let reopened = DownloadLibrary(folder: folder, background: recovery)
        recovery.emit(.recovered([]))
        let failure = try XCTUnwrap(reopened.failed(for: account.accountID).first)
        XCTAssertEqual(failure.chapters, saved)
        reopened.retry(failure.id, accountID: account.accountID, session: account)
        let attempt = try XCTUnwrap(recovery.started.first)
        XCTAssertNotEqual(attempt, initial)
        let incoming = folder.appending(path: "incoming")
        try Data([1, 2, 3]).write(to: incoming)
        recovery.emit(.completed(attempt, incoming, suggestedName: "Story.m4a"))

        let restored = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(restored.items(for: account.accountID).first)
        XCTAssertEqual(item.chapters, saved)
        XCTAssertEqual(item.mediaSourceID, "narration")
        XCTAssertTrue(restored.items(for: "other-profile").isEmpty)
        let legacy = try JSONDecoder().decode(DownloadedMedia.self, from: Data(#"{"id":"old","title":"Legacy","fileName":"old.m4a"}"#.utf8))
        XCTAssertNil(legacy.chapters)
    }

    private final class DownloadTransport: BackgroundDownloadTransport {
        private(set) var started: [UUID] = []
        private var handler: ((BackgroundDownloadEvent) -> Void)?

        func connect(receive handler: @escaping (BackgroundDownloadEvent) -> Void) { self.handler = handler }
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) {}
        func emit(_ event: BackgroundDownloadEvent) { handler?(event) }
    }
    #endif

    private func chapter(_ title: String, _ start: Double) -> PlaybackChapter { PlaybackChapter(title: title, start: start) }

    private func account(_ kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/proxy")!, serverName: "Fixture", kind: kind,
            userID: "viewer", userName: "viewer", token: "fixture", deviceID: "device")
    }
}
