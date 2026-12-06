#if os(iOS)
import Foundation

enum PlexDownloadFailure: LocalizedError {
    case notAllowed, multipart, invalidSource

    var errorDescription: String? {
        switch self {
        case .notAllowed: "This Plex profile doesn’t have permission to download."
        case .multipart: "Download is unavailable for this title because Plex split it into several files."
        case .invalidSource: "Plex didn’t provide an original file for this version."
        }
    }
}

struct PlexDownloadClient {
    struct PreparedRequest {
        let request: URLRequest
        let estimatedBytes: Int64?
    }

    let server: MediaServer
    var transport: (URLRequest) async throws -> Data = MediaServer.sendRequest

    func isAllowed() async throws -> Bool {
        let root = try authorized(path: "/")
        let data = try await transport(root)
        return try JSONDecoder().decode(Availability.self, from: data).container.allowSync
    }

    func request(itemID: String, mediaSourceID: String?) async throws -> PreparedRequest {
        guard try await isAllowed() else { throw PlexDownloadFailure.notAllowed }
        let metadata = try await transport(server.request(for: .detail(itemID)))
        let media: PlexCatalog.Playable
        do {
            media = try PlexCatalog.decodePlayback(metadata, preferredID: mediaSourceID)
        } catch PlexCatalog.PlaybackMetadataError.missingPartDurations {
            throw PlexDownloadFailure.multipart
        } catch {
            throw PlexDownloadFailure.invalidSource
        }
        guard media.parts.count == 1, let part = media.parts.first else { throw PlexDownloadFailure.multipart }
        guard let resource = URLComponents(string: part.key),
              resource.path.hasPrefix("/library/parts/"), resource.scheme == nil,
              resource.host == nil, resource.fragment == nil else { throw PlexDownloadFailure.invalidSource }
        var address = resource
        let query = (address.queryItems ?? []).filter { $0.name.caseInsensitiveCompare("download") != .orderedSame }
        address.queryItems = query + [URLQueryItem(name: "download", value: "1")]
        guard let path = address.string else { throw PlexDownloadFailure.invalidSource }
        var request = try authorized(path: path)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        return PreparedRequest(request: request, estimatedBytes: part.size)
    }

    private func authorized(path: String) throws -> URLRequest {
        let url = try PlexCatalog.url(base: server.session.baseURL, path: path)
        var request = URLRequest(url: url)
        server.authorize(&request)
        return request
    }

    private struct Availability: Decodable {
        let container: Policy
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
    }

    private struct Policy: Decodable {
        let allowSync: Bool
        enum CodingKeys: String, CodingKey { case allowSync }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if let flag = try? fields.decode(Bool.self, forKey: .allowSync) {
                allowSync = flag
            } else if let number = try? fields.decode(Int.self, forKey: .allowSync) {
                allowSync = number == 1
            } else {
                let flag = (try? fields.decode(String.self, forKey: .allowSync))?.lowercased()
                allowSync = flag == "1" || flag == "true"
            }
        }
    }
}
#endif
