import Foundation

enum SecondarySubtitleRules {
    static let enabledPreferenceKey = "tvJellyfinSecondarySubtitlesEnabled"

    static func availableTracks(_ tracks: [PlaybackSubtitleTrack], primary: Int?) -> [PlaybackSubtitleTrack] {
        tracks.filter { $0.supportsSecondary && $0.id != primary }
    }

    static func offeredTracks(_ tracks: [PlaybackSubtitleTrack], primary: Int?, secondary: Int?,
                              enabled: Bool, preferredLanguage: String) -> [PlaybackSubtitleTrack] {
        guard enabled || secondary != nil else { return [] }
        let available = availableTracks(tracks, primary: primary)
        let preferred = canonicalLanguage(preferredLanguage)
        guard !preferred.isEmpty else { return available }
        var matching: [PlaybackSubtitleTrack] = []
        var other: [PlaybackSubtitleTrack] = []
        for track in available {
            if canonicalLanguage(track.sourceLanguage ?? "") == preferred {
                matching.append(track)
            } else {
                other.append(track)
            }
        }
        return matching + other
    }

    static func canonicalLanguage(_ code: String) -> String {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = String(normalized.prefix { $0 != "-" && $0 != "_" })
        return isoCodes[base] ?? base
    }

    static func languageOptions(in locale: Locale) -> [String] {
        let common = ["ara", "dan", "deu", "eng", "fin", "fra", "hin", "ita", "jpn", "kor", "nld", "nor",
                      "pol", "por", "rus", "spa", "swe", "tur", "ukr", "zho"]
        let additional = Set(isoCodes.values).subtracting(common)
        return common + additional.sorted {
            let first = locale.localizedString(forLanguageCode: $0) ?? $0
            let second = locale.localizedString(forLanguageCode: $1) ?? $1
            let order = first.compare(second, locale: locale)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }

    // ISO 639-1 and bibliographic aliases from the shared Moonfin matcher.
    private static let isoCodes = [
        "aa": "aar", "ab": "abk", "af": "afr", "ak": "aka", "am": "amh", "an": "arg", "ar": "ara",
        "as": "asm", "av": "ava", "ae": "ave", "ay": "aym", "az": "aze", "ba": "bak", "bm": "bam",
        "be": "bel", "bn": "ben", "bh": "bih", "bi": "bis", "bo": "bod", "bs": "bos", "br": "bre",
        "bg": "bul", "ca": "cat", "cs": "ces", "ch": "cha", "ce": "che", "cu": "chu", "cv": "chv",
        "kw": "cor", "co": "cos", "cr": "cre", "cy": "cym", "da": "dan", "de": "deu", "dv": "div",
        "dz": "dzo", "el": "ell", "en": "eng", "eo": "epo", "et": "est", "eu": "eus", "ee": "ewe",
        "fo": "fao", "fa": "fas", "fj": "fij", "fi": "fin", "fr": "fra", "fy": "fry", "ff": "ful",
        "gd": "gla", "ga": "gle", "gl": "glg", "gv": "glv", "gn": "grn", "gu": "guj", "ht": "hat",
        "ha": "hau", "he": "heb", "hz": "her", "hi": "hin", "ho": "hmo", "hr": "hrv", "hu": "hun",
        "hy": "hye", "ig": "ibo", "is": "isl", "io": "ido", "ii": "iii", "iu": "iku", "ie": "ile",
        "ia": "ina", "id": "ind", "ik": "ipk", "it": "ita", "jv": "jav", "ja": "jpn", "kl": "kal",
        "kn": "kan", "ks": "kas", "ka": "kat", "kr": "kau", "kk": "kaz", "km": "khm", "ki": "kik",
        "rw": "kin", "ky": "kir", "kv": "kom", "kg": "kon", "ko": "kor", "kj": "kua", "ku": "kur",
        "lo": "lao", "la": "lat", "lv": "lav", "li": "lim", "ln": "lin", "lt": "lit", "lb": "ltz",
        "lu": "lub", "lg": "lug", "mh": "mah", "ml": "mal", "mr": "mar", "mk": "mkd", "mg": "mlg",
        "mt": "mlt", "mn": "mon", "mi": "mri", "ms": "msa", "my": "mya", "na": "nau", "nv": "nav",
        "nr": "nbl", "nd": "nde", "ng": "ndo", "ne": "nep", "nl": "nld", "nn": "nno", "nb": "nob",
        "no": "nor", "ny": "nya", "oc": "oci", "oj": "oji", "or": "ori", "om": "orm", "os": "oss",
        "pa": "pan", "pi": "pli", "pl": "pol", "pt": "por", "ps": "pus", "qu": "que", "rm": "roh",
        "ro": "ron", "rn": "run", "ru": "rus", "sg": "sag", "sa": "san", "sr": "srp", "si": "sin",
        "sk": "slk", "sl": "slv", "se": "sme", "sm": "smo", "sn": "sna", "sd": "snd", "so": "som",
        "st": "sot", "es": "spa", "sq": "sqi", "sc": "srd", "ss": "ssw", "su": "sun", "sw": "swa",
        "sv": "swe", "ty": "tah", "ta": "tam", "tt": "tat", "te": "tel", "tg": "tgk", "tl": "tgl",
        "th": "tha", "ti": "tir", "to": "ton", "tn": "tsn", "ts": "tso", "tk": "tuk", "tr": "tur",
        "tw": "twi", "ug": "uig", "uk": "ukr", "ur": "urd", "uz": "uzb", "ve": "ven", "vi": "vie",
        "vo": "vol", "wa": "wln", "wo": "wol", "xh": "xho", "yi": "yid", "yo": "yor", "za": "zha",
        "zh": "zho", "zu": "zul", "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho",
        "cze": "ces", "dut": "nld", "fre": "fra", "geo": "kat", "ger": "deu", "gre": "ell", "ice": "isl",
        "mac": "mkd", "mao": "mri", "may": "msa", "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod",
        "wel": "cym"
    ]

    private static let maximumDelaySeconds = 5.0
    static let maximumDelayMilliseconds = Int(maximumDelaySeconds * 1_000)

    static func delay(_ value: Double) -> Double {
        value.isFinite ? min(maximumDelaySeconds, max(-maximumDelaySeconds, value)) : 0
    }

    static func cueTime(mediaTime: Double, delay: Double) -> Double {
        mediaTime - Self.delay(delay)
    }
}

struct SecondarySubtitleLanguagePreferences {
    static let storageKey = "tvJellyfinSecondarySubtitleLanguageByProfile"
    private var languages: [String: String]

