import Foundation
import SwiftUI

enum AdministrationEncodingProvider: Equatable, Sendable {
    case jellyfin, emby

    init?(_ provider: ServerKind) {
        switch provider {
        case .jellyfin: self = .jellyfin
        case .emby: self = .emby
        default: return nil
        }
    }

    fileprivate var fields: [AdministrationEncodingField] {
        switch self {
        case .jellyfin:
            [.hevc, .av1, .preset, .h265, .h264, .threads, .deinterlace, .doubleRate, .hardwareAcceleration,
             .audioVbr, .downmixBoost, .stereoDownmix, .hlsAudioSeek, .muxingQueue,
             .encoderAppPath, .transcodingTempPath, .fallbackFontPath, .enableFallbackFont,
             .subtitleExtraction, .throttle, .segmentDeletion, .throttleDelay, .segmentKeep]
                + Array(AdministrationJellyfinHardwareMode.dependentFields)
        case .emby:
            [.transcodingTempPath, .throttle, .downmixBoost, .subtitleExtraction, .fontExtraction, .embyHevc, .maximumWidth,
             .embySoftwareToneMapping, .embyHardwareToneMapping, .embyHardwareAcceleration, .embyCodecConfigurations]
        }
    }

    var accessibilityPrefix: String {
        self == .jellyfin ? "admin.encoding" : "admin.emby.encoding"
    }
}

enum AdministrationEncodingField: String, Sendable {
    case hevc = "AllowHevcEncoding"
    case av1 = "AllowAv1Encoding"
    case preset = "EncoderPreset"
    case h265 = "H265Crf"
    case h264 = "H264Crf"
    case threads = "EncodingThreadCount"
    case deinterlace = "DeinterlaceMethod"
    case doubleRate = "DeinterlaceDoubleRate"
    case throttle = "EnableThrottling"
    case downmixBoost = "DownMixAudioBoost"
    case subtitleExtraction = "EnableSubtitleExtraction"
    case fontExtraction = "EnableOnTheFlyAttachmentExtraction"
    case embyHevc = "EnableHevcEncoding"
    case maximumWidth = "TranscodingMaxWidth"
    case hardwareAcceleration = "HardwareAccelerationType"
    case hardwareDecodingCodecs = "HardwareDecodingCodecs"
    case vaapiDevice = "VaapiDevice"
    case qsvDevice = "QsvDevice"
    case hevc10Bit = "EnableDecodingColorDepth10Hevc"
    case vp910Bit = "EnableDecodingColorDepth10Vp9"
    case hevcRext10Bit = "EnableDecodingColorDepth10HevcRext"
    case hevcRext12Bit = "EnableDecodingColorDepth12HevcRext"
    case enhancedNvdec = "EnableEnhancedNvdecDecoder"
    case preferNativeDecoder = "PreferSystemNativeHwDecoder"
    case hardwareEncoding = "EnableHardwareEncoding"
    case h264LowPower = "EnableIntelLowPowerH264HwEncoder"
    case hevcLowPower = "EnableIntelLowPowerHevcHwEncoder"
    case embyHardwareAcceleration = "HardwareAccelerationMode"
    case embyCodecConfigurations = "CodecConfigurations"
    case embySoftwareToneMapping = "EnableSoftwareToneMapping"
    case embyHardwareToneMapping = "EnableHardwareToneMapping"
    case toneMapping = "EnableTonemapping"
    case vppToneMapping = "EnableVppTonemapping"
    case videoToolboxToneMapping = "EnableVideoToolboxTonemapping"
    case toneAlgorithm = "TonemappingAlgorithm"
    case toneMode = "TonemappingMode"
    case toneRange = "TonemappingRange"
    case toneDesaturation = "TonemappingDesat"
    case tonePeak = "TonemappingPeak"
    case toneParameter = "TonemappingParam"
    case vppBrightness = "VppTonemappingBrightness"
    case vppContrast = "VppTonemappingContrast"
    case audioVbr = "EnableAudioVbr"
    case stereoDownmix = "DownMixStereoAlgorithm"
    case hlsAudioSeek = "HlsAudioSeekStrategy"
    case muxingQueue = "MaxMuxingQueueSize"
    case segmentDeletion = "EnableSegmentDeletion"
    case throttleDelay = "ThrottleDelaySeconds"
    case segmentKeep = "SegmentKeepSeconds"
    case encoderAppPath = "EncoderAppPathDisplay"
    case transcodingTempPath = "TranscodingTempPath"
    case fallbackFontPath = "FallbackFontPath"
    case enableFallbackFont = "EnableFallbackFont"

    fileprivate static let embyToneMapping: Set<Self> = [.embySoftwareToneMapping, .embyHardwareToneMapping]

    fileprivate static let folderPaths: [Self] = [.transcodingTempPath, .fallbackFontPath]

    fileprivate var needsWritableFolder: Bool { self == .transcodingTempPath }

    private static let presets = ["auto", "veryslow", "slower", "slow", "medium", "fast",
                                  "faster", "veryfast", "superfast", "ultrafast"]
    private static let threadCounts = [-1] + Array(1...16) + [0]
    private static let deinterlacers = ["yadif", "bwdif"]
    private static let crfRange = 0...51
    private static let widths = [0, 3840, 1920, 1280, 720]
    private static let toneAlgorithms = ["none", "clip", "linear", "gamma", "reinhard", "hable", "mobius", "bt2390"]
    private static let toneModes = ["auto", "max", "rgb", "lum", "itp"]
    private static let toneRanges = ["auto", "tv", "pc"]
    private static let stereoAlgorithms = ["None", "Dave750", "NightmodeDialogue", "Rfc7845", "Ac4"]
    private static let hlsAudioSeekStrategies = ["TrimCopiedAudio", "TranscodeAudio"]
    private static let muxingQueueRange = 0...Int(Int32.max)
    private static let streamingSeconds = 10...3600

    fileprivate var choices: [String] {
        switch self {
        case .preset: Self.presets
        case .threads: Self.threadCounts.map(String.init)
        case .deinterlace: Self.deinterlacers
        case .maximumWidth: Self.widths.map(String.init)
        case .hardwareAcceleration: AdministrationJellyfinHardwareMode.allCases.map(\.rawValue)
        case .toneAlgorithm: Self.toneAlgorithms
        case .toneMode: Self.toneModes
        case .toneRange: Self.toneRanges
        case .stereoDownmix: Self.stereoAlgorithms
        case .hlsAudioSeek: Self.hlsAudioSeekStrategies
        default: []
        }
    }

    var suggestedNumber: Int {
        switch self {
        case .h265: 28
        case .downmixBoost, .vppContrast: 1
        case .vppBrightness: 16
        case .tonePeak: 100
        case .toneDesaturation, .toneParameter: 0
        case .muxingQueue: 2048
        case .throttleDelay: 180
        case .segmentKeep: 720
        default: 23
        }
    }

    func suggestedNumber(for provider: AdministrationEncodingProvider) -> Int {
        self == .downmixBoost && provider == .jellyfin ? 2 : suggestedNumber
    }

