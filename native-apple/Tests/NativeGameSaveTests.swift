import XCTest
@testable import MoonfinNative

final class NativeGameSaveTests: XCTestCase {
    func testMoonbaseKeysAndAuthorizedBinaryRequestsMatchTheFlutterClient() throws {
        let state = MoonbaseGameSaveKey.state(gameID: "romm/fox", core: "nes")
        let battery = MoonbaseGameSaveKey.battery(gameID: "romm/fox")
        XCTAssertEqual(state.id, "lr-nes-romm/fox")
        XCTAssertEqual(battery.id, "romm/fox")
        let session = ServerSession(baseURL: URL(string: "https://media.example.test/emby")!, serverName: "Fixture",
            kind: .emby, userID: "viewer", userName: "Viewer", token: "fixture-secret", deviceID: "fixture-device")
        let client = MoonbaseGamesClient(server: MediaServer(session: session))
        let download = try client.saveRequest(state)
        let upload = try client.saveRequest(battery, body: Data([1, 2, 3]))
        XCTAssertEqual(download.url?.absoluteString, "https://media.example.test/emby/Moonfin/Games/Saves/lr-nes-romm%2Ffox?kind=state")
        XCTAssertEqual(download.value(forHTTPHeaderField: "Authorization"), session.authorization)
        XCTAssertEqual(download.httpMethod, "GET")
        XCTAssertEqual(upload.url?.query, "kind=sram")
        XCTAssertEqual(upload.httpMethod, "PUT")
        XCTAssertEqual(upload.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
        XCTAssertEqual(upload.httpBody, Data([1, 2, 3]))
    }

    func testLocalStatesAreProfileRomAndCoreScopedAndCanBeRestoredAfterReopening() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = location(root)
        let remote = RemoteFixture()
        let original = NativeGameSaveStore(location: base, remote: remote.connection)
        try await original.storeState(Data([12, 34]))

        let restored = try await NativeGameSaveStore(location: base, remote: remote.connection).localState()
        XCTAssertEqual(restored, Data([12, 34]))
        for alternate in [location(root, profile: "other"), location(root, game: "different"), location(root, core: "snes")] {
            let absent = try await NativeGameSaveStore(location: alternate, remote: remote.connection).localState()
            XCTAssertNil(absent)
        }
        XCTAssertTrue(base.batteryFile.path.hasPrefix(root.path + "/"))
    }

    func testExistingRemoteBatterySaveIsImportedBeforeTheCoreReadsIt() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        await remote.set(Data([1, 7]), for: location.batteryKey)

        let result = try await store.synchronize(.sram)
        XCTAssertEqual(result, .synchronized)
        XCTAssertEqual(try Data(contentsOf: location.batteryFile), Data([1, 7]))
        let writes = await remote.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testLegacyNativeStateCanBeRestoredWithoutReplacingTheServerSlot() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        await remote.set(Data([9, 7]), for: MoonbaseGameSaveKey(id: "lr-fox", kind: .state))

        let selected = try await store.stateForRestoring()
        XCTAssertEqual(selected, Data([9, 7]))
        let restored = try await store.localState()
        XCTAssertEqual(restored, Data([9, 7]))
        let writes = await remote.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testDivergingBatterySavesArePreservedAndTheRemoteIsNotOverwritten() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        await remote.set(Data([1]), for: location.batteryKey)
        _ = try await store.synchronize(.sram)
        try Data([2]).write(to: location.batteryFile, options: .atomic)
        await remote.set(Data([3]), for: location.batteryKey)

        let outcome = try await store.synchronize(.sram)
        XCTAssertEqual(outcome, .conflict)
        XCTAssertEqual(try Data(contentsOf: location.batteryFile), Data([2]))
        let unchanged = await remote.read(location.batteryKey)
        XCTAssertEqual(unchanged, Data([3]))
        let writes = await remote.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testFailedStateUploadCanRetryWithoutLosingTheLocalSnapshot() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        try await store.storeState(Data([41, 42]))
        await remote.failNextUpload()
        do {
            _ = try await store.synchronize(.state)
            XCTFail("Expected the simulated upload failure")
        } catch RemoteFixture.Failure.offline {}
        let local = try await store.localState()
        XCTAssertEqual(local, Data([41, 42]))
        let retry = try await store.synchronize(.state)
        XCTAssertEqual(retry, .synchronized)
        let uploaded = await remote.read(location.stateKey)
        XCTAssertEqual(uploaded, Data([41, 42]))

        try await store.storeState(Data([43, 44]))
        let update = try await store.synchronize(.state)
        XCTAssertEqual(update, .synchronized)
        let updated = await remote.read(location.stateKey)
        XCTAssertEqual(updated, Data([43, 44]))
    }

    func testMoonbaseLoopbackServerPersistsBothAuthorizedSaveKinds() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"],
              let url = URL(string: address) else {
            throw XCTSkip("Run with the local Moonbase Games fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
            password: "", deviceID: "games-save-test")
        let remote = MoonbaseGamesClient(server: MediaServer(session: session)).saveRemote
        let id = UUID().uuidString
        let state = MoonbaseGameSaveKey.state(gameID: id, core: "nes")
        let sram = MoonbaseGameSaveKey.battery(gameID: id)
        let empty = try await remote.read(state)
        XCTAssertNil(empty)
        try await remote.write(state, Data([0, 1, 2, 0]))
        try await remote.write(sram, Data([3, 4, 5, 0]))
        let stateBytes = try await remote.read(state)
        let sramBytes = try await remote.read(sram)
        XCTAssertEqual(stateBytes, Data([0, 1, 2, 0]))
        XCTAssertEqual(sramBytes, Data([3, 4, 5, 0]))
    }

    func testLibretroStateCanBeRestoredInANewSession() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Run with the signed libretro test core.")
        }
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = root.appending(path: "fox.nes")
        try Data("repository game fixture".utf8).write(to: rom)
        let core = URL(fileURLWithPath: path)
        let runner = NativeGameRunner()
        try await runner.open(core: core, rom: rom, directory: root, gameID: "fox", audio: false)
        await runner.setPaused(true)
        let snapshot = try await runner.saveState()
        XCTAssertFalse(snapshot.isEmpty)
        await runner.close()

        try await runner.open(core: core, rom: rom, directory: root, gameID: "fox", audio: false)
        await runner.setPaused(true)
        try await runner.restoreState(snapshot)
        let restored = try await runner.saveState()
        XCTAssertEqual(restored, snapshot)
        await runner.close()
    }

    private func location(_ root: URL, profile: String = "viewer/primary", game: String = "fox", core: String = "nes") -> NativeGameSaveLocation {
        NativeGameSaveLocation(root: root, profileID: profile, libraryID: "retro", gameID: game, core: core)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private actor RemoteFixture {
        enum Failure: Error { case offline }
        private var saved: [MoonbaseGameSaveKey: Data] = [:]
        private(set) var writes: [MoonbaseGameSaveKey] = []
        private var failUpload = false

        nonisolated var connection: MoonbaseGameSaveRemote {
            MoonbaseGameSaveRemote(read: { await self.read($0) }, write: { try await self.write($0, $1) })
        }

        func read(_ key: MoonbaseGameSaveKey) -> Data? { saved[key] }
        func set(_ data: Data, for key: MoonbaseGameSaveKey) { saved[key] = data }
        func failNextUpload() { failUpload = true }

        func write(_ key: MoonbaseGameSaveKey, _ bytes: Data) throws {
            if failUpload {
                failUpload = false
                throw Failure.offline
            }
            writes.append(key)
            saved[key] = bytes
        }
    }
}
