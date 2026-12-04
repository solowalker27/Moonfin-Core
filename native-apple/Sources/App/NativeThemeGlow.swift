import SwiftUI

extension EnvironmentValues {
    @Entry var nativeThemeTextGlow: [ThemeTextGlow] = []
}

extension View {
    func nativeThemeTextGlow(active: Bool = true) -> some View {
        modifier(NativeThemeGlow(active: active))
    }
}

private struct NativeThemeGlow: ViewModifier {
    let active: Bool
    @Environment(\.nativeThemeTextGlow) private var themeShadows
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shadows = NativeThemeGlowRenderer.visibleShadows(themeShadows, active: active, contrast: contrast)
        if shadows.isEmpty {
            content
        } else {
            content.textRenderer(NativeThemeGlowRenderer(shadows: shadows))
        }
    }
}

struct NativeThemeGlowRenderer: TextRenderer {
    let shadows: [ThemeTextGlow]

    static func visibleShadows(_ shadows: [ThemeTextGlow], active: Bool, contrast: ColorSchemeContrast) -> [ThemeTextGlow] {
        guard active, contrast != .increased else { return [] }
        return shadows.filter { shadow in
            // A shadow farther away than a screen is offscreen. Leave its saved
            // value intact and avoid feeding extreme coordinates into the filter.
            max(abs(shadow.offsetX), abs(shadow.offsetY)) <= 4096 && shadow.color.opacity > 0
        }
    }

    var displayPadding: EdgeInsets {
        let padding = max(0, min(128, shadows.map { shadow in
            shadow.blurRadius * 2 + max(abs(shadow.offsetX), abs(shadow.offsetY))
        }.max() ?? 0))
        return EdgeInsets(top: padding, leading: padding, bottom: padding, trailing: padding)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for shadow in shadows {
            var shadowContext = context
            shadowContext.addFilter(.shadow(color: shadow.color.color, radius: shadow.blurRadius,
                                            x: shadow.offsetX, y: shadow.offsetY, options: .shadowOnly))
            shadowContext.drawLayer { layer in
                for line in layout { layer.draw(line) }
            }
        }
        for line in layout { context.draw(line) }
    }
}
