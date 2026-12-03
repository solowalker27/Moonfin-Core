import XCTest
@testable import MoonfinNative

final class NativeGameCoreSettingsTests: XCTestCase {
    func testSettingsUseFlutterDeviceScopedKeysAndTheAuthenticatedBinaryRoute() throws {
        let account = ServerSession(baseURL: URL(string: "https://media.example.test/proxy")!,
            serverName: "Fixture", kind: .jellyfin, userID: "viewer", userName: "Viewer",
            token: "fixture-secret", deviceID: "phone")
        let client = MoonbaseGamesClient(server: MediaServer(session: account))
        let key = MoonbaseGameSaveKey.settings(coreID: "fceumm", gameID: "romm/fox", deviceID: "phone")
        let body = Data("stub_speed=fast".utf8)
        let request = try client.saveRequest(key, body: body)

        XCTAssertEqual(key.id, "moonfin-native-fceumm-romm/fox-phone")
        XCTAssertEqual(request.url?.absoluteString,
            "https://media.example.test/proxy/Moonfin/Games/Saves/moonfin-native-fceumm-romm%2Ffox-phone?kind=settings")
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), account.authorization)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
        XCTAssertEqual(request.httpBody, body)
    }

    func testSettingsDocumentMatchesTheFlutterWireFormatAndRejectsTruncatedValues() throws {
        let input = Data("stub_speed=normal\nignored\n=ignored\nstub_pattern=特殊=on\nstub_speed=fast\nbad=\0value".utf8)
        let decoded = try NativeGameCoreSettingsDocument.decode(input)
        let values = ["stub_speed": "fast", "stub_pattern": "特殊=on"]
        XCTAssertEqual(decoded, values)
        XCTAssertEqual(try NativeGameCoreSettingsDocument.encode(values), Data("stub_pattern=特殊=on\nstub_speed=fast".utf8))
        XCTAssertEqual(try NativeGameCoreSettingsDocument.encode([:]), Data([10]))
        XCTAssertThrowsError(try NativeGameCoreSettingsDocument.decode(Data([255])))
        XCTAssertThrowsError(try NativeGameCoreSettingsDocument.encode(["invalid": String(repeating: "x", count: 128)]))
    }

    func testOlderOptionsAreReadInOrderAndOnlyTheCurrentGameAndDeviceAreWritten() async throws {
        let remote = RemoteFixture()
        let current = MoonbaseGameSaveKey.settings(coreID: "fceumm", gameID: "fox", deviceID: "phone")
        let earlierGame = MoonbaseGameSaveKey.settings(coreID: "fceumm", gameID: "fox")
        let earlierCore = MoonbaseGameSaveKey.settings(coreID: "fceumm")
        await remote.seed(try NativeGameCoreSettingsDocument.encode(["stub_speed": "normal"]), for: earlierCore)
        await remote.seed(try NativeGameCoreSettingsDocument.encode(["stub_speed": "fast"]), for: earlierGame)
        let store = NativeGameCoreSettingsStore(coreID: "fceumm", gameID: "fox", deviceID: "phone", remote: remote.connection)

        let inherited = try await store.load()
        let reads = await remote.reads
        XCTAssertEqual(inherited, ["stub_speed": "fast"])
        XCTAssertEqual(reads, [current, earlierGame])
        try await store.save(["stub_speed": "normal"])

        let writes = await remote.writes
        let earlierBytes = await remote.bytes(for: earlierGame)
        XCTAssertEqual(writes, [current])
        XCTAssertEqual(earlierBytes, Data("stub_speed=fast".utf8))
        let reopened = NativeGameCoreSettingsStore(coreID: "fceumm", gameID: "fox", deviceID: "phone", remote: remote.connection)
        let restored = try await reopened.load()
        XCTAssertEqual(restored, ["stub_speed": "normal"])
        let otherDevice = NativeGameCoreSettingsStore(coreID: "fceumm", gameID: "fox", deviceID: "tv", remote: remote.connection)
        let otherOptions = try await otherDevice.load()
        XCTAssertEqual(otherOptions, ["stub_speed": "fast"])
    }

    func testFailedReadNeverBlindlyOverwritesCloudSettings() async throws {
        let remote = RemoteFixture()
        await remote.rejectReads()
        let store = NativeGameCoreSettingsStore(coreID: "fceumm", gameID: "fox", deviceID: "phone", remote: remote.connection)
        do {
            _ = try await store.load()
            XCTFail("The fixture's read should be unavailable.")
        } catch RemoteFixture.Error.unavailable {}
        do {
            try await store.save(["stub_speed": "fast"])
            XCTFail("An unread remote copy should never be overwritten.")
        } catch NativeGameCoreSettingsError.unreadable {}
        let writes = await remote.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testAuthenticatedMoonbaseCanReadBackDeviceScopedSettings() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"],
              let url = URL(string: address) else {
            throw XCTSkip("Start the local Moonbase Games fixture.")
        }
        let account = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
            password: "fixture-password", deviceID: "game-core-settings-test")
        let client = MoonbaseGamesClient(server: MediaServer(session: account))
        let store = NativeGameCoreSettingsStore(coreID: "fceumm", gameID: "settings-test", deviceID: account.deviceID,
            remote: client.saveRemote)
        let initial = try await store.load()
        XCTAssertTrue(initial.isEmpty)
        try await store.save(["stub_pattern": "on"])
        let reopened = NativeGameCoreSettingsStore(coreID: "fceumm", gameID: "settings-test", deviceID: account.deviceID,
            remote: client.saveRemote)
        let restored = try await reopened.load()
        XCTAssertEqual(restored, ["stub_pattern": "on"])
    }

    func testSignedCoreReadsInitialOptionsAndOnlyAcceptsAdvertisedChoices() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Embed the repository’s signed libretro fixture core.")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = root.appending(path: "world.nes")
        try Data("repository game fixture".utf8).write(to: rom)
        let runner = NativeGameRunner()
        try await runner.open(core: URL(fileURLWithPath: path), rom: rom, directory: root, gameID: "world",
            options: ["stub_speed": "fast"], audio: false)

        let initial = await runner.coreOptions()
        let speed = try XCTUnwrap(initial.first { $0.id == "stub_speed" })
        XCTAssertEqual(speed.label, "Speed")
        XCTAssertEqual(speed.current, "fast")
        XCTAssertEqual(speed.choices, ["normal", "fast"])
        // The harmless fixture sets this field in retro_init, before any runtime option change.
        let state = try await runner.saveState()
        XCTAssertEqual(state.dropFirst(4).prefix(4), Data([1, 0, 0, 0]))
        do {
            _ = try await runner.setCoreOption(id: speed.id, value: "unadvertised")
            XCTFail("Libretro accepted a value the core did not offer.")
        } catch NativeGameCoreSettingsError.invalidOption {}
        let changed = try await runner.setCoreOption(id: speed.id, value: "normal")
        XCTAssertEqual(changed.first { $0.id == speed.id }?.current, "normal")
        await runner.close()
    }

    func testSignedCoreRestartAppliesStartupOnlyOptionsAndResetRestoresDefaults() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Embed the repository’s signed libretro fixture core.")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = root.appending(path: "world.nes")
        try Data("repository game fixture".utf8).write(to: rom)
        let runner = NativeGameRunner()
        try await runner.open(core: URL(fileURLWithPath: path), rom: rom, directory: root, gameID: "world", audio: false)
        await runner.setPaused(true)

        _ = try await runner.setCoreOption(id: "stub_speed", value: "fast")
        let before = try await runner.saveState()
        XCTAssertEqual(before.dropFirst(4).prefix(4), Data([0, 0, 0, 0]))

        let restarted = try await runner.restart()
        let fast = try await runner.saveState()
        XCTAssertEqual(restarted.first { $0.id == "stub_speed" }?.current, "fast")
        XCTAssertEqual(fast.dropFirst(4).prefix(4), Data([1, 0, 0, 0]))

        let reset = try await runner.restart(resetOptions: true)
        let normal = try await runner.saveState()
        XCTAssertEqual(reset.first { $0.id == "stub_speed" }?.current, "normal")
        XCTAssertEqual(normal.dropFirst(4).prefix(4), Data([0, 0, 0, 0]))
        await runner.close()
    }

    private actor RemoteFixture {
        enum Error: Swift.Error { case unavailable }
        private var stored: [MoonbaseGameSaveKey: Data] = [:]
        private var readsFail = false
        private(set) var reads: [MoonbaseGameSaveKey] = []
        private(set) var writes: [MoonbaseGameSaveKey] = []

        nonisolated var connection: MoonbaseGameSaveRemote {
            MoonbaseGameSaveRemote(read: { try await self.read($0) }, write: { await self.write($0, $1) })
        }

        func seed(_ bytes: Data, for key: MoonbaseGameSaveKey) { stored[key] = bytes }
        func bytes(for key: MoonbaseGameSaveKey) -> Data? { stored[key] }
        func rejectReads() { readsFail = true }

        func read(_ key: MoonbaseGameSaveKey) throws -> Data? {
            reads.append(key)
            if readsFail { throw Error.unavailable }
            return stored[key]
        }

        func write(_ key: MoonbaseGameSaveKey, _ bytes: Data) {
            writes.append(key)
            stored[key] = bytes
        }
    }
}