    private var integerBounds: ClosedRange<Int> {
        switch self {
        case .muxingQueue: Self.muxingQueueRange
        case .throttleDelay, .segmentKeep: Self.streamingSeconds
        default: Self.crfRange
        }
    }

    func clampedNumber(_ text: String) -> Int {
        let bounds = integerBounds
        let parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let number = parsed.flatMap { $0.isFinite ? $0 : nil } ?? Double(suggestedNumber)
        return Int(min(max(number, Double(bounds.lowerBound)), Double(bounds.upperBound)))
    }

    fileprivate var decimalBounds: ClosedRange<Double>? {
        switch self {
        case .downmixBoost: 0.5...3
        case .vppBrightness: 0...100
        case .vppContrast: 1...2
        case .toneDesaturation, .tonePeak, .toneParameter: 0...Double.greatestFiniteMagnitude
        default: nil
        }
    }

    func clampedDecimal(_ text: String, for provider: AdministrationEncodingProvider = .emby,
                        decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> Double? {
        guard let decimalBounds else { return nil }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: decimalSeparator, with: ".")
        let parsed = Double(normalized)
        let number = parsed.flatMap { $0.isFinite ? $0 : nil } ?? Double(suggestedNumber(for: provider))
        return min(max(number, decimalBounds.lowerBound), decimalBounds.upperBound)
    }

    static func clampedDownmix(_ text: String, for provider: AdministrationEncodingProvider = .emby,
                               decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> Double {
        Self.downmixBoost.clampedDecimal(text, for: provider, decimalSeparator: decimalSeparator)
            ?? Double(Self.downmixBoost.suggestedNumber(for: provider))
    }

    fileprivate var isSwitch: Bool {
        switch self {
        case .hevc, .av1, .doubleRate, .throttle, .subtitleExtraction, .fontExtraction, .embyHevc, .audioVbr, .segmentDeletion,
             .enableFallbackFont, .hevc10Bit, .vp910Bit, .hevcRext10Bit, .hevcRext12Bit, .enhancedNvdec, .preferNativeDecoder,
             .hardwareEncoding, .h264LowPower, .hevcLowPower, .embySoftwareToneMapping, .embyHardwareToneMapping,
             .toneMapping, .vppToneMapping, .videoToolboxToneMapping: true
        default: false
        }
    }

    fileprivate func accepts(_ edit: AdministrationConfigurationEdit) -> Bool {
        switch (self, edit) {
        case (_, .bool): isSwitch
        case (.preset, .string(let text)): Self.presets.contains(text)
        case (.deinterlace, .string(let text)): Self.deinterlacers.contains(text)
        case (.toneAlgorithm, .string(let text)): Self.toneAlgorithms.contains(text)
        case (.toneMode, .string(let text)): Self.toneModes.contains(text)
        case (.toneRange, .string(let text)): Self.toneRanges.contains(text)
        case (.stereoDownmix, .string(let text)): Self.stereoAlgorithms.contains(text)
        case (.hlsAudioSeek, .string(let text)): Self.hlsAudioSeekStrategies.contains(text)
        case (.hardwareAcceleration, .string(let text)): AdministrationJellyfinHardwareMode(rawValue: text) != nil
        case (.vaapiDevice, .string), (.qsvDevice, .string), (.transcodingTempPath, .string),
             (.fallbackFontPath, .string), (.hardwareDecodingCodecs, .strings): true
        case (.embyHardwareAcceleration, .integer(let mode)): AdministrationEmbyHardwareMode(rawValue: mode) != nil
        case (.threads, .integer(let count)): Self.threadCounts.contains(count)
        case (.maximumWidth, .integer(let width)): Self.widths.contains(width)
        case (_, .decimal(let number)): number.isFinite && decimalBounds?.contains(number) == true
        case (.h264, .integer(let number)), (.h265, .integer(let number)), (.muxingQueue, .integer(let number)),
             (.throttleDelay, .integer(let number)), (.segmentKeep, .integer(let number)): integerBounds.contains(number)
        default: false
        }
    }

    fileprivate func edit(for text: String, provider: AdministrationEncodingProvider) -> AdministrationConfigurationEdit? {
        if isSwitch { return .bool(text == "true") }
        return switch self {
        case .h264, .h265, .muxingQueue, .throttleDelay, .segmentKeep: .integer(clampedNumber(text))
        case .threads, .maximumWidth, .embyHardwareAcceleration: Int(text).map(AdministrationConfigurationEdit.integer)
        case .downmixBoost: .decimal(Self.clampedDownmix(text, for: provider))
        case .vppBrightness, .vppContrast, .toneDesaturation, .tonePeak, .toneParameter:
            clampedDecimal(text).map(AdministrationConfigurationEdit.decimal)
        case .preset, .deinterlace, .hardwareAcceleration, .vaapiDevice, .qsvDevice, .transcodingTempPath, .fallbackFontPath,
             .toneAlgorithm, .toneMode, .toneRange, .stereoDownmix, .hlsAudioSeek: .string(text)
        default: nil
        }
    }
}

struct AdministrationEncodingConfiguration: Sendable {
    fileprivate let accountID: String
    fileprivate let provider: AdministrationEncodingProvider
    fileprivate let baseline: [AdministrationEncodingField: Data]

    init(accountID: String, values: [String: Any], provider: AdministrationEncodingProvider = .jellyfin) throws {
        self.accountID = accountID
        self.provider = provider
        baseline = try AdministrationConfigurationDocument.fragments(provider.fields, in: values)
    }

    func text(_ field: AdministrationEncodingField) -> String {
        let decoder = JSONDecoder()
        if field == .hardwareAcceleration {
            let defaultMode = AdministrationJellyfinHardwareMode.none.rawValue
            guard let data = baseline[field] else { return defaultMode }
            do {
                guard let type = try decoder.decode(String?.self, from: data) else { return defaultMode }
                return type.isEmpty ? defaultMode : type
            } catch {
                return ""
            }
        }
        if field == .embyHardwareAcceleration {
            guard let data = baseline[field] else { return "0" }
            do { return String(try decoder.decode(Int?.self, from: data) ?? 0) }
            catch { return "" }
        }
        if field == .maximumWidth {
            guard let data = baseline[field] else { return "0" }
            if let width = try? decoder.decode(Int.self, from: data) { return String(width) }
            let number = try? decoder.decode(Double.self, from: data)
            return String(number.flatMap { Int(exactly: $0.rounded(.towardZero)) } ?? 0)
        }
        guard let data = baseline[field] else { return field.isSwitch ? "false" : "" }
        if field.isSwitch {
            return String((try? decoder.decode(Bool.self, from: data)) ?? false)
        }
        if let text = try? decoder.decode(String.self, from: data) { return text }
        if let number = try? decoder.decode(Int.self, from: data) { return String(number) }
        if let number = try? decoder.decode(Double.self, from: data) { return String(number) }
        return ""
    }

