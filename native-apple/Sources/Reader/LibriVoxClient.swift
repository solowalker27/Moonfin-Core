import Foundation

struct LibriVoxClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    static let defaultGenres = ["Fantasy Fiction", "Mystery & Detective Stories", "Science Fiction"]
    static let genres = [
        "Action & Adventure", "Adventure Fiction", "Biography & Autobiography", "Children’s Fiction", "Classical",
        "Detective Fiction", "Drama", "Fantasy Fiction", "General Fiction", "General Non-fiction", "Historical Fiction",
        "Horror & Supernatural Fiction", "Humor", "Humorous Fiction", "Mystery & Detective Stories", "Mythology", "Nature",
        "Naval Fiction", "Philosophy", "Plays", "Poetry", "Religion", "Romance", "Satire", "Science Fiction", "Short Stories",
        "Travel & Geography", "Tragedy", "War & Military Fiction", "Westerns"
    ]

    private static let pageSize = 24
    private let baseURL: URL
    private let send: Transport

    init(baseURL: URL = URL(string: "https://librivox.org")!, send: Transport? = nil) {
        self.baseURL = baseURL
        self.send = send ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw LibriVoxError.invalidResponse }
            return (data, http.statusCode)
        }
    }

    func books(in genre: String, offset: Int = 0) async throws -> LibriVoxBookPage {
        try await page([("genre", genre.replacingOccurrences(of: "’", with: "'")), ("sort_field", "popularity"), ("sort_order", "desc")], offset: offset)
    }

    func search(_ text: String, offset: Int = 0) async throws -> LibriVoxBookPage {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return LibriVoxBookPage(books: [], nextOffset: nil) }
        let title = term.replacingOccurrences(of: #"(?i)^(the|a|an)\s+"#, with: "", options: .regularExpression)
        return try await page([("title", "^\(title)")], offset: offset)
    }

    func books(by author: LibriVoxAuthor, offset: Int = 0) async throws -> LibriVoxBookPage {
        let query = author.lastName.isEmpty ? author.firstName : author.lastName
        guard !query.isEmpty else { return LibriVoxBookPage(books: [], nextOffset: nil) }
        let page = try await page([("author", query)], offset: offset)
        return LibriVoxBookPage(books: page.books.filter { book in
            book.authors.contains { candidate in
                if let expected = author.providerID, let actual = candidate.providerID { return actual == expected }
                return candidate.name.localizedCaseInsensitiveCompare(author.name) == .orderedSame
            }
        }, nextOffset: page.nextOffset)
    }

    func detail(id: String) async throws -> LibriVoxBook {
        let data = try await request("audiobooks", parameters: [("id", id), ("extended", "1"), ("coverart", "1")])
        guard let book = try decodeBooks(data).first(where: { $0.id == id }) else { throw LibriVoxError.bookUnavailable }
        return book
    }

    func chapters(for book: LibriVoxBook) async throws -> [LibriVoxChapter] {
        guard book.chapters.isEmpty else { return book.chapters }
        do {
            let data = try await request("audiotracks", parameters: [("project_id", book.id)])
            let tracks = try JSONDecoder().decode(TrackFeed.self, from: data)
            return LibriVoxChapter.playable(tracks.sections ?? [])
        } catch LibriVoxError.http(404) {
            return []
        }
    }

    private func page(_ parameters: [(String, String)], offset: Int) async throws -> LibriVoxBookPage {
        let offset = max(0, offset)
        var query = parameters + [("limit", String(Self.pageSize)), ("coverart", "1")]
        if offset > 0 { query.append(("offset", String(offset))) }
        do {
            let records = try decodeBooks(try await request("audiobooks", parameters: query))
            return LibriVoxBookPage(books: LibriVoxBook.unique(records),
                                    nextOffset: records.count == Self.pageSize ? offset + records.count : nil)
        } catch LibriVoxError.http(404) {
            return LibriVoxBookPage(books: [], nextOffset: nil)
        }
    }

    private func request(_ endpoint: String, parameters: [(String, String)]) async throws -> Data {
        let address = baseURL.appending(path: "api/feed/\(endpoint)/")
        guard var components = URLComponents(url: address, resolvingAgainstBaseURL: false) else { throw LibriVoxError.invalidResponse }
        components.queryItems = [("format", "json")].map { URLQueryItem(name: $0.0, value: $0.1) }
            + parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw LibriVoxError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await send(request)
        guard (200..<300).contains(status) else { throw LibriVoxError.http(status) }
        return data
    }

    private func decodeBooks(_ data: Data) throws -> [LibriVoxBook] {
        try JSONDecoder().decode(BookFeed.self, from: data).books ?? []
    }

    private struct BookFeed: Decodable { let books: [LibriVoxBook]? }
    private struct TrackFeed: Decodable { let sections: [LibriVoxRawChapter]? }
}

