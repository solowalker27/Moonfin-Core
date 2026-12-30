import SwiftUI

struct NativeSetupHomeRowsView: View {
    @Binding var selection: NativeHomeRowsStyle
    let back: () -> Void
    let skip: () -> Void
    let proceed: () -> Void

    var body: some View {
        NativeSetupPreviewPage(title: Text("How should your rows look?"), accessibilityPrefix: "setup.homeRows",
            back: back, skip: skip, proceed: proceed,
            options: NativeHomeRowsChoices(selection: $selection, accessibilityPrefix: "setup.homeRows.style", showsHints: true),
            preview: NativeHomeRowsPreview(style: selection))
    }
}

struct NativeHomeRowsChoices: View {
    @Binding var selection: NativeHomeRowsStyle
    let accessibilityPrefix: String
    var showsHints = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if showsHints && dynamicTypeSize.isAccessibilitySize {
            accessibleChoices
        } else {
            cards
        }
    }

    private var accessibleChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu {
                ForEach(NativeHomeRowsStyle.allCases) { style in
                    Button {
                        selection = style
                    } label: {
                        if selection == style {
                            Label { style.title } icon: { Image(systemName: "checkmark") }
                        } else {
                            style.title
                        }
                    }
                    .accessibilityIdentifier("\(accessibilityPrefix).\(style.rawValue)")
                }
            } label: {
                HStack(spacing: 12) {
                    selection.title
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
                }
                .padding(12)
                .frame(minHeight: 44)
                .background(.thinMaterial, in: .rect(cornerRadius: 16))
            }
            .accessibilityLabel("Home Rows")
            .accessibilityValue(selection.title)
            .accessibilityIdentifier("\(accessibilityPrefix).menu")
            selection.hint.font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(NativeHomeRowsStyle.allCases) { style in
                Button {
                    selection = style
                } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            style.title
                                .fontWeight(selection == style ? .semibold : .regular)
                                .foregroundStyle(.primary)
                            if showsHints {
                                style.hint.font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if selection == style {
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
                .accessibilityAddTraits(selection == style ? .isSelected : [])
                .accessibilityIdentifier("\(accessibilityPrefix).\(style.rawValue)")
            }
        }
    }
}

struct NativeHomeRowsPreview: View {
    let style: NativeHomeRowsStyle
    var identifier = "setup.homeRows.preview"
    @State private var catalog = CatalogModel.demo()

    var body: some View {
        let items = catalog.shelves.first { $0.id == HomeLayout.latest }?.items ?? []
        let presentation = style.presentation(prefersWide: true, isAudio: false)
        VStack(alignment: .leading, spacing: 12) {
            Text("Recently Added").font(.headline)
            HStack(alignment: .top, spacing: 8) {
                ForEach(items.prefix(3)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Color.clear
                            .aspectRatio(presentation.wide ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
                            .overlay { MediaArtwork(catalog: catalog, item: item, wide: presentation.wide) }
                            .clipShape(.rect(cornerRadius: 10))
                        Text(item.name).font(.caption2).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if presentation.showsDetails, let featured = items.first {
                HomeCarouselTitlePanel(item: featured)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Home Rows Preview")
        .accessibilityValue(style.title)
        .accessibilityIdentifier(identifier)
    }
}
