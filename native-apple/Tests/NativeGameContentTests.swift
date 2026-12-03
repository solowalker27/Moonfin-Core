import XCTest
@testable import MoonfinNative

final class NativeGameContentTests: XCTestCase {
    func testDecodesMoonbaseFirmwareAndUsesTheAuthorizedBIOSRoute() throws {
        let game = try JSONDecoder().decode(MoonbaseGame.self, from: Data("""
            {"id":"earth","title":"Planet Earth","core":"psx","fileName":"Earth.cue",
             "bios":[{"id":"us bios","fileName":"scph5501.bin","sizeBytes":524288}]}
            """.utf8))
        let bios = try XCTUnwrap(game.bios.first)
        XCTAssertEqual(bios.id, "us bios")
        XCTAssertEqual(bios.fileName, "scph5501.bin")
        XCTAssertEqual(bios.sizeBytes, 524288)

        let session = ServerSession(baseURL: URL(string: "https://media.example.test/proxy")!, serverName: "Fixture",
            kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture-secret", deviceID: "fixture-device")
        let client = MoonbaseGamesClient(server: MediaServer(session: session))
        let request = try client.request(.bios(libraryID: "PlayStation library", biosID: bios.id))
        XCTAssertEqual(request.url?.absoluteString, "https://media.example.test/proxy/Moonfin/Games/PlayStation%20library/Bios/us%20bios")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
        XCTAssertEqual(request.httpMethod, "GET")
    }

    func testLaunchRejectsEscapingOrMissingDiscReferences() throws {
        let paths: Set<String> = ["Disc 1/Main.cue", "Disc 1/Track.bin", "Disc 2/Extra.chd", "Set.m3u"]
        XCTAssertEqual(try NativeGameContent.references(in: "FILE \"Track.bin\" BINARY\n  TRACK 01 MODE2/2352\n",
            at: "Disc 1/Main.cue", available: paths), ["Disc 1/Track.bin"])
        XCTAssertEqual(try NativeGameContent.references(in: "#EXTM3U\nDisc 1/Main.cue\nDisc 2/Extra.chd\n",
            at: "Set.m3u", available: paths), ["Disc 1/Main.cue", "Disc 2/Extra.chd"])
        XCTAssertThrowsError(try NativeGameContent.references(in: "FILE \"../../Private.bin\" BINARY",
            at: "Disc 1/Main.cue", available: paths))
        XCTAssertThrowsError(try NativeGameContent.references(in: "FILE \"Missing.bin\" BINARY",
            at: "Disc 1/Main.cue", available: paths))
        XCTAssertThrowsError(try NativeGameContent.references(in: "Set.m3u\n",
            at: "Set.m3u", available: paths))
        XCTAssertThrowsError(try NativeGameContent.references(in: "FILE /var/private.bin BINARY",
            at: "Disc 1/Main.cue", available: paths))
        XCTAssertNil(NativeGameContent.firmwareName("../scph5501.bin"))
        XCTAssertNil(NativeGameContent.firmwareName("folder\\scph5501.bin"))
        XCTAssertEqual(NativeGameContent.firmwareName("scph5501.bin"), "scph5501.bin")
    }

    func testRawGamePassesThroughAndStandaloneDescriptorsRequireTheirFiles() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rom = root.appending(path: "Disc.chd")
        try Data("fixture disc".utf8).write(to: rom)
        let result = try NativeGameContent.playableROM(at: rom, fileName: "Disc.chd", isPlayStation: true, in: root)
        XCTAssertEqual(result, rom)

        let cue = root.appending(path: "Disc.cue")
        try Data("FILE \"Track.bin\" BINARY".utf8).write(to: cue)
        XCTAssertThrowsError(try NativeGameContent.playableROM(at: cue, fileName: "Disc.cue", isPlayStation: true, in: root))
    }

    func testAuthenticatedFixtureDownloadsBIOSAndPreparesBothPlayStationDiscs() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"],
              let url = URL(string: address) else {
            throw XCTSkip("Run with the local Moonbase Games fixture.")
        }
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let account = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer", password: "", deviceID: "games-content-test")
        let client = MoonbaseGamesClient(server: MediaServer(session: account))
        let game = try await client.game(in: "retro", id: "earth")
        let prepared = try await NativeGameContent.prepare(client: client, libraryID: "retro", game: game, in: root)

        XCTAssertEqual(prepared.rom.lastPathComponent, "Earth.m3u")
        let discs = prepared.rom.deletingLastPathComponent()
        let first = discs.appending(path: "Disc 1/main.cue")
        let second = discs.appending(path: "Disc 2/main.cue")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(try Data(contentsOf: discs.appending(path: "Disc 1/track.bin")), Data("generated first track".utf8))
        XCTAssertEqual(try Data(contentsOf: discs.appending(path: "Disc 2/track.bin")),
            Data(String(repeating: "generated second track", count: 20_000).utf8))
        XCTAssertEqual(try Data(contentsOf: prepared.systemDirectory.appending(path: "scph5501.bin")), Data("synthetic BIOS".utf8))

        let unsafe = try await client.game(in: "retro", id: "bad-disc")
        let badRoot = root.appending(path: "bad", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: badRoot, withIntermediateDirectories: true)
        do {
            _ = try await NativeGameContent.prepare(client: client, libraryID: "retro", game: unsafe, in: badRoot)
            XCTFail("Expected the escaping track reference to fail")
        } catch NativeGameContentError.invalidDisc {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "unsafe.bin").path))
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
