import libretro_host
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeGameControllerStartTests: XCTestCase {
    private let start: UInt16 = 1 << 3
    private let select: UInt16 = 1 << 2

    func testFlutterStillReceivesPhysicalStartEdgesWithoutDirectHostDelivery() {
        let input = GameInputController()
        var edges: [Int] = []
        input.onButton = { index, pressed in edges.append(pressed ? index : -index) }
        input.updatePhysicalInput(mask: 0, menu: true, options: false, port: 0)
        XCTAssertEqual(input.mask(forPort: 0), 0)
        input.updatePhysicalInput(mask: 0, menu: false, options: false, port: 0)
        XCTAssertEqual(edges, [3, -3])
        XCTAssertEqual(input.mask(forPort: 0), 0)
    }

    func testShortPhonePressPulseReachesTheExistingLibretroCore() async throws {
        guard let path = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Run with the signed libretro fixture.")
        }
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let rom = temporary.appending(path: "test.nes")
        try Data("repository game fixture".utf8).write(to: rom)
        let host = try XCTUnwrap(lh_create(LH_FORMAT_RGBA8888, lh_callbacks()))
        defer { lh_destroy(host) }
        var geometry = lh_av_info()
        XCTAssertEqual(lh_load(host, path, rom.path, temporary.path, temporary.path, "physical-start", nil, nil, 0, &geometry),
                       LH_OK.rawValue)
        XCTAssertEqual(lh_start(host), 0)
        let input = GameInputController(startPolicy: .nativeTouch)
        input.attach(host: host)
        defer { input.stop() }

        input.updatePhysicalInput(mask: 0, menu: true, options: false, port: 0)
        XCTAssertEqual(input.mask(forPort: 0) & start, 0)
        input.updatePhysicalInput(mask: 0, menu: false, options: false, port: 0)
        XCTAssertEqual(input.mask(forPort: 0) & start, start)
        var sawPulse = false
        for _ in 0..<24 where !sawPulse {
            sawPulse = frameByte(in: host).map { $0 & UInt8(start) != 0 } ?? false
            if !sawPulse { try await Task.sleep(for: .milliseconds(15)) }
        }
        XCTAssertTrue(sawPulse)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(input.mask(forPort: 0) & start, 0)
    }

    func testHeldPhoneMenuPausesAndPressingInThePauseMenuResumesWithoutStart() async throws {
        let input = GameInputController(startPolicy: .nativeTouch)
        defer { input.stop() }
        var toggles = 0
        input.onMenuPressed = { toggles += 1 }

        input.updatePhysicalInput(mask: 0, menu: true, options: false, port: 0)
        for _ in 0..<95 where toggles == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(toggles, 1)
        input.updatePhysicalInput(mask: 0, menu: false, options: false, port: 0)
        XCTAssertEqual(input.mask(forPort: 0) & start, 0)
        input.setNativeMenuOpen(true)
        input.updatePhysicalInput(mask: 0, menu: true, options: false, port: 0)
        input.updatePhysicalInput(mask: 0, menu: false, options: false, port: 0)
        XCTAssertEqual(toggles, 2)
        XCTAssertEqual(input.mask(forPort: 0) & start, 0)
    }

    func testDisconnectingAnUnfinishedHoldDoesNotOpenTheNewGameMenu() async throws {
        let input = GameInputController(startPolicy: .nativeTouch)
        var toggles = 0
        input.onMenuPressed = { toggles += 1 }
        input.updatePhysicalInput(mask: 0, menu: true, options: false, port: 0)
        input.stop()
        try await Task.sleep(for: .milliseconds(1_600))
        XCTAssertEqual(toggles, 0)
        XCTAssertEqual(input.mask(forPort: 0), 0)
    }

    func testLateEventsFromAnUnassignedDeviceDoNotReachTheHost() {
        let input = GameInputController(startPolicy: .television)
        let disconnectedController = NSObject()
        var toggles = 0
        input.onMenuPressed = { toggles += 1 }
        input.updatePhysicalInput(mask: 1, menu: true, options: true, port: 0,
                                  controllerID: ObjectIdentifier(disconnectedController))
        XCTAssertEqual(input.mask(forPort: 0), 0)
        XCTAssertEqual(toggles, 0)
    }

    func testTelevisionUsesMenuForPauseAndOptionsForStartOnEveryPort() {
        let input = GameInputController(startPolicy: .television)
        var toggles = 0
        input.onMenuPressed = { toggles += 1 }
        input.updatePhysicalInput(mask: 1, menu: true, options: false, port: 0)
        input.updatePhysicalInput(mask: 1, menu: true, options: false, port: 0)
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(input.mask(forPort: 0), 1)
        input.updatePhysicalInput(mask: 1, menu: false, options: true, port: 0)
        XCTAssertEqual(input.mask(forPort: 0), start | 1)
        XCTAssertEqual(input.mask(forPort: 0) & select, 0)
        input.updatePhysicalInput(mask: 0, menu: false, options: true, port: 1)
        XCTAssertEqual(input.mask(forPort: 1), start)
        input.updatePhysicalInput(mask: 0, menu: false, options: false, port: 0)
        XCTAssertEqual(input.mask(forPort: 0), 0)
        XCTAssertEqual(toggles, 1)
    }

    private func frameByte(in host: OpaquePointer) -> UInt8? {
        var pixels: UnsafeRawPointer?
        var width: Int32 = 0
        var height: Int32 = 0
        var stride: Int32 = 0
        guard lh_get_frame(host, &pixels, &width, &height, &stride) == 1, let pixels, width > 0, height > 0 else { return nil }
        return pixels.load(fromByteOffset: 1, as: UInt8.self)
    }
}