    var embyHardwareMode: AdministrationEmbyHardwareMode? {
        Int(text(.embyHardwareAcceleration)).flatMap(AdministrationEmbyHardwareMode.init(rawValue:))
    }

    func embyCodecDraft(catalogue: [AdministrationEmbyHardwareCodec]) throws -> AdministrationEmbyCodecDraft {
        let data = baseline[.embyCodecConfigurations]
        let preferences = try data.map { try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
        return try AdministrationEmbyCodecDraft(catalogue: catalogue, saved: preferences)
    }

    var hardwareCodecs: [String]? {
        guard let data = baseline[.hardwareDecodingCodecs] else { return [] }
        do {
            return try JSONDecoder().decode([String]?.self, from: data) ?? []
        } catch {
            return nil
        }
    }

    var supportsHlsAudioSeek: Bool {
        guard provider == .jellyfin, let advertised = baseline[.hlsAudioSeek] else { return false }
        return (try? JSONDecoder().decode(String.self, from: advertised)) != nil
    }

    fileprivate func acceptsModeEdits(_ edits: [AdministrationEncodingField: AdministrationConfigurationEdit],
                                      selecting acceleration: AdministrationConfigurationEdit?) -> Bool {
        guard !edits.isEmpty else { return true }
        let proposedType: String
        if case .string(let selected)? = acceleration {
            proposedType = selected
        } else {
            proposedType = text(.hardwareAcceleration)
        }
        guard let mode = AdministrationJellyfinHardwareMode(rawValue: proposedType),
              edits.keys.allSatisfy(mode.modeDependentFields.contains) else { return false }
        if case .strings(let proposed)? = edits[.hardwareDecodingCodecs] {
            guard let hardwareCodecs else { return false }
            return proposed == mode.projectedCodecs(original: hardwareCodecs, draft: proposed)
        }
        return true
    }
}

enum AdministrationEmbyHardwareMode: Int, CaseIterable, Sendable {
    case off = 0
    case automatic = 1
    case advanced = 2

    var title: LocalizedStringResource {
        switch self {
        case .off: LocalizedStringResource("Off")
        case .automatic: LocalizedStringResource("Automatic")
        case .advanced: LocalizedStringResource("Advanced")
        }
    }
}

enum AdministrationEmbyHardwareError: Error {
    case premiereRequired(AdministrationEmbyHardwareMode)
}

struct AdministrationEmbyToneMappingCapabilities: Sendable, Decodable {
    let software: Bool
    let hardware: Bool
    let requiresPremiere: Bool

    static let unavailable = Self(software: false, hardware: false, requiresPremiere: false)

    private enum Envelope: String, CodingKey { case object = "Object" }

    private enum Options: String, CodingKey {
        case visibility = "OptionsVisibility"
        case requiresPremiere = "FeatureRequiresPremiere"
    }

    private enum Visibility: String, CodingKey {
        case software = "IsSoftwareToneMappingAvailable"
        case hardware = "IsAnyHardwareToneMappingAvailable"
    }

    private init(software: Bool, hardware: Bool, requiresPremiere: Bool) {
        self.software = software
        self.hardware = hardware
        self.requiresPremiere = requiresPremiere
    }

    init(from decoder: any Decoder) throws {
        let envelope = try decoder.container(keyedBy: Envelope.self)
        let options = try envelope.nestedContainer(keyedBy: Options.self, forKey: .object)
        let visibility = try options.nestedContainer(keyedBy: Visibility.self, forKey: .visibility)
        software = try visibility.decodeIfPresent(Bool.self, forKey: .software) ?? false
        hardware = try visibility.decodeIfPresent(Bool.self, forKey: .hardware) ?? false
        requiresPremiere = try options.decodeIfPresent(Bool.self, forKey: .requiresPremiere) ?? false
    }

    fileprivate func supports(_ field: AdministrationEncodingField) -> Bool {
        switch field {
        case .embySoftwareToneMapping: software
        case .embyHardwareToneMapping: hardware
        default: false
        }
    }
}

enum AdministrationEmbyToneMappingError: Error {
    case premiereRequired(Set<AdministrationEncodingField>)
}

extension ServerAdministrationClient {
    private static let encodingPath = ["System", "Configuration", "encoding"]

    func embyHardwareRequiresPremiere(isCurrent: @escaping CurrentScope = { true }) async throws -> Bool {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        struct HardwareStatus: Decodable {
            let requiresPremiere: Bool?
            enum CodingKeys: String, CodingKey { case requiresPremiere = "HardwareAccelerationRequiresPremiere" }
        }
        let data = try await administrationRequest(path: ["System", "Info"], isCurrent: isCurrent)
        return try JSONDecoder().decode(HardwareStatus.self, from: data).requiresPremiere == true
    }

    func embyHardwareCodecCatalogue(isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationEmbyHardwareCodec] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["Encoding", "CodecInformation", "Video"], isCurrent: isCurrent)
        return try JSONDecoder().decode([AdministrationEmbyHardwareCodec].self, from: data)
    }

    private func plannedEmbyHardwareCodecs(_ edit: AdministrationConfigurationEdit?,
                                           from original: AdministrationEncodingConfiguration,
                                           acknowledged: AdministrationEmbyHardwareMode?,
                                           isCurrent: @escaping CurrentScope) async throws -> AdministrationEmbyCodecPlan? {
        guard case .integer(let rawMode)? = edit, let mode = AdministrationEmbyHardwareMode(rawValue: rawMode),
              mode != original.embyHardwareMode else { return nil }
        let previous = original.embyHardwareMode ?? .off
        if previous == .off, mode != .off, try await embyHardwareRequiresPremiere(isCurrent: isCurrent) {
            let active = try await embyToneMappingPremiereIsActive(isCurrent: isCurrent)
            guard active || acknowledged == mode else { throw AdministrationEmbyHardwareError.premiereRequired(mode) }
        }
        guard mode == .advanced else { return .clear }
        return .seed(try await embyHardwareCodecCatalogue(isCurrent: isCurrent))
    }

