import Foundation
import SwiftUI

enum CaptionPaletteColor: String, Codable, CaseIterable, Identifiable {
    case white, lightGray, gray, darkGray, black, yellow, green, cyan, blue, magenta, red, navy
    case transparent, semiTransparentBlack, semiTransparentWhite

    var id: Self { self }

    var argb: UInt32 {
        switch self {
        case .white: 0xFFFFFFFF
        case .lightGray: 0xFFCCCCCC
        case .gray: 0xFF808080
        case .darkGray: 0xFF404040
        case .black: 0xFF000000
        case .yellow: 0xFFFFFF00
        case .green: 0xFF00FF00
        case .cyan: 0xFF00FFFF
        case .blue: 0xFF0000FF
        case .magenta: 0xFFFF00FF
        case .red: 0xFFFF0000
        case .navy: 0xFF000080
        case .transparent: 0x00000000
        case .semiTransparentBlack: 0x80000000
        case .semiTransparentWhite: 0x80FFFFFF
        }
    }

    var opacity: Double { Double(argb >> 24) / 255 }
    var color: Color { color(opacity: opacity) }
    var opaqueColor: Color { color(opacity: 1) }

    private func color(opacity: Double) -> Color {
        Color(.sRGB, red: Double((argb >> 16) & 255) / 255, green: Double((argb >> 8) & 255) / 255,
              blue: Double(argb & 255) / 255, opacity: opacity)
    }

    var title: LocalizedStringResource {
        switch self {
        case .white: LocalizedStringResource("White")
        case .lightGray: LocalizedStringResource("Light Gray")
        case .gray: LocalizedStringResource("Gray")
        case .darkGray: LocalizedStringResource("Dark Gray")
        case .black: LocalizedStringResource("Black")
        case .yellow: LocalizedStringResource("Yellow")
        case .green: LocalizedStringResource("Green")
        case .cyan: LocalizedStringResource("Cyan")
        case .blue: LocalizedStringResource("Blue")
        case .magenta: LocalizedStringResource("Magenta")
        case .red: LocalizedStringResource("Red")
        case .navy: LocalizedStringResource("Navy")
        case .transparent: LocalizedStringResource("Transparent")
        case .semiTransparentBlack: LocalizedStringResource("Semi-transparent Black")
        case .semiTransparentWhite: LocalizedStringResource("Semi-transparent White")
        }
    }

    static func legacyBackground(opacity: Double) -> Self? {
        switch opacity {
        case 0: .transparent
        case 1: .black
        default: nil
        }
    }
}

struct CaptionTextEffects: Codable, Equatable {
    enum StrokeWidth: Int, Codable, CaseIterable {
        case standard = 100, medium = 150, large = 200

        var title: LocalizedStringResource {
            switch self {
            case .standard: "Default"
            case .medium: "Medium"
            case .large: "Large"
            }
        }

        var scale: Double { Double(rawValue) / 100 }
    }

    var strokeWidth: StrokeWidth = .standard
    var castsShadow = false
    var shadowIntensity = 80
    var shadowOffset = 2
    var shadowBlur = 2

    var shadowOpacity: Double { castsShadow ? Double(min(100, max(10, shadowIntensity))) / 100 : 0 }
    var shadowOffsetScale: CGFloat { CGFloat(min(8, max(0, shadowOffset))) * 0.02 }
    var shadowBlurScale: CGFloat { CGFloat(min(8, max(0, shadowBlur))) * 0.02 }
}

struct CaptionAppearance: Codable, Equatable {
    enum Foreground: String, Codable, CaseIterable, Identifiable {
        case white, yellow, cyan
        var id: Self { self }

        var color: Color {
            switch self {
            case .white: .white
            case .yellow: .yellow
            case .cyan: .cyan
            }
        }
    }

    static let storageKey = "nativeCaptionAppearance"
    static let defaultTextSize = 20.0
    static let minimumTextSize = 12.0
    static let maximumTextSize = 48.0
    static let maximumVerticalOffset = 0.36

    var textSize = CaptionAppearance.defaultTextSize
    var foreground = Foreground.white
    var emphasis = false
    var backgroundOpacity = 0.78
    var verticalOffset = 0.0
    var paletteForeground: CaptionPaletteColor?
    var paletteBackground: CaptionPaletteColor?
    var paletteOutline: CaptionPaletteColor?

    init() {}

