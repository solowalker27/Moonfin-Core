import Foundation
import SwiftUI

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
    static let minimumTextSize = 12.0
    static let maximumTextSize = 48.0

    var textSize = 20.0
    var foreground = Foreground.white
    var emphasis = false
    var backgroundOpacity = 0.78
    var verticalOffset = 0.0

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
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    var renderedTextSize: Double { min(Self.maximumTextSize, max(Self.minimumTextSize, textSize)) }
    var renderedOpacity: Double { min(1, max(0, backgroundOpacity)) }
    var renderedOffset: Double { min(0.36, max(0, verticalOffset)) }

    private enum CodingKeys: String, CodingKey { case textSize, foreground, emphasis, backgroundOpacity, verticalOffset }
}

struct CaptionProfiles {
    static let alternateKey = "nativeHDRCaptionAppearance"
    static let separateHDRKey = "nativeSeparateHDRCaptionAppearance"

    var standard: CaptionAppearance
    var highDynamicRange: CaptionAppearance
    var separateHDR: Bool

    init(standard: Data = Data(), alternate: Data = Data(), separateHDR: Bool = false) {
        self.standard = CaptionAppearance(data: standard)
        highDynamicRange = alternate.isEmpty ? self.standard : CaptionAppearance(data: alternate)
        self.separateHDR = separateHDR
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

struct JellyfinTVCaptionSizes {
    static let storageKey = "nativeTVJellyfinCaptionSizes"

    private struct Sizes: Codable {
        var standard: Double?
        var hdr: Double?
    }

    private var persisted: [String: Sizes]

    init(data: Data) {
        persisted = (try? JSONDecoder().decode([String: Sizes].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(persisted)) ?? Data() }

    func appearance(from profiles: CaptionProfiles, isHDR: Bool, accountID: String?) -> CaptionAppearance {
        var appearance = profiles.appearance(isHDR: isHDR)
        if let accountID, let sizes = persisted[accountID],
           let size = profiles.separateHDR && isHDR ? sizes.hdr : sizes.standard {
            appearance.textSize = size
        }
        return appearance
    }

    mutating func setSize(_ size: Double, for accountID: String, isHDR: Bool, separatesHDR: Bool) {
        guard size.isFinite else { return }
        let bounded = min(CaptionAppearance.maximumTextSize, max(CaptionAppearance.minimumTextSize, size))
        if separatesHDR && isHDR {
            persisted[accountID, default: Sizes()].hdr = bounded
        } else {
            persisted[accountID, default: Sizes()].standard = bounded
        }
    }
}

struct NativeCaptionText: View {
    let text: String
    let appearance: CaptionAppearance
    @ScaledMetric(relativeTo: .title3) private var baseSize = 20.0

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: baseSize * appearance.renderedTextSize / 20,
                          weight: appearance.emphasis ? .semibold : .regular))
            .multilineTextAlignment(.center)
            .foregroundStyle(appearance.foreground.color)
            .padding(8)
            .background(.black.opacity(appearance.renderedOpacity), in: .rect(cornerRadius: 8))
            .shadow(color: .black.opacity(0.8), radius: 1, x: 1, y: 1)
    }
}

struct CaptionSettingsView: View {
    @AppStorage(CaptionAppearance.storageKey) private var stored = Data()
    @AppStorage(CaptionProfiles.alternateKey) private var alternate = Data()
    @AppStorage(CaptionProfiles.separateHDRKey) private var separateHDR = false
    @State private var editsHDR = false
    #if os(tvOS)
    @Environment(Accounts.self) private var accounts: Accounts?
    @AppStorage(JellyfinTVCaptionSizes.storageKey) private var jellyfinTVSizes = Data()

    private var jellyfinTVAccountID: String? {
        guard let active = accounts?.active, active.kind == .jellyfin else { return nil }
        return active.accountID
    }
    #endif

    private var profiles: CaptionProfiles {
        CaptionProfiles(standard: stored, alternate: alternate, separateHDR: separateHDR)
    }

