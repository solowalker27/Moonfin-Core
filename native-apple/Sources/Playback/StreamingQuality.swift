import Foundation

enum StreamingQuality: Int, CaseIterable, Identifiable {
    case automatic = 0
    case mbps40 = 40
    case mbps20 = 20
    case mbps12 = 12
    case mbps8 = 8
    case mbps4 = 4
    case mbps2 = 2

    var id: Int { rawValue }
    var bitrate: Int? { self == .automatic ? nil : rawValue * 1_000_000 }

    var title: String {
        self == .automatic ? String(localized: "Automatic") : String(localized: "\(rawValue) Mbps")
    }
}
