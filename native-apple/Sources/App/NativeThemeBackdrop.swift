import SwiftUI

extension EnvironmentValues {
    @Entry var nativeThemeUsesGlass: Bool = false
}

struct NativeThemeBackdrop: View {
    let palette: CommunityTheme.Palette
    let isGlass: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    static func usesGlass(community: CommunityTheme?, builtIn: NativeBuiltInTheme) -> Bool {
        community?.isGlass ?? (builtIn == .glass)
    }

    static func showsBloom(isGlass: Bool, contrast: ColorSchemeContrast) -> Bool {
        isGlass && contrast != .increased
    }

    var body: some View {
        if Self.showsBloom(isGlass: isGlass, contrast: contrast) {
            NativeGlassBloom(palette: palette)
        } else {
            palette.nativeBackground.color
        }
    }
}

private struct NativeGlassBloom: View {
    private static let blue = ThemeColor(hex: "#0A85FF")!
    private static let violet = ThemeColor(hex: "#7D59F2")!
    private static let aqua = ThemeColor(hex: "#00C7C7")!
    private static let deepBackground = ThemeColor(hex: "#05080F")!

    let palette: CommunityTheme.Palette

    var body: some View {
        let dark = palette.usesDarkAppearance
        let base = dark ? palette.nativeBackground.mixed(with: Self.deepBackground, amount: 0.55) : palette.nativeBackground
        GeometryReader { geometry in
            let radius = max(1, geometry.size.width, geometry.size.height)
            ZStack {
                base.color
                bloom(Self.blue, opacity: dark ? 0.55 : 0.19, center: UnitPoint(x: 1, y: 0), radius: radius * 1.1)
                bloom(Self.violet, opacity: dark ? 0.42 : 0.16, center: UnitPoint(x: 0, y: 1), radius: radius)
                bloom(Self.aqua, opacity: dark ? 0.28 : 0.09, center: .center, radius: radius * 0.9)
                if dark {
                    Color.white.opacity(0.20)
                    LinearGradient(colors: [.black.opacity(0.22), .black.opacity(0.5)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bloom(_ color: ThemeColor, opacity: Double, center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [color.color.opacity(opacity), color.color.opacity(0)],
                       center: center, startRadius: 0, endRadius: radius)
    }
}

struct ThemeGlassPreview: View {
    let theme: CommunityTheme

    var body: some View {
        Label("Continue Watching", systemImage: "play.circle")
            .font(.subheadline.weight(.semibold))
            .padding(14)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 132)
            .background {
                NativeThemeBackdrop(palette: theme.colors, isGlass: theme.isGlass)
            }
            .clipShape(.rect(cornerRadius: 16))
            .environment(\.colorScheme, theme.usesDarkAppearance ? .dark : .light)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Theme background")
            .accessibilityIdentifier("themeStore.glass.preview")
    }
}
