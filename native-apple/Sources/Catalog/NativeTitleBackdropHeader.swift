import SwiftUI

struct NativeTitleBackdropHeader<Artwork: View, Information: View, Actions: View>: View {
    let minimumHeight: CGFloat
    let inset: CGFloat
    var alignment: HorizontalAlignment = .center
    let artwork: Artwork
    let information: Information
    let actions: Actions

    var body: some View {
        VStack(alignment: alignment, spacing: 14) {
            information
            actions
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .center)
        .frame(maxWidth: 780, alignment: .init(horizontal: alignment, vertical: .center))
        .padding(.horizontal, inset)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .init(horizontal: alignment, vertical: .bottom))
        .background {
            artwork.overlay {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.05), location: 0),
                    .init(color: .black.opacity(0.42), location: 0.43),
                    .init(color: .black.opacity(0.88), location: 0.78),
                    .init(color: .black, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