    init(data: Data) {
        self = (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        textSize = (try? values.decode(Double.self, forKey: .textSize)) ?? textSize
        foreground = (try? values.decode(Foreground.self, forKey: .foreground)) ?? foreground
        emphasis = (try? values.decode(Bool.self, forKey: .emphasis)) ?? emphasis
        backgroundOpacity = (try? values.decode(Double.self, forKey: .backgroundOpacity)) ?? backgroundOpacity
        verticalOffset = (try? values.decode(Double.self, forKey: .verticalOffset)) ?? verticalOffset
        if let color = try? values.decode(CaptionPaletteColor.self, forKey: .paletteForeground), color != .transparent {
            paletteForeground = color
        }
        paletteBackground = try? values.decode(CaptionPaletteColor.self, forKey: .paletteBackground)
        paletteOutline = try? values.decode(CaptionPaletteColor.self, forKey: .paletteOutline)
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    var renderedTextSize: Double { min(Self.maximumTextSize, max(Self.minimumTextSize, textSize)) }
    var renderedOpacity: Double { min(1, max(0, backgroundOpacity)) }
    var renderedForeground: Color { paletteForeground?.color ?? foreground.color }
    var renderedBackground: Color { paletteBackground?.color ?? .black.opacity(renderedOpacity) }
    var renderedOffset: Double { min(Self.maximumVerticalOffset, max(0, verticalOffset)) }

    private enum CodingKeys: String, CodingKey {
        case textSize, foreground, emphasis, backgroundOpacity, verticalOffset, paletteForeground, paletteBackground, paletteOutline
    }
}

struct CaptionProfiles {
    static let alternateKey = "nativeHDRCaptionAppearance"
    static let separateHDRKey = "nativeSeparateHDRCaptionAppearance"

    var standard: CaptionAppearance
    var highDynamicRange: CaptionAppearance
    var separateHDR: Bool
    private let storedStandard: LegacyAppearance?
    private let storedHDR: LegacyAppearance?
    fileprivate let hasSavedHDRTextSize: Bool
    fileprivate let hasSavedHDRFill: Bool
    fileprivate let hasSavedHDRBackground: Bool
    fileprivate let hasSavedHDROffset: Bool

    private struct LegacyAppearance: Decodable {
        let textSize: Double?
        let verticalOffset: Double?
        let foreground: CaptionAppearance.Foreground?
        let backgroundOpacity: Double?

        private enum CodingKeys: String, CodingKey { case textSize, verticalOffset, foreground, backgroundOpacity }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            textSize = try? values.decode(Double.self, forKey: .textSize)
            verticalOffset = try? values.decode(Double.self, forKey: .verticalOffset)
            foreground = try? values.decode(CaptionAppearance.Foreground.self, forKey: .foreground)
            backgroundOpacity = try? values.decode(Double.self, forKey: .backgroundOpacity)
        }
    }

    init(standard: Data = Data(), alternate: Data = Data(), separateHDR: Bool = false) {
        self.standard = CaptionAppearance(data: standard)
        highDynamicRange = alternate.isEmpty ? self.standard : CaptionAppearance(data: alternate)
        self.separateHDR = separateHDR
        let decoder = JSONDecoder()
        storedStandard = try? decoder.decode(LegacyAppearance.self, from: standard)
        let dedicatedHDR = try? decoder.decode(LegacyAppearance.self, from: alternate)
        storedHDR = alternate.isEmpty ? storedStandard : dedicatedHDR
        hasSavedHDRTextSize = dedicatedHDR?.textSize != nil
        hasSavedHDRFill = dedicatedHDR?.foreground != nil
        hasSavedHDRBackground = dedicatedHDR?.backgroundOpacity != nil
        hasSavedHDROffset = dedicatedHDR?.verticalOffset != nil
    }

    func savedVerticalOffset(isHDR: Bool) -> Double? {
        (separateHDR && isHDR ? storedHDR : storedStandard)?.verticalOffset
    }

    func savedForeground(isHDR: Bool) -> CaptionPaletteColor? {
        let foreground = (separateHDR && isHDR ? storedHDR : storedStandard)?.foreground
        return foreground.flatMap { CaptionPaletteColor(rawValue: $0.rawValue) }
    }

    func savedBackgroundOpacity(isHDR: Bool) -> Double? {
        (separateHDR && isHDR ? storedHDR : storedStandard)?.backgroundOpacity
    }

    func appearance(isHDR: Bool) -> CaptionAppearance {
        separateHDR && isHDR ? highDynamicRange : standard
    }

    static func isHDR(range: String?, isTranscoding: Bool) -> Bool {
        guard !isTranscoding, let range = range?.trimmingCharacters(in: .whitespacesAndNewlines), !range.isEmpty else {
            return false
        }
        return range.caseInsensitiveCompare("SDR") != .orderedSame
    }
}

#if os(iOS)
struct JellyfinIPhoneCaptionProfiles {
    static let storageKey = "nativeIPhoneJellyfinCaptionProfiles"
    static let defaultBackground = CaptionPaletteColor.transparent
    static let defaultVerticalOffset = 0.04

    enum LiveEdit {
        case size(Double)
        case verticalOffset(Double)
    }

