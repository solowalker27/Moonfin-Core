import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TitleArtworkError: LocalizedError {
    case changed, invalidImage, unavailableCategory

    var errorDescription: String? {
        switch self {
        case .changed: "The artwork changed on the server. Refresh the list and review the image again."
        case .invalidImage: "Moonfin couldn’t read or prepare this image."
        case .unavailableCategory: "This title no longer supports the selected artwork type."
        }
    }
}

struct TitleArtworkClient: Sendable {
    enum Kind: String, CaseIterable, Decodable, Identifiable, Sendable {
        case primary = "Primary", backdrop = "Backdrop", logo = "Logo", thumbnail = "Thumb", banner = "Banner"
        case art = "Art", disc = "Disc"
        var id: Self { self }
        var name: String { self == .thumbnail ? "Thumbnail" : rawValue }

        static let uploads: [Self] = [.primary, .backdrop, .logo, .thumbnail, .banner]

        static func remote(for itemType: String) -> [Self] {
            switch itemType.lowercased() {
            case "movie": [.primary, .backdrop, .banner, .logo, .thumbnail, .art, .disc]
            case "series": [.primary, .backdrop, .banner, .logo, .thumbnail, .art]
            case "season": [.primary, .backdrop, .banner]
            case "episode", "audio", "book", "audiobook": [.primary]
            case "musicvideo", "boxset": [.primary, .backdrop, .banner, .logo, .thumbnail]
            case "trailer": [.primary, .backdrop, .thumbnail]
            case "musicartist": [.primary, .backdrop, .banner, .logo]
            case "musicalbum": [.primary, .backdrop, .disc]
            default: [.primary, .backdrop]
            }
        }
    }

    enum Format {
        case jpeg, png
        var type: UTType { self == .jpeg ? .jpeg : .png }
        var mime: String { self == .jpeg ? "image/jpeg" : "image/png" }
    }

    struct Entry: Decodable, Equatable, Identifiable {
        struct ID: Hashable {
            let type: Kind
            let index: Int?
        }

        let type: Kind
        let index: Int?
        let tag: String?
        var width: Int? = nil
        var height: Int? = nil
        var id: ID { ID(type: type, index: index) }

        enum CodingKeys: String, CodingKey {
            case type = "ImageType", index = "ImageIndex", tag = "ImageTag", width = "Width", height = "Height"
        }
    }

