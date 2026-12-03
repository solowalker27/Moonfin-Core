import Foundation

enum ReaderFormat: Equatable, Sendable {
    case epub
    case comic

    private static let comicMediaTypes: Set<String> = [
        "application/vnd.comicbook+zip", "application/x-cbz", "application/x-tar", "application/vnd.comicbook+tar",
        "application/x-cbr", "application/vnd.comicbook-rar", "application/vnd.comicbook+rar", "application/x-rar-compressed",
        "application/vnd.rar", "application/x-cb7", "application/x-7z-compressed", "application/vnd.comicbook+7z",
    ]

    static func identify(fileName: String?, mimeType: String?) -> Self? {
        let mime = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        if mime == "application/epub+zip" { return .epub }
        if let mime, comicMediaTypes.contains(mime) { return .comic }
        guard let fileName else { return nil }
        let name = fileName.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/").last.map(String.init) ?? ""
        switch (name as NSString).pathExtension.lowercased() {
        case "epub": return .epub
        case "cbz", "zip", "cbt", "tar", "cbr", "rar", "cb7", "7z": return .comic
        default: return nil
        }
    }
}

struct ReaderSection: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let title: String
}

struct ReaderPublication: Sendable {
    static let bookImages: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "avif", "heic", "bmp", "tif", "tiff"]

    let format: ReaderFormat
    let sections: [ReaderSection]
    let rightToLeft: Bool
    private let archive: Archive

    private enum Archive: Sendable {
        case standard(ReaderArchive)
        case compressedComic(ReaderCompressedComicArchive)

        var paths: [String] {
            switch self {
            case .standard(let archive): archive.paths
            case .compressedComic(let archive): archive.paths
            }
        }

        func contents(at path: String) throws -> Data {
            switch self {
            case .standard(let archive): try archive.contents(at: path)
            case .compressedComic(let archive): try archive.contents(at: path)
            }
        }
    }

    init(data: Data, format: ReaderFormat? = nil) throws {
        let archive: Archive
        if ReaderCompressedComicArchive.recognizes(data) {
            guard format != .epub else { throw ReaderError.invalidPublication }
            archive = .compressedComic(try ReaderCompressedComicArchive(data: data))
        } else {
            archive = .standard(try ReaderArchive(data: data))
        }
        let paths = Set(archive.paths)
        if case .standard(let archive) = archive, paths.contains("META-INF/container.xml") || format == .epub {
            let xml = ReaderMetadata()
            try xml.parse(archive.contents(at: "META-INF/container.xml"))
            guard let package = xml.rootFile,
                  let packagePath = Self.resolve(package, relativeTo: ""),
                  paths.contains(packagePath) else {
                throw ReaderError.invalidPublication
            }
            try xml.parse(archive.contents(at: packagePath))
            let spine = xml.spine.compactMap { id -> String? in
                guard let item = xml.manifest[id],
                      Self.isChapterMediaType(item.mediaType),
                      let path = Self.resolve(item.href, relativeTo: packagePath),
                      paths.contains(path) else { return nil }
                return path
            }
            var seen: Set<String> = []
            let chapters = spine.filter { seen.insert($0).inserted }
            guard !chapters.isEmpty else { throw ReaderError.invalidPublication }

            let titles = xml.navigationTitles(archive: archive, relativeTo: packagePath)
            self.format = .epub
            rightToLeft = xml.rightToLeft
            sections = chapters.enumerated().map { offset, path in
                ReaderSection(path: path, title: titles[path] ?? "Chapter \(offset + 1)")
            }
        } else {
            let locale = Locale(identifier: "en_US_POSIX")
            let images = paths.filter { path in
                !path.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) &&
                    Self.bookImages.contains((path as NSString).pathExtension.lowercased())
            }.sorted { lhs, rhs in
                let result = lhs.compare(rhs, options: [.numeric, .caseInsensitive], locale: locale)
                return result == .orderedSame ? lhs < rhs : result == .orderedAscending
            }
            guard !images.isEmpty else { throw ReaderError.invalidPublication }
            self.format = .comic
            let metadata = ReaderMetadata()
            let comicInfo = paths.sorted().first { path in
                (path as NSString).lastPathComponent.caseInsensitiveCompare("ComicInfo.xml") == .orderedSame &&
                    !path.hasPrefix("__MACOSX/")
            }
            if let comicInfo, let xml = try? archive.contents(at: comicInfo) {
                try? metadata.parse(xml)
            }
            rightToLeft = metadata.rightToLeft
            sections = images.enumerated().map { ReaderSection(path: $0.element, title: "Page \($0.offset + 1)") }
        }
        self.archive = archive
    }

    func data(for path: String) throws -> Data {
        try archive.contents(at: path)
    }

    static func resolve(_ href: String, relativeTo path: String) -> String? {
        guard let components = URLComponents(string: href), components.scheme == nil, components.host == nil,
              components.query == nil, !href.hasPrefix("//"),
              let relative = components.percentEncodedPath.removingPercentEncoding,
              !relative.hasPrefix("/"), !relative.contains("\\"), !relative.contains(":"),
              !relative.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        if relative.isEmpty { return path.isEmpty ? nil : path }
        var segments = path.split(separator: "/").dropLast().map(String.init)
        for component in relative.split(separator: "/") {
            switch component {
            case "..":
                guard !segments.isEmpty else { return nil }
                segments.removeLast()
            case ".": continue
            default: segments.append(String(component))
            }
        }
        guard !segments.isEmpty else { return nil }
        return segments.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    private static func isChapterMediaType(_ type: String) -> Bool {
        ["application/xhtml+xml", "text/html", "image/svg+xml"].contains(type)
    }
}

