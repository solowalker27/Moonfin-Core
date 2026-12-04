import SwiftUI

struct NativeSetupMediaBarView: View {
    @Binding var selection: NativeMediaBarMode
    let homeRowsStyle: NativeHomeRowsStyle
    let back: () -> Void
    let skip: () -> Void
    let proceed: () -> Void

    var body: some View {
        NativeSetupPreviewPage(title: Text("How should featured titles look?"), accessibilityPrefix: "setup.mediaBar",
            back: back, skip: skip, proceed: proceed,
            options: NativeMediaBarChoices(selection: $selection, accessibilityPrefix: "setup.mediaBar.mode", showsHints: true),
            preview: NativeMediaBarPreview(mode: selection, homeRowsStyle: homeRowsStyle))
    }
}

struct NativeMediaBarChoices: View {
    @Binding var selection: NativeMediaBarMode
    let accessibilityPrefix: String
    var showsHints = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if showsHints && dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Menu {
                    ForEach(NativeMediaBarMode.allCases) { mode in
                        Button { selection = mode } label: { mode.title }
                            .accessibilityIdentifier("\(accessibilityPrefix).\(mode.id)")
                    }
                } label: {
                    HStack {
                        selection.title
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
                    }
                    .padding(12)
                    .frame(minHeight: 44)
                    .background(.thinMaterial, in: .rect(cornerRadius: 16))
                }
                .accessibilityLabel("Media Bar")
                .accessibilityValue(selection.title)
                .accessibilityIdentifier("\(accessibilityPrefix).menu")
                selection.hint.font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(NativeMediaBarMode.allCases) { mode in
                    Button { selection = mode } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                mode.title.fontWeight(selection == mode ? .semibold : .regular)
                                if showsHints { mode.hint.font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 0)
                            if selection == mode {
                                Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                            }
                        }
                        .padding(showsHints ? 12 : 0)
                        .frame(minHeight: 44)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            if showsHints { RoundedRectangle(cornerRadius: 16).fill(.thinMaterial) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == mode ? .isSelected : [])
                    .accessibilityIdentifier("\(accessibilityPrefix).\(mode.id)")
                }
            }
        }
    }
}

private struct NativeMediaBarPreview: View {
    let mode: NativeMediaBarMode
    let homeRowsStyle: NativeHomeRowsStyle
    @State private var catalog = CatalogModel.demo()
    @State private var selection = FeaturedMediaBarSelection()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let featured = catalog.featured, let height = mode.cardHeight(relativeTo: 185) {
                if mode.supportsMultipleTitles {
                    NativeFeaturedMediaBar(catalog: catalog, titles: catalog.featuredTitles.map(NativeMediaBarSlide.local), mode: mode,
                                           height: height, inset: 8, open: nil, selection: $selection)
                } else {
                    let slide = NativeMediaBarSlide.local(featured)
                    NativeMediaBarCard(catalog: catalog, item: slide, mode: mode, height: height, inset: 14,
                                       ratings: NativeMediaBarRatingPresentation(slide: slide, mode: mode, options: .init()))
                }
            }
            NativeHomeRowsPreview(style: homeRowsStyle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Media Bar Preview")
        .accessibilityValue(mode.title)
        .accessibilityIdentifier("setup.mediaBar.preview")
    }
}