    struct RemoteImage: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let itemID: String
            let type: Kind
            let provider: String
            let url: String

            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.itemID == rhs.itemID && lhs.type == rhs.type && lhs.provider == rhs.provider
                    && lhs.url.utf8.elementsEqual(rhs.url.utf8)
            }

            func hash(into hasher: inout Hasher) {
                hasher.combine(itemID)
                hasher.combine(type)
                hasher.combine(provider)
                hasher.combine(Data(url.utf8))
            }
        }

        let id: ID
        let thumbnailURL: String?
        let width: Int?
        let height: Int?
        let language: String?
        let communityRating: Double?
        let voteCount: Int?

        var type: Kind { id.type }
        var provider: String { id.provider }
        var dimensions: String? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return "\(width) × \(height)"
        }
    }

    struct RemoteChoices: Sendable {
        let providers: [String]
        let images: [RemoteImage]
    }

    struct RemotePreviewRequest: Sendable {
        let request: URLRequest
        let requiresServerAuthorization: Bool
    }

    private struct RemoteResponse: Decodable {
        struct Record: Decodable {
            let type: String?
            let url: String?
            let thumbnailURL: String?
            let provider: String?
            let width: Int?
            let height: Int?
            let language: String?
            let communityRating: Double?
            let voteCount: Int?

            enum CodingKeys: String, CodingKey {
                case type = "Type", url = "Url", thumbnailURL = "ThumbnailUrl", provider = "ProviderName"
                case width = "Width", height = "Height", language = "Language"
                case communityRating = "CommunityRating", voteCount = "VoteCount"
            }
        }

        struct Element: Decodable {
            let value: Record?
            init(from decoder: Decoder) { value = try? Record(from: decoder) }
        }

        let images: [Element]
        let providers: [String]

        enum CodingKeys: String, CodingKey { case images = "Images", providers = "Providers" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            images = (try? fields.decode([Element].self, forKey: .images)) ?? []
            providers = (try? fields.decode([String].self, forKey: .providers)) ?? []
        }
    }

    private static let publicImages: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCredentialStorage = nil
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        return URLSession(configuration: settings)
    }()
    private static let maximumPreviewBytes = 16 * 1_048_576

    private let session: ServerSession
    private let administration: ServerAdministrationClient

    init(session: ServerSession, administration: ServerAdministrationClient? = nil) {
        self.session = session
        self.administration = administration ?? ServerAdministrationClient(session: session)
    }

    func images(itemID: String, isCurrent: ServerAdministrationClient.CurrentScope? = nil) async throws -> [Entry] {
        struct Record: Decodable {
            let value: Entry?
            init(from decoder: Decoder) throws { value = try? Entry(from: decoder) }
        }
        let data = try await administration.administrationRequest(path: ["Items", itemID, "Images"], isCurrent: isCurrent)
        let records = try JSONDecoder().decode([Record].self, from: data)
        var seen = Set<Entry.ID>()
        return records.compactMap(\.value).filter { ($0.index ?? 0) >= 0 && seen.insert($0.id).inserted }
    }

    func preview(itemID: String, entry: Entry) -> URL? {
        var components = ["Items", itemID, "Images", entry.type.rawValue]
        if let index = entry.index { components.append(String(index)) }
        var query = [URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token),
                     URLQueryItem(name: "maxWidth", value: "720")]
        if let tag = entry.tag { query.append(URLQueryItem(name: "tag", value: tag)) }
        return try? MediaServer(session: session).request(path: components, query: query).url
    }

    func upload(itemID: String, type: Kind, bytes: Data, format: Format,
                isCurrent: ServerAdministrationClient.CurrentScope? = nil) async throws {
        guard (1...10_485_760).contains(bytes.count) else { throw TitleArtworkError.invalidImage }
        _ = try await administration.administrationRequest(path: ["Items", itemID, "Images", type.rawValue],
            method: "POST", body: bytes.base64EncodedData(), contentType: format.mime, isCurrent: isCurrent)
    }

    func remove(itemID: String, entry: Entry, isCurrent: ServerAdministrationClient.CurrentScope? = nil) async throws {
        let current = try await images(itemID: itemID, isCurrent: isCurrent)
        guard current.contains(entry) else { throw TitleArtworkError.changed }
        let name = session.kind == .emby ? "Index" : "ImageIndex"
        let query = entry.index.map { [URLQueryItem(name: name, value: String($0))] } ?? []
        _ = try await administration.administrationRequest(path: ["Items", itemID, "Images", entry.type.rawValue],
            query: query, method: "DELETE", isCurrent: isCurrent)
    }

    func remoteImages(itemID: String, type: Kind, isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> RemoteChoices {
        let item = try await administration.titleMetadataItem(id: itemID, isCurrent: isCurrent)
        guard let itemType = item["Type"] as? String, Kind.remote(for: itemType).contains(type) else {
            throw TitleArtworkError.unavailableCategory
        }
        let data = try await administration.administrationRequest(path: ["Items", itemID, "RemoteImages"], query: [
            .init(name: "Type", value: type.rawValue), .init(name: "IncludeAllLanguages", value: "true"),
        ], isCurrent: isCurrent)
        let response = try JSONDecoder().decode(RemoteResponse.self, from: data)
        var accepted = Set<RemoteImage.ID>()
        let images = response.images.compactMap(\.value).compactMap { row -> RemoteImage? in
            guard row.type == nil || row.type == type.rawValue,
                  let url = row.url, approvedURL(url) != nil else { return nil }
            let id = RemoteImage.ID(itemID: itemID, type: type, provider: row.provider ?? "", url: url)
            guard accepted.insert(id).inserted else { return nil }
            return RemoteImage(id: id, thumbnailURL: row.thumbnailURL, width: row.width, height: row.height,
                               language: row.language, communityRating: row.communityRating, voteCount: row.voteCount)
        }
        var seenProviders = Set<String>()
        let providers = (response.providers + images.map(\.provider)).filter { !$0.isEmpty && seenProviders.insert($0).inserted }
        return RemoteChoices(providers: providers, images: images)
    }

    func useRemoteImage(itemID: String, image: RemoteImage, isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard image.id.itemID == itemID else { throw TitleArtworkError.changed }
        let available = try await remoteImages(itemID: itemID, type: image.type, isCurrent: isCurrent)
        guard available.images.contains(where: { $0.id == image.id }) else { throw TitleArtworkError.changed }
        _ = try await administration.administrationRequest(path: ["Items", itemID, "RemoteImages", "Download"], query: [
            .init(name: "Type", value: image.type.rawValue), .init(name: "ImageUrl", value: image.id.url),
        ], method: "POST", isCurrent: isCurrent)
    }

    func remotePreviewRequest(for image: RemoteImage, thumbnail: Bool) -> RemotePreviewRequest? {
        let preferred = thumbnail ? image.thumbnailURL.flatMap(approvedURL) : nil
        guard let url = preferred ?? approvedURL(image.id.url) else { return nil }
        let authorized = isServerURL(url)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        if authorized { MediaServer(session: session).authorize(&request) }
        return RemotePreviewRequest(request: request, requiresServerAuthorization: authorized)
    }

    func remotePreview(for image: RemoteImage, thumbnail: Bool,
                       isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> CGImage {
        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard let preview = remotePreviewRequest(for: image, thumbnail: thumbnail) else { throw TitleArtworkError.invalidImage }
        let body: URLSession.AsyncBytes
        let response: URLResponse
        if preview.requiresServerAuthorization {
            let authenticated = try await MediaServer.stream(for: preview.request)
            body = authenticated.0
            response = authenticated.1
        } else {
            (body, response) = try await Self.publicImages.bytes(for: preview.request)
        }
        defer { body.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TitleArtworkError.invalidImage
        }
        let data = try await withTaskCancellationHandler {
            try await Self.readPreviewData(body, expectedLength: http.expectedContentLength, limit: Self.maximumPreviewBytes)
        } onCancel: {
            body.task.cancel()
        }
        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnail ? 400 : 1_600,
              ] as CFDictionary) else { throw TitleArtworkError.invalidImage }
        return image
    }

    static func readPreviewData<Bytes: AsyncSequence>(_ bytes: Bytes, expectedLength: Int64, limit: Int) async throws -> Data
    where Bytes.Element == UInt8 {
        guard expectedLength <= Int64(limit) else { throw TitleArtworkError.invalidImage }
        var data = Data()
        if expectedLength > 0 { data.reserveCapacity(Int(expectedLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw TitleArtworkError.invalidImage }
            data.append(byte)
        }
        return data
    }

    private func approvedURL(_ raw: String) -> URL? {
        guard !raw.isEmpty, raw == raw.trimmingCharacters(in: .whitespacesAndNewlines), !raw.hasPrefix("//"),
              let url = URL(string: raw, relativeTo: session.baseURL.appendingPathComponent("", isDirectory: true))?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        let containsServerToken = !session.token.isEmpty && (url.absoluteString.removingPercentEncoding ?? url.absoluteString).contains(session.token)
        return isServerURL(url) || !containsServerToken ? url : nil
    }

    private func isServerURL(_ url: URL) -> Bool {
        let base = session.baseURL
        guard let scheme = url.scheme?.lowercased(), scheme == base.scheme?.lowercased(),
              url.host?.lowercased() == base.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        guard (url.port ?? defaultPort) == (base.port ?? defaultPort) else { return false }
        guard !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else { return false }
        let prefix = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return prefix.isEmpty || url.path == "/\(prefix)" || url.path.hasPrefix("/\(prefix)/")
    }

    static func prepare(_ input: Data, format: Format) throws -> Data {
        guard (1...25_165_824).contains(input.count),
              let imageSource = CGImageSourceCreateWithData(input as CFData, nil) else { throw TitleArtworkError.invalidImage }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4_096]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            throw TitleArtworkError.invalidImage
        }
        let output = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(output, format.type.identifier as CFString, 1, nil) else {
            throw TitleArtworkError.invalidImage
        }
        CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else { throw TitleArtworkError.invalidImage }
        return output as Data
    }
}
