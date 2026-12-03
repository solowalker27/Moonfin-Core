import XCTest
@testable import MoonfinNative

final class NativeGamePlaybackTests: XCTestCase {
    func testRomDownloadUsesTheMoonbaseRouteAndServerAuthorization() throws {
        let account = ServerSession(baseURL: URL(string: "https://media.example.test/proxy")!,
            serverName: "Fixture", kind: .jellyfin, userID: "viewer", userName: "Viewer",
            token: "fixture-secret", deviceID: "fixture-device")
        let client = MoonbaseGamesClient(server: MediaServer(session: account))
        let request = try client.request(.rom(libraryID: "Snes Collection", gameID: "forest-fox"))

        XCTAssertEqual(request.url?.absoluteString, "https://media.example.test/proxy/Moonfin/Games/Snes%20Collection/Rom/forest-fox")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), account.authorization)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
    }

    func testOnlyBundledCoreIdentifiersAndSafeTemporaryFileExtensionsCanBeUsed() {
        XCTAssertEqual(BundledGameCore.frameworkName(for: "fceumm"), "fceumm_libretro")
        XCTAssertEqual(BundledGameCore.frameworkName(for: "snes9x"), "snes9x_libretro")
        XCTAssertEqual(BundledGameCore.frameworkName(for: "nes"), "fceumm_libretro")
        XCTAssertEqual(BundledGameCore.frameworkName(for: "segaGG"), "genesis_plus_gx_libretro")
        XCTAssertNil(BundledGameCore.frameworkName(for: "../fceumm"))
        XCTAssertNil(BundledGameCore.frameworkName(for: "https://example.test/emulator.dylib"))
        XCTAssertNil(BundledGameCore.frameworkName(for: "mupen64plus_next"))
        XCTAssertNil(BundledGameCore.frameworkName(for: "arcade"))
        XCTAssertEqual(NativeGameRunner.romExtension(for: "Forest Fox.NES"), "nes")
        XCTAssertNil(NativeGameRunner.romExtension(for: "Forest Fox"))
        XCTAssertNil(NativeGameRunner.romExtension(for: "Forest Fox.a-b"))
    }

    func testExistingLibretroFixtureRunsFramesReceivesInputAndReleasesItsHost() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Build the repository's libretro test core for the simulator and pass MOONFIN_GAME_TEST_CORE.")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rom = folder.appending(path: "world.nes")
        try Data("repository game fixture".utf8).write(to: rom)
        let core = URL(fileURLWithPath: path)
        let runner = NativeGameRunner()
        try await runner.open(core: core, rom: rom, directory: folder, gameID: "world", audio: false)

        let initial = try await waitForFrame(from: runner) { _ in true }
        XCTAssertEqual(initial.width, 64)
        XCTAssertEqual(initial.height, 48)
        XCTAssertEqual(initial.pixels.count, initial.stride * 48)
        XCTAssertEqual(initial.aspect, 4.0 / 3, accuracy: 0.001)
        try await runner.setInput(.down, pressed: true)
        let second = try await waitForFrame(from: runner) { $0.pixels[1] == 32 }
        XCTAssertNotEqual(initial.pixels[0], second.pixels[0])

        await runner.close()
        let stopped = try await runner.frame()
        XCTAssertNil(stopped)
        try await runner.open(core: core, rom: rom, directory: folder, gameID: "world", audio: false)
        await runner.close()
    }

    private func waitForFrame(from runner: NativeGameRunner, matching condition: (NativeGameFrame) -> Bool) async throws -> NativeGameFrame {
        for _ in 0..<80 {
            if let frame = try await runner.frame(), condition(frame) { return frame }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw FixtureError.frameMissing
    }

    private enum FixtureError: Error { case frameMissing }
}
