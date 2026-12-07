import Darwin
import Foundation

enum PlexMoonbaseError: LocalizedError {
    case insecureAddress, unavailableAccount, protectedProfiles

    var errorDescription: String? {
        switch self {
        case .insecureAddress: "Use HTTPS for a Moonbase address outside your local network."
        case .unavailableAccount: "Relink this Plex account to configure its Moonbase connection."
        case .protectedProfiles: "Remove Moonbase profile PINs for this server from this device before changing its address."
        }
    }
}

struct PlexMoonbaseEndpoint: Equatable, Sendable {
    let baseURL: URL

    init(_ address: String) throws {
        let url = try ServerAddress.parse(address)
        guard let host = url.host, host.lowercased() != "plex.tv", !host.lowercased().hasSuffix(".plex.tv") else {
            throw ConnectionError.invalidAddress
        }
        guard url.scheme == "https" || Self.isLocal(host) else { throw PlexMoonbaseError.insecureAddress }
        baseURL = url
    }

    static func suggested(for server: URL) -> URL? {
        guard let host = server.host else { return nil }
        let labels = host.lowercased().split(separator: ".")
        let companionHost: String
        if labels.count == 4, labels[2] == "plex", labels[3] == "direct",
           labels[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
            companionHost = labels[0].replacingOccurrences(of: "-", with: ".")
        } else {
            companionHost = host
        }
        guard isLocal(companionHost) else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        let unbracketed = companionHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        components.host = unbracketed.contains(":") ? "[\(unbracketed)]" : unbracketed
        components.port = 32500
        return components.url
    }

    private static func isLocal(_ name: String) -> Bool {
        let host = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let pieces = host.split(separator: ".")
        if pieces.count == 4 {
            let octets = pieces.compactMap { piece in
                piece.utf8.allSatisfy { (48...57).contains($0) } ? UInt8(piece) : nil
            }
            if octets.count == 4 {
                return octets[0] == 10 || octets[0] == 127 ||
                    (octets[0] == 172 && (16...31).contains(octets[1])) ||
                    (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254)
            }
        }
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return false }
        return withUnsafeBytes(of: &address) { bytes in
            host == "::1" || bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
        }
    }
}

struct PlexMoonbaseCompanion: Sendable {
    let endpoint: PlexMoonbaseEndpoint
    var transport: MoonbasePINClient.Transport = PlexMoonbaseCompanion.defaultTransport

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static let defaultTransport: MoonbasePINClient.Transport = { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw MediaServerError.invalidResponse }
        return (data, response)
    }

    static func stream(for request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw MediaServerError.invalidResponse
        }
        return (bytes, response)
    }

    func send(_ path: [String], method: String, body: Data?, account: ServerSession) async throws -> (Data, HTTPURLResponse)? {
        guard account.kind == .plex, let cloudToken = account.plexHome?.cloudToken, !cloudToken.isEmpty,
              !account.token.isEmpty, account.token != cloudToken else { return nil }

        let probe = probeRequest(for: account)
        let (data, response) = try await transport(probe)
        try Task.checkCancellation()
        guard response.url == probe.url else { return nil }
        if response.statusCode == 401 || response.statusCode == 403 { return (Data(), response) }
        guard response.statusCode == 200,
              let reply = try? JSONDecoder().decode(InstallStatus.self, from: data), reply.installed,
              reply.pinSupported != false else { return nil }

        let request = request(path, method: method, body: body, account: account)
        let result = try await transport(request)
        try Task.checkCancellation()
        return result.1.url == request.url ? result : nil
    }

    fileprivate func probeRequest(for account: ServerSession) -> URLRequest {
        request(["Moonfin", "Ping"], method: "GET", body: nil, account: account)
    }

    private func request(_ path: [String], method: String, body: Data?, account: ServerSession) -> URLRequest {
        let url = path.reduce(endpoint.baseURL) { url, segment in url.appendingPathComponent(segment) }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(account.token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    fileprivate struct InstallStatus: Decodable {
        let installed: Bool
        let pinSupported: Bool?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

struct PlexMoonbaseDiscovery: Sendable {
    var transport: MoonbasePINClient.Transport = PlexMoonbaseCompanion.defaultTransport

    func find(for account: ServerSession) async throws -> PlexMoonbaseEndpoint? {
        guard account.kind == .plex, let home = account.plexHome, !home.cloudToken.isEmpty,
              !account.token.isEmpty, account.token != home.cloudToken,
              let address = PlexMoonbaseEndpoint.suggested(for: account.baseURL),
              let endpoint = try? PlexMoonbaseEndpoint(address.absoluteString) else { return nil }
        let probe = PlexMoonbaseCompanion(endpoint: endpoint).probeRequest(for: account)
        let (data, response) = try await transport(probe)
        try Task.checkCancellation()
        guard response.url == probe.url, response.statusCode == 200,
              let status = try? JSONDecoder().decode(PlexMoonbaseCompanion.InstallStatus.self, from: data),
              status.installed else { return nil }
        return endpoint
    }
}
