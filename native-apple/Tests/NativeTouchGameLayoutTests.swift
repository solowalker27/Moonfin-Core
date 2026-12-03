import Foundation
import XCTest
@testable import MoonfinNative

final class NativeTouchGameLayoutTests: XCTestCase {
    func testBundledNintendoLayoutsExposeOnlyTheirConsoleButtons() {
        let nes = NativeTouchGamePreset(system: "nes", core: "fceumm")
        XCTAssertEqual(nes.faceRows.flatMap { $0 }.map(\.input), [.b, .a])
        XCTAssertEqual(nes.faceRows.count, 1)
        XCTAssertTrue(nes.leftShoulders.isEmpty)
        XCTAssertEqual(nes.systemButtons.map(\.input), [.select, .start])

        let gameBoy = NativeTouchGamePreset(system: nil, core: "gambatte")
        XCTAssertEqual(gameBoy.faceRows.map { $0.map(\.input) }, [[.a], [.b]])
        XCTAssertTrue(gameBoy.rightShoulders.isEmpty)

        let gameBoyAdvance = NativeTouchGamePreset(system: "gba", core: "mgba")
        XCTAssertEqual(gameBoyAdvance.faceRows.map { $0.map(\.input) }, [[.a], [.b]])
        XCTAssertEqual(gameBoyAdvance.leftShoulders.map(\.input), [.l])
        XCTAssertEqual(gameBoyAdvance.rightShoulders.map(\.input), [.r])

        let snes = NativeTouchGamePreset(system: "Super Nintendo", core: "snes9x")
        XCTAssertEqual(snes.faceRows.map { $0.map(\.input) }, [[.x], [.y, .a], [.b]])
        XCTAssertEqual(snes.leftShoulders.map(\.input), [.l])
        XCTAssertEqual(snes.rightShoulders.map(\.input), [.r])
    }

    func testSegaVariantsShareACoreButKeepTheirOwnButtons() {
        let genesis = NativeTouchGamePreset(system: "segaMD", core: "genesis_plus_gx")
        XCTAssertEqual(genesis.faceRows.flatMap { $0 }.map(\.title), ["A", "B", "C"])
        XCTAssertEqual(genesis.faceRows.flatMap { $0 }.map(\.input), [.y, .b, .a])
        XCTAssertEqual(genesis.systemButtons.map(\.title), ["Start"])

        let masterSystem = NativeTouchGamePreset(system: "segaMS", core: "genesis_plus_gx")
        XCTAssertEqual(masterSystem.faceRows.flatMap { $0 }.map(\.title), ["1", "2"])
        XCTAssertEqual(masterSystem.systemButtons.map(\.title), ["Pause"])
        XCTAssertEqual(masterSystem.systemButtons.map(\.input), [.start])

        let gameGear = NativeTouchGamePreset(system: "segaGG", core: "genesis_plus_gx")
        XCTAssertEqual(gameGear.faceRows.map { $0.map(\.title) }, [["2"], ["1"]])
        XCTAssertEqual(gameGear.systemButtons.map(\.title), ["Start"])
    }

    func testPlayStationKeepsTheFourFaceAndFourDigitalShoulderInputs() {
        let preset = NativeTouchGamePreset(system: "PlayStation", core: "pcsx_rearmed")
        XCTAssertEqual(preset.faceRows.map { $0.map(\.title) }, [["Triangle"], ["Square", "Circle"], ["Cross"]])
        XCTAssertEqual(preset.faceRows.map { $0.map(\.input) }, [[.x], [.y, .a], [.b]])
        XCTAssertEqual(preset.leftShoulders.map(\.input), [.l2, .l])
        XCTAssertEqual(preset.rightShoulders.map(\.input), [.r2, .r])
        XCTAssertEqual(NativeGameButton.l2.mask, 1 << 12)
        XCTAssertEqual(NativeGameButton.r2.mask, 1 << 13)
    }

    func testOnlyMatchingSystemMetadataChangesTheSelectedCorePreset() {
        let coreStillWins = NativeTouchGamePreset(system: "segaMS", core: "fceumm")
        XCTAssertEqual(coreStillWins.faceRows.flatMap { $0 }.map(\.title), ["B", "A"])
        let fallback = NativeTouchGamePreset(system: "unknown", core: nil)
        XCTAssertEqual(fallback.leftShoulders.map(\.input), [.l])
        XCTAssertEqual(fallback.faceRows.flatMap { $0 }.map(\.input), [.y, .x, .b, .a])
    }

    func testResponsivePlacementPreservesThe44PointTargetsAndWidePictureRegion() {
        let samples: [(CGSize, NativeTouchGameSizing.Placement)] = [
            (.init(width: 288, height: 615), .belowPicture),
            (.init(width: 390, height: 770), .belowPicture),
            (.init(width: 764, height: 297), .besidePicture),
            (.init(width: 1024, height: 1280), .belowPicture),
            (.init(width: 1280, height: 990), .besidePicture),
            (.init(width: 500, height: 330), .belowPicture),
        ]
        for (size, placement) in samples {
            let sizing = NativeTouchGameSizing(size: size)
            XCTAssertEqual(sizing.placement, placement)
            XCTAssertGreaterThanOrEqual(sizing.buttonSize, 44)
            XCTAssertLessThanOrEqual(sizing.buttonSize, 60)
            let leftAndRight = 2 * sizing.padColumnWidth + sizing.spacing
            XCTAssertLessThanOrEqual(leftAndRight, size.width)
            if placement == .besidePicture {
                XCTAssertGreaterThanOrEqual(size.width - leftAndRight - sizing.spacing, 210)
            }
        }
    }

    func testShallowWindowsLeaveSpaceForTheVideoAndShoulderRow() {
        let wide = NativeTouchGameSizing(size: CGSize(width: 764, height: 222))
        XCTAssertEqual(wide.placement, .besidePicture)
        XCTAssertLessThanOrEqual(4 * (wide.buttonSize + wide.spacing), 222)
        let compact = NativeTouchGameSizing(size: CGSize(width: 500, height: 330))
        XCTAssertEqual(compact.placement, .belowPicture)
        XCTAssertLessThanOrEqual(5 * compact.buttonSize + 8 * compact.spacing, 260)
    }
}
