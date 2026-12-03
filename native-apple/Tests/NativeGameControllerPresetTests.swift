import libretro_host
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeGameControllerPresetTests: XCTestCase {
    func testClaimedActionSuppressesTheOldDefaultWithoutChangingOtherButtons() {
        var preset = GameControllerPreset()
        let original = preset.bindings(for: nil)
        XCTAssertEqual(original.action(for: .south), .b)
        XCTAssertEqual(original.action(for: .east), .a)

        preset.bind(.b, to: .east, for: nil)
        let edited = preset.bindings(for: nil)
        XCTAssertEqual(edited.action(for: .east), .b)
        XCTAssertNil(edited.action(for: .south))
        XCTAssertEqual(edited.action(for: .west), .y)
        preset.bind(.b, to: .down, for: nil)
        XCTAssertEqual(preset.bindings(for: nil).action(for: .east), .a)
        XCTAssertEqual(preset.bindings(for: nil).action(for: .down), .b)
    }

    func testGamesInheritThePresetAndResetOnlyTheirOwnBindings() {
        var preset = GameControllerPreset()
        preset.bind(.down, to: .south, for: nil)
        preset.bind(.left, to: .east, for: "fox")
        XCTAssertEqual(preset.bindings(for: "fox").action(for: .south), .down)
        XCTAssertEqual(preset.bindings(for: "fox").action(for: .east), .left)
        XCTAssertEqual(preset.bindings(for: "bear").action(for: .east), .a)
        preset.reset(for: "fox")
        XCTAssertEqual(preset.bindings(for: "fox"), preset.bindings(for: nil))
    }

    func testFlutterWireCodesAndEmptyGameOverrideDecodeWithoutUsingReservedInputs() throws {
        let raw = Data("""
            {"1000":5,"1008":2,"1009":3,"unsupported":true,
             "bindingsByGame":{"fox":{},"bear":{"1004":8,"1005":"7"}}}
            """.utf8)
        let preset = try JSONDecoder().decode(GameControllerPreset.self, from: raw)
        XCTAssertEqual(preset.bindings(for: nil).action(for: .south), .down)
        XCTAssertEqual(preset.bindings(for: "fox").action(for: .south), .b)
        XCTAssertEqual(preset.bindings(for: "bear").action(for: .leftShoulder), .a)
        XCTAssertEqual(preset.bindings(for: "bear").action(for: .rightShoulder), .right)
        let encoded = try JSONEncoder().encode(preset)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["1000"] as? Int, 5)
        XCTAssertNil(json["1008"])
        XCTAssertNil(json["1009"])
        XCTAssertEqual(try JSONDecoder().decode(GameControllerPreset.self, from: encoded), preset)
    }

    func testSavedPresetsSurviveReopeningAndStayWithinTheAccountAndDeviceSlot() throws {
        let name = "GameControllerPresets-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = GameControllerModel(category: "Test Pad", vendor: "Fixture")
        let primary = GameControllerKey(model: model, slot: 0)
        let secondary = GameControllerKey(model: model, slot: 1)
        var preset = GameControllerPreset()
        preset.bind(.down, to: .south, for: nil)
        preset.bind(.left, to: .west, for: "fox")
        GameControllerPresetStore(accountID: "account/one", defaults: defaults).save(preset, for: primary)

        let reopened = GameControllerPresetStore(accountID: "account/one", defaults: defaults)
        XCTAssertEqual(reopened.preset(for: primary), preset)
        XCTAssertEqual(reopened.preset(for: secondary), GameControllerPreset())
        XCTAssertEqual(GameControllerPresetStore(accountID: "account/two", defaults: defaults).preset(for: primary),
                       GameControllerPreset())
        XCTAssertEqual(reopened.bindings(for: "fox")[primary]?.action(for: .west), .left)
        XCTAssertEqual(reopened.bindings(for: "bear")[primary]?.action(for: .west), .y)
    }

    func testAConnectedIdenticalDeviceKeepsItsPresetWhenItsPortChanges() throws {
        let input = GameInputController(startPolicy: .nativeTouch)
        let first = NSObject()
        let second = NSObject()
        let model = GameControllerModel(category: "Test Pad", vendor: "Fixture")
        input.updateControllerRoster([(ObjectIdentifier(first), model), (ObjectIdentifier(second), model)])
        let original = input.controllerDevices
        XCTAssertEqual(original.map(\.key.slot), [0, 1])
        input.updateControllerRoster([(ObjectIdentifier(second), model)])
        let remaining = try XCTUnwrap(input.controllerDevices.first)
        XCTAssertEqual(remaining.key, original[1].key)
        XCTAssertEqual(remaining.port, 0)
    }

    func testSavedBindingReachesTheSignedCoreWithoutTakingOverStartOrSelect() async throws {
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
        XCTAssertEqual(lh_load(host, path, rom.path, temporary.path, temporary.path, "physical-remap", nil, nil, 0, &geometry),
                       LH_OK.rawValue)
        XCTAssertEqual(lh_start(host), 0)
        let input = GameInputController(startPolicy: .nativeTouch)
        input.attach(host: host)
        defer { input.stop() }
        let controller = NSObject()
        let model = GameControllerModel(category: "Test Pad", vendor: "Fixture")
        let identity = ObjectIdentifier(controller)
        input.updateControllerRoster([(identity, model)])
        let key = try XCTUnwrap(input.controllerDevices.first?.key)
        var preset = GameControllerPreset()
        preset.bind(.down, to: .south, for: "fox")
        input.setControllerBindings([key: preset.bindings(for: "fox")])
        input.updatePhysicalInput(mask: 1, menu: false, options: true, port: 0, controllerID: identity)
        XCTAssertEqual(input.mask(forPort: 0), 32 | 4)

        var read: UInt8?
        for _ in 0..<30 where read != 36 {
            read = frameByte(in: host)
            if read != 36 { try await Task.sleep(for: .milliseconds(12)) }
        }
        XCTAssertEqual(read, 36)
        input.setControllerBindings([:])
        XCTAssertEqual(input.mask(forPort: 0), 1 | 4)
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
