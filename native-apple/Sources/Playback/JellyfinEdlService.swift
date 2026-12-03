import Foundation

struct JellyfinEdlError: LocalizedError {
    let message: String
    var statusCode: Int? = nil

    var errorDescription: String? { message }
}

struct JellyfinEdlService {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)

    let serverURL: URL
    let authorization: String
    let transport: Transport

    private static let limit = 1_048_576

    init(
        serverURL: URL,
        authorization: String,
        transport: @escaping Transport = PlaybackHTTP.data(for:)
    ) {
        self.serverURL = serverURL
        self.authorization = authorization
        self.transport = transport
    }

    func load(itemID: String, mediaSourceID: String?) async throws -> EdlPlaybackPolicy? {
        guard Self.isGUID(itemID), mediaSourceID.map(Self.isGUID) ?? true else { return nil }

        var url = serverURL.appending(path: "Plugins/Edl/ByItem").appending(component: itemID)
        if let mediaSourceID {
            url = url.appending(queryItems: [URLQueryItem(name: "mediaSourceId", value: mediaSourceID)])
        }
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("text/plain, application/json", forHTTPHeaderField: "Accept")

        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport(request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw JellyfinEdlError(message: "Could not reach the Jellyfin EDL plugin.")
        }

        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else {
            var message = "The Jellyfin EDL plugin returned HTTP \(response.statusCode)."
            if response.statusCode == 422, let details = Self.diagnostics(from: data) {
                message += "\n" + details
            }
            throw JellyfinEdlError(message: message, statusCode: response.statusCode)
        }
        guard data.count <= Self.limit else {
            throw JellyfinEdlError(message: "The Simple EDL file exceeds 1 MiB.")
        }
        guard let text = Self.decode(data) else {
            throw JellyfinEdlError(message: "The Simple EDL text could not be decoded.")
        }

        do {
            return try EdlPlaybackPolicy.parse(text)
        } catch {
            throw JellyfinEdlError(message: error.localizedDescription)
        }
    }

    private static func isGUID(_ id: String) -> Bool {
        guard id.utf8.count == 32 || id.utf8.count == 36 else { return false }
        if id.utf8.count == 36 { return UUID(uuidString: id) != nil }
        return id.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    private static func decode(_ data: Data) -> String? {
        switch Array(data.prefix(4)) {
        case [0xff, 0xfe, 0, 0]: String(data: data.dropFirst(4), encoding: .utf32LittleEndian)
        case [0, 0, 0xfe, 0xff]: String(data: data.dropFirst(4), encoding: .utf32BigEndian)
        default:
            switch Array(data.prefix(2)) {
            case [0xff, 0xfe]: String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
            case [0xfe, 0xff]: String(data: data.dropFirst(2), encoding: .utf16BigEndian)
            default: String(data: data, encoding: .utf8)
            }
        }
    }

    private static func diagnostics(from data: Data) -> String? {
        guard data.count <= limit,
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = (body["diagnostics"] ?? body["Diagnostics"]) as? [[String: Any]] else { return nil }
        let lines: [String] = entries.prefix(5).compactMap { entry in
            guard let message = (entry["message"] ?? entry["Message"]) as? String,
                  !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let summary = message.count > 300 ? String(message.prefix(300)) + "…" : message
            if let line = (entry["lineNumber"] ?? entry["LineNumber"]) as? Int, line > 0 {
                return "Line \(line): \(summary)"
            }
            return summary
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

enum PlaybackHTTP {
    private static let session = URLSession(configuration: .ephemeral, delegate: Redirects(), delegateQueue: nil)

    static func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let result: (Data, URLResponse)
        if let transport = try MediaServer.clientCertificateTransport(for: request) {
            result = try await transport.data(for: request)
        } else {
            result = try await session.data(for: request)
        }
        let (data, response) = result
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && (lhs.port ?? defaultPort(lhs)) == (rhs.port ?? defaultPort(rhs))
    }

    static func redirectedRequest(from original: URLRequest, to request: URLRequest) -> URLRequest? {
        guard let source = original.url, let destination = request.url,
              sameOrigin(source, destination) else { return nil }
        var redirected = request
        redirected.setValue(original.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
        if destination.query() == nil,
           let query = URLComponents(url: source, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
           var components = URLComponents(url: destination, resolvingAgainstBaseURL: false) {
            components.percentEncodedQuery = query
            redirected.url = components.url
        }
        return redirected
    }

    private static func defaultPort(_ url: URL) -> Int {
        url.scheme?.lowercased() == "https" ? 443 : 80
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let original = task.originalRequest else { return nil }
            return redirectedRequest(from: original, to: request)
        }
    }
}