    static func textSizeChoices(including current: Double) -> [Double] {
        let minimum = Int(CaptionAppearance.minimumTextSize)
        let maximum = Int(CaptionAppearance.maximumTextSize)
        let choices = stride(from: minimum, through: maximum, by: 2).map { Double($0) }
        return Array(Set(choices + [current])).sorted()
    }

    static func playbackTextScale(viewportHeight: CGFloat) -> CGFloat {
        guard viewportHeight.isFinite, viewportHeight > 0 else { return 1 }
        // The reference iOS overlay renders size 24 at 55 points on a 1080-point viewport.
        return viewportHeight / 1080 * 55 / 24
    }

    private struct Profile: Codable {
        var standard: CaptionAppearance?
        var hdr: CaptionAppearance?
        var separatesHDR: Bool?
        var textEffects: CaptionTextEffects?
    }

    private var profiles: [String: Profile]

    init(data: Data) {
        profiles = (try? JSONDecoder().decode([String: Profile].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(profiles)) ?? Data() }

    func separatesHDR(for accountID: String, legacy: CaptionProfiles) -> Bool {
        profiles[accountID]?.separatesHDR ?? legacy.separateHDR
    }

    func appearance(for accountID: String, isHDR: Bool, legacy: CaptionProfiles) -> CaptionAppearance {
        let usesHDR = isHDR && separatesHDR(for: accountID, legacy: legacy)
        let profile = profiles[accountID]
        if let saved = usesHDR ? profile?.hdr : profile?.standard { return saved }
        var appearance = usesHDR ? legacy.highDynamicRange : legacy.standard
        if usesHDR && !legacy.hasSavedHDRTextSize { appearance.textSize = CaptionAppearance.defaultTextSize }
        if usesHDR && !legacy.hasSavedHDRFill { appearance.paletteForeground = .gray }
        let hasLegacyBackground = usesHDR ? legacy.hasSavedHDRBackground : legacy.savedBackgroundOpacity(isHDR: false) != nil
        if !hasLegacyBackground { appearance.paletteBackground = Self.defaultBackground }
        let hasLegacyOffset = usesHDR ? legacy.hasSavedHDROffset : legacy.savedVerticalOffset(isHDR: false) != nil
        if !hasLegacyOffset { appearance.verticalOffset = Self.defaultVerticalOffset }
        return appearance
    }

    mutating func applyLiveEdit(_ edit: LiveEdit, for accountID: String, isHDR: Bool, legacy: CaptionProfiles) {
        var updated = appearance(for: accountID, isHDR: isHDR, legacy: legacy)
        switch edit {
        case .size(let size):
            guard size.isFinite else { return }
            updated.textSize = min(CaptionAppearance.maximumTextSize, max(CaptionAppearance.minimumTextSize, size))
        case .verticalOffset(let offset):
            guard offset.isFinite else { return }
            updated.verticalOffset = min(CaptionAppearance.maximumVerticalOffset, max(0, offset))
        }
        save(updated, for: accountID, isHDR: isHDR && separatesHDR(for: accountID, legacy: legacy))
    }

    func textEffects(for accountID: String) -> CaptionTextEffects? { profiles[accountID]?.textEffects }

    mutating func setTextEffects(_ effects: CaptionTextEffects?, for accountID: String) {
        profiles[accountID, default: Profile()].textEffects = effects
    }

    mutating func setSeparatesHDR(_ enabled: Bool, for accountID: String) {
        profiles[accountID, default: Profile()].separatesHDR = enabled
    }

    mutating func save(_ appearance: CaptionAppearance, for accountID: String, isHDR: Bool) {
        if isHDR { profiles[accountID, default: Profile()].hdr = appearance }
        else { profiles[accountID, default: Profile()].standard = appearance }
    }
}
#endif

struct JellyfinTVCaptionPreferences {
    // Existing size and offset records use this key and can omit palette choices.
    static let storageKey = "nativeTVJellyfinCaptionSizes"
    static let defaultOffset = 0.04
    private static let offsetStepsPerScreen = 50.0

    private struct Preferences: Codable {
        var standard: Double?
        var hdr: Double?
        var standardOffset: Double?
        var hdrOffset: Double?
        var standardForeground: CaptionPaletteColor?
        var hdrForeground: CaptionPaletteColor?
        var standardBackground: CaptionPaletteColor?
        var hdrBackground: CaptionPaletteColor?
    }

    private var persisted: [String: Preferences]

