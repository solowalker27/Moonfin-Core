import Foundation

struct NativeTouchGameKey {
    let title: String
    let input: NativeGameButton
    let symbol: String?

    init(_ title: String, _ input: NativeGameButton, symbol: String? = nil) {
        self.title = title
        self.input = input
        self.symbol = symbol
    }
}

struct NativeTouchGamePreset {
    let faceRows: [[NativeTouchGameKey]]
    let leftShoulders: [NativeTouchGameKey]
    let rightShoulders: [NativeTouchGameKey]
    let systemButtons: [NativeTouchGameKey]

    init(system: String?, core: String?) {
        let a = NativeTouchGameKey("A", .a)
        let b = NativeTouchGameKey("B", .b)
        let x = NativeTouchGameKey("X", .x)
        let y = NativeTouchGameKey("Y", .y)
        let l = NativeTouchGameKey("L", .l)
        let r = NativeTouchGameKey("R", .r)
        let start = NativeTouchGameKey("Start", .start)
        let select = NativeTouchGameKey("Select", .select)
        let coreID = BundledGameCore.identifier(for: core)
        switch coreID {
        case "fceumm":
            self.init(faceRows: [[b, a]], systemButtons: [select, start])
        case "gambatte":
            self.init(faceRows: [[a], [b]], systemButtons: [select, start])
        case "mgba":
            self.init(faceRows: [[a], [b]], leftShoulders: [l], rightShoulders: [r], systemButtons: [select, start])
        case "snes9x":
            self.init(faceRows: [[x], [y, a], [b]], leftShoulders: [l], rightShoulders: [r], systemButtons: [select, start])
        case "genesis_plus_gx":
            let one = NativeTouchGameKey("1", .b)
            let two = NativeTouchGameKey("2", .a)
            switch Self.segaSystem(system: system, core: core) {
            case .masterSystem:
                self.init(faceRows: [[one, two]], systemButtons: [NativeTouchGameKey("Pause", .start)])
            case .gameGear:
                self.init(faceRows: [[two], [one]], systemButtons: [start])
            case .genesis:
                self.init(faceRows: [[NativeTouchGameKey("A", .y), b, NativeTouchGameKey("C", .a)]], systemButtons: [start])
            }
        case "pcsx_rearmed":
            let triangle = NativeTouchGameKey("Triangle", .x, symbol: "triangle")
            let square = NativeTouchGameKey("Square", .y, symbol: "square")
            let circle = NativeTouchGameKey("Circle", .a, symbol: "circle")
            let cross = NativeTouchGameKey("Cross", .b, symbol: "xmark")
            self.init(faceRows: [[triangle], [square, circle], [cross]],
                      leftShoulders: [NativeTouchGameKey("L2", .l2), NativeTouchGameKey("L1", .l)],
                      rightShoulders: [NativeTouchGameKey("R2", .r2), NativeTouchGameKey("R1", .r)],
                      systemButtons: [select, start])
        default:
            self.init(faceRows: [[y, x], [b, a]], leftShoulders: [l], rightShoulders: [r], systemButtons: [select, start])
        }
    }

    private init(faceRows: [[NativeTouchGameKey]], leftShoulders: [NativeTouchGameKey] = [],
                 rightShoulders: [NativeTouchGameKey] = [], systemButtons: [NativeTouchGameKey]) {
        self.faceRows = faceRows
        self.leftShoulders = leftShoulders
        self.rightShoulders = rightShoulders
        self.systemButtons = systemButtons
    }

    private enum SegaSystem {
        case genesis, masterSystem, gameGear
    }

    private static func segaSystem(system: String?, core: String?) -> SegaSystem {
        switch core {
        case "segaMD": return .genesis
        case "segaMS": return .masterSystem
        case "segaGG": return .gameGear
        default: break
        }
        let name = system?.lowercased().filter(\.isLetter)
        switch name {
        case "segams", "mastersystem", "segamastersystem", "sms": return .masterSystem
        case "segagg", "gamegear", "segagamegear", "gg": return .gameGear
        default: return .genesis
        }
    }
}

struct NativeTouchGameSizing {
    enum Placement: Equatable { case belowPicture, besidePicture }

    let placement: Placement
    let buttonSize: CGFloat
    let spacing: CGFloat = 4

    var padColumnWidth: CGFloat { 3 * buttonSize + 2 * spacing }

    init(size: CGSize) {
        let minimumTarget: CGFloat = 44
        let maximumTarget: CGFloat = 60
        let wideSpace = (size.width - 240 - 6 * spacing) / 6
        placement = size.width > size.height && wideSpace >= minimumTarget ? .besidePicture : .belowPicture
        let horizontal = placement == .besidePicture ? wideSpace : (size.width - 5 * spacing) / 6
        let vertical = placement == .besidePicture
            ? (size.height - 4 * spacing) / 4
            : (size.height - 100 - 8 * spacing) / 5
        buttonSize = max(minimumTarget, min(maximumTarget, floor(min(horizontal, vertical))))
    }
}
