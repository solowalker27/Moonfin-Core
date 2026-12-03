import SwiftUI

struct NativeTitlePremiere<Artwork: View, Information: View, Actions: View>: View {
    let minimumHeight: CGFloat
    let inset: CGFloat
    let artwork: Artwork
    let information: Information
    let actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            information
            actions
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 780)
        .padding(.horizontal, inset)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .bottom)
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