    func embyToneMappingCapabilities(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyToneMappingCapabilities {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        do {
            let data = try await administrationRequest(path: ["Encoding", "FullToneMapOptions"], isCurrent: isCurrent)
            return (try? JSONDecoder().decode(AdministrationEmbyToneMappingCapabilities.self, from: data)) ?? .unavailable
        } catch MediaServerError.http(404) {
            return .unavailable
        }
    }

    func embyToneMappingPremiereIsActive(isCurrent: @escaping CurrentScope = { true }) async throws -> Bool {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        struct Entitlement: Decodable {
            let active: Bool?
            enum CodingKeys: String, CodingKey { case active = "IsMBSupporter" }
        }
        let data = try await administrationRequest(path: ["Plugins", "SecurityInfo"], isCurrent: isCurrent, cacheControl: "no-store")
        return try JSONDecoder().decode(Entitlement.self, from: data).active == true
    }

    func encodingConfiguration(for provider: AdministrationEncodingProvider = .jellyfin,
                               isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEncodingConfiguration {
        guard AdministrationEncodingProvider(providerKind) == provider else { throw AdministrationConfigurationError.unsupported }
        let values = try await readAdministrationConfiguration(Self.encodingPath, isCurrent: isCurrent)
        return try AdministrationEncodingConfiguration(accountID: currentAccountID, values: values, provider: provider)
    }

    func saveEncodingConfiguration(_ edits: [AdministrationEncodingField: AdministrationConfigurationEdit],
                                   from original: AdministrationEncodingConfiguration,
                                   for provider: AdministrationEncodingProvider = .jellyfin,
                                   embyPremiereAcknowledged: Set<AdministrationEncodingField> = [],
                                   embyHardwarePremiereAcknowledged: AdministrationEmbyHardwareMode? = nil,
                                   embyCodecEdits: [AdministrationEmbyCodecEdit] = [],
                                   isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEncodingConfiguration {
        guard AdministrationEncodingProvider(providerKind) == provider else { throw AdministrationConfigurationError.unsupported }
        guard original.provider == provider, original.accountID == currentAccountID,
              !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard edits.allSatisfy({ provider.fields.contains($0.key) && $0.key.accepts($0.value) }) else {
            throw AdministrationConfigurationError.unsupported
        }
        let changesHlsAudioSeek = edits[.hlsAudioSeek] != nil
        guard !changesHlsAudioSeek || original.supportsHlsAudioSeek else { throw AdministrationConfigurationError.unsupported }
        if !embyCodecEdits.isEmpty {
            let mode: AdministrationEmbyHardwareMode?
            if case .integer(let raw)? = edits[.embyHardwareAcceleration] { mode = AdministrationEmbyHardwareMode(rawValue: raw) }
            else { mode = original.embyHardwareMode }
            guard provider == .emby, mode == .advanced else { throw AdministrationConfigurationError.unsupported }
        }
        guard !edits.isEmpty || !embyCodecEdits.isEmpty else { return original }
        let acceleration = edits[.hardwareAcceleration]
        let modeEdits = edits.filter { AdministrationJellyfinHardwareMode.dependentFields.contains($0.key) }
        guard original.acceptsModeEdits(modeEdits, selecting: acceleration) else {
            throw AdministrationConfigurationError.unsupported
        }
        let embyToneEdits = edits.filter { AdministrationEncodingField.embyToneMapping.contains($0.key) }
        if !embyToneEdits.isEmpty {
            let capabilities = try await embyToneMappingCapabilities(isCurrent: isCurrent)
            guard embyToneEdits.keys.allSatisfy(capabilities.supports) else { throw AdministrationConfigurationError.changed }
            if capabilities.requiresPremiere {
                let enabling: Set<AdministrationEncodingField> = Set(embyToneEdits.compactMap { field, edit in
                    if case .bool(true) = edit, original.text(field) != "true" { return field }
                    return nil
                })
                if !enabling.isEmpty {
                    let active = try await embyToneMappingPremiereIsActive(isCurrent: isCurrent)
                    let unacknowledged = enabling.subtracting(embyPremiereAcknowledged)
                    guard active || unacknowledged.isEmpty else {
                        throw AdministrationEmbyToneMappingError.premiereRequired(unacknowledged)
                    }
                }
            }
        }
        let modePlan = try await plannedEmbyHardwareCodecs(edits[.embyHardwareAcceleration], from: original,
                                                           acknowledged: embyHardwarePremiereAcknowledged, isCurrent: isCurrent)
        var codecPlan = modePlan
        if codecPlan == nil, !embyCodecEdits.isEmpty {
            codecPlan = .seed(try await embyHardwareCodecCatalogue(isCurrent: isCurrent))
        }
        for field in AdministrationEncodingField.folderPaths {
            if case .string(let path)? = edits[field], !path.isEmpty {
                try await validateLibraryFolder(path, writable: field.needsWritableFolder, isCurrent: isCurrent)
            }
        }
        var values = try await readAdministrationConfiguration(Self.encodingPath, isCurrent: isCurrent)
        if changesHlsAudioSeek, !(values[AdministrationEncodingField.hlsAudioSeek.rawValue] is String) {
            throw AdministrationConfigurationError.changed
        }
        if !modeEdits.isEmpty, acceleration == nil {
            let current = try AdministrationConfigurationDocument.fragments([AdministrationEncodingField.hardwareAcceleration], in: values)
            guard current[.hardwareAcceleration] == original.baseline[.hardwareAcceleration] else {
                throw AdministrationConfigurationError.changed
            }
        }
        var codecsChanged = false
        if let codecPlan {
            let coupled: [AdministrationEncodingField] = [.embyHardwareAcceleration, .embyCodecConfigurations]
            let current = try AdministrationConfigurationDocument.fragments(coupled, in: values)
            guard coupled.allSatisfy({ current[$0] == original.baseline[$0] }) else { throw AdministrationConfigurationError.changed }
            let key = AdministrationEncodingField.embyCodecConfigurations.rawValue
            switch codecPlan {
            case .clear:
                values[key] = []
                codecsChanged = true
            case .seed(let catalogue):
                var draft = try AdministrationEmbyCodecDraft(catalogue: catalogue, saved: values[key])
                let before = draft.rows
                try draft.apply(embyCodecEdits)
                if modePlan != nil || draft.rows != before {
                    values[key] = draft.records
                    codecsChanged = true
                }
            }
        }
        if try AdministrationConfigurationDocument.merge(edits, baseline: original.baseline, into: &values) || codecsChanged {
            try await postAdministrationConfiguration(values, to: Self.encodingPath, isCurrent: isCurrent)
        }
        return try AdministrationEncodingConfiguration(accountID: currentAccountID, values: values, provider: provider)
    }
}

struct AdministrationEncodingSettingsView: View {
    private typealias Field = AdministrationEncodingField

    private enum Issue {
        case permission, changed, load, save

        init(_ error: any Error, saving: Bool) {
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else { self = saving ? .save : .load }
        }

        var title: LocalizedStringResource {
            switch self {
            case .permission: LocalizedStringResource("Administrator Access Required")
            case .changed: LocalizedStringResource("Transcoding Settings Changed on the Server")
            case .load: LocalizedStringResource("Could not load transcoding settings")
            case .save: LocalizedStringResource("Couldn’t Save Transcoding Settings")
            }
        }
    }

    private enum DiscardAction { case back, revert, reload }

    private enum PremierePrompt {
        case enable(Field)
        case hardwareMode(AdministrationEmbyHardwareMode)
        case save(Set<Field>)
    }

    private struct FolderChoice: Identifiable {
        let id = UUID()
        let field: Field
    }

    let client: ServerAdministrationClient
    let provider: AdministrationEncodingProvider
    let isCurrent: ServerAdministrationClient.CurrentScope

    @Environment(\.dismiss) private var dismiss
    @State private var original: AdministrationEncodingConfiguration?
    @State private var draft: [Field: String] = [:]
    @State private var draftHardwareCodecs: [String] = []
    @State private var issue: Issue?
    @State private var saved = false
    @State private var saving: Task<Void, Never>?
    @State private var revision = 0
    @State private var discard: DiscardAction?
    @State private var browsingPath: FolderChoice?
    @State private var embyToneMapping = AdministrationEmbyToneMappingCapabilities.unavailable
    @State private var checkingPremiere: Task<Void, Never>?
    @State private var premierePrompt: PremierePrompt?
    @State private var embyPremiereAcknowledged: Set<Field> = []
    @State private var embyHardwarePremiereRequired: Bool?
    @State private var embyHardwarePremiereAcknowledged: AdministrationEmbyHardwareMode?
    @State private var embyCodecCatalogue: [AdministrationEmbyHardwareCodec]?
    @State private var embyCodecEdits: [AdministrationEmbyCodecEdit] = []

    private var embyCodecScope: Int? {
        guard provider == .emby, original != nil, embyHardwarePremiereRequired != nil,
              draft[.embyHardwareAcceleration] == String(AdministrationEmbyHardwareMode.advanced.rawValue) else { return nil }
        return revision
    }

    private var embyCodecEditsForSave: [AdministrationEmbyCodecEdit] {
        embyCodecScope == nil ? [] : embyCodecEdits
    }

    private var hasChanges: Bool { !edits.isEmpty || !embyCodecEditsForSave.isEmpty }

    private var edits: [Field: AdministrationConfigurationEdit] {
        guard let original else { return [:] }
        let availableFields = hardwareMode?.modeDependentFields ?? []
        var changes = draft.reduce(into: [Field: AdministrationConfigurationEdit]()) { edits, entry in
            if AdministrationJellyfinHardwareMode.dependentFields.contains(entry.key), !availableFields.contains(entry.key) {
                return
            }
            if entry.value != original.text(entry.key), let edit = entry.key.edit(for: entry.value, provider: provider) {
                edits[entry.key] = edit
            }
        }
        if let hardwareMode, availableFields.contains(.hardwareDecodingCodecs), let originalCodecs = original.hardwareCodecs {
            let projected = hardwareMode.projectedCodecs(original: originalCodecs, draft: draftHardwareCodecs)
            if projected != originalCodecs { changes[.hardwareDecodingCodecs] = .strings(projected) }
        }
        return changes
    }

    private var hardwareMode: AdministrationJellyfinHardwareMode? {
        guard provider == .jellyfin, let selected = draft[.hardwareAcceleration] else { return nil }
        return AdministrationJellyfinHardwareMode(rawValue: selected)
    }

    var body: some View {
        Form {
            if isCurrent() {
                if let issue {
                    Section {
                        Label { Text(issue.title) } icon: { Image(systemName: issue == .permission ? "lock" : "exclamationmark.circle") }
                        if original == nil {
                            Button("Retry", action: reload)
                        } else if issue == .changed {
                            Button("Reload Settings") { discard = .reload }
                        }
                    }
                }
                if saved && !hasChanges { Label("Transcoding Settings Saved", systemImage: "checkmark.circle") }
                if original != nil {
                    Group {
                        switch provider {
                        case .jellyfin:
                            jellyfinHardwareControls
                            Section("Encoding") { jellyfinControls }
                            jellyfinToneMappingControls
                            Section("Audio") { jellyfinAudioControls }
                            Section("Paths") { jellyfinPathControls }
                            Section("Streaming") { jellyfinStreamingControls }
                        case .emby:
                            embyHardwareControls
                            if let rows = embyCodecRows {
                                AdministrationEmbyCodecControls(rows: rows, stage: stageEmbyCodec)
                            }
                            Section { embyControls }
                            embyToneMappingControls
                        }
                    }
                    .disabled(saving != nil)
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .navigationTitle("Transcoding")
        .navigationBarBackButtonHidden(hasChanges)
        .toolbar {
            if original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!hasChanges || saving != nil || checkingPremiere != nil || !isCurrent())
                        .accessibilityIdentifier("\(provider.accessibilityPrefix).save")
                }
            }
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.backward") { discard = .back }
                        .disabled(saving != nil)
                }
                ToolbarItem(placement: discardPlacement) {
                    Button("Discard Changes", role: .destructive) { discard = .revert }
                        .disabled(saving != nil)
                }
            }
        }
        .confirmationDialog("Discard Transcoding Settings Changes?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), titleVisibility: .visible) {
            let action = discard
            Button("Discard Changes", role: .destructive) {
                switch action {
                case .back: dismiss()
                case .reload: reload()
                case .revert:
                    if let original { present(original) }
                    saved = false
                case nil: break
                }
            }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Emby Premiere required", isPresented: Binding(
            get: { premierePrompt != nil }, set: { if !$0 { premierePrompt = nil } }
        )) {
            let prompt = premierePrompt
            Button("Cancel", role: .cancel) {}
            Button("Save anyway") {
                guard let prompt, isCurrent() else { return }
                applyPremiereChoice(prompt, acknowledged: true)
            }
        } message: {
            Text("This needs an active Emby Premiere subscription. Emby keeps the setting but won't use it until Premiere is active.")
        }
        .sheet(item: $browsingPath) { choice in
            if isCurrent() {
                let field = choice.field
                let path = draft[field, default: ""]
                AdministrationServerPathPicker(client: client, path: path.isEmpty ? nil : path,
                                               selection: .folder(writable: field.needsWritableFolder), isCurrent: isCurrent) { selected in
                    guard browsingPath?.id == choice.id, isCurrent() else { return }
                    draft[field] = selected
                    browsingPath = nil
                }
            }
        }
        .task(id: revision) { await load() }
        .task(id: embyCodecScope) { await loadEmbyCodecCatalogue(for: embyCodecScope) }
        .onDisappear {
            saving?.cancel()
            checkingPremiere?.cancel()
        }
    }

