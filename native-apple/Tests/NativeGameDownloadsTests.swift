import XCTest
@testable import MoonfinNative

final class NativeGameDownloadsTests: XCTestCase {
    func testCompatibleGameReopensFromDiskWithAllDiscTracksAndFirmware() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let game = try game()
        let key = key(for: game)
        let builder = Builder()
        let store = NativeGameDownloads(root: root)

        let downloaded = try await store.acquire(key) { try await builder.prepare(in: $0) }
        try verifyAssets(in: downloaded.content)
        await store.release(downloaded)

        let reopenedStore = NativeGameDownloads(root: root)
        let reopened = try await reopenedStore.acquire(key) { try await builder.prepare(in: $0) }
        try verifyAssets(in: reopened.content)
        let attempts = await builder.attempts
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(reopened.content.rom, downloaded.content.rom)
        let rows = try await reopenedStore.entries(accountID: "viewer")
        XCTAssertEqual(rows.map(\.title), ["Planet Earth"])
        XCTAssertEqual(rows.first?.system, "PlayStation")
        XCTAssertEqual(rows.first?.bytes, Builder.payloads.values.reduce(0) { $0 + Int64($1.count) })
        await reopenedStore.release(reopened)
    }

    func testChangedROMOrFirmwareMetadataUsesASeparateRevisionAndKeepsAnOpenDiscSet() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let builder = Builder()
        let store = NativeGameDownloads(root: root)
        let initial = try await store.acquire(key(for: game())) { try await builder.prepare(in: $0) }
        let modified = try game(biosID: "other-firmware")
        let updated = try await store.acquire(key(for: modified)) { try await builder.prepare(in: $0) }
        let differentlySized = try game(size: 22_120, biosID: "other-firmware")
        let resized = try await store.acquire(key(for: differentlySized)) { try await builder.prepare(in: $0) }

        let attempts = await builder.attempts
        XCTAssertEqual(attempts, 3)
        XCTAssertNotEqual(initial.content.rom, updated.content.rom)
        XCTAssertNotEqual(updated.content.rom, resized.content.rom)
        try verifyAssets(in: initial.content)
        try verifyAssets(in: updated.content)
        try verifyAssets(in: resized.content)
        await store.release(updated)
        await store.release(initial)
        await store.release(resized)
        let inventory = try await store.entries(accountID: "viewer")
        XCTAssertEqual(inventory.map(\.title), ["Planet Earth"])
    }

    func testInventoryAndRemovalAreAccountScopedAndDoNotDeleteAnActiveCheckout() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let builder = Builder()
        let store = NativeGameDownloads(root: root)
        let game = try game()
        let playing = try await store.acquire(key(for: game)) { try await builder.prepare(in: $0) }
        let otherProfile = try await store.acquire(key(for: game, accountID: "guest")) { try await builder.prepare(in: $0) }
        await store.release(otherProfile)
        XCTAssertNotEqual(playing.content.rom, otherProfile.content.rom)

        let inventory = try await store.entries(accountID: "viewer")
        let entry = try XCTUnwrap(inventory.first)
        let guestInventory = try await store.entries(accountID: "guest")
        XCTAssertEqual(guestInventory.count, 1)
        do {
            try await store.remove(entry.id, accountID: "viewer")
            XCTFail("Removing an active checkout should fail.")
        } catch NativeGameDownloadsError.inUse {}
        do {
            try await store.removeAll(accountID: "viewer")
            XCTFail("Removing all downloads must preserve an active checkout.")
        } catch NativeGameDownloadsError.inUse {}
        try verifyAssets(in: playing.content)
        await store.release(playing)
        try await store.remove(entry.id, accountID: "viewer")

        let remaining = try await store.entries(accountID: "viewer")
        XCTAssertTrue(remaining.isEmpty)
        try verifyAssets(in: otherProfile.content)
        try await store.removeAll(accountID: "guest")
        let guestRemaining = try await store.entries(accountID: "guest")
        XCTAssertTrue(guestRemaining.isEmpty)
    }

    func testPartialStagingIsDiscardedAndMissingDiscFilesTriggerADownloadInsteadOfReuse() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let builder = Builder()
        let store = NativeGameDownloads(root: root)
        let key = key(for: try game())
        do {
            _ = try await store.acquire(key) { try await builder.prepare(in: $0, incomplete: true) }
            XCTFail("A failed preparation cannot become a download.")
        } catch Builder.Failure.interrupted {}
        let failedInventory = try await store.entries(accountID: "viewer")
        XCTAssertTrue(failedInventory.isEmpty)

        let saved = try await store.acquire(key) { try await builder.prepare(in: $0) }
        await store.release(saved)
        let missingTrack = saved.content.rom.deletingLastPathComponent().appending(path: "Disc 2/track.bin")
        try FileManager.default.removeItem(at: missingTrack)
        let invalidInventory = try await store.entries(accountID: "viewer")
        XCTAssertTrue(invalidInventory.isEmpty)
        let repaired = try await store.acquire(key) { try await builder.prepare(in: $0) }
        try verifyAssets(in: repaired.content)
        let attempts = await builder.attempts
        XCTAssertEqual(attempts, 3)
        await store.release(repaired)
    }

    func testTheAuthenticatedFixtureDiscsAndBIOSCanBeReusedWithoutDownloadingAgain() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"],
              let url = URL(string: address) else { throw XCTSkip("Start the local Moonbase Games fixture.") }
        let account = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer", password: "",
            deviceID: "downloads-fixture")
        let client = MoonbaseGamesClient(server: MediaServer(session: account))
        let game = try await client.game(in: "retro", id: "earth")
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NativeGameDownloads(root: root)
        let key = NativeGameDownloadKey(accountID: account.accountID, source: url, libraryID: "retro", game: game)
        let first = try await store.acquire(key) { directory in
            try await NativeGameContent.prepare(client: client, libraryID: "retro", game: game, in: directory)
        }
        await store.release(first)
        let second = try await store.acquire(key) { _ in
            XCTFail("A compatible download should reuse its prepared files.")
            throw Builder.Failure.interrupted
        }
        let discs = second.content.rom.deletingLastPathComponent()
        XCTAssertEqual(try Data(contentsOf: discs.appending(path: "Disc 1/track.bin")), Data("generated first track".utf8))
        XCTAssertEqual(try Data(contentsOf: discs.appending(path: "Disc 2/track.bin")),
            Data(String(repeating: "generated second track", count: 20_000).utf8))
        XCTAssertEqual(try Data(contentsOf: second.content.systemDirectory.appending(path: "scph5501.bin")), Data("synthetic BIOS".utf8))
        await store.release(second)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func game(size: Int = 18_080, biosID: String = "firmware") throws -> MoonbaseGame {
        try JSONDecoder().decode(MoonbaseGame.self, from: Data("""
            {"id":"earth","title":"Planet Earth","core":"psx","system":"PlayStation","fileName":"Earth.m3u","sizeBytes":\(size),
             "bios":[{"id":"\(biosID)","fileName":"scph5501.bin","sizeBytes":14}]}
            """.utf8))
    }

    private func key(for game: MoonbaseGame, accountID: String = "viewer") -> NativeGameDownloadKey {
        NativeGameDownloadKey(accountID: accountID, source: URL(string: "https://moonbase.example.test")!, libraryID: "retro", game: game)
    }

    private func verifyAssets(in content: NativeGameContent) throws {
        let base = content.systemDirectory.deletingLastPathComponent()
        XCTAssertEqual(content.rom.pathExtension, "m3u")
        for (path, bytes) in Builder.payloads {
            XCTAssertEqual(try Data(contentsOf: base.appending(path: path)), bytes)
        }
    }

    private actor Builder {
        enum Failure: Error { case interrupted }
        static let payloads = [
            "Game/Earth.m3u": Data("Disc 1/main.cue\nDisc 2/main.cue".utf8),
            "Game/Disc 1/main.cue": Data("FILE \"track.bin\" BINARY".utf8),
            "Game/Disc 1/track.bin": Data([1, 2, 3]),
            "Game/Disc 2/main.cue": Data("FILE \"track.bin\" BINARY".utf8),
            "Game/Disc 2/track.bin": Data([5, 6, 7, 8]),
            "System/scph5501.bin": Data("synthetic BIOS".utf8),
        ]
        private(set) var attempts = 0

        func prepare(in root: URL, incomplete: Bool = false) throws -> NativeGameContent {
            attempts += 1
            let payloads = incomplete ? ["Game/partial.bin": Data([0])] : Self.payloads
            for (path, bytes) in payloads {
                let output = root.appending(path: path)
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: output)
            }
            if incomplete { throw Failure.interrupted }
            return NativeGameContent(rom: root.appending(path: "Game/Earth.m3u"), systemDirectory: root.appending(path: "System"))
        }
    }
}