    init(data: Data) {
        persisted = (try? JSONDecoder().decode([String: Preferences].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(persisted)) ?? Data() }

    func appearance(from profiles: CaptionProfiles, isHDR: Bool, accountID: String?) -> CaptionAppearance {
        var appearance = profiles.appearance(isHDR: isHDR)
        guard let accountID else { return appearance }
        let saved = persisted[accountID]
        let useHDR = profiles.separateHDR && isHDR
        if let size = useHDR ? saved?.hdr : saved?.standard { appearance.textSize = size }
        appearance.verticalOffset = (useHDR ? saved?.hdrOffset : saved?.standardOffset)
            ?? profiles.savedVerticalOffset(isHDR: isHDR) ?? Self.defaultOffset
        let foreground = useHDR ? saved?.hdrForeground : saved?.standardForeground
        appearance.paletteForeground = foreground ?? profiles.savedForeground(isHDR: isHDR) ?? Self.defaultForeground(isHDR: useHDR)
        if let background = useHDR ? saved?.hdrBackground : saved?.standardBackground {
            appearance.paletteBackground = background
        } else if profiles.savedBackgroundOpacity(isHDR: isHDR) != nil {
            appearance.paletteBackground = CaptionPaletteColor.legacyBackground(opacity: appearance.renderedOpacity)
        } else {
            appearance.paletteBackground = .transparent
        }
        return appearance
    }

    mutating func setSize(_ size: Double, for accountID: String, isHDR: Bool, separatesHDR: Bool) {
        guard size.isFinite else { return }
        let bounded = min(CaptionAppearance.maximumTextSize, max(CaptionAppearance.minimumTextSize, size))
        if separatesHDR && isHDR {
            persisted[accountID, default: Preferences()].hdr = bounded
        } else {
            persisted[accountID, default: Preferences()].standard = bounded
        }
    }

    mutating func setOffset(_ offset: Double, for accountID: String, isHDR: Bool, separatesHDR: Bool) {
        guard offset.isFinite else { return }
        let bounded = min(CaptionAppearance.maximumVerticalOffset, max(0, offset))
        if separatesHDR && isHDR {
            persisted[accountID, default: Preferences()].hdrOffset = bounded
        } else {
            persisted[accountID, default: Preferences()].standardOffset = bounded
        }
    }

    mutating func setForeground(_ foreground: CaptionPaletteColor, for accountID: String,
                                isHDR: Bool, separatesHDR: Bool) {
        guard foreground != .transparent else { return }
        if separatesHDR && isHDR {
            persisted[accountID, default: Preferences()].hdrForeground = foreground
        } else {
            persisted[accountID, default: Preferences()].standardForeground = foreground
        }
    }

    mutating func setBackground(_ background: CaptionPaletteColor, for accountID: String,
                                isHDR: Bool, separatesHDR: Bool) {
        if separatesHDR && isHDR {
            persisted[accountID, default: Preferences()].hdrBackground = background
        } else {
            persisted[accountID, default: Preferences()].standardBackground = background
        }
    }

    static func defaultForeground(isHDR: Bool) -> CaptionPaletteColor { isHDR ? .gray : .white }

    static func steppedOffset(from stored: Double, raising: Bool,
                              maximum: Double = CaptionAppearance.maximumVerticalOffset,
                              fallback: Double = JellyfinTVCaptionPreferences.defaultOffset) -> Double {
        guard stored.isFinite else { return fallback }
        guard (0...maximum).contains(stored) else { return min(maximum, max(0, stored)) }
        let step = stored * offsetStepsPerScreen
        let nearest = step.rounded()
        let next = abs(step - nearest) < 0.000001 ? nearest + (raising ? 1 : -1)
            : (raising ? step.rounded(.up) : step.rounded(.down))
        return min(maximum, max(0, next / offsetStepsPerScreen))
    }
}

struct NativeCaptionText: View {
    let text: String
    let appearance: CaptionAppearance
    var textSizeScale: CGFloat = 1
    var effects: CaptionTextEffects?
    var styledRuns: [PlaybackSubtitlePresentation.Run]?
    @ScaledMetric(relativeTo: .title3) private var baseSize = 20.0

    private var pointSize: CGFloat { baseSize * appearance.renderedTextSize / 20 * textSizeScale }

    private var caption: Text {
        guard let styledRuns else { return Text(verbatim: text) }
        var content = AttributedString()
        for run in styledRuns {
            var part = AttributedString(run.text)
            let weight: Font.Weight = run.emphasis.contains(.bold) ? .bold : (appearance.emphasis ? .semibold : .regular)
            let font = Font.system(size: pointSize, weight: weight)
            part.font = run.emphasis.contains(.italic) ? font.italic() : font
            if run.emphasis.contains(.underline) { part.underlineStyle = .single }
            content.append(part)
        }
        return Text(content)
    }

    private var label: some View {
        caption
            .font(.system(size: pointSize, weight: appearance.emphasis ? .semibold : .regular))
            .multilineTextAlignment(.center)
    }

    var body: some View {
        if let effects {
            label
                .foregroundStyle(.white)
                .textRenderer(CaptionGlyphRenderer(fill: appearance.renderedForeground,
                                                    outline: appearance.paletteOutline ?? .black,
                                                    effects: effects, pointSize: pointSize))
                .padding(8)
                .background(appearance.renderedBackground, in: .rect(cornerRadius: 8))
        } else {
            label
                .foregroundStyle(appearance.renderedForeground)
                .padding(8)
                .background(appearance.renderedBackground, in: .rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.8), radius: 1, x: 1, y: 1)
        }
    }
}

private struct CaptionGlyphRenderer: TextRenderer {
    let fill: Color
    let outline: CaptionPaletteColor
    let effects: CaptionTextEffects
    let pointSize: CGFloat

