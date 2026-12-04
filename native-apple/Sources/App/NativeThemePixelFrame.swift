import SwiftUI

struct NativePixelArtworkShape: InsettableShape {
    private static let shadowOffset: CGFloat = 4
    private static let cornerCut: CGFloat = 4
    private var insetAmount: CGFloat = 0
    private let shadow: Bool

    init(shadow: Bool = false) { self.shadow = shadow }

    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let width = rect.width - Self.shadowOffset - 2 * insetAmount
        let height = rect.height - Self.shadowOffset - 2 * insetAmount
        guard width > 0, height > 0 else { return Path() }

        let offset = shadow ? Self.shadowOffset : 0
        let box = CGRect(x: rect.minX + insetAmount + offset, y: rect.minY + insetAmount + offset,
                         width: width, height: height)
        let cut = min(Self.cornerCut, min(width, height) / 2)
        return Path { path in
            path.addLines([
                CGPoint(x: box.minX + cut, y: box.minY),
                CGPoint(x: box.maxX - cut, y: box.minY),
                CGPoint(x: box.maxX, y: box.minY + cut),
                CGPoint(x: box.maxX, y: box.maxY - cut),
                CGPoint(x: box.maxX - cut, y: box.maxY),
                CGPoint(x: box.minX + cut, y: box.maxY),
                CGPoint(x: box.minX, y: box.maxY - cut),
                CGPoint(x: box.minX, y: box.minY + cut)
            ])
            path.closeSubpath()
        }
    }

    func inset(by amount: CGFloat) -> Self {
        var result = self
        result.insetAmount += amount
        return result
    }
}

struct NativePixelArtworkFrame: ViewModifier {
    let border: ThemeCardAppearance.Border?

    static func usesPixel(community: CommunityTheme?, builtIn: NativeBuiltInTheme) -> Bool {
        community?.isPixel ?? (builtIn == .eightBitHero)
    }

    func body(content: Content) -> some View {
        let shape = NativePixelArtworkShape()
        content
            .clipShape(shape)
            .background {
                NativePixelArtworkShape(shadow: true)
                    .fill(.black.opacity(Double(0xB3) / 255))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                if let border, border.isVisible {
                    shape.strokeBorder(border.color.color, lineWidth: border.width)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}