    private var style: CaptionAppearance {
        #if os(tvOS)
        JellyfinTVCaptionSizes(data: jellyfinTVSizes).appearance(from: profiles, isHDR: editsHDR, accountID: jellyfinTVAccountID)
        #else
        profiles.appearance(isHDR: editsHDR)
        #endif
    }

    var body: some View {
        Form {
            Section {
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [.blue.opacity(0.8), .indigo.opacity(0.3)], startPoint: .top, endPoint: .bottom)
                    GeometryReader { geometry in
                        VStack {
                            Spacer(minLength: 0)
                            NativeCaptionText(text: "Subtitles appear here.", appearance: style)
                                .padding(.bottom, 8 + geometry.size.height * style.renderedOffset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: 145)
                .clipShape(.rect(cornerRadius: 12))
                .accessibilityLabel("Subtitle Preview")
            } footer: {
                Text("These options apply to external text subtitles. Built-in tracks follow the device’s caption settings.")
            }
            Section {
                Toggle("Separate HDR Appearance", isOn: $separateHDR)
                    .accessibilityIdentifier("captions.hdr.toggle")
                if separateHDR {
                    Picker("Edit Profile", selection: $editsHDR) {
                        Text("Standard").tag(false)
                        Text("HDR").tag(true)
                    }
                    .accessibilityIdentifier("captions.profile")
                }
            }
            Section("Appearance") {
                Picker("Text Color", selection: value(\.foreground)) {
                    ForEach(CaptionAppearance.Foreground.allCases) { color in
                        Label(color.rawValue.capitalized, systemImage: "circle.fill").tag(color)
                    }
                }
                Toggle("Bold Text", isOn: value(\.emphasis))
                numberPicker("Text Size", values: textSizes, number: textSize, label: { $0.formatted() })
                numberPicker("Background", values: [0, 0.25, 0.5, 0.78, 1],
                             number: value(\.backgroundOpacity), label: { $0.formatted(.percent) })
                numberPicker("Raise from Bottom", values: [0, 0.06, 0.12, 0.18, 0.24, 0.30, 0.36],
                             number: value(\.verticalOffset), label: { $0.formatted(.percent) })
            }
            Section {
                Button("Restore Defaults", systemImage: "arrow.counterclockwise", action: restoreDefaults)
            }
        }
        .navigationTitle("Subtitle Appearance")
    }

    private var textSizes: [Double] {
        let presets: [Double] = [14, 17, 20, 23, 26, 32, 40, 48]
        #if os(tvOS)
        if jellyfinTVAccountID != nil { return Array(Set(presets + [style.renderedTextSize])).sorted() }
        #endif
        return presets
    }

    private var textSize: Binding<Double> {
        Binding(get: { style.renderedTextSize }, set: { updated in
            #if os(tvOS)
            if let accountID = jellyfinTVAccountID {
                saveJellyfinSize(updated, accountID: accountID)
                return
            }
            #endif
            var appearance = profiles.appearance(isHDR: editsHDR)
            appearance.textSize = updated
            save(appearance)
        })
    }

    private func restoreDefaults() {
        var defaults = CaptionAppearance()
        #if os(tvOS)
        if let accountID = jellyfinTVAccountID {
            saveJellyfinSize(defaults.textSize, accountID: accountID)
            defaults.textSize = profiles.appearance(isHDR: editsHDR).textSize
        }
        #endif
        save(defaults)
    }

    #if os(tvOS)
    private func saveJellyfinSize(_ updated: Double, accountID: String) {
        var sizes = JellyfinTVCaptionSizes(data: jellyfinTVSizes)
        sizes.setSize(updated, for: accountID, isHDR: editsHDR, separatesHDR: separateHDR)
        jellyfinTVSizes = sizes.data
    }
    #endif

    private func save(_ updated: CaptionAppearance) {
        if separateHDR && editsHDR { alternate = updated.data }
        else { stored = updated.data }
    }

    private func value<Value>(_ keyPath: WritableKeyPath<CaptionAppearance, Value>) -> Binding<Value> {
        Binding(get: { profiles.appearance(isHDR: editsHDR)[keyPath: keyPath] }, set: { new in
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
