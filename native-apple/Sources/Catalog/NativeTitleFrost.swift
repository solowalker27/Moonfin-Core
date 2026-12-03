import SwiftUI

struct NativeTitleFrost<Artwork: View, Panel: View, Actions: View>: View {
    let artwork: Artwork
    let panel: Panel
    let actions: Actions

    var body: some View {
        GeometryReader { geometry in
            let spaceAbovePanel = min(220, max(52, geometry.size.height * 0.23))
            ScrollView {
                panel
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 22)
                    .modifier(NativeFrostPanel())
                    .padding(.horizontal, CatalogLayout.inset)
                    .padding(.top, spaceAbovePanel)
                    .padding(.bottom, CatalogLayout.inset)
            }
            .background(alignment: .top) {
                artwork
                    .frame(height: min(640, max(260, geometry.size.height * 0.62)))
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black, location: 0.42),
                                                 .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actions
                    .padding(8)
                    .modifier(NativeFrostActionSurface())
                    .padding(.horizontal, CatalogLayout.inset)
                    .padding(.bottom, 8)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.frost.actions")
                    #if os(tvOS)
                    .focusSection()
                    #endif
            }
        }
    }
}

struct NativeFrostPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: .rect(cornerRadius: 32))
            .overlay {
                RoundedRectangle(cornerRadius: 32).strokeBorder(.primary.opacity(0.09))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct NativeFrostActionSurface: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.glassEffect(.regular, in: .capsule)
        #else
        content.background(.regularMaterial, in: .capsule)
        #endif
    }
}