    // Draw the contour from the same shaped lines as the fill so wrapping and fallback glyphs match.
    private static let outlineDirections = (0..<16).map { index in
        let angle = Double(index) * .pi / 8
        return CGSize(width: cos(angle), height: sin(angle))
    }

    private var outlineRadius: CGFloat {
        outline.opacity == 0 ? 0 : max(1, pointSize * 0.024) * effects.strokeWidth.scale
    }

    private var shadowRadius: CGFloat { effects.shadowBlurScale * pointSize }
    private var shadowOffset: CGFloat { effects.shadowOffsetScale * pointSize }

    var displayPadding: EdgeInsets {
        let margin = ceil(outlineRadius + (effects.castsShadow ? shadowRadius * 3 + shadowOffset : 0))
        return EdgeInsets(top: margin, leading: margin, bottom: margin, trailing: margin)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var glyphs = context
        if effects.castsShadow {
            glyphs.addFilter(.shadow(color: .black.opacity(effects.shadowOpacity),
                                     radius: shadowRadius, x: shadowOffset, y: shadowOffset))
        }
        glyphs.drawLayer { content in
            if outlineRadius > 0 {
                var contour = content
                contour.opacity = outline.opacity
                contour.addFilter(.colorMultiply(outline.opaqueColor))
                contour.drawLayer { mask in
                    for direction in Self.outlineDirections {
                        var displaced = mask
                        displaced.translateBy(x: direction.width * outlineRadius, y: direction.height * outlineRadius)
                        for line in layout { displaced.draw(line) }
                    }
                }
            }
            var face = content
            face.addFilter(.colorMultiply(fill))
            face.drawLayer { face in
                for line in layout { face.draw(line) }
            }
        }
    }
}

struct CaptionSettingsView: View {
    @AppStorage(CaptionAppearance.storageKey) private var stored = Data()
    @AppStorage(CaptionProfiles.alternateKey) private var alternate = Data()
    @AppStorage(CaptionProfiles.separateHDRKey) private var separateHDR = false
    @State private var editsHDR = false
    #if os(iOS)
    @Environment(Accounts.self) private var accounts: Accounts?
    @AppStorage(JellyfinIPhoneCaptionProfiles.storageKey) private var jellyfinIPhoneCaptionProfiles = Data()

    private var jellyfinIPhoneAccountID: String? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let active = accounts?.active,
              active.kind == .jellyfin, !active.token.isEmpty else { return nil }
        return active.accountID
    }
    #elseif os(tvOS)
    @Environment(Accounts.self) private var accounts: Accounts?
    @AppStorage(JellyfinTVCaptionPreferences.storageKey) private var jellyfinTVCaptionPreferences = Data()

    private var jellyfinTVAccountID: String? {
        guard let active = accounts?.active, active.kind == .jellyfin else { return nil }
        return active.accountID
    }
    #endif

    private var profiles: CaptionProfiles {
        CaptionProfiles(standard: stored, alternate: alternate, separateHDR: separateHDR)
    }

    private var editedAppearance: CaptionAppearance {
        #if os(iOS)
        if let accountID = jellyfinIPhoneAccountID {
            return JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
                .appearance(for: accountID, isHDR: editsHDR, legacy: profiles)
        }
        #endif
        return profiles.appearance(isHDR: editsHDR)
    }

    private var separateAppearance: Binding<Bool> {
        #if os(iOS)
        if let accountID = jellyfinIPhoneAccountID {
            return Binding(get: {
                JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
                    .separatesHDR(for: accountID, legacy: profiles)
            }, set: { separates in
                guard jellyfinIPhoneAccountID == accountID else { return }
                var saved = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
                saved.setSeparatesHDR(separates, for: accountID)
                jellyfinIPhoneCaptionProfiles = saved.data
                if !separates { editsHDR = false }
            })
        }
        #endif
        return $separateHDR
    }

    private var style: CaptionAppearance {
        #if os(tvOS)
        JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences).appearance(from: profiles, isHDR: editsHDR,
                                                                                   accountID: jellyfinTVAccountID)
        #else
        editedAppearance
        #endif
    }

