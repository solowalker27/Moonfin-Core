import Foundation

enum NativeBuiltInTheme: String, CaseIterable, Identifiable {
    case moonfin
    case neonPulse = "neon_pulse"
    case glass
    case eightBitHero = "8bit_hero"

    static let storageKey = "nativeBuiltInTheme"

    var id: String { rawValue }

    func palette(isDark: Bool) -> CommunityTheme.Palette? {
        let colors: (background: String, surface: String, accent: String)
        switch self {
        case .moonfin: return nil
        case .neonPulse: colors = ("#0B0420", "#1E0A3F", "#FF2E92")
        case .glass: colors = ("#07090F", "#0E1117", "#0A84FF")
        case .eightBitHero: colors = ("#1A1C2C", "#333C57", "#EF7D57")
        }
        let background = ThemeColor(hex: colors.background)!
        let surface = ThemeColor(hex: colors.surface)!
        let accent = ThemeColor(hex: colors.accent)!
        let white = ThemeColor(hex: "#FFFFFF")!
        return CommunityTheme.Palette(
            background: isDark ? background : white.mixed(with: background, amount: 0.10),
            surface: isDark ? surface : white.mixed(with: surface, amount: 0.18),
            accent: accent
        )
    }

    var cardAppearance: ThemeCardAppearance? {
        guard self == .eightBitHero else { return nil }
        return ThemeCardAppearance(border: .init(color: ThemeColor(hex: "#566C86")!, width: 2), radius: nil)
    }

    func apply(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
        guard let data = defaults.data(forKey: ThemeStoreLibrary.storageKey) else { return }
        var library = ThemeStoreLibrary(data: data)
        guard library.active != nil else { return }
        library.select(nil)
        defaults.set(library.data, forKey: ThemeStoreLibrary.storageKey)
    }
}
