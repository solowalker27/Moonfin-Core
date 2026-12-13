import CoreGraphics
import Foundation
import ImageIO

struct SiloStoryboard: Sendable {
    struct Tile: Equatable, Sendable {
        let sheetURL: URL
        let rect: CGRect
        let size: CGSize
        let expiresAt: Date
    }

    private struct Manifest: Decodable, Sendable {
        struct Sheet: Decodable, Sendable {
            let index: Int
            let url: String
        }

        let fileID: String
        let width: Int
        let height: Int
        let columns: Int
        let rows: Int
        let interval: Int
        let count: Int
        let sheets: [Sheet]
        let expiresAt: String

        enum CodingKeys: String, CodingKey {
            case fileID = "file_id", width = "thumbnail_width", height = "thumbnail_height"
            case columns = "tile_columns", rows = "tile_rows", interval = "interval_ms"
            case count = "thumbnail_count", sheets, expiresAt = "expires_at"
        }
    }

    private struct SignedSheet: Sendable {
        let url: URL
        let expiresAt: Date
    }

    private let manifest: Manifest
    private let sheets: [SignedSheet]
    private let tilesPerSheet: Int
    private let refreshAt: Date

    init(data: Data, fileID: String, server: URL, now: Date) throws {
        guard data.count <= 1_048_576 else { throw SiloClientError.invalidResponse }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.fileID.utf8.elementsEqual(fileID.utf8),
              (1...8192).contains(manifest.width), (1...8192).contains(manifest.height),
              (1...(8192 / manifest.width)).contains(manifest.columns), (1...(8192 / manifest.height)).contains(manifest.rows),
              manifest.width * manifest.columns * manifest.height * manifest.rows <= 24_000_000,
              manifest.interval > 0, manifest.count > 0, (1...256).contains(manifest.sheets.count) else {
            throw SiloClientError.invalidResponse
        }
        let tilesPerSheet = manifest.columns * manifest.rows
        guard manifest.sheets.count == 1 + (manifest.count - 1) / tilesPerSheet,
              let expiry = Self.date(manifest.expiresAt), expiry > now else { throw SiloClientError.invalidResponse }

        let sheets = try manifest.sheets.enumerated().map { index, sheet in
            guard sheet.index == index, let signed = Self.signedSheet(sheet.url, fileID: fileID,
                                                                    server: server, expiresAt: expiry, now: now) else {
                throw SiloClientError.invalidResponse
            }
            return signed
        }
        self.manifest = manifest
        self.sheets = sheets
        self.tilesPerSheet = tilesPerSheet
        refreshAt = (sheets.map(\.expiresAt).min() ?? expiry).addingTimeInterval(-120)
    }

    func needsRefresh(at now: Date) -> Bool { now >= refreshAt }

    func tile(at sourceSeconds: Double, now: Date) -> Tile? {
        guard sourceSeconds.isFinite, sourceSeconds >= 0 else { return nil }
        let local = (sourceSeconds * 1_000 / Double(manifest.interval)).rounded(.down)
        guard let index = Int(exactly: min(local, Double(manifest.count - 1))) else { return nil }
        let sheet = sheets[index / tilesPerSheet]
        guard sheet.expiresAt > now else { return nil }
        let cell = index % tilesPerSheet
        return Tile(sheetURL: sheet.url,
                    rect: CGRect(x: cell % manifest.columns * manifest.width, y: cell / manifest.columns * manifest.height,
                                 width: manifest.width, height: manifest.height),
                    size: CGSize(width: manifest.width * manifest.columns, height: manifest.height * manifest.rows),
                    expiresAt: sheet.expiresAt)
    }

    private static func date(_ raw: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
            ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }

    private static func signedSheet(_ raw: String, fileID: String, server: URL,
                                    expiresAt: Date, now: Date) -> SignedSheet? {
        guard (1...8_192).contains(raw.utf8.count), raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.hasPrefix("//"), let parts = URLComponents(string: raw),
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath.lowercased()
        guard !path.contains("\\"),
              !["%2e", "%2f", "%5c", "%25"].contains(where: path.contains) else { return nil }
        let basePath = server.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let mount = basePath.isEmpty ? "" : "/" + basePath
        let route = "/api/v2/artwork/trickplay/"
        let url: URL
        let relative: String
        if parts.scheme != nil {
            guard let absolute = parts.url, PlaybackHTTP.sameOrigin(absolute, server),
                  parts.path.hasPrefix(mount + route) else { return nil }
            url = absolute
            relative = String(parts.path.dropFirst((mount + route).count))
        } else {
            guard parts.host == nil, parts.path.hasPrefix(route),
                  var mounted = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
            mounted.path = mount + parts.path
            mounted.percentEncodedQuery = parts.percentEncodedQuery
            guard let absolute = mounted.url, PlaybackHTTP.sameOrigin(absolute, server) else { return nil }
            url = absolute
            relative = String(parts.path.dropFirst(route.count))
        }
        let segments = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 3, segments[0].utf8.elementsEqual(fileID.utf8),
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") }),
              ["jpg", "jpeg"].contains((String(segments[2]) as NSString).pathExtension.lowercased()),
              let query = parts.queryItems, query.count == 2,
              let signature = query.first(where: { $0.name == "sig" })?.value,
              !signature.isEmpty, signature.utf8.count <= 1024,
              let rawExpiry = query.first(where: { $0.name == "exp" })?.value,
              let stamp = Int64(rawExpiry), stamp > 0, String(stamp) == rawExpiry else { return nil }

        let deadline = min(expiresAt, Date(timeIntervalSince1970: Double(stamp)))
        guard deadline > now else { return nil }
        return SignedSheet(url: url, expiresAt: deadline)
    }
}

enum SiloStoryboardImages {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func filmstripPreview(_ croppedTile: CGImage) -> CGImage? {
        // A crop can retain the full sheet backing it. Keep each small neighboring tile independent.
        let scale = min(1, 480 / CGFloat(max(croppedTile.width, croppedTile.height)))
        let width = max(1, Int(CGFloat(croppedTile.width) * scale))
        let height = max(1, Int(CGFloat(croppedTile.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(croppedTile, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func load(_ tile: SiloStoryboard.Tile, isCurrent: @escaping @Sendable () async -> Bool) async throws -> CGImage {
        guard await isCurrent(), tile.expiresAt > .now, !Task.isCancelled else { throw CancellationError() }
        var request = URLRequest(url: tile.sheetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        let (body, response) = try await session.bytes(for: request)
        defer { body.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == tile.sheetURL,
              http.mimeType == "image/jpeg" else { throw SiloClientError.invalidResponse }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(body, expectedLength: http.expectedContentLength,
                                                  limit: 8 * 1_048_576, oversizedError: SiloClientError.invalidResponse)
        } onCancel: {
            body.task.cancel()
        }
        guard await isCurrent(), tile.expiresAt > .now, !Task.isCancelled else { throw CancellationError() }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = details[kCGImagePropertyPixelWidth] as? Int, width == Int(tile.size.width),
              let height = details[kCGImagePropertyPixelHeight] as? Int, height == Int(tile.size.height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw SiloClientError.invalidResponse }
        return image
    }
}
