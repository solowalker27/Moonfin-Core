import Foundation

struct AudiobookSavedPlacesClient {
    let key: ReaderBookmarkKey
    private let baseURL: URL
    private let authorization: String
    private let transport: JellyfinEdlService.Transport

    struct Snapshot: Decodable {
        let bookmarks: [AudiobookBookmark]?
        let notes: [AudiobookNote]?
    }

    init?(playback: PlaybackRequest, transport: @escaping JellyfinEdlService.Transport = PlaybackHTTP.data(for:)) {
        guard let key = playback.savedPlacesKey, key.itemID != ".", key.itemID != "..",
              playback.localURL == nil, let baseURL = playback.serverURL,
              playback.serverKind == .jellyfin || playback.serverKind == .emby,
              !playback.accessToken.isEmpty, !playback.authorization.isEmpty else { return nil }
        self.key = key
        self.baseURL = baseURL
        authorization = playback.authorization
        self.transport = transport
    }

    func load() async throws -> Snapshot? {
        let (data, response) = try await transport(request())
        if [404, 405, 501].contains(response.statusCode) { return nil }
        guard response.statusCode == 200, data.count <= 8 * 1_048_576 else {
            throw MediaServerError.invalidResponse
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            let standard = Date.ISO8601FormatStyle()
            for candidate in [value, value + "Z"] {
                if let date = (try? precise.parse(candidate)) ?? (try? standard.parse(candidate)) { return date }
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid saved place timestamp.")
        }
        if let snapshot = try? decoder.decode(Snapshot.self, from: data) { return snapshot }
        return Snapshot(bookmarks: try decoder.decode([AudiobookBookmark].self, from: data), notes: nil)
    }

    func saveBookmarks(_ bookmarks: [AudiobookBookmark]) async throws {
        try await post(bookmarks, notes: false)
    }

    func saveNotes(_ notes: [AudiobookNote]) async throws {
        try await post(notes, notes: true)
    }

    private func post<Value: Encodable>(_ value: Value, notes: Bool) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        let (_, response) = try await transport(request(body: encoder.encode(value), notes: notes))
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
    }

    private func request(body: Data? = nil, notes: Bool = false) -> URLRequest {
        let path = ["Moonfin", "Bookmarks", key.itemID] + (notes ? ["Notes"] : [])
        let endpoint = path.reduce(baseURL) { $0.appending(component: $1) }
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}
