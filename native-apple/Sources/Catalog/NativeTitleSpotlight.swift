import SwiftUI

struct NativeSpotlightCard<Artwork: View>: View {
    let section: NativeTitleSection
    let artwork: Artwork
    let count: Int?
    var titleOverride: Text? = nil
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear.aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay { artwork }
                    .accessibilityHidden(true)
                HStack(spacing: 8) {
                    (titleOverride ?? section.title).font(.headline)
                    Spacer(minLength: 0)
                    if let count { Text(count, format: .number).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
            .clipShape(.rect(cornerRadius: 16))
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityIdentifier("detail.spotlight.card.\(section.id)")
    }
}

struct NativeSpotlightSectionSheet<Content: View>: View {
    let section: NativeTitleSection
    let close: () -> Void
    let content: Content
    var titleOverride: Text? = nil

    var body: some View {
        NavigationStack {
            ScrollView { content.padding(.vertical, CatalogLayout.inset) }
                .navigationTitle(titleOverride ?? section.title)
                .accessibilityIdentifier("detail.spotlight.section.\(section.id)")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: close)
                            .accessibilityIdentifier("detail.spotlight.close")
                    }
                }
        }
        .modifier(NativeThemeCanvas())
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
    }
}
