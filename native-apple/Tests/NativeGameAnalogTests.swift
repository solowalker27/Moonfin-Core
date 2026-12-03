import libretro_host
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeGameAnalogTests: XCTestCase {
    func testPlayStationControllerModesUseTheFlutterLibretroIDsAndCoreAdvertisement() {
        XCTAssertEqual(NativeTouchControllerMode.standard.rawValue, 1)
        XCTAssertEqual(NativeTouchControllerMode.dualShock.rawValue, 517)
        XCTAssertEqual(NativeTouchControllerMode.available(core: "nes", controllerIDs: [517]), [.standard])
        XCTAssertEqual(NativeTouchControllerMode.available(core: "pcsx_rearmed", controllerIDs: [261]), [.standard])
        XCTAssertEqual(NativeTouchControllerMode.available(core: "psx", controllerIDs: [1, 517]), [.standard, .dualShock])
    }

    func testStickTouchesAreIndependentAndFallBackToDigitalDirectionsWhenTheCoreNeedsThem() {
        let frames = NativeTouchGameHitTargets(frames: [.b: CGRect(x: 190, y: 50, width: 40, height: 40)],
            stickFrames: [.left: CGRect(x: 30, y: 190, width: 60, height: 60),
                          .right: CGRect(x: 210, y: 190, width: 60, height: 60)])
        var input = NativeTouchGameInput<Int>()
        input.move(1, to: CGPoint(x: 70.5, y: 220), targets: frames, analogEnabled: true)
        input.move(2, to: CGPoint(x: 240, y: 209.5), targets: frames, analogEnabled: true)
        input.move(3, to: CGPoint(x: 210, y: 70), targets: frames, analogEnabled: true)
        XCTAssertEqual(input.mask, NativeGameButton.b.mask)
        XCTAssertEqual(input.sticks.left, GameAnalogAxes(x: 16384, y: 0))
        XCTAssertEqual(input.sticks.right, GameAnalogAxes(x: 0, y: -16384))

        input.move(1, to: CGPoint(x: 240, y: 220), targets: frames, analogEnabled: true)
        XCTAssertEqual(input.sticks.left, GameAnalogAxes(x: 32767, y: 0), "The left stick owns its original touch outside its bounds.")
        input.end(1)
        XCTAssertEqual(input.sticks.left, .zero)
        XCTAssertEqual(input.sticks.right.y, -16384)
        input.reset()
        XCTAssertEqual(input.sticks, .zero)
        XCTAssertEqual(input.mask, 0)

        input.move(4, to: CGPoint(x: 250.5, y: 209.5), targets: frames)
        XCTAssertEqual(input.mask, NativeGameButton.up.mask | NativeGameButton.right.mask)
        XCTAssertEqual(input.sticks, .zero)
    }

    func testAxisConversionClampsToLibretroSignedMagnitude() {
        XCTAssertEqual(GameAnalogAxes(normalizedX: 2, normalizedY: -2), GameAnalogAxes(x: 32767, y: -32767))
        XCTAssertEqual(GameAnalogAxes(normalizedX: .nan, normalizedY: .infinity), .zero)
    }

    func testSignedCoreReadsHardwareAndTouchSticksOnSeparateIndicesAndClearsThemOnReassignment() async throws {
        guard let core = ProcessInfo.processInfo.environment["MOONFIN_GAME_TEST_CORE"] else {
            throw XCTSkip("Run with the signed libretro fixture.")
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rom = directory.appending(path: "input.nes")
        try Data("repository analog input fixture".utf8).write(to: rom)
        let messages = CoreMessages()
        var callbacks = lh_callbacks()
        callbacks.user = Unmanaged.passUnretained(messages).toOpaque()
        callbacks.message = { user, message in
            guard let user, let message else { return }
            Unmanaged<CoreMessages>.fromOpaque(user).takeUnretainedValue().record(String(cString: message))
        }
        let host = try XCTUnwrap(lh_create(LH_FORMAT_RGBA8888, callbacks))
        defer {
            lh_destroy(host)
            withExtendedLifetime(messages) {}
        }
        let key = try XCTUnwrap(strdup("stub_analog_check"))
        let value = try XCTUnwrap(strdup("on"))
        defer { free(key); free(value) }
        var keys: [UnsafePointer<CChar>?] = [UnsafePointer(key)]
        var values: [UnsafePointer<CChar>?] = [UnsafePointer(value)]
        var info = lh_av_info()
        XCTAssertEqual(lh_load(host, core, rom.path, directory.path, directory.path, "native-analog",
                              &keys, &values, 1, &info), LH_OK.rawValue)
        XCTAssertEqual(lh_start(host), 0)

        let input = GameInputController(startPolicy: .nativeTouch)
        input.attach(host: host)
        defer { input.stop() }
        let first = NSObject()
        let second = NSObject()
        let model = GameControllerModel(category: "Fixture", vendor: "")
        input.updateControllerRoster([(ObjectIdentifier(first), model), (ObjectIdentifier(second), model)])
        input.setNativeAnalogPorts(1)
        let hardware = GameAnalogSticks(left: GameAnalogAxes(x: 12345, y: -678), right: GameAnalogAxes(x: 9, y: 10))
        input.updatePhysicalInput(mask: NativeGameButton.b.mask, menu: false, options: false, port: 0,
                                  controllerID: ObjectIdentifier(first), stickDirections: NativeGameButton.right.mask, sticks: hardware)
        input.setNativePadState(mask: 0, sticks: GameAnalogSticks(left: .zero, right: GameAnalogAxes(x: -23456, y: 3456)))
        XCTAssertEqual(input.mask(forPort: 0), NativeGameButton.b.mask)
        try await expectMessage("lx=12345 ly=-678 rx=-23456 ry=3456 l2=0 r2=0 db=32767", from: messages)

        input.setNativePadState(mask: 0, sticks: .zero)
        try await expectMessage("lx=12345 ly=-678 rx=9 ry=10", from: messages)
        input.setNativeAnalogPorts(0)
        XCTAssertEqual(input.mask(forPort: 0), NativeGameButton.b.mask | NativeGameButton.right.mask)
        try await expectMessage("lx=0 ly=0 rx=0 ry=0", from: messages)

        input.setNativeAnalogPorts(1)
        input.updateControllerRoster([(ObjectIdentifier(second), model)])
        input.updatePhysicalInput(mask: NativeGameButton.b.mask, menu: false, options: false, port: 0,
                                  controllerID: ObjectIdentifier(first), stickDirections: NativeGameButton.right.mask, sticks: hardware)
        XCTAssertEqual(input.mask(forPort: 0), 0)
        try await expectMessage("lx=0 ly=0 rx=0 ry=0 l2=0 r2=0 db=0", from: messages)
    }

    private func expectMessage(_ value: String, from messages: CoreMessages) async throws {
        for _ in 0..<50 {
            if messages.latest.contains(value) { return }
            try await Task.sleep(for: .milliseconds(18))
        }
        XCTFail("The signed core reported '\(messages.latest)' instead of '\(value)'.")
    }
}

private final class CoreMessages {
    private let lock = NSLock()
    private var message = ""

    var latest: String { lock.withLock { message } }

    func record(_ text: String) { lock.withLock { message = text } }
}