    private var discardPlacement: ToolbarItemPlacement {
        #if os(tvOS)
        .automatic
        #else
        .secondaryAction
        #endif
    }

    @ViewBuilder private var jellyfinHardwareControls: some View {
        let fields = hardwareMode?.fields ?? []
        Section("Hardware Acceleration") {
            selection(.hardwareAcceleration, LocalizedStringResource("Hardware acceleration"))
            if let hardwareMode, hardwareMode != .none {
                Text("Hardware acceleration can be unstable on some systems. Keep the operating system and video drivers up to date, and set this back to None if video stops playing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if fields.contains(.vaapiDevice) {
                    hardwareDevice(.vaapiDevice, LocalizedStringResource("VA-API device"), placeholder: "/dev/dri/renderD128")
                }
                if fields.contains(.qsvDevice) {
                    hardwareDevice(.qsvDevice, LocalizedStringResource("QSV device"))
                }
                if fields.contains(.hardwareDecodingCodecs) {
                    if original?.hardwareCodecs != nil {
                        #if os(tvOS)
                        Text("Enable hardware decoding for")
                        hardwareCodecToggles(hardwareMode)
                        #else
                        DisclosureGroup {
                            hardwareCodecToggles(hardwareMode)
                        } label: {
                            Text("Enable hardware decoding for")
                                .accessibilityIdentifier("admin.encoding.codecs")
                        }
                        .id(hardwareMode)
                        #endif
                    } else {
                        Text("Couldn’t Read Hardware Decoding Settings")
                            .foregroundStyle(.secondary)
                    }
                }
                if fields.contains(.hevc10Bit) { toggle(.hevc10Bit, LocalizedStringResource("10-bit HEVC decoding")) }
                if fields.contains(.vp910Bit) { toggle(.vp910Bit, LocalizedStringResource("10-bit VP9 decoding")) }
                if fields.contains(.hevcRext10Bit) { toggle(.hevcRext10Bit, LocalizedStringResource("HEVC RExt 8/10-bit decoding")) }
                if fields.contains(.hevcRext12Bit) { toggle(.hevcRext12Bit, LocalizedStringResource("HEVC RExt 12-bit decoding")) }
                if fields.contains(.enhancedNvdec) { toggle(.enhancedNvdec, LocalizedStringResource("Enable enhanced NVDEC decoder")) }
                if fields.contains(.preferNativeDecoder) {
                    toggle(.preferNativeDecoder, LocalizedStringResource("Prefer system native hardware decoder"))
                }
            }
        }
        if fields.contains(.hardwareEncoding) {
            Section("Hardware encoding") {
                toggle(.hardwareEncoding, LocalizedStringResource("Enable hardware encoding"))
                if fields.contains(.h264LowPower) { toggle(.h264LowPower, LocalizedStringResource("Enable Intel low-power H.264 encoder")) }
                if fields.contains(.hevcLowPower) { toggle(.hevcLowPower, LocalizedStringResource("Enable Intel low-power HEVC encoder")) }
            }
        }
    }

