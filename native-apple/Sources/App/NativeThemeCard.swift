import SwiftUI

struct ThemeCardAppearance: Codable, Equatable, Sendable {
    struct Border: Codable, Equatable, Sendable {
        let color: ThemeColor
        let width: Double

        var isVisible: Bool { width > 0 && color.opacity > 0 }

        init(color: ThemeColor, width: Double) {
            self.color = color
            self.width = width
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            color = try fields.decodeIfPresent(ThemeColor.self, forKey: .color) ?? ThemeColor(hex: "#00000000")!
            width = try fields.decodeIfPresent(Double.self, forKey: .width) ?? 1
            guard (0...16).contains(width) else { throw ThemeStoreError.invalidTheme }
        }
    }

    struct Radius: Codable, Equatable, Sendable {
        private enum CodingKeys: String, CodingKey { case topLeft, topRight, bottomLeft, bottomRight }

        let topLeft: Double
        let topRight: Double
        let bottomLeft: Double
        let bottomRight: Double

        init(from decoder: Decoder) throws {
            if let uniform = try? decoder.singleValueContainer().decode(Double.self) {
                topLeft = uniform
                topRight = uniform
                bottomLeft = uniform
                bottomRight = uniform
            } else {
                let corners = try decoder.container(keyedBy: CodingKeys.self)
                topLeft = try corners.decodeIfPresent(Double.self, forKey: .topLeft) ?? 0
                topRight = try corners.decodeIfPresent(Double.self, forKey: .topRight) ?? 0
                bottomLeft = try corners.decodeIfPresent(Double.self, forKey: .bottomLeft) ?? 0
                bottomRight = try corners.decodeIfPresent(Double.self, forKey: .bottomRight) ?? 0
            }
            guard [topLeft, topRight, bottomLeft, bottomRight].allSatisfy({ (0...9999).contains($0) }) else {
                throw ThemeStoreError.invalidTheme
            }
        }

        func encode(to encoder: Encoder) throws {
            if topLeft == topRight && topLeft == bottomLeft && topLeft == bottomRight {
                var value = encoder.singleValueContainer()
                try value.encode(topLeft)
            } else {
                var corners = encoder.container(keyedBy: CodingKeys.self)
                try corners.encode(topLeft, forKey: .topLeft)
                try corners.encode(topRight, forKey: .topRight)
                try corners.encode(bottomLeft, forKey: .bottomLeft)
                try corners.encode(bottomRight, forKey: .bottomRight)
            }
        }

        var cornerRadii: RectangleCornerRadii {
            RectangleCornerRadii(topLeading: topLeft, bottomLeading: bottomLeft,
                                 bottomTrailing: bottomRight, topTrailing: topRight)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case border = "cardBorder"
        case radius = "cardRadius"
    }

    let border: Border?
    let radius: Radius?

    var hasFrame: Bool { radius != nil || border?.isVisible == true }
}

extension EnvironmentValues {
    @Entry var nativeThemeCardAppearance: ThemeCardAppearance? = nil
    @Entry var nativeThemeUsesPixel: Bool = false
}

extension View {
    func nativeThemeCardFrame(defaultCornerRadius: CGFloat) -> some View {
        modifier(NativeThemeCardFrame(defaultCornerRadius: defaultCornerRadius))
    }
}

private struct NativeThemeCardFrame: ViewModifier {
    let defaultCornerRadius: CGFloat
    @Environment(\.nativeThemeCardAppearance) private var appearance
    @Environment(\.nativeThemeUsesPixel) private var usesPixel

    func body(content: Content) -> some View {
        if usesPixel {
            content.modifier(NativePixelArtworkFrame(border: appearance?.border))
        } else if let appearance, appearance.hasFrame {
            let radii = appearance.radius?.cornerRadii
                ?? RectangleCornerRadii(topLeading: defaultCornerRadius, bottomLeading: defaultCornerRadius,
                                       bottomTrailing: defaultCornerRadius, topTrailing: defaultCornerRadius)
            let shape = UnevenRoundedRectangle(cornerRadii: radii)
            content
                .mask {
                    // The theme stores physical left and right corners.
                    shape.fill(.white).environment(\.layoutDirection, .leftToRight)
                }
                .overlay {
                    if let border = appearance.border, border.isVisible {
                        shape.strokeBorder(border.color.color, lineWidth: border.width)
                            .environment(\.layoutDirection, .leftToRight)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            content.clipShape(.rect(cornerRadius: defaultCornerRadius))
        }
    }
}

struct ThemeCardPreview: View {
    let theme: CommunityTheme

    var body: some View {
        Rectangle().fill(theme.colors.nativeSurface.color)
            .overlay {
                Image(systemName: "film")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(height: 94)
            .nativeThemeCardFrame(defaultCornerRadius: 13)
            .environment(\.nativeThemeCardAppearance, theme.cardAppearance)
            .environment(\.nativeThemeUsesPixel, theme.isPixel)
            .environment(\.colorScheme, theme.usesDarkAppearance ? .dark : .light)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Card artwork")
            .accessibilityIdentifier("themeStore.card.preview")
    }
}
