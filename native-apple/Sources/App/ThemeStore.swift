import Foundation

struct ThemeColor: Codable, Equatable, Sendable {
    let argb: UInt32

    init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        switch digits.count {
        case 3: digits = "FF" + digits.map { String(repeating: $0, count: 2) }.joined()
        case 6: digits = "FF" + digits
        case 8: break
        default: return nil
        }
        guard let value = UInt32(digits, radix: 16) else { return nil }
        argb = value
    }

    private init(argb: UInt32) { self.argb = argb }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let hex = try container.decode(String.self)
        guard let value = Self(hex: hex) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid theme color")
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(String(format: "#%08X", argb))
    }

    var opacity: Double { channel(24) }
    var red: Double { channel(16) }
    var green: Double { channel(8) }
    var blue: Double { channel(0) }

    var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(with other: Self) -> Double {
        let first = luminance
        let second = other.luminance
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    func mixed(with other: Self, amount: Double) -> Self {
        func blend(_ first: Double, _ second: Double) -> UInt32 {
            UInt32(((first * (1 - amount) + second * amount) * 255).rounded())
        }
        return Self(argb: 0xFF000000 | (blend(red, other.red) << 16)
                     | (blend(green, other.green) << 8) | blend(blue, other.blue))
    }

    private func channel(_ shift: UInt32) -> Double { Double((argb >> shift) & 0xFF) / 255 }
}

struct ThemeTextGlow: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey { case color, blurRadius, offsetX, offsetY }

    static let maximumLayers = 8

    let color: ThemeColor
    let blurRadius: Double
    let offsetX: Double
    let offsetY: Double

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        color = try fields.decode(ThemeColor.self, forKey: .color)
        blurRadius = try fields.decodeIfPresent(Double.self, forKey: .blurRadius) ?? 0
        offsetX = try fields.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0
        offsetY = try fields.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0
        guard (0...64).contains(blurRadius), offsetX.isFinite, offsetY.isFinite else {
            throw ThemeStoreError.invalidTheme
        }
    }
}

struct CommunityThemeEntry: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var displayName: String
    let description: String?
    let file: String

    static func isCommunityID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 100 && !["moonfin", "neon_pulse", "glass", "8bit_hero"].contains(id)
            && id.utf8.allSatisfy { $0 == 45 || $0 == 95 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }
}

struct CommunityTheme: Codable, Identifiable, Equatable, Sendable {
    struct Palette: Codable, Equatable, Sendable {
        let background: ThemeColor
        let surface: ThemeColor
        let accent: ThemeColor
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, displayName, description, colors, fontFamily, textGlow, borders, isGlass, isPixel
    }

    let id: String
    let displayName: String
    let description: String?
    let colors: Palette
    let fontFamily: String?
    let textGlow: [ThemeTextGlow]
    let cardAppearance: ThemeCardAppearance?
    let isGlass: Bool
    let isPixel: Bool

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try fields.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        let id = try fields.decode(String.self, forKey: .id)
        let name = try fields.decode(String.self, forKey: .displayName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard schemaVersion == 1, CommunityThemeEntry.isCommunityID(id), !name.isEmpty else {
            throw ThemeStoreError.invalidTheme
        }
        self.id = id
        displayName = name
        description = try fields.decodeIfPresent(String.self, forKey: .description)
        colors = try fields.decode(Palette.self, forKey: .colors)
        let font = (try? fields.decode(String.self, forKey: .fontFamily))?.trimmingCharacters(in: .whitespacesAndNewlines)
        fontFamily = font?.isEmpty == false ? font : nil
        textGlow = try fields.decodeIfPresent([ThemeTextGlow].self, forKey: .textGlow) ?? []
        guard textGlow.count <= ThemeTextGlow.maximumLayers else { throw ThemeStoreError.invalidTheme }
        cardAppearance = try fields.decodeIfPresent(ThemeCardAppearance.self, forKey: .borders)
        isGlass = try fields.decodeIfPresent(Bool.self, forKey: .isGlass) ?? false
        isPixel = try fields.decodeIfPresent(Bool.self, forKey: .isPixel) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(1, forKey: .schemaVersion)
        try fields.encode(id, forKey: .id)
        try fields.encode(displayName, forKey: .displayName)
        try fields.encodeIfPresent(description, forKey: .description)
        try fields.encode(colors, forKey: .colors)
        try fields.encodeIfPresent(fontFamily, forKey: .fontFamily)
        if !textGlow.isEmpty { try fields.encode(textGlow, forKey: .textGlow) }
        try fields.encodeIfPresent(cardAppearance, forKey: .borders)
        if isGlass { try fields.encode(true, forKey: .isGlass) }
        if isPixel { try fields.encode(true, forKey: .isPixel) }
    }

    var nativeFontFamily: NativeCommunityThemeFont? { fontFamily.flatMap(NativeCommunityThemeFont.init(rawValue:)) }
    var usesDarkAppearance: Bool { colors.usesDarkAppearance }
    var nativeBackground: ThemeColor { colors.nativeBackground }
    var nativeTint: ThemeColor { colors.nativeTint }
}

