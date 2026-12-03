import XCTest
@testable import MoonfinNative

final class NativeGameResumeTests: XCTestCase {
    func testPreviewFindsCanonicalAndLegacySavesWithoutWritingOrImportingThem() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = NativeGameSaveLocation(root: root, profileID: "viewer", libraryID: "retro", gameID: "fox", core: "nes")
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        let initiallyAbsent = try await store.hasRestorableState()
        XCTAssertFalse(initiallyAbsent)

        await remote.set(Data([6, 7]), for: location.legacyStateKey)
        let legacyFound = try await store.hasRestorableState()
        XCTAssertTrue(legacyFound)
        let disk = try await store.localState()
        XCTAssertNil(disk)
        let writes = await remote.writes
        XCTAssertEqual(writes, 0)
        let resumed = try await NativeGameLaunchMode.resume.initialState(using: store)
        XCTAssertEqual(resumed, Data([6, 7]))
    }

    func testFreshSkipsStateReadsAndLeavesAnOfflineSaveAvailableToContinue() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = NativeGameSaveLocation(root: root, profileID: "viewer", libraryID: "retro", gameID: "fox", core: "nes")
        let remote = RemoteFixture()
        await remote.disconnect()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        let original = Data([10, 20, 30, 40])
        try await store.storeState(original)

        let found = try await store.hasRestorableState()
        XCTAssertTrue(found)
        let fresh = try await NativeGameLaunchMode.fresh.initialState(using: store)
        XCTAssertNil(fresh)
        let readsBeforeContinue = await remote.reads
        XCTAssertEqual(readsBeforeContinue, 0)
        let resumed = try await NativeGameLaunchMode.resume.initialState(using: store)
        XCTAssertEqual(resumed, original)
        let stillSaved = try await store.localState()
        XCTAssertEqual(stillSaved, original)
    }

    func testPlayCanStartWithoutASaveButExplicitContinueRequiresOne() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = NativeGameSaveLocation(root: root, profileID: "viewer", libraryID: "retro", gameID: "fox", core: "nes")
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        let play = try await NativeGameLaunchMode.play.initialState(using: store)
        XCTAssertNil(play)
        do {
            _ = try await NativeGameLaunchMode.resume.initialState(using: store)
            XCTFail("Continue started without a save")
        } catch NativeGameError.invalidSave {}

        await remote.disconnect()
        let offlinePlay = try await NativeGameLaunchMode.play.initialState(using: store)
        XCTAssertNil(offlinePlay)
    }

    func testFixtureCoreRestoresBeforeItsFirstFrameAndCanRetryAfterRejection() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Run with the signed libretro fixture core.")
        }
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = root.appending(path: "fox.nes")
        try Data("ordinary fixture ROM".utf8).write(to: rom)
        let core = URL(fileURLWithPath: path)
        let runner = NativeGameRunner()

        do {
            try await runner.open(core: core, rom: rom, directory: root, gameID: "fox", initialState: Data([4]), audio: false)
            XCTFail("The malformed state was accepted")
        } catch NativeGameError.invalidSave {}

        let counters: [Int32] = [150, 0, 0, 0]
        let state = counters.withUnsafeBytes { Data($0) }
        try await runner.open(core: core, rom: rom, directory: root, gameID: "fox", initialState: state, audio: false)
        var first: NativeGameFrame?
        for _ in 0..<50 {
            first = try await runner.frame()
            if first != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(try XCTUnwrap(first).pixels[0], 150)
        await runner.close()
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private actor RemoteFixture {
        enum Failure: Error { case offline }
        private var saved: [MoonbaseGameSaveKey: Data] = [:]
        private var offline = false
        private(set) var reads = 0
        private(set) var writes = 0

        nonisolated var connection: MoonbaseGameSaveRemote {
            MoonbaseGameSaveRemote(read: { try await self.read($0) }, write: { await self.write($0, $1) })
        }

        func set(_ data: Data, for key: MoonbaseGameSaveKey) { saved[key] = data }
        func disconnect() { offline = true }
        func read(_ key: MoonbaseGameSaveKey) throws -> Data? {
            reads += 1
            if offline { throw Failure.offline }
            return saved[key]
        }
        func write(_ key: MoonbaseGameSaveKey, _ data: Data) {
            writes += 1
            saved[key] = data
        }
    }
}
