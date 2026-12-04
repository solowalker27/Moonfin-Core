import SwiftUI

extension NativeBuiltInTheme {
    var label: Text {
        switch self {
        case .moonfin: Text("Moonfin")
        case .neonPulse: Text("Neon Pulse")
        case .glass: Text("Glass")
        case .eightBitHero: Text("8-bit Hero")
        }
    }
}

struct NativeSetupAppearanceView: View {
    let back: () -> Void
    let skip: () -> Void
    let proceed: () -> Void
    @AppStorage(NativeBuiltInTheme.storageKey) private var builtInTheme = NativeBuiltInTheme.moonfin
    @AppStorage(ThemeStoreLibrary.storageKey) private var themeData = Data()

    private var activeTheme: CommunityTheme? { ThemeStoreLibrary(data: themeData).active }

    var body: some View {
        NativeSetupPreviewPage(title: Text("App Theme"), accessibilityPrefix: "setup.appearance",
            back: back, skip: skip, proceed: proceed,
            options: VStack(spacing: 8) {
                NativeBuiltInThemeChoices(accessibilityPrefix: "setup.appearance.theme", usesCards: true)
            }, preview: NativeThemePreview(name: activeTheme.map { Text($0.displayName) } ?? builtInTheme.label))
    }
}

struct NativeSetupPreviewPage<Options: View, Preview: View>: View {
    let title: Text
    let accessibilityPrefix: String
    let back: () -> Void
    let skip: () -> Void
    let proceed: () -> Void
    let options: Options
    let preview: Preview
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    title
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 20) {
                            options
                            preview
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 24) {
                                options.frame(minWidth: 280)
                                preview.frame(minWidth: 340)
                            }
                            stacked
                        }
                    }
                }
                .frame(maxWidth: 840, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height, alignment:
                    geometry.size.width >= 700 && !dynamicTypeSize.isAccessibilitySize ? .center : .top)
            }
            .accessibilityIdentifier("\(accessibilityPrefix).content")
        }
        .modifier(NativeThemeCanvas())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 8) {
                        continueButton
                        HStack(spacing: 16) {
                            Button("Back", action: back)
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("\(accessibilityPrefix).back")
                            Spacer(minLength: 0)
                            Button("Skip", action: skip)
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Skip Setup")
                                .accessibilityIdentifier("\(accessibilityPrefix).skip")
                        }
                        .font(.footnote.weight(.semibold))
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            backButton
                            Spacer()
                            skipButton
                            continueButton
                        }
                        VStack(spacing: 8) {
                            continueButton
                            HStack(spacing: 16) {
                                backButton
                                Spacer()
                                skipButton
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 840)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
        }
        #if os(tvOS)
        .onExitCommand(perform: back)
        #endif
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 20) {
            preview
            options
        }
    }

    private var backButton: some View {
        Button("Back", systemImage: "chevron.backward", action: back)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("\(accessibilityPrefix).back")
    }

    private var skipButton: some View {
        Button("Skip Setup", action: skip)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("\(accessibilityPrefix).skip")
    }

    private var continueButton: some View {
        Button("Continue", action: proceed)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("\(accessibilityPrefix).continue")
    }
}

struct NativeBuiltInThemeChoices: View {
    let accessibilityPrefix: String
    var usesCards = false
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(NativeBuiltInTheme.storageKey) private var builtInTheme = NativeBuiltInTheme.moonfin
    @AppStorage(ThemeStoreLibrary.storageKey) private var themeData = Data()

    var body: some View {
        ForEach(NativeBuiltInTheme.allCases) { theme in
            let selected = builtInTheme == theme && ThemeStoreLibrary(data: themeData).active == nil
            Button { theme.apply() } label: {
                HStack(spacing: 12) {
                    Circle()
                        .fill(theme.palette(isDark: colorScheme == .dark)?.nativeTint.color ?? .accentColor)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    theme.label
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(.primary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .padding(usesCards ? 12 : 0)
                .frame(minHeight: 44)
                .background {
                    if usesCards {
                        RoundedRectangle(cornerRadius: 16).fill(.thinMaterial)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("\(accessibilityPrefix).\(theme.rawValue)")
        }
    }
}

private struct NativeThemePreview: View {
    let name: Text
    @Environment(\.nativeThemePalette) private var palette
    @Environment(\.nativeThemeUsesGlass) private var usesGlass

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Home")
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Text("Continue Watching")
                    .font(.subheadline.weight(.semibold))
                Label("The Silent Coast", systemImage: "film")
                    .font(.headline)
                Capsule()
                    .fill(.secondary.opacity(0.25))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.tint).frame(width: 62)
                    }
                    .frame(maxWidth: 130)
                    .frame(height: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background {
                let shape = RoundedRectangle(cornerRadius: 16)
                if let palette {
                    shape.fill(palette.nativeSurface.color)
                } else {
                    shape.fill(.thinMaterial)
                }
            }
            Label("Play", systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.tint.opacity(0.18), in: Capsule())
                .foregroundStyle(.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background {
            let shape = RoundedRectangle(cornerRadius: 22)
            if let palette {
                NativeThemeBackdrop(palette: palette, isGlass: usesGlass)
                    .clipShape(shape)
            } else {
                shape.fill(.background)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(.secondary.opacity(0.32))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Appearance Preview")
        .accessibilityValue(name)
        .accessibilityIdentifier("setup.appearance.preview")
    }
}
