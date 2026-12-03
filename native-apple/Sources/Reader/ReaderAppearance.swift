import Foundation

struct ReaderAppearance: Codable, Hashable, Sendable {
    enum Theme: String, CaseIterable, Codable, Sendable {
        case original, paper, quiet, calm, night

        var colors: (background: String, foreground: String, link: String)? {
            switch self {
            case .original: nil
            case .paper: ("#f4ecd8", "#3e3023", "#6b4e2a")
            case .quiet: ("#e8e4da", "#413e37", "#5a4b33")
            case .calm: ("#2a2c2e", "#cbced1", "#8ab4f8")
            case .night: ("#000000", "#b8b8b8", "#6fa8ff")
            }
        }
    }

    enum Typeface: String, CaseIterable, Codable, Sendable {
        case publisher, serif, sansSerif, monospaced

        var title: String {
            switch self {
            case .publisher: "Publisher"
            case .serif: "Serif"
            case .sansSerif: "Sans Serif"
            case .monospaced: "Monospaced"
            }
        }

        var css: String? {
            switch self {
            case .publisher: nil
            case .serif: "Georgia, serif"
            case .sansSerif: "system-ui, sans-serif"
            case .monospaced: "Menlo, monospace"
            }
        }
    }

    enum LineSpacing: String, CaseIterable, Codable, Sendable {
        case publisher, tight, normal, relaxed

        var css: String? {
            switch self {
            case .publisher: nil
            case .tight: "1.4"
            case .normal: "1.65"
            case .relaxed: "1.95"
            }
        }
    }

    enum Margins: String, CaseIterable, Codable, Sendable {
        case publisher, narrow, normal, wide

        var layout: (padding: Int, width: Int)? {
            switch self {
            case .publisher: nil
            case .narrow: (12, 920)
            case .normal: (22, 760)
            case .wide: (40, 620)
            }
        }
    }

    var theme: Theme
    var typeface: Typeface
    var sizePercent: Int {
        didSet { sizePercent = Self.clamp(sizePercent) }
    }
    var lineSpacing: LineSpacing
    var margins: Margins
    var bold: Bool
    var justified: Bool

    init(
        theme: Theme = .original, typeface: Typeface = .publisher, sizePercent: Int = 100,
        lineSpacing: LineSpacing = .publisher, margins: Margins = .publisher, bold: Bool = false, justified: Bool = false
    ) {
        self.theme = theme
        self.typeface = typeface
        self.sizePercent = Self.clamp(sizePercent)
        self.lineSpacing = lineSpacing
        self.margins = margins
        self.bold = bold
        self.justified = justified
    }

    init(data: Data) {
        self = (try? JSONDecoder().decode(Self.self, from: data)) ?? .init()
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            theme: (try? values.decode(Theme.self, forKey: .theme)) ?? .original,
            typeface: (try? values.decode(Typeface.self, forKey: .typeface)) ?? .publisher,
            sizePercent: (try? values.decode(Int.self, forKey: .sizePercent)) ?? 100,
            lineSpacing: (try? values.decode(LineSpacing.self, forKey: .lineSpacing)) ?? .publisher,
            margins: (try? values.decode(Margins.self, forKey: .margins)) ?? .publisher,
            bold: (try? values.decode(Bool.self, forKey: .bold)) ?? false,
            justified: (try? values.decode(Bool.self, forKey: .justified)) ?? false
        )
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    func apply(to chapter: Data) -> Data {
        let encoding: String.Encoding = chapter.starts(with: [0xff, 0xfe]) || chapter.starts(with: [0xfe, 0xff])
            ? .utf16 : .utf8
        guard var document = String(data: chapter, encoding: encoding), !document.utf8.contains(0) else { return chapter }
        var markup = ""
        if document.range(of: #"(?i)<(?:[\w.-]+:)?meta\b[^>]*\bname\s*=\s*['"]viewport['"]"#,
                          options: .regularExpression) == nil {
            markup = #"<meta xmlns="http://www.w3.org/1999/xhtml" name="viewport" content="width=device-width, initial-scale=1"/>"#
        }
        let styles = css
        if !styles.isEmpty {
            markup += "<style xmlns=\"http://www.w3.org/1999/xhtml\" type=\"text/css\">\(styles)</style>"
        }
        guard !markup.isEmpty else { return chapter }
        if let endOfHead = document.range(of: #"(?i)</(?:[\w.-]+:)?head\s*>"#, options: .regularExpression) {
            document.insert(contentsOf: markup, at: endOfHead.lowerBound)
        } else if let body = document.range(of: #"(?i)<(?:[\w.-]+:)?body\b"#, options: .regularExpression) {
            document.insert(contentsOf: "<head xmlns=\"http://www.w3.org/1999/xhtml\">\(markup)</head>", at: body.lowerBound)
        }
        return document.data(using: encoding) ?? chapter
    }

    private var css: String {
        var rules: [String] = []
        if let colors = theme.colors {
            rules.append("html, body { background: \(colors.background) !important; color: \(colors.foreground) !important; }")
            rules.append("body * { color: inherit !important; } body a { color: \(colors.link) !important; }")
        }
        if let font = typeface.css {
            rules.append("body, body * { font-family: \(font) !important; }")
        }
        if sizePercent != 100 {
            let pixels = Int((18.0 * Double(sizePercent) / 100).rounded())
            rules.append("html, body { font-size: \(pixels)px !important; }")
            rules.append("p, li, blockquote { font-size: 1rem !important; }")
        }
        if let spacing = lineSpacing.css {
            rules.append("body, p, li, blockquote { line-height: \(spacing) !important; }")
        }
        if let layout = margins.layout {
            rules.append("body { box-sizing: border-box; padding-inline: \(layout.padding)px !important; max-width: \(layout.width)px !important; margin-inline: auto !important; }")
        }
        if bold { rules.append("p, li, blockquote { font-weight: bold !important; }") }
        if justified { rules.append("p, li, blockquote { text-align: justify !important; }") }
        return rules.joined(separator: "\n")
    }

    private static func clamp(_ value: Int) -> Int { min(180, max(80, value)) }
}
