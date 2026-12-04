import SwiftUI

extension ThemeColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }
}

extension EnvironmentValues {
    @Entry var nativeThemePalette: CommunityTheme.Palette? = nil
}

struct NativeThemeStyle: ViewModifier {
    let builtInTheme: NativeBuiltInTheme
    let communityTheme: CommunityTheme?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = communityTheme?.colors ?? builtInTheme.palette(isDark: colorScheme == .dark)
        let card = communityTheme == nil ? builtInTheme.cardAppearance : communityTheme?.cardAppearance
        content
            .tint(palette?.nativeTint.color)
            .environment(\.nativeThemePalette, palette)
            .environment(\.nativeThemeFontFamily, communityTheme?.nativeFontFamily)
            .environment(\.nativeThemeTextGlow, communityTheme?.textGlow ?? [])
            .environment(\.nativeThemeCardAppearance, card)
            .environment(\.nativeThemeUsesPixel, NativePixelArtworkFrame.usesPixel(community: communityTheme, builtIn: builtInTheme))
            .environment(\.nativeThemeUsesGlass, NativeThemeBackdrop.usesGlass(community: communityTheme, builtIn: builtInTheme))
            .font(communityTheme?.nativeFontFamily?.font(.body))
    }
}

struct NativeThemeCanvas: ViewModifier {
    @Environment(\.nativeThemePalette) private var palette
    @Environment(\.nativeThemeUsesGlass) private var usesGlass

    func body(content: Content) -> some View {
        content.background {
            if let palette {
                NativeThemeBackdrop(palette: palette, isGlass: usesGlass)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct ThemeStoreView: View {
    var client = ThemeStoreClient()
    @AppStorage(ThemeStoreLibrary.storageKey) private var savedData = Data()
    @State private var catalog: [CommunityThemeEntry]?
    @State private var error: String?
    @State private var reload = 0

    private var library: ThemeStoreLibrary { ThemeStoreLibrary(data: savedData) }

    var body: some View {
        List {
            if !library.themes.isEmpty {
                Section("Saved Themes") {
                    if let selected = library.active {
                        LabeledContent("Current Theme", value: selected.displayName)
                            .accessibilityIdentifier("themeStore.selected")
                        Button("Use App Theme", action: clearSelection)
                    }
                    ForEach(library.themes.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }) { installed in
                        NavigationLink {
                            ThemeStoreDetailView(installed: installed, client: client)
                        } label: {
                            Label(installed.displayName, systemImage: "paintpalette")
                        }
                        .accessibilityIdentifier("themeStore.saved.\(installed.id)")
                    }
                }
            }
            Section("Community Themes") {
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { reload += 1 }
                } else if let catalog {
                    if catalog.isEmpty { Text("No themes are available.") }
                    ForEach(catalog) { entry in
                        NavigationLink {
                            ThemeStoreDetailView(entry: entry, client: client)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(entry.displayName)
                                if let description = entry.description, !description.isEmpty {
                                    Text(description).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("themeStore.catalog.\(entry.id)")
                    }
                } else {
                    ProgressView("Loading Themes")
                }
            }
        }
        .navigationTitle("Theme Store")
        .task(id: reload) {
            do {
                error = nil
                catalog = try await client.catalog()
            } catch where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {}
        }
    }

    private func clearSelection() {
        var updated = library
        updated.select(nil)
        savedData = updated.data
    }
}

private struct ThemeStoreDetailView: View {
    var entry: CommunityThemeEntry?
    var installed: CommunityTheme?
    let client: ThemeStoreClient

    @AppStorage(ThemeStoreLibrary.storageKey) private var savedData = Data()
    @Environment(\.dismiss) private var dismiss
    @State private var fetched: CommunityTheme?
    @State private var error: String?
    @State private var reload = 0
    @State private var confirmRemoval = false

    private var library: ThemeStoreLibrary { ThemeStoreLibrary(data: savedData) }
    private var savedTheme: CommunityTheme? {
        library.themes.first { $0.id == (installed?.id ?? entry?.id) }
    }
    private var theme: CommunityTheme? { savedTheme ?? fetched ?? installed }

    var body: some View {
        Form {
            if let theme {
                Section {
                    HStack(spacing: 12) {
                        swatch(theme.colors.background, name: "Background")
                        swatch(theme.colors.surface, name: "Surface")
                        swatch(theme.colors.accent, name: "Accent")
                    }
                    .padding(.vertical, 8)
                    if let description = theme.description { Text(description) }
                }
                if theme.nativeFontFamily != nil || !theme.textGlow.isEmpty {
                    Section("Typography Preview") {
                        ThemeTypographyPreview(theme: theme)
                            .listRowInsets(EdgeInsets())
                    }
                }
                if theme.isGlass {
                    Section("Background Preview") {
                        ThemeGlassPreview(theme: theme)
                            .listRowInsets(EdgeInsets())
                    }
                }
                if theme.isPixel || theme.cardAppearance?.hasFrame == true {
                    Section("Card Preview") {
                        ThemeCardPreview(theme: theme)
                            .listRowInsets(EdgeInsets())
                    }
                }
                if savedTheme != nil {
                    if library.active?.id == theme.id {
                        Label("Active Theme", systemImage: "checkmark.circle.fill")
                    } else {
                        Button("Apply Theme") { save(theme, apply: true) }
                    }
                    Button("Remove Theme", role: .destructive) { confirmRemoval = true }
                } else {
                    Button("Save Theme") { save(theme, apply: false) }
                    Button("Save and Apply") { save(theme, apply: true) }
                }
            } else if let error {
                Text(error)
                Button("Try Again") { reload += 1 }
            } else {
                ProgressView("Loading Preview")
            }
        }
        .navigationTitle(theme?.displayName ?? entry?.displayName ?? "Theme")
        .task(id: reload) {
            guard theme == nil, let entry else { return }
            do {
                error = nil
                fetched = try await client.theme(for: entry)
            } catch where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {}
        }
        .confirmationDialog("Remove this theme?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            if let theme {
                Button("Remove Theme", role: .destructive) {
                    var updated = library
                    updated.remove(theme.id)
                    savedData = updated.data
                    dismiss()
                }
            }
        }
    }

    private func swatch(_ color: ThemeColor, name: String) -> some View {
        VStack {
            RoundedRectangle(cornerRadius: 12).fill(color.color).frame(height: 52)
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.4)) }
                .accessibilityHidden(true)
            Text(name).font(.caption)
        }
    }

    private func save(_ theme: CommunityTheme, apply: Bool) {
        var updated = library
        updated.install(theme, apply: apply)
        savedData = updated.data
    }
}
