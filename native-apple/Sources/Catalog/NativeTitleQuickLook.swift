import SwiftUI

enum NativeQuickLookPlacement: Equatable, Sendable {
    case sheet, drawer

    static func preferred(for viewport: CGSize, television: Bool = false) -> Self {
        television || viewport.width > viewport.height ? .drawer : .sheet
    }

    static func drawerWidth(for availableWidth: CGFloat) -> CGFloat {
        min(availableWidth, min(620, max(420, availableWidth * 0.5)))
    }
}

struct NativeQuickLookRequest {
    let item: MediaItem
    let openFull: () -> Void
    let openOther: (MediaItem) -> Void
    var adaptsIPadSearchMovie = false
}

struct NativeQuickLookRouter {
    let style: NativeDetailStyle
    let present: (NativeQuickLookRequest) -> Void
}

struct NativeQuickLookActions {
    let placement: NativeQuickLookPlacement
    let openFull: () -> Void
    let close: () -> Void
}

struct NativeQuickLookLibraryLink {
    let offersPreview: (MediaItem) -> Bool
    let open: (MediaItem) -> Void
}

extension EnvironmentValues {
    @Entry var quickLookRouter: NativeQuickLookRouter? = nil
    @Entry var quickLookActions: NativeQuickLookActions? = nil
    @Entry var quickLookLibraryLink: NativeQuickLookLibraryLink? = nil
}

struct CatalogMediaDetailLink<Label: View>: View {
    let item: MediaItem
    @ViewBuilder let label: () -> Label
    @Environment(\.catalogDetailDestination) private var details
    @Environment(\.quickLookLibraryLink) private var quickLook

    var body: some View {
        if let quickLook, quickLook.offersPreview(item) {
            Button { quickLook.open(item) } label: { label() }
        } else if let details {
            NavigationLink { details(item) } label: { label() }
        }
    }
}

struct NativeQuickLookDrawer<Content: View>: View {
    let close: () -> Void
    let content: Content

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.56)
                    .ignoresSafeArea()
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                content
                    .frame(width: NativeQuickLookPlacement.drawerWidth(for: geometry.size.width))
                    .frame(maxHeight: .infinity)
                    .background(.regularMaterial)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.quickLook.drawer")
            }
        }
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
    }
}