    private func hardwareDevice(_ field: Field, _ title: LocalizedStringResource, placeholder: String? = nil) -> some View {
        TextField(text: binding(field), prompt: placeholder.map { Text(verbatim: $0) }) { Text(title) }
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #endif
            .accessibilityIdentifier(identifier(field))
    }

    private func hardwareCodecToggles(_ mode: AdministrationJellyfinHardwareMode) -> some View {
        ForEach(mode.codecs, id: \.self) { codec in
            Toggle(isOn: Binding(
                get: { draftHardwareCodecs.contains(codec.rawValue) },
                set: { enabled in
                    if enabled {
                        if !draftHardwareCodecs.contains(codec.rawValue) { draftHardwareCodecs.append(codec.rawValue) }
                    } else {
                        draftHardwareCodecs.removeAll { $0 == codec.rawValue }
                    }
                }
            )) {
                Text(verbatim: codec.title)
            }
            .accessibilityIdentifier("admin.encoding.codec.\(codec.rawValue)")
        }
    }

    @ViewBuilder private var jellyfinControls: some View {
        toggle(.hevc, LocalizedStringResource("Allow HEVC encoding"))
        toggle(.av1, LocalizedStringResource("Allow AV1 encoding"))
        selection(.preset, LocalizedStringResource("Encoder preset"))
        number(.h265, LocalizedStringResource("H.265 (HEVC) encoding CRF"))
        number(.h264, LocalizedStringResource("H.264 encoding CRF"))
        withHelp(LocalizedStringResource("The most threads a transcode can use. Fewer threads lower CPU use but may be too slow for smooth playback.")) {
            selection(.threads, LocalizedStringResource("Encoding threads"))
        }
        selection(.deinterlace, LocalizedStringResource("Deinterlace method"))
        toggle(.doubleRate, LocalizedStringResource("Double the frame rate when deinterlacing"))
    }

    @ViewBuilder private var jellyfinToneMappingControls: some View {
        if let fields = hardwareMode?.toneMappingFields, !fields.isEmpty {
            Section("Tone Mapping") {
                if fields.contains(.vppToneMapping) {
                    toggle(.vppToneMapping, LocalizedStringResource("Enable VPP tone mapping"))
                    number(.vppBrightness, LocalizedStringResource("VPP tone mapping brightness"))
                    number(.vppContrast, LocalizedStringResource("VPP tone mapping contrast"))
                }
                if fields.contains(.videoToolboxToneMapping) {
                    toggle(.videoToolboxToneMapping, LocalizedStringResource("Enable VideoToolbox tone mapping"))
                }
                if fields.contains(.toneMapping) {
                    toggle(.toneMapping, LocalizedStringResource("Enable tone mapping"))
                }
                selection(.toneAlgorithm, LocalizedStringResource("Tone mapping algorithm"))
                if fields.contains(.toneMode) {
                    selection(.toneMode, LocalizedStringResource("Tone mapping mode"))
                }
                selection(.toneRange, LocalizedStringResource("Tone mapping range"))
                number(.toneDesaturation, LocalizedStringResource("Tone mapping desaturation"))
                number(.tonePeak, LocalizedStringResource("Tone mapping peak"))
                number(.toneParameter, LocalizedStringResource("Tone mapping parameter"))
            }
        }
    }

    @ViewBuilder private var jellyfinAudioControls: some View {
        toggle(.audioVbr, LocalizedStringResource("Enable audio VBR encoding"))
        number(.downmixBoost, LocalizedStringResource("Audio downmix boost"))
        selection(.stereoDownmix, LocalizedStringResource("Stereo downmix algorithm"))
        if original?.supportsHlsAudioSeek == true {
            withHelp(LocalizedStringResource("How the server handles audio when you seek in an HLS stream.")) {
                selection(.hlsAudioSeek, LocalizedStringResource("Audio seek strategy"))
            }
        }
        number(.muxingQueue, LocalizedStringResource("Max muxing queue size"))
    }