    private var previewTextEffects: CaptionTextEffects? {
        #if os(iOS)
        if let accountID = jellyfinIPhoneAccountID {
            let saved = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles).textEffects(for: accountID)
            return saved ?? (style.paletteOutline == nil ? nil : CaptionTextEffects())
        }
        #endif
        return nil
    }

    var body: some View {
        Form {
            Section {
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [.blue.opacity(0.8), .indigo.opacity(0.3)], startPoint: .top, endPoint: .bottom)
                    GeometryReader { geometry in
                        VStack {
                            Spacer(minLength: 0)
                            NativeCaptionText(text: "Subtitles appear here.", appearance: style, effects: previewTextEffects)
                                .padding(.bottom, 8 + geometry.size.height * style.renderedOffset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: 145)
                .clipShape(.rect(cornerRadius: 12))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Subtitle Preview")
                .accessibilityIdentifier("settings.captions.preview")
            } footer: {
                Text("These options apply to external text subtitles. Built-in tracks follow the device’s caption settings.")
            }
            Section {
                Toggle("Separate HDR Appearance", isOn: separateAppearance)
                    .accessibilityIdentifier("captions.hdr.toggle")
                if separateAppearance.wrappedValue {
                    Picker("Edit Profile", selection: $editsHDR) {
                        Text("Standard").tag(false)
                        Text("HDR").tag(true)
                    }
                    .accessibilityIdentifier("captions.profile")
                }
            }
            Section("Appearance") {
                foregroundSetting
                #if os(iOS)
                if let accountID = jellyfinIPhoneAccountID {
                    textOutlineSettings(for: accountID)
                }
                #endif
                Toggle("Bold Text", isOn: value(\.emphasis))
                numberPicker("Text Size", values: textSizes, number: textSize, label: { $0.formatted() })
                    .accessibilityIdentifier("settings.captions.textSize")
                    .accessibilityValue(Text(style.renderedTextSize.formatted()))
                backgroundSetting
                numberPicker("Raise from Bottom", values: verticalOffsets, number: verticalOffset,
                             label: { $0.formatted(.percent) })
                    .accessibilityIdentifier("settings.captions.verticalOffset")
                    .accessibilityValue(Text(style.renderedOffset.formatted(.percent)))
            }
            #if os(iOS)
            if let accountID = jellyfinIPhoneAccountID {
                Section {
                    textShadowSettings(for: accountID)
                }
            }
            #endif
            Section {
                Button("Restore Defaults", systemImage: "arrow.counterclockwise", action: restoreDefaults)
            }
        }
        .navigationTitle("Subtitle Appearance")
    }

    @ViewBuilder private var foregroundSetting: some View {
        #if os(tvOS)
        if let accountID = jellyfinTVAccountID {
            let selection = Binding(get: { style.paletteForeground ?? .white }, set: { updated in
                guard jellyfinTVAccountID == accountID else { return }
                var preferences = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
                preferences.setForeground(updated, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
                jellyfinTVCaptionPreferences = preferences.data
            })
            NavigationLink {
                List {
                    Picker("Text Fill Color", selection: selection) {
                        ForEach(CaptionPaletteColor.allCases.filter { $0 != .transparent }) { color in
                            swatch(color).tag(color)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .navigationTitle("Text Fill Color")
            } label: {
                LabeledContent {
                    Text((style.paletteForeground ?? .white).title)
                } label: {
                    Label("Text Fill Color", systemImage: "textformat")
                }
            }
        } else {
            legacyForegroundPicker
        }
        #elseif os(iOS)
        if jellyfinIPhoneAccountID != nil {
            let fill = value(\.paletteForeground)
            Picker("Text Fill Color", selection: Binding(get: {
                fill.wrappedValue ?? CaptionPaletteColor(rawValue: style.foreground.rawValue) ?? .white
            }, set: { color in fill.wrappedValue = color })) {
                ForEach(CaptionPaletteColor.allCases.filter { $0 != .transparent }) { color in
                    swatch(color).tag(color)
                }
            }
        } else {
            legacyForegroundPicker
        }
        #endif
    }

    #if os(iOS)
    @ViewBuilder private func textOutlineSettings(for accountID: String) -> some View {
        let selection = value(\.paletteOutline)
        Picker("Text Stroke Color", selection: Binding(get: { selection.wrappedValue ?? .black },
                                                       set: { selection.wrappedValue = $0 })) {
            ForEach(CaptionPaletteColor.allCases) { color in
                swatch(color).tag(color)
            }
        }
        .accessibilityIdentifier("settings.captions.outlineColor")
        Picker("Text Stroke Width", selection: textEffect(\.strokeWidth, for: accountID)) {
            ForEach(CaptionTextEffects.StrokeWidth.allCases, id: \.self) { width in
                Text(width.title).tag(width)
            }
        }
        .accessibilityIdentifier("settings.captions.outlineWidth")
    }

    @ViewBuilder private func textShadowSettings(for accountID: String) -> some View {
        let shadow = textEffect(\.castsShadow, for: accountID)
        Toggle("Text Shadow", isOn: shadow)
            .accessibilityIdentifier("settings.captions.shadow")
        if shadow.wrappedValue {
            Picker("Shadow Intensity", selection: textEffect(\.shadowIntensity, for: accountID)) {
                ForEach(Array(stride(from: 10, through: 100, by: 10)), id: \.self) { amount in
                    Text(Double(amount) / 100, format: .percent).tag(amount)
                }
            }
            .accessibilityIdentifier("settings.captions.shadowIntensity")
            Picker("Shadow Offset", selection: textEffect(\.shadowOffset, for: accountID)) {
                ForEach(0...8, id: \.self) { Text($0, format: .number).tag($0) }
            }
            .accessibilityIdentifier("settings.captions.shadowOffset")
            Picker("Shadow Blur", selection: textEffect(\.shadowBlur, for: accountID)) {
                ForEach(0...8, id: \.self) { Text($0, format: .number).tag($0) }
            }
            .accessibilityIdentifier("settings.captions.shadowBlur")
        }
    }

    private func textEffect<Value>(_ field: WritableKeyPath<CaptionTextEffects, Value>, for accountID: String) -> Binding<Value> {
        let revision = accounts?.activeProfileRevision
        return Binding(get: {
            let profiles = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
            return (profiles.textEffects(for: accountID) ?? CaptionTextEffects())[keyPath: field]
        }, set: { new in
            guard jellyfinIPhoneAccountID == accountID, accounts?.activeProfileRevision == revision else { return }
            var profiles = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
            var effects = profiles.textEffects(for: accountID) ?? CaptionTextEffects()
            effects[keyPath: field] = new
            profiles.setTextEffects(effects, for: accountID)
            jellyfinIPhoneCaptionProfiles = profiles.data
        })
    }
    #endif

    private var legacyForegroundPicker: some View {
        Picker("Text Color", selection: value(\.foreground)) {
            ForEach(CaptionAppearance.Foreground.allCases) { color in
                Label(color.rawValue.capitalized, systemImage: "circle.fill").tag(color)
            }
        }
    }

    @ViewBuilder private var backgroundSetting: some View {
        #if os(tvOS)
        if let accountID = jellyfinTVAccountID {
            let selection = Binding(get: { style.paletteBackground }, set: { updated in
                guard jellyfinTVAccountID == accountID, let updated else { return }
                var preferences = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
                preferences.setBackground(updated, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
                jellyfinTVCaptionPreferences = preferences.data
            })
            NavigationLink {
                List {
                    Picker("Background Color", selection: selection) {
                        if style.paletteBackground == nil {
                            LabeledContent("Black", value: style.renderedOpacity.formatted(.percent)).tag(nil as CaptionPaletteColor?)
                        }
                        ForEach(CaptionPaletteColor.allCases) { color in
                            swatch(color).tag(Optional(color))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .navigationTitle("Background Color")
            } label: {
                LabeledContent {
                    if let color = style.paletteBackground { Text(color.title) }
                    else { Text(style.renderedOpacity.formatted(.percent)) }
                } label: {
                    Label("Background Color", systemImage: "rectangle")
                }
            }
        } else {
            legacyBackgroundPicker
        }
        #elseif os(iOS)
        if jellyfinIPhoneAccountID != nil {
            let background = value(\.paletteBackground)
            let legacyPreset = CaptionPaletteColor.legacyBackground(opacity: style.renderedOpacity)
            Picker("Background Color", selection: Binding(get: {
                background.wrappedValue ?? legacyPreset
            }, set: { color in background.wrappedValue = color })) {
                if style.paletteBackground == nil, legacyPreset == nil {
                    LabeledContent("Black", value: style.renderedOpacity.formatted(.percent))
                        .tag(nil as CaptionPaletteColor?)
                }
                ForEach(CaptionPaletteColor.allCases) { color in
                    swatch(color).tag(Optional(color))
                }
            }
        } else {
            legacyBackgroundPicker
        }
        #endif
    }

    private var legacyBackgroundPicker: some View {
        numberPicker("Background", values: [0, 0.25, 0.5, 0.78, 1],
                     number: value(\.backgroundOpacity), label: { $0.formatted(.percent) })
    }

    private func swatch(_ preset: CaptionPaletteColor) -> some View {
        Label {
            Text(preset.title)
        } icon: {
            Circle()
                .fill(preset.color)
                .overlay { Circle().strokeBorder(.secondary.opacity(0.7), lineWidth: 1) }
                .frame(width: 24, height: 24)
        }
    }

    private var textSizes: [Double] {
        let presets: [Double] = [14, 17, 20, 23, 26, 32, 40, 48]
        #if os(tvOS)
        if jellyfinTVAccountID != nil { return Array(Set(presets + [style.renderedTextSize])).sorted() }
        #elseif os(iOS)
        if jellyfinIPhoneAccountID != nil {
            return JellyfinIPhoneCaptionProfiles.textSizeChoices(including: style.renderedTextSize)
        }
        #endif
        return presets
    }

    private var textSize: Binding<Double> {
        #if os(iOS)
        if jellyfinIPhoneAccountID != nil { return value(\.textSize) }
        #endif
        return Binding(get: { style.renderedTextSize }, set: { updated in
            #if os(tvOS)
            if let accountID = jellyfinTVAccountID {
                var preferences = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
                preferences.setSize(updated, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
                jellyfinTVCaptionPreferences = preferences.data
                return
            }
            #endif
            var appearance = profiles.appearance(isHDR: editsHDR)
            appearance.textSize = updated
            save(appearance)
        })
    }

    private var verticalOffsets: [Double] {
        #if os(tvOS)
        let usesScopedPosition = jellyfinTVAccountID != nil
        #elseif os(iOS)
        let usesScopedPosition = jellyfinIPhoneAccountID != nil
        #endif
        if usesScopedPosition {
            let choices = stride(from: 0, through: 36, by: 2).map { Double($0) / 100 }
            return Array(Set(choices + [style.renderedOffset])).sorted()
        }
        return [0, 0.06, 0.12, 0.18, 0.24, 0.30, 0.36]
    }

    private var verticalOffset: Binding<Double> {
        #if os(tvOS)
        if let accountID = jellyfinTVAccountID {
            return Binding(get: { style.renderedOffset }, set: { updated in
                guard jellyfinTVAccountID == accountID else { return }
                var preferences = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
                preferences.setOffset(updated, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
                jellyfinTVCaptionPreferences = preferences.data
            })
        }
        #endif
        return value(\.verticalOffset)
    }

    private func restoreDefaults() {
        var defaults = CaptionAppearance()
        #if os(iOS)
        if let accountID = jellyfinIPhoneAccountID {
            let isHDR = separateAppearance.wrappedValue && editsHDR
            if isHDR { defaults.paletteForeground = .gray }
            defaults.paletteBackground = JellyfinIPhoneCaptionProfiles.defaultBackground
            defaults.verticalOffset = JellyfinIPhoneCaptionProfiles.defaultVerticalOffset
            var updated = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
            updated.save(defaults, for: accountID, isHDR: isHDR)
            updated.setTextEffects(nil, for: accountID)
            jellyfinIPhoneCaptionProfiles = updated.data
            return
        }
        #elseif os(tvOS)
        if let accountID = jellyfinTVAccountID {
            var preferences = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
            preferences.setSize(defaults.textSize, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
            preferences.setOffset(JellyfinTVCaptionPreferences.defaultOffset, for: accountID,
                                  isHDR: editsHDR, separatesHDR: separateHDR)
            preferences.setForeground(JellyfinTVCaptionPreferences.defaultForeground(isHDR: separateHDR && editsHDR),
                                      for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
            preferences.setBackground(.transparent, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
            jellyfinTVCaptionPreferences = preferences.data
            let legacy = profiles.appearance(isHDR: editsHDR)
            defaults.textSize = legacy.textSize
            defaults.verticalOffset = legacy.verticalOffset
            defaults.foreground = legacy.foreground
            defaults.backgroundOpacity = legacy.backgroundOpacity
        }
        #endif
        save(defaults)
    }

    private func save(_ updated: CaptionAppearance) {
        if separateHDR && editsHDR { alternate = updated.data }
        else { stored = updated.data }
    }

    #if os(iOS)
    private func saveIPhone(_ appearance: CaptionAppearance, for accountID: String, isHDR: Bool) {
        guard jellyfinIPhoneAccountID == accountID else { return }
        var saved = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
        saved.save(appearance, for: accountID, isHDR: isHDR)
        jellyfinIPhoneCaptionProfiles = saved.data
    }
    #endif

    private func value<Value>(_ keyPath: WritableKeyPath<CaptionAppearance, Value>) -> Binding<Value> {
        #if os(iOS)
        if let accountID = jellyfinIPhoneAccountID {
            return Binding(get: { editedAppearance[keyPath: keyPath] }, set: { new in
                var updated = editedAppearance
                updated[keyPath: keyPath] = new
                saveIPhone(updated, for: accountID, isHDR: separateAppearance.wrappedValue && editsHDR)
            })
        }
        #endif
        return Binding(get: { profiles.appearance(isHDR: editsHDR)[keyPath: keyPath] }, set: { new in
            var updated = profiles.appearance(isHDR: editsHDR)
            updated[keyPath: keyPath] = new
            save(updated)
        })
    }

    private func numberPicker(_ title: String, values: [Double], number: Binding<Double>,
                              label: @escaping (Double) -> String) -> some View {
        let selectedValue = values.min(by: { abs($0 - number.wrappedValue) < abs($1 - number.wrappedValue) }) ?? number.wrappedValue
        return Picker(title, selection: Binding(get: { selectedValue }, set: { number.wrappedValue = $0 })) {
            ForEach(values, id: \.self) { Text(label($0)).tag($0) }
        }
    }
}
