import Foundation

enum BundledGameCore {
    private static let names: [String: String] = [
        "nes": "fceumm", "fceumm": "fceumm",
        "snes": "snes9x", "snes9x": "snes9x",
        "gb": "gambatte", "gambatte": "gambatte",
        "gba": "mgba", "mgba": "mgba",
        "segaMD": "genesis_plus_gx", "segaMS": "genesis_plus_gx", "segaGG": "genesis_plus_gx",
        "genesis_plus_gx": "genesis_plus_gx",
        "psx": "pcsx_rearmed", "pcsx_rearmed": "pcsx_rearmed"
    ]

    static func identifier(for system: String?) -> String? { system.flatMap { names[$0] } }

    static func frameworkName(for identifier: String?) -> String? {
        self.identifier(for: identifier).map { "\($0)_libretro" }
    }

    static func installedURL(for identifier: String?, bundle: Bundle = .main) -> URL? {
        guard let name = frameworkName(for: identifier), let directory = bundle.privateFrameworksURL else { return nil }
        let binary = directory.appending(path: "\(name).framework", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .notDirectory)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: binary.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return binary
    }
}