    @ViewBuilder private var jellyfinPathControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FFmpeg path")
            let path = draft[.encoderAppPath, default: ""]
            Text(verbatim: path.isEmpty ? "—" : path)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(identifier(.encoderAppPath))
        }
        folderPath(.transcodingTempPath, LocalizedStringResource("Transcoding temp path"))
        folderPath(.fallbackFontPath, LocalizedStringResource("Fallback font path"))
        toggle(.enableFallbackFont, LocalizedStringResource("Enable fallback font"))
    }

    private func folderPath(_ field: Field, _ title: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            HStack {
                TextField(text: binding(field)) { Text("Server Folder Path") }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel(Text(title))
                    .accessibilityIdentifier(identifier(field))
                Button("Browse", systemImage: "folder") { browsingPath = FolderChoice(field: field) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityHint(Text(title))
                    .accessibilityIdentifier("\(provider.accessibilityPrefix).browse.\(field.rawValue)")
            }
        }
    }

    @ViewBuilder private var jellyfinStreamingControls: some View {
        toggle(.subtitleExtraction, LocalizedStringResource("Allow subtitle extraction on the fly"))
        toggle(.throttle, LocalizedStringResource("Throttle buffering"))
        toggle(.segmentDeletion, LocalizedStringResource("Allow segment deletion"))
        number(.throttleDelay, LocalizedStringResource("Throttle delay (seconds)"))
        number(.segmentKeep, LocalizedStringResource("Segment keep (seconds)"))
    }

    @ViewBuilder private var embyHardwareControls: some View {
        if embyHardwarePremiereRequired != nil {
            let selected = draft[.embyHardwareAcceleration, default: "0"]
            let selection = Binding(get: { draft[.embyHardwareAcceleration, default: "0"] }, set: stageEmbyHardwareMode)
            Section {
                Picker("Hardware acceleration", selection: selection) {
                    ForEach(AdministrationEmbyHardwareMode.allCases, id: \.rawValue) { mode in
                        Text(mode.title).tag(String(mode.rawValue))
                    }
                    if Int(selected).flatMap(AdministrationEmbyHardwareMode.init(rawValue:)) == nil {
                        Text("Select").tag(selected).disabled(true)
                    }
                }
                .disabled(checkingPremiere != nil)
                .accessibilityIdentifier(identifier(.embyHardwareAcceleration))
            } header: {
                Text("Hardware Acceleration")
            } footer: {
                if original?.embyHardwareMode == .advanced, selected != String(AdministrationEmbyHardwareMode.advanced.rawValue) {
                    Text("Saving Off or Automatic clears Advanced hardware codec preferences.")
                }
            }
        }
    }

    private var embyCodecRows: [AdministrationEmbyCodecRow]? {
        guard embyCodecScope != nil, let original, let embyCodecCatalogue else { return nil }
        do {
            var settings = try original.embyCodecDraft(catalogue: embyCodecCatalogue)
            try settings.apply(embyCodecEdits)
            return settings.rows
        } catch {
            return nil
        }
    }

    private func stageEmbyCodec(_ edit: AdministrationEmbyCodecEdit) {
        guard embyCodecScope != nil, saving == nil, isCurrent(),
              let original, let embyCodecCatalogue else { return }
        do {
            var settings = try original.embyCodecDraft(catalogue: embyCodecCatalogue)
            let before = settings.rows
            let proposed = embyCodecEdits + [edit]
            try settings.apply(proposed)
            embyCodecEdits = settings.rows == before ? [] : proposed
        } catch {
            return
        }
    }

    private func loadEmbyCodecCatalogue(for scope: Int?) async {
        guard let scope else {
            embyCodecCatalogue = nil
            return
        }
        do {
            let catalogue = try await optionalEmbyCapability {
                try await client.embyHardwareCodecCatalogue(isCurrent: isCurrent)
            }
            guard !Task.isCancelled, embyCodecScope == scope, isCurrent() else { return }
            embyCodecCatalogue = catalogue
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, embyCodecScope == scope, isCurrent() else { return }
            report(error, saving: false)
        }
    }

    @ViewBuilder private var embyControls: some View {
        withHelp(LocalizedStringResource("Where the transcoder keeps its working files. Leave it empty to use the server's data folder.")) {
            folderPath(.transcodingTempPath, LocalizedStringResource("Transcoding temp path"))
        }
        withHelp(LocalizedStringResource("Slows transcoding down once enough is buffered, to lower CPU use.")) {
            toggle(.throttle, LocalizedStringResource("Throttle buffering"))
        }
        withHelp(LocalizedStringResource("Raises the volume when audio is downmixed. 1 keeps the original volume.")) {
            number(.downmixBoost, LocalizedStringResource("Audio downmix boost"))
        }
        toggle(.subtitleExtraction, LocalizedStringResource("Allow subtitle extraction on the fly"))
        toggle(.fontExtraction, LocalizedStringResource("Allow font extraction on the fly"))
        toggle(.embyHevc, LocalizedStringResource("Allow HEVC encoding"))
        withHelp(LocalizedStringResource("A limit on every transcode, whatever quality the app asks for.")) {
            selection(.maximumWidth, LocalizedStringResource("Max transcoding resolution"))
        }
    }

    @ViewBuilder private var embyToneMappingControls: some View {
        if embyToneMapping.software || embyToneMapping.hardware {
            Section {
                if embyToneMapping.software {
                    embyToneMappingToggle(.embySoftwareToneMapping, "Tone mapping in software transcodes")
                }
                if embyToneMapping.hardware {
                    embyToneMappingToggle(.embyHardwareToneMapping, "Tone mapping in hardware transcodes")
                }
            } header: {
                Text("Tone Mapping")
            } footer: {
                Text("Keeps HDR video from looking dim and washed out when it's transcoded.")
            }
        }
    }

    private func embyToneMappingToggle(_ field: Field, _ title: LocalizedStringResource) -> some View {
        Toggle(isOn: Binding(get: { draft[field] == "true" }, set: { stageEmbyToneMapping(field, enabled: $0) })) {
            Text(title)
        }
        .disabled(checkingPremiere != nil)
        .accessibilityIdentifier(identifier(field))
    }

    private func stageEmbyToneMapping(_ field: Field, enabled: Bool) {
        guard checkingPremiere == nil, premierePrompt == nil, isCurrent(), embyToneMapping.supports(field) else { return }
        if !enabled || !embyToneMapping.requiresPremiere {
            draft[field] = String(enabled)
            if !enabled { embyPremiereAcknowledged.remove(field) }
            return
        }
        checkPremiere(.enable(field))
    }

    private func stageEmbyHardwareMode(_ selected: String) {
        guard checkingPremiere == nil, premierePrompt == nil, isCurrent(),
              let embyHardwarePremiereRequired, let raw = Int(selected), let mode = AdministrationEmbyHardwareMode(rawValue: raw) else { return }
        let previous = Int(draft[.embyHardwareAcceleration, default: "0"]).flatMap(AdministrationEmbyHardwareMode.init(rawValue:))
        guard previous != mode else { return }
        if embyHardwarePremiereRequired, (previous ?? .off) == .off, mode != .off {
            checkPremiere(.hardwareMode(mode))
        } else {
            applyPremiereChoice(.hardwareMode(mode), acknowledged: false)
        }
    }

    private func checkPremiere(_ prompt: PremierePrompt) {
        checkingPremiere = Task {
            defer { checkingPremiere = nil }
            do {
                let active = try await client.embyToneMappingPremiereIsActive(isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                if active { applyPremiereChoice(prompt, acknowledged: false) }
                else { premierePrompt = prompt }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                report(error, saving: true)
            }
        }
    }

    private func applyPremiereChoice(_ prompt: PremierePrompt, acknowledged: Bool) {
        switch prompt {
        case .enable(let field):
            draft[field] = "true"
            if acknowledged { embyPremiereAcknowledged.insert(field) }
        case .hardwareMode(let mode):
            draft[.embyHardwareAcceleration] = String(mode.rawValue)
            embyHardwarePremiereAcknowledged = acknowledged ? mode : nil
        case .save(let fields):
            if acknowledged { embyPremiereAcknowledged.formUnion(fields) }
        }
    }

    private func withHelp<Control: View>(_ help: LocalizedStringResource, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            control()
            Text(help).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func identifier(_ field: Field) -> String { "\(provider.accessibilityPrefix).field.\(field.rawValue)" }

    private func toggle(_ field: Field, _ title: LocalizedStringResource) -> some View {
        Toggle(isOn: Binding(get: { draft[field] == "true" }, set: { draft[field] = String($0) })) {
            Text(title)
        }
        .accessibilityIdentifier(identifier(field))
    }

    private func number(_ field: Field, _ title: LocalizedStringResource) -> some View {
        TextField(text: binding(field), prompt: Text(verbatim: String(field.suggestedNumber(for: provider)))) {
            Text(title)
        }
        #if os(iOS)
        .keyboardType(field.decimalBounds == nil ? .numberPad : .decimalPad)
        #endif
        .accessibilityIdentifier(identifier(field))
    }

    private func selection(_ field: Field, _ title: LocalizedStringResource) -> some View {
        let current = draft[field, default: ""]
        return Picker(selection: binding(field)) {
            ForEach(field.choices, id: \.self) { choice in
                choiceCaption(field, choice).tag(choice)
            }
            if !field.choices.contains(current) {
                if current.isEmpty {
                    Text("Select").tag(current).disabled(true)
                } else {
                    Text(verbatim: current).tag(current)
                }
            }
        } label: {
            Text(title)
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif
        .accessibilityIdentifier(identifier(field))
    }

    @ViewBuilder private func choiceCaption(_ field: Field, _ token: String) -> some View {
        switch (field, token) {
        case (.preset, "auto"), (.threads, "-1"), (.toneMode, "auto"), (.toneRange, "auto"): Text("Auto")
        case (.threads, "0"), (.toneMode, "max"): Text("Max")
        case (.deinterlace, "yadif"): Text(verbatim: "YADIF")
        case (.deinterlace, "bwdif"): Text(verbatim: "BWDIF")
        case (.maximumWidth, "0"): Text("No limit")
        case (.maximumWidth, "3840"): Text(verbatim: "4K")
        case (.maximumWidth, "1920"): Text(verbatim: "1080p")
        case (.maximumWidth, "1280"): Text(verbatim: "720p")
        case (.maximumWidth, "720"): Text(verbatim: "480p")
        case (.hardwareAcceleration, "none"), (.toneAlgorithm, "none"), (.stereoDownmix, "None"): Text("None")
        case (.hardwareAcceleration, _): Text(verbatim: AdministrationJellyfinHardwareMode(rawValue: token)?.title ?? token)
        case (.toneAlgorithm, "bt2390"): Text(verbatim: "BT.2390")
        case (.toneAlgorithm, _): Text(verbatim: token.capitalized)
        case (.toneMode, "lum"): Text(verbatim: "Luminance")
        case (.toneMode, _), (.toneRange, _): Text(verbatim: token.uppercased())
        case (.stereoDownmix, "NightmodeDialogue"): Text(verbatim: "Nightmode Dialogue")
        case (.stereoDownmix, "Rfc7845"): Text(verbatim: "RFC 7845")
        case (.stereoDownmix, "Ac4"): Text(verbatim: "AC-4")
        case (.hlsAudioSeek, "TrimCopiedAudio"): Text("Trim copied audio")
        case (.hlsAudioSeek, "TranscodeAudio"): Text("Transcode audio")
        default: Text(verbatim: token)
        }
    }

    private func binding(_ field: Field) -> Binding<String> {
        Binding(get: { draft[field, default: ""] }, set: { draft[field] = $0 })
    }

    private func present(_ configuration: AdministrationEncodingConfiguration) {
        draft = Dictionary(uniqueKeysWithValues: provider.fields.map { ($0, configuration.text($0)) })
        draftHardwareCodecs = configuration.hardwareCodecs ?? []
        original = configuration
        embyCodecEdits = []
        embyPremiereAcknowledged = []
        embyHardwarePremiereAcknowledged = nil
        premierePrompt = nil
        issue = nil
    }

    private func reload() {
        original = nil
        draft = [:]
        draftHardwareCodecs = []
        issue = nil
        saved = false
        embyToneMapping = .unavailable
        embyPremiereAcknowledged = []
        embyHardwarePremiereRequired = nil
        embyHardwarePremiereAcknowledged = nil
        embyCodecCatalogue = nil
        embyCodecEdits = []
        premierePrompt = nil
        revision += 1
    }

    private func load() async {
        guard original == nil, isCurrent() else { return }
        do {
            let loaded = try await client.encodingConfiguration(for: provider, isCurrent: isCurrent)
            if provider == .emby {
                embyToneMapping = try await optionalEmbyCapability {
                    try await client.embyToneMappingCapabilities(isCurrent: isCurrent)
                } ?? .unavailable
                embyHardwarePremiereRequired = try await optionalEmbyCapability {
                    try await client.embyHardwareRequiresPremiere(isCurrent: isCurrent)
                }
            }
            guard !Task.isCancelled, isCurrent() else { return }
            present(loaded)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error, saving: false)
        }
    }

    private func optionalEmbyCapability<Value: Sendable>(_ request: () async throws -> Value) async throws -> Value? {
        do { return try await request() }
        catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { throw error }
            return nil
        }
    }

    private func save() {
        let changes = edits
        let codecEdits = embyCodecEditsForSave
        guard let original, saving == nil, checkingPremiere == nil, premierePrompt == nil,
              !changes.isEmpty || !codecEdits.isEmpty, isCurrent() else { return }
        let acknowledged = embyPremiereAcknowledged
        let hardwareAcknowledged = embyHardwarePremiereAcknowledged
        issue = nil
        saved = false
        saving = Task {
            defer { saving = nil }
            do {
                let updated = try await client.saveEncodingConfiguration(changes, from: original,
                                                                          for: provider, embyPremiereAcknowledged: acknowledged,
                                                                          embyHardwarePremiereAcknowledged: hardwareAcknowledged,
                                                                          embyCodecEdits: codecEdits,
                                                                          isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(updated)
                saved = true
            } catch AdministrationEmbyToneMappingError.premiereRequired(let fields) {
                guard !Task.isCancelled, isCurrent() else { return }
                premierePrompt = .save(fields)
            } catch AdministrationEmbyHardwareError.premiereRequired(let mode) {
                guard !Task.isCancelled, isCurrent() else { return }
                premierePrompt = .hardwareMode(mode)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                report(error, saving: true)
            }
        }
    }

    private func report(_ error: any Error, saving: Bool) {
        let failure = Issue(error, saving: saving)
        if failure == .permission {
            original = nil
            draft = [:]
            draftHardwareCodecs = []
            embyToneMapping = .unavailable
            embyPremiereAcknowledged = []
            embyHardwarePremiereRequired = nil
            embyHardwarePremiereAcknowledged = nil
            embyCodecCatalogue = nil
            embyCodecEdits = []
            premierePrompt = nil
        }
        issue = failure
    }
}
