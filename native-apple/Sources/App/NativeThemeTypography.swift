import SwiftUI
import UIKit

enum NativeCommunityThemeFont: String, CaseIterable {
    case roboto = "Roboto"
    case neonPulseDisplay = "NeonPulseDisplay"
    case neonPulseBody = "NeonPulseBody"
    case notoSans = "NotoSans"
    case eightBitHero = "EightBitHero"
    case literata = "Literata"
    case jersey10 = "Jersey10"

    func postScriptName(weight: Font.Weight) -> String {
        let emphasized = [Font.Weight.semibold, .bold, .heavy, .black].contains(weight)
        switch self {
        case .roboto:
            if weight == .medium { return "Roboto-Medium" }
            return emphasized ? "Roboto-Bold" : "Roboto-Regular"
        case .neonPulseDisplay: return emphasized ? "Orbitron-Bold" : "Orbitron-Regular"
        case .neonPulseBody: return emphasized ? "Rajdhani-Bold" : "Rajdhani-Regular"
        case .notoSans: return "NotoSans-Regular"
        case .eightBitHero: return "PressStart2P-Regular"
        case .literata: return emphasized ? "Literata-SemiBold" : "Literata-Regular"
        case .jersey10: return "Jersey10-Regular"
        }
    }

    func font(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        let platformStyle: UIFont.TextStyle = switch style {
        #if os(tvOS)
        case .largeTitle, .title: .title1
        #else
        case .largeTitle: .largeTitle
        case .title: .title1
        #endif
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
        let standardTraits = UITraitCollection(preferredContentSizeCategory: .large)
        let pointSize = UIFont.preferredFont(forTextStyle: platformStyle, compatibleWith: standardTraits).pointSize
        return .custom(postScriptName(weight: weight), size: pointSize, relativeTo: style)
    }
}

extension EnvironmentValues {
    @Entry var nativeThemeFontFamily: NativeCommunityThemeFont? = nil
}

extension View {
    func nativeThemeFont(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> some View {
        modifier(NativeThemeFont(style: style, weight: weight))
    }
}

private struct NativeThemeFont: ViewModifier {
    let style: Font.TextStyle
    let weight: Font.Weight
    @Environment(\.nativeThemeFontFamily) private var family

    func body(content: Content) -> some View {
        let baseWeight = weight == .regular && style == .headline ? .semibold : weight
        content.font(family?.font(style, weight: baseWeight) ?? .system(style, weight: baseWeight))
    }
}

struct ThemeTypographyPreview: View {
    let theme: CommunityTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Featured Titles")
                .nativeThemeFont(.title2, weight: .bold)
                .nativeThemeTextGlow()
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("themeStore.typography.title")
            Text("Pick up where you left off.")
                .nativeThemeFont(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(theme.colors.nativeSurface.color, in: .rect(cornerRadius: 14))
        .environment(\.nativeThemeFontFamily, theme.nativeFontFamily)
        .environment(\.nativeThemeTextGlow, theme.textGlow)
        .environment(\.colorScheme, theme.usesDarkAppearance ? .dark : .light)
    }
}
