import SwiftUI

struct NativeSetupDetailStyleView: View {
    @Binding var selection: NativeDetailStyle
    let back: () -> Void
    let skip: () -> Void
    let proceed: () -> Void

    var body: some View {
        NativeSetupPreviewPage(title: Text("How should details look?"), accessibilityPrefix: "setup.detailStyle",
            back: back, skip: skip, proceed: proceed,
            options: NativeDetailStyleChoices(selection: $selection, accessibilityPrefix: "setup.detailStyle.style", showsHints: true),
            preview: NativeDetailStylePreview(style: selection))
    }
}

struct NativeDetailStyleChoices: View {
    @Binding var selection: NativeDetailStyle
    let accessibilityPrefix: String
    var showsHints = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if showsHints && dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Menu {
                    ForEach(NativeDetailStyle.allCases) { style in
                        Button { selection = style } label: { style.title }
                            .accessibilityIdentifier("\(accessibilityPrefix).\(style.id)")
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
                .accessibilityLabel("Detail Style")
                .accessibilityValue(selection.title)
                .accessibilityIdentifier("\(accessibilityPrefix).menu")
                selection.hint.font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(NativeDetailStyle.allCases) { style in
                    Button { selection = style } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                style.title.fontWeight(selection == style ? .semibold : .regular).foregroundStyle(.primary)
                                if showsHints { style.hint.font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 0)
                            if selection == style {
                                Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                            }
                        }
                        .padding(showsHints ? 12 : 0)
                        .frame(minHeight: 44)
                        .background {
                            if showsHints { RoundedRectangle(cornerRadius: 16).fill(.thinMaterial) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
                    .accessibilityIdentifier("\(accessibilityPrefix).\(style.id)")
                }
            }
        }
    }
}

struct NativeDetailStylePreview: View {
    let style: NativeDetailStyle
    var identifier = "setup.detailStyle.preview"
    @State private var catalog = CatalogModel.demo()
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let item = catalog.featured {
                switch style {
                case .classic:
                    let stacks = sizeClass == .compact || dynamicTypeSize.isAccessibilitySize
                    NativeTitleClassic(posterWidth: 96, summaryMinimum: 126, prefersStacked: stacks,
                                       poster: artwork(item, wide: false), summary: information(item, centered: stacks),
                                       actions: playLabel)
                case .modern:
                    NativeTitleBackdropHeader(minimumHeight: 190, inset: 12, alignment: .leading,
                        artwork: MediaArtwork(catalog: catalog, item: item, wide: true),
                        information: information(item), actions: playLabel)
                        .clipShape(.rect(cornerRadius: 12))
                    HStack(spacing: 12) {
                        Text("Details")
                        Text("Similar")
                    }
                    .font(.caption.weight(.semibold))
                case .spotlight:
                    artwork(item, wide: true)
                    Text(item.name).font(.headline)
                    playLabel
                    HStack(spacing: 12) {
                        Label("Extras", systemImage: "film.stack")
                        Label("Similar", systemImage: "rectangle.stack")
                    }
                    .font(.caption.weight(.semibold))
                case .stage:
                    NativeTitleStage(posterWidth: 96, summaryMinimum: 126, poster: artwork(item, wide: false),
                                     primary: playLabel, summary: information(item))
                case .minimalist:
                    artwork(item, wide: true)
                    Text(item.name).font(.headline)
                    playLabel
                case .nouveau:
                    artwork(item, wide: true)
                    information(item)
                    playLabel
                case .premiere:
                    NativeTitleBackdropHeader(minimumHeight: 220, inset: 12, artwork: MediaArtwork(catalog: catalog, item: item, wide: true),
                        information: VStack(spacing: 6) {
                            Text(item.name).font(.headline)
                            Text(item.metadata).font(.caption).foregroundStyle(.secondary)
                        }, actions: playLabel)
                        .clipShape(.rect(cornerRadius: 12))
                case .quickLook:
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .bottom, spacing: 12) {
                            artwork(item, wide: false).frame(width: 58)
                            Text(item.name).font(.headline)
                        }
                        playLabel
                        Label("Full Details", systemImage: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
                case .frost:
                    VStack(spacing: 10) {
                        ZStack(alignment: .bottom) {
                            artwork(item, wide: true)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.name).font(.headline)
                                HStack(spacing: 12) {
                                    Text("Overview")
                                    Text("Details")
                                }
                                .font(.caption.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .modifier(NativeFrostPanel())
                            .padding(8)
                        }
                        playLabel
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Detail Style Preview")
        .accessibilityValue(style.title)
        .accessibilityIdentifier(identifier)
    }

    private func artwork(_ item: MediaItem, wide: Bool) -> some View {
        Color.clear
            .aspectRatio(wide ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
            .overlay { MediaArtwork(catalog: catalog, item: item, wide: wide) }
            .clipShape(.rect(cornerRadius: 12))
    }

    private func information(_ item: MediaItem, centered: Bool = false) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 6) {
            Text(item.name).font(.headline)
            Text(item.metadata).font(.caption).foregroundStyle(.secondary)
            if let overview = item.overview {
                Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .multilineTextAlignment(centered ? .center : .leading)
    }

    private var playLabel: some View {
        Label("Play", systemImage: "play.fill")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.tint.opacity(0.17), in: .capsule)
            .foregroundStyle(.tint)
    }
}