    init(data: Data) {
        languages = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func language(for accountID: String?) -> String {
        accountID.flatMap { languages[$0] } ?? ""
    }

    mutating func setLanguage(_ language: String, for accountID: String) {
        languages[accountID] = language.isEmpty ? nil : language
    }

    var data: Data { (try? JSONEncoder().encode(languages)) ?? Data() }
}

struct IPhoneJellyfinSecondarySubtitlePreferences {
    static let storageKey = "nativeIPhoneJellyfinSecondarySubtitlePreferences"

    struct Settings: Codable {
        var enabled = true
        var language = ""
    }

    private var saved: [String: Settings]

    init(data: Data = Data()) {
        saved = (try? JSONDecoder().decode([String: Settings].self, from: data)) ?? [:]
    }

    // Unset profiles predate the switch and keep the formerly available picker.
    func settings(for accountID: String) -> Settings {
        saved[accountID] ?? Settings()
    }

    mutating func seedFreshProfile(_ accountID: String) {
        guard saved[accountID] == nil else { return }
        saved[accountID] = Settings(enabled: false)
    }

    mutating func setEnabled(_ enabled: Bool, for accountID: String) {
        var profile = settings(for: accountID)
        profile.enabled = enabled
        saved[accountID] = profile
    }

    mutating func setLanguage(_ language: String, for accountID: String) {
        var profile = settings(for: accountID)
        profile.language = language
        saved[accountID] = profile
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }
}

struct SecondarySubtitleRestoreMetadata: Codable, Hashable, Sendable {
    let language: String?
    let title: String?
    let displayTitle: String?
    let codec: String?
    let isExternal: Bool?
    let isForced: Bool?
    let isHearingImpaired: Bool?
}

struct JellyfinSecondarySubtitleChoices {
    static let storageKey = "tvJellyfinSecondarySubtitleChoiceBySource"

