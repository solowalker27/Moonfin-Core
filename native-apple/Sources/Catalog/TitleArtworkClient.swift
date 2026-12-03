import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TitleArtworkError: LocalizedError {
    case changed, invalidImage

    var errorDescription: String? {
        switch self {
        case .changed: "The artwork changed on the server. Refresh the list and review the image again."
        case .invalidImage: "Moonfin couldn’t read or prepare this image."
        }
    }
}

struct TitleArtworkClient {
    enum Kind: String, CaseIterable, Decodable, Identifiable {
        case primary = "Primary", backdrop = "Backdrop", logo = "Logo", thumbnail = "Thumb", banner = "Banner"
        var id: Self { self }
        var name: String { self == .thumbnail ? "Thumbnail" : rawValue }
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

    private let session: ServerSession
    private let administration: ServerAdministrationClient

    init(session: ServerSession, administration: ServerAdministrationClient? = nil) {
        self.session = session
        self.administration = administration ?? ServerAdministrationClient(session: session)
    }

    func images(itemID: String) async throws -> [Entry] {
        struct Record: Decodable {
            let value: Entry?
            init(from decoder: Decoder) throws { value = try? Entry(from: decoder) }
        }
        let data = try await administration.administrationRequest(path: ["Items", itemID, "Images"])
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

    func upload(itemID: String, type: Kind, bytes: Data, format: Format) async throws {
        guard (1...10_485_760).contains(bytes.count) else { throw TitleArtworkError.invalidImage }
        _ = try await administration.administrationRequest(path: ["Items", itemID, "Images", type.rawValue],
            method: "POST", body: bytes.base64EncodedData(), contentType: format.mime)
    }

    func remove(itemID: String, entry: Entry) async throws {
        let current = try await images(itemID: itemID)
        guard current.contains(entry) else { throw TitleArtworkError.changed }
        let name = session.kind == .emby ? "Index" : "ImageIndex"
        let query = entry.index.map { [URLQueryItem(name: name, value: String($0))] } ?? []
        _ = try await administration.administrationRequest(path: ["Items", itemID, "Images", entry.type.rawValue],
            query: query, method: "DELETE")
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