enum LibriVoxError: LocalizedError {
    case invalidResponse
    case bookUnavailable
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Moonfin couldn’t read the LibriVox response."
        case .bookUnavailable: "LibriVox couldn’t find this recording."
        case .http(429): "LibriVox is receiving too many requests. Try again shortly."
        case .http(let status): "LibriVox returned HTTP \(status)."
        }
    }
}

struct LibriVoxBookPage: Sendable {
    let books: [LibriVoxBook]
    let nextOffset: Int?
}

struct LibriVoxAuthor: Decodable, Identifiable, Hashable, Sendable {
    let providerID: String?
    let firstName: String
    let lastName: String

    var id: String { providerID.map { "id:\($0)" } ?? "name:\(name.lowercased())" }
    var name: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }

    enum CodingKeys: String, CodingKey { case id, firstName = "first_name", lastName = "last_name" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        providerID = values.scalar(.id)
        firstName = values.scalar(.firstName) ?? ""
        lastName = values.scalar(.lastName) ?? ""
    }
}

struct LibriVoxAuthorGroup: Identifiable, Sendable {
    let author: LibriVoxAuthor
    let books: [LibriVoxBook]

    var id: String { author.id }

    static func groups(in books: [LibriVoxBook]) -> [Self] {
        var groups: [String: (author: LibriVoxAuthor, books: [LibriVoxBook])] = [:]
        for book in LibriVoxBook.unique(books) {
            for author in book.authors {
                groups[author.id, default: (author, [])].books.append(book)
            }
        }
        return groups.values.map { Self(author: $0.author, books: LibriVoxBook.unique($0.books)) }.sorted {
            let comparison = $0.author.name.localizedStandardCompare($1.author.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }
}

struct LibriVoxBook: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let authors: [LibriVoxAuthor]
    let description: String
    let language: String?
    let copyrightYear: Int?
    let sectionCount: Int?
    let duration: Int?
    let genres: [String]
    let readerNames: [String]
    let chapters: [LibriVoxChapter]
    let catalogURL: URL?
    let archiveURL: URL?
    let rssURL: URL?
    let zipURL: URL?
    let coverURL: URL?

    var authorName: String { authors.first?.name ?? "Unknown Author" }

    private enum CodingKeys: String, CodingKey {
        case id, title, authors, description, language, genres, readers, sections
        case copyrightYear = "copyright_year", sectionCount = "num_sections", duration = "totaltimesecs"
        case catalog = "url_librivox", archive = "url_iarchive", rss = "url_rss", zip = "url_zip_file"
        case thumbnail = "coverart_thumbnail", cover = "coverart_jpg"
        case isbn, isbn10, isbn13, isbnTen = "isbn_10", isbnThirteen = "isbn_13"
    }

    private struct Genre: Decodable { let name: String? }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.scalar(.id) ?? ""
        title = values.scalar(.title) ?? ""
        authors = try values.decodeIfPresent([LibriVoxAuthor].self, forKey: .authors)?.filter { !$0.name.isEmpty } ?? []
        description = plainLibriVoxText(values.scalar(.description) ?? "")
        language = values.scalar(.language)
        copyrightYear = values.scalar(.copyrightYear).flatMap(Int.init)
        sectionCount = values.scalar(.sectionCount).flatMap(Int.init)
        duration = values.scalar(.duration).flatMap(Int.init)
        let listedGenres = try values.decodeIfPresent([Genre].self, forKey: .genres) ?? []
        genres = Self.uniqueNames(listedGenres.compactMap(\.name))
        let raw = try values.decodeIfPresent([LibriVoxRawChapter].self, forKey: .sections) ?? []
        chapters = LibriVoxChapter.playable(raw)
        let readers = try values.decodeIfPresent([LibriVoxReader].self, forKey: .readers) ?? []
        readerNames = Self.uniqueNames(readers.map(\.name) + raw.flatMap { $0.readers.map(\.name) })
        catalogURL = librivoxWebURL(values.scalar(.catalog))
        archiveURL = librivoxWebURL(values.scalar(.archive))
        rssURL = librivoxWebURL(values.scalar(.rss))
        zipURL = librivoxWebURL(values.scalar(.zip))
        let artwork = librivoxWebURL(values.scalar(.thumbnail)) ?? librivoxWebURL(values.scalar(.cover))
        let archiveCover = [archiveURL, zipURL].compactMap { $0 }.lazy.compactMap(Self.archiveCover).first
        let isbn = [CodingKeys.isbn, .isbn10, .isbn13, .isbnTen, .isbnThirteen].lazy
            .flatMap { values.scalars($0) }.compactMap(Self.normalizedISBN).first
        coverURL = artwork ?? archiveCover ?? isbn.flatMap { URL(string: "https://covers.openlibrary.org/b/isbn/\($0)-M.jpg?default=false") }
    }