    struct Scope: Codable, Hashable {
        let serverURL: URL
        let accountID: String
        let viewerID: String
        let itemID: String
        let sourceID: String

        init?(request: PlaybackRequest, sourceID: String?) {
            guard request.serverKind == .jellyfin, request.localURL == nil, !request.isAudio, !request.isLive,
                  let serverURL = request.serverURL, let accountID = request.accountID, !accountID.isEmpty,
                  !request.userID.isEmpty, !request.accessToken.isEmpty, !request.itemID.isEmpty,
                  let sourceID, !sourceID.isEmpty else { return nil }
            self.serverURL = serverURL
            self.accountID = accountID
            viewerID = request.userID
            itemID = request.itemID
            self.sourceID = sourceID
        }

        #if os(iOS)
        init?(downloadedEpisodeID: String, owner: ServerSession) {
            guard owner.kind == .jellyfin, !owner.token.isEmpty, !owner.authorization.isEmpty,
                  !owner.accountID.isEmpty, !owner.userID.isEmpty, JellyfinEdlService.isGUID(downloadedEpisodeID) else { return nil }
            serverURL = owner.baseURL
            accountID = owner.accountID
            viewerID = owner.userID
            itemID = downloadedEpisodeID
            sourceID = downloadedEpisodeID
        }
        #endif
    }

    enum Choice: Codable, Equatable {
        case off
        case track(id: Int, metadata: SecondarySubtitleRestoreMetadata)
    }

    private var saved: [Scope: Choice]

    init(data: Data) {
        saved = (try? JSONDecoder().decode([Scope: Choice].self, from: data)) ?? [:]
    }

    subscript(scope: Scope) -> Choice? {
        get { saved[scope] }
        set { saved[scope] = newValue }
    }

    func hasChoice(for accountID: String) -> Bool {
        saved.keys.contains { $0.accountID == accountID }
    }

    func restoredTrack(for scope: Scope, in eligible: [PlaybackSubtitleTrack]) -> Int? {
        guard case let .track(id, metadata) = saved[scope] else { return nil }
        let matches = eligible.filter { $0.secondaryRestoreMetadata == metadata }
        if matches.contains(where: { $0.id == id }) { return id }
        return matches.count == 1 ? matches.first?.id : nil
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }
}

struct SecondarySubtitleAppearance: Codable, Equatable {
    static let storageKey = "nativeSecondarySubtitleAppearance"

    var foreground: CaptionAppearance.Foreground?
    var textSize: Double?
    var separation: Double = 0

    init() {}

