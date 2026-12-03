enum NativeTouchControllerMode: UInt32, CaseIterable, Sendable {
    case standard = 1
    case dualShock = 517

    static func available(core: String?, controllerIDs: [UInt32]) -> [Self] {
        guard BundledGameCore.identifier(for: core) == "pcsx_rearmed",
              controllerIDs.contains(dualShock.rawValue) else { return [.standard] }
        return [.standard, .dualShock]
    }
}