    static func unique(_ books: [Self]) -> [Self] {
        var seen: Set<String> = []
        return books.filter { !$0.id.isEmpty && !$0.title.isEmpty && seen.insert($0.id).inserted }
    }

    private static func uniqueNames(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func archiveCover(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), host == "archive.org" || host.hasSuffix(".archive.org") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, ["details", "download", "compress"].contains(parts[0]) else { return nil }
        return URL(string: "https://archive.org/services/img/")?.appending(path: parts[1])
    }

    private static func normalizedISBN(_ input: String) -> String? {
        let isbn = input.uppercased().filter { $0.isASCII && ($0.isNumber || $0 == "X") }
        return [10, 13].contains(isbn.count) ? isbn : nil
    }
}

struct LibriVoxChapter: Equatable, Identifiable, Sendable {
    let id: String
    let number: Int
    let title: String
    let url: URL
    let duration: Int?
    let readers: [String]

    fileprivate static func playable(_ sections: [LibriVoxRawChapter]) -> [Self] {
        var seen: Set<String> = []
        return sections.enumerated().compactMap { index, section in
            guard let url = librivoxWebURL(section.listenURL) else { return nil }
            let number = section.number ?? index + 1
            let id = section.id ?? "\(number):\(url.absoluteString)"
            guard seen.insert(id).inserted else { return nil }
            return Self(id: id, number: number, title: section.title ?? "Chapter \(number)", url: url,
                        duration: section.duration, readers: section.readers.map(\.name).filter { !$0.isEmpty })
        }.sorted { $0.number < $1.number }
    }
}

private struct LibriVoxRawChapter: Decodable {
    let id: String?
    let number: Int?
    let title: String?
    let listenURL: String?
    let duration: Int?
    let readers: [LibriVoxReader]

    enum CodingKeys: String, CodingKey {
        case id, number = "section_number", title, listenURL = "listen_url", duration = "playtime", readers
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.scalar(.id)
        number = values.scalar(.number).flatMap(Int.init)
        title = values.scalar(.title)
        listenURL = values.scalar(.listenURL)
        duration = values.scalar(.duration).flatMap(Int.init)
        readers = (try? values.decode([LibriVoxReader].self, forKey: .readers)) ?? []
    }
}

private struct LibriVoxReader: Decodable {
    let name: String

    enum CodingKeys: String, CodingKey { case display = "display_name", first = "first_name", last = "last_name" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = values.scalar(.display) ?? [values.scalar(.first), values.scalar(.last)].compactMap { $0 }.joined(separator: " ")
    }
}

private struct LibriVoxScalar: Decodable {
    let text: String

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let text = try? value.decode(String.self) {
            self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            text = String(try value.decode(Int.self))
        }
    }
}

private extension KeyedDecodingContainer {
    func scalar(_ key: Key) -> String? {
        guard let value = try? decode(LibriVoxScalar.self, forKey: key), !value.text.isEmpty else { return nil }
        return value.text
    }

    func scalars(_ key: Key) -> [String] {
        if let value = scalar(key) { return [value] }
        return (try? decode([LibriVoxScalar].self, forKey: key).map(\.text)) ?? []
    }
}

private func librivoxWebURL(_ value: String?) -> URL? {
    guard let value, var url = URLComponents(string: value), let host = url.host?.lowercased(),
          url.user == nil, url.password == nil, let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return nil }
    if scheme == "http", host == "archive.org" || host.hasSuffix(".archive.org") || host == "librivox.org" || host.hasSuffix(".librivox.org") {
        url.scheme = "https"
    }
    return url.url
}

private func plainLibriVoxText(_ markup: String) -> String {
    var plain = markup.replacingOccurrences(of: #"(?i)<br\s*/?>|</p\s*>"#, with: "\n", options: .regularExpression)
        .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    let names = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": " ",
                 "&mdash;": "—", "&ndash;": "–", "&lsquo;": "‘", "&rsquo;": "’", "&ldquo;": "“", "&rdquo;": "”"]
    let entity = /&(?:[a-zA-Z]+|#[0-9]+|#[xX][a-fA-F0-9]+);/
    for match in plain.matches(of: entity).reversed() {
        let name = String(match.output)
        if let decoded = names[name] {
            plain.replaceSubrange(match.range, with: decoded)
        } else if name.hasPrefix("&#") {
            let value = name.dropFirst(2).dropLast()
            let hex = value.first?.lowercased() == "x"
            if let number = UInt32(hex ? value.dropFirst() : value, radix: hex ? 16 : 10), let character = Unicode.Scalar(number) {
                plain.replaceSubrange(match.range, with: String(character))
            }
        }
    }
    return plain.trimmingCharacters(in: .whitespacesAndNewlines)
}