    init(data: Data) {
        self = (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    var renderedSeparation: Double { JellyfinSecondaryCaptionSpacing.rendered(separation) }

    func spacing(forHeight height: Double, adjustment: Double? = nil) -> Double {
        8 + max(0, height) * JellyfinSecondaryCaptionSpacing.rendered(adjustment ?? separation)
    }

    func style(basedOn primary: CaptionAppearance, color: JellyfinSecondaryCaptionColors.Choice? = nil,
               sizeAdjustment: Double? = nil) -> CaptionAppearance {
        var style = primary
        if let color {
            style.paletteForeground = color.paletteColor ?? primary.paletteForeground
        } else if let foreground {
            style.foreground = foreground
            style.paletteForeground = nil
        }
        if let sizeAdjustment {
            style.textSize = JellyfinSecondaryCaptionSizes.resolvedSize(primary: primary.renderedTextSize, adjustment: sizeAdjustment)
        } else if let textSize, textSize.isFinite {
            style.textSize = textSize
        }
        return style
    }
}

struct JellyfinSecondaryCaptionSpacing {
    static let tvStorageKey = "nativeTVJellyfinSecondaryCaptionSpacing"
    static let iPhoneStorageKey = "nativeIPhoneJellyfinSecondaryCaptionSpacing"
    static let maximumOffset = 0.06
    private var saved: [String: Double]

    init(data: Data = Data()) {
        saved = (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }

    func offset(for accountID: String, legacy: Double) -> Double {
        let value = saved[accountID] ?? legacy
        return value.isFinite ? value : 0
    }

    mutating func setOffset(_ value: Double, for accountID: String) {
        guard !accountID.isEmpty, value.isFinite else { return }
        saved[accountID] = Self.rendered(value)
    }

    static func rendered(_ value: Double) -> Double {
        value.isFinite ? min(maximumOffset, max(0, value)) : 0
    }

    static func steppedOffset(from value: Double, raising: Bool) -> Double {
        JellyfinTVCaptionPreferences.steppedOffset(from: value, raising: raising, maximum: maximumOffset, fallback: 0)
    }
}

struct JellyfinSecondaryCaptionSizes {
    static let tvStorageKey = "nativeTVJellyfinSecondaryCaptionSizes"
    static let iPhoneStorageKey = "nativeIPhoneJellyfinSecondaryCaptionSizes"
    static let minimumAdjustment = -50.0
    static let maximumAdjustment = 50.0
    private static let step = 10.0
    private var saved: [String: Double]

    init(data: Data = Data()) {
        saved = (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }

    func adjustment(for accountID: String) -> Double? {
        guard let value = saved[accountID], value.isFinite else { return nil }
        return Self.boundedAdjustment(value)
    }

    mutating func setAdjustment(_ value: Double, for accountID: String) {
        guard !accountID.isEmpty, value.isFinite else { return }
        saved[accountID] = Self.boundedAdjustment(value)
    }

    static func steppedAdjustment(_ value: Double, increasing: Bool) -> Double {
        let proposed = boundedAdjustment(value) + (increasing ? step : -step)
        return (boundedAdjustment(proposed) * 100).rounded() / 100
    }

    static func legacyAdjustment(absolute: Double?, primary: Double) -> Double {
        guard let absolute, absolute.isFinite else { return 0 }
        return boundedAdjustment((boundedFontSize(absolute) / boundedFontSize(primary) - 1) * 100)
    }

    static func resolvedSize(primary: Double, adjustment: Double) -> Double {
        boundedFontSize(boundedFontSize(primary) * (1 + boundedAdjustment(adjustment) / 100))
    }

    private static func boundedAdjustment(_ value: Double) -> Double {
        value.isFinite ? min(maximumAdjustment, max(minimumAdjustment, value)) : 0
    }

    private static func boundedFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return CaptionAppearance().renderedTextSize }
        return min(CaptionAppearance.maximumTextSize, max(CaptionAppearance.minimumTextSize, value))
    }
}

struct JellyfinSecondaryCaptionColors {
    static let tvStorageKey = "nativeTVJellyfinSecondaryCaptionColors"
    static let iPhoneStorageKey = "nativeIPhoneJellyfinSecondaryCaptionColors"

    enum Choice: String, CaseIterable, Identifiable {
        case matchPrimary, white, yellow, green, cyan, blue, magenta, red

        var id: Self { self }
        var paletteColor: CaptionPaletteColor? { CaptionPaletteColor(rawValue: rawValue) }
        var title: LocalizedStringResource { paletteColor?.title ?? LocalizedStringResource("Default") }
    }

    private var saved: [String: String]

    init(data: Data = Data()) {
        saved = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }

    func savedChoice(for accountID: String) -> Choice? {
        saved[accountID].flatMap(Choice.init(rawValue:))
    }

    func choice(for accountID: String, legacy: CaptionAppearance.Foreground?) -> Choice {
        savedChoice(for: accountID) ?? legacy.flatMap { Choice(rawValue: $0.rawValue) } ?? .matchPrimary
    }

    mutating func set(_ choice: Choice, for accountID: String) {
        guard !accountID.isEmpty else { return }
        saved[accountID] = choice.rawValue
    }
}