extension CommunityTheme.Palette {
    var usesDarkAppearance: Bool { background.luminance < 0.179 }

    var nativeBackground: ThemeColor {
        let base = ThemeColor(hex: usesDarkAppearance ? "#1C1C1E" : "#FFFFFF")!
        return base.mixed(with: background, amount: 0.4 * background.opacity)
    }

    var nativeSurface: ThemeColor {
        nativeBackground.mixed(with: surface, amount: 0.28 * surface.opacity)
    }

    var nativeTint: ThemeColor {
        let target = ThemeColor(hex: usesDarkAppearance ? "#FFFFFF" : "#000000")!
        let canvas = nativeBackground
        let color = canvas.mixed(with: accent, amount: accent.opacity)
        for step in 0..<20 {
            let tint = color.mixed(with: target, amount: Double(step) / 20)
            if tint.contrast(with: canvas) >= 4.6 { return tint }
        }
        return target
    }
}

struct ThemeStoreLibrary: Codable {
    static let storageKey = "communityThemeLibrary"
    private(set) var themes: [CommunityTheme] = []
    private var selectedID: String?

    init(data: Data = Data()) {
        if let saved = try? JSONDecoder().decode(Self.self, from: data) { self = saved }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    var active: CommunityTheme? { themes.first { $0.id == selectedID } }

    mutating func install(_ theme: CommunityTheme, apply: Bool) {
        themes.removeAll { $0.id == theme.id }
        themes.append(theme)
        if apply { selectedID = theme.id }
    }

    mutating func select(_ id: String?) {
        selectedID = themes.first(where: { $0.id == id })?.id
    }

    mutating func remove(_ id: String) {
        themes.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }
}

enum ThemeStoreError: LocalizedError, Equatable {
    case invalidCatalog, invalidTheme, unavailable

    var errorDescription: String? {
        switch self {
        case .invalidCatalog: "The community theme catalog couldn’t be read."
        case .invalidTheme: "Moonfin couldn’t read this theme."
        case .unavailable: "The Theme Store is temporarily unavailable."
        }
    }
}

struct ThemeStoreClient {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    private static let baseURL = URL(string: "https://raw.githubusercontent.com/Moonfin-Client/Themes/main/")!
    private let transport: Transport

    init(transport: @escaping Transport = MediaServer.response(for:)) {
        self.transport = transport
    }

    func catalog() async throws -> [CommunityThemeEntry] {
        try Self.decodeCatalog(await payload(for: request("index.json")))
    }

    func theme(for entry: CommunityThemeEntry) async throws -> CommunityTheme {
        let data = try await payload(for: themeRequest(for: entry))
        guard let theme = try? JSONDecoder().decode(CommunityTheme.self, from: data), theme.id == entry.id else {
            throw ThemeStoreError.invalidTheme
        }
        return theme
    }

    static func decodeCatalog(_ data: Data) throws -> [CommunityThemeEntry] {
        struct Catalog: Decodable {
            struct Element: Decodable {
                let entry: CommunityThemeEntry?

                init(from decoder: Decoder) {
                    let fields = try? decoder.container(keyedBy: CodingKeys.self)
                    if let fields, let id = try? fields.decode(String.self, forKey: .id),
                       let file = try? fields.decode(String.self, forKey: .file) {
                        entry = CommunityThemeEntry(
                            id: id, displayName: (try? fields.decode(String.self, forKey: .displayName)) ?? id,
                            description: try? fields.decode(String.self, forKey: .description), file: file
                        )
                    } else {
                        entry = nil
                    }
                }

                enum CodingKeys: String, CodingKey { case id, file, displayName, description }
            }

            let schemaVersion: Int?
            let themes: [Element]
        }

        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data), (catalog.schemaVersion ?? 1) == 1 else {
            throw ThemeStoreError.invalidCatalog
        }
        var seen = Set<String>()
        return catalog.themes.compactMap(\.entry).filter {
            CommunityThemeEntry.isCommunityID($0.id) && isThemeFile($0.file) && seen.insert($0.id).inserted
        }
    }

    func themeRequest(for entry: CommunityThemeEntry) throws -> URLRequest {
        guard CommunityThemeEntry.isCommunityID(entry.id), Self.isThemeFile(entry.file) else {
            throw ThemeStoreError.invalidTheme
        }
        return request(entry.file)
    }

    private static func isThemeFile(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.first == "themes" && path.hasSuffix(".json") && path.utf8.count <= 240
            && parts.allSatisfy { part in
                !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
                    $0 == 45 || $0 == 46 || $0 == 95 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                }
            }
    }

    private func request(_ path: String) -> URLRequest {
        let url = path.split(separator: "/").reduce(Self.baseURL) { $0.appending(component: String($1)) }
        return URLRequest(url: url, timeoutInterval: 12)
    }

    private func payload(for request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        guard response.statusCode == 200, response.url == request.url, data.count <= 256 * 1_024 else {
            throw ThemeStoreError.unavailable
        }
        return data
    }
}