// XMLParser is used only for bounded publication metadata. Chapter markup is
// handled by the reader's isolated WebKit view.
private final class ReaderMetadata: NSObject, XMLParserDelegate {
    struct Item {
        let href: String
        let mediaType: String
        let properties: Set<String>
    }

    var rootFile: String?
    var manifest: [String: Item] = [:]
    var spine: [String] = []
    var spineTOC: String?
    var rightToLeft = false

    private var mangaText: String?
    private var navDepth: Int?
    private var depth = 0
    private var anchor: (path: String, text: String)?
    private var titles: [String: String] = [:]
    private var ncxMarkers: [(path: String?, title: String)] = []
    private var ncxText = false

    func parse(_ data: Data) throws {
        guard data.count <= 2 * 1_024 * 1_024 else { throw ReaderError.archiveTooLarge }
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            encoding = .utf16
        } else if data.starts(with: [0, 0x3c, 0, 0x3f]) {
            encoding = .utf16BigEndian
        } else if data.starts(with: [0x3c, 0, 0x3f, 0]) {
            encoding = .utf16LittleEndian
        } else {
            encoding = .utf8
        }
        guard let text = String(data: data, encoding: encoding), !text.utf8.contains(0),
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              text.range(of: "<!ENTITY", options: .caseInsensitive) == nil else {
            throw ReaderError.invalidPublication
        }

        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse() else { throw ReaderError.invalidPublication }
    }

    func navigationTitles(archive: ReaderArchive, relativeTo path: String) -> [String: String] {
        let nav = manifest.values.first { $0.properties.contains("nav") }
        guard let href = nav?.href ?? spineTOC.flatMap({ manifest[$0]?.href }),
              let navPath = ReaderPublication.resolve(href, relativeTo: path),
              let data = try? archive.contents(at: navPath) else { return [:] }

        let navigation = ReaderMetadata()
        guard (try? navigation.parse(data)) != nil else { return [:] }
        var result: [String: String] = [:]
        for (link, title) in navigation.titles {
            if let resolved = ReaderPublication.resolve(link, relativeTo: navPath) {
                result[resolved] = title
            }
        }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        switch elementName {
        case "rootfile":
            if rootFile == nil { rootFile = attributes["full-path"] }
        case "item":
            if let id = attributes["id"], let href = attributes["href"], let mediaType = attributes["media-type"] {
                let properties = attributes["properties", default: ""].split(whereSeparator: \.isWhitespace).map(String.init)
                manifest[id] = Item(href: href, mediaType: mediaType, properties: Set(properties))
            }
        case "spine":
            rightToLeft = attributes["page-progression-direction"] == "rtl"
            spineTOC = attributes["toc"]
        case "itemref":
            if let id = attributes["idref"] { spine.append(id) }
        case "nav":
            let types = (attributes["epub:type"] ?? attributes["type"] ?? "").split(separator: " ")
            if types.contains("toc") { navDepth = depth }
        case "a":
            if navDepth != nil, let href = attributes["href"] { anchor = (href, "") }
        case "navPoint":
            ncxMarkers.append((nil, ""))
        case "text":
            ncxText = !ncxMarkers.isEmpty
        case "content":
            if !ncxMarkers.isEmpty { ncxMarkers[ncxMarkers.count - 1].path = attributes["src"] }
        case "Manga":
            mangaText = ""
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if anchor != nil { anchor?.text += string }
        if mangaText != nil { mangaText?.append(string) }
        if ncxText, !ncxMarkers.isEmpty { ncxMarkers[ncxMarkers.count - 1].title += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        switch elementName {
        case "nav":
            if depth == navDepth { navDepth = nil }
        case "a":
            if let anchor { saveTitle(anchor.text, for: anchor.path) }
            anchor = nil
        case "text":
            ncxText = false
        case "navPoint":
            if let marker = ncxMarkers.popLast(), let path = marker.path { saveTitle(marker.title, for: path) }
        case "Manga":
            if mangaText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "yesandrighttoleft" {
                rightToLeft = true
            }
            mangaText = nil
        default: break
        }
    }

    private func saveTitle(_ raw: String, for path: String) {
        let name = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !name.isEmpty, titles[path] == nil { titles[path] = name }
    }
}
