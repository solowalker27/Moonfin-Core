import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeTouchGameInputTests: XCTestCase {
    private let targets = NativeTouchGameHitTargets(frames: [
        .up: CGRect(x: 50, y: 0, width: 40, height: 40),
        .left: CGRect(x: 0, y: 50, width: 40, height: 40),
        .right: CGRect(x: 100, y: 50, width: 40, height: 40),
        .down: CGRect(x: 50, y: 100, width: 40, height: 40),
        .b: CGRect(x: 190, y: 50, width: 40, height: 40),
        .a: CGRect(x: 240, y: 50, width: 40, height: 40),
    ])

    func testDPadFollowsARollingThumbThroughDiagonalsAndReleasesOnLift() {
        var input = NativeTouchGameInput<Int>()
        input.move(1, to: CGPoint(x: 115, y: 70), targets: targets)
        XCTAssertEqual(input.mask, NativeGameButton.right.mask)
        input.move(1, to: CGPoint(x: 110, y: 30), targets: targets)
        XCTAssertEqual(input.mask, NativeGameButton.right.mask | NativeGameButton.up.mask)
        input.move(1, to: CGPoint(x: 70, y: -30), targets: targets)
        XCTAssertEqual(input.mask, NativeGameButton.up.mask, "The original D-pad owns this thumb beyond its original bounds.")
        input.move(1, to: CGPoint(x: 72, y: 72), targets: targets)
        XCTAssertEqual(input.mask, 0)
        input.end(1)
        XCTAssertEqual(input.mask, 0)
    }

    func testTwoFingersKeepTheHeldDirectionWhileSlidingBetweenAdjacentButtons() {
        var input = NativeTouchGameInput<Int>()
        input.move(1, to: CGPoint(x: 25, y: 70), targets: targets)
        input.move(2, to: CGPoint(x: 260, y: 70), targets: targets)
        XCTAssertEqual(input.mask, NativeGameButton.left.mask | NativeGameButton.a.mask)
        input.move(2, to: CGPoint(x: 210, y: 70), targets: targets)
        XCTAssertEqual(input.mask, NativeGameButton.left.mask | NativeGameButton.b.mask)
        input.end(2)
        XCTAssertEqual(input.mask, NativeGameButton.left.mask)
        input.end(1)
        XCTAssertEqual(input.mask, 0)
    }

    func testTwoFingersOnTheSameButtonKeepItHeldUntilBothLift() {
        var input = NativeTouchGameInput<Int>()
        input.move(1, to: CGPoint(x: 260, y: 70), targets: targets)
        input.move(2, to: CGPoint(x: 260, y: 70), targets: targets)
        input.end(1)
        XCTAssertEqual(input.mask, NativeGameButton.a.mask)
        input.end(2)
        XCTAssertEqual(input.mask, 0)
    }

    func testCancellationAndLayoutChangesClearPreviouslyHeldInputs() {
        var input = NativeTouchGameInput<Int>()
        input.move(1, to: CGPoint(x: 115, y: 70), targets: targets)
        input.move(2, to: CGPoint(x: 260, y: 70), targets: targets)
        input.move(2, to: CGPoint(x: 300, y: 70), targets: targets)
        XCTAssertEqual(input.mask, NativeGameButton.right.mask)
        input.reset()
        XCTAssertEqual(input.mask, 0)
        input.end(1)
        XCTAssertEqual(input.mask, 0)
    }

    func testSignedCoreReadsDirectionalAndFaceButtonsTogetherThenRelease() async throws {
        guard let core = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Run with the signed libretro fixture.")
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rom = directory.appending(path: "input.nes")
        try Data("repository touch fixture".utf8).write(to: rom)
        let runner = NativeGameRunner()
        try await runner.open(core: URL(fileURLWithPath: core), rom: rom, directory: directory, gameID: "native-touch", audio: false)
        var input = NativeTouchGameInput<Int>()
        input.move(1, to: CGPoint(x: 25, y: 70), targets: targets)
        input.move(2, to: CGPoint(x: 210, y: 70), targets: targets)
        await runner.setTouchInputs(input.mask)
        try await expectFrameGreen(65, from: runner)
        input.end(2)
        await runner.setTouchInputs(input.mask)
        try await expectFrameGreen(64, from: runner)
        input.reset()
        await runner.setTouchInputs(input.mask)
        try await expectFrameGreen(0, from: runner)
        await runner.close()
    }

    private func expectFrameGreen(_ expected: UInt8, from runner: NativeGameRunner) async throws {
        for _ in 0..<50 {
            if let frame = try await runner.frame(), frame.pixels[1] == expected { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTFail("The signed libretro core did not observe input mask byte \(expected)")
    }
}
