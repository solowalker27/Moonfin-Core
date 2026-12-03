import XCTest
@testable import MoonfinNative

final class NativeGameDiskTests: XCTestCase {
    func testCoreDiskChangesAreAvailableWhilePausedAndLegacyLabelsHaveFallbacks() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Run with the signed libretro fixture core.")
        }
        let work = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let rom = work.appending(path: "discs.rom")
        let core = URL(fileURLWithPath: path)
        let runner = NativeGameRunner()

        try Data("test-discs-extended".utf8).write(to: rom)
        try await runner.open(core: core, rom: rom, directory: work, gameID: "discs", audio: false)
        await runner.setPaused(true)
        let initial = await runner.diskState()
        XCTAssertEqual(initial?.selectedIndex, 0)
        XCTAssertEqual(initial?.ejected, false)
        XCTAssertEqual(initial?.discs.map(\.name), ["Fixture Disc 1", "Fixture Disc 2"])
        try await runner.ejectDisk()
        let withTrayOpen = await runner.diskState()
        XCTAssertEqual(withTrayOpen?.ejected, true)
        try await runner.insertDisk(1)
        let changed = await runner.diskState()
        XCTAssertEqual(changed?.selectedIndex, 1)
        XCTAssertEqual(changed?.ejected, false)
        await runner.close()

        try Data("test-discs-legacy".utf8).write(to: rom)
        try await runner.open(core: core, rom: rom, directory: work, gameID: "legacy", audio: false)
        let legacy = await runner.diskState()
        XCTAssertEqual(legacy?.discs.map(\.name), ["Disc 1", "Disc 2"])
        await runner.close()

        try Data("standard game fixture".utf8).write(to: rom)
        try await runner.open(core: core, rom: rom, directory: work, gameID: "standard", audio: false)
        let unavailable = await runner.diskState()
        XCTAssertNil(unavailable)
        await runner.close()
    }
}
