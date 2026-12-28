import Foundation
import Security

enum ServerAddress {
    static func parse(_ input: String) throws -> URL {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = text.contains("://") ? text : "https://\(text)"
        guard var components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ConnectionError.invalidAddress
        }
        components.scheme = scheme
        while components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath.removeLast()
        }
        guard let url = components.url else { throw ConnectionError.invalidAddress }
        return url
    }
}

enum QuickConnectCode {
    static func normalized(_ input: String) -> String? {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return code
    }

    #if os(tvOS)
    static func approvalURL(baseURL: URL, code: String, serverVersion: String?) -> URL? {
        guard let scheme = baseURL.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let code = normalized(code.filter { !$0.isWhitespace }),
              let base = try? ServerAddress.parse(baseURL.absoluteString),
              var address = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        if let version = serverVersion?.components(separatedBy: "."),
           version.count >= 2, let major = Int(version[0]), let minor = Int(version[1]),
           major < 10 || (major == 10 && minor < 9) {
            return nil
        }
        address.percentEncodedPath += "/web/"
        address.fragment = "/quickconnect?code=\(code)"
        return address.url
    }
    #endif
}

enum ConnectionError: LocalizedError {
    case invalidAddress, keychain(OSStatus), quickConnectUnavailable, unrecognizedResponse, accountUnavailable, kidsModeLocked

    case freshSignInRequired, differentProfile

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "Enter a valid HTTP or HTTPS server address."
        case .keychain(let code): "Moonfin couldn’t update your saved accounts (\(code))."
        case .quickConnectUnavailable: "Quick Connect is unavailable on this server."
        case .unrecognizedResponse: "Moonfin couldn’t read the server response."
        case .accountUnavailable: "This account is no longer saved on this device."
        case .kidsModeLocked: "Enter the Kids Mode PIN before changing accounts."
        case .freshSignInRequired: "Sign in with your server password to open this saved profile."
        case .differentProfile: "The server signed in to a different profile."
        }
    }
}

extension ServerSession {
    var accountID: String {
        [kind.rawValue, baseURL.absoluteString, userID].joined(separator: "|")
    }
}

struct AccountKeychain {
    var service = "org.moonfin.native"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "saved-server-accounts"]
    }

    func load() throws -> [ServerSession] {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw ConnectionError.keychain(status) }
        guard let data = value as? Data else { throw ConnectionError.unrecognizedResponse }
        return try JSONDecoder().decode([ServerSession].self, from: data)
    }

    func save(_ accounts: [ServerSession]) throws {
        let data = try JSONEncoder().encode(accounts)
        let attributes = [kSecValueData as String: data]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw ConnectionError.keychain(updated) }
        var request = query
        request[kSecValueData as String] = data
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(request as CFDictionary, nil)
        guard added == errSecSuccess else { throw ConnectionError.keychain(added) }
    }
}

struct QuickConnectClient {
    struct Challenge: Decodable {
        let code: String
        let secret: String
        enum CodingKeys: String, CodingKey { case code = "Code", secret = "Secret" }
    }

    private struct Status: Decodable {
        let authenticated: Bool
        enum CodingKeys: String, CodingKey { case authenticated = "Authenticated" }
    }

    private struct Login: Decodable {
        struct User: Decodable {
            let id: String
            let name: String
            enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
        }
        let user: User
        let accessToken: String
        enum CodingKeys: String, CodingKey { case user = "User", accessToken = "AccessToken" }
    }

    let baseURL: URL
    let deviceID: String

    func initiate() async throws -> Challenge {
        let data = try await send(["QuickConnect", "Initiate"], method: "POST")
        return try JSONDecoder().decode(Challenge.self, from: data)
    }

    #if os(tvOS)
    func webApprovalURL(for code: String) async -> URL? {
        struct PublicInfo: Decodable {
            let version: String?
            enum CodingKeys: String, CodingKey { case version = "Version" }
        }
        let data = try? await send(["System", "Info", "Public"])
        let version = data.flatMap { try? JSONDecoder().decode(PublicInfo.self, from: $0).version }
        return QuickConnectCode.approvalURL(baseURL: baseURL, code: code, serverVersion: version)
    }
    #endif

    func wait(for challenge: Challenge) async throws -> ServerSession {
        for _ in 0..<120 {
            let data = try await send(["QuickConnect", "Connect"], query: [
                URLQueryItem(name: "Secret", value: challenge.secret)
            ])
            let current = try JSONDecoder().decode(Status.self, from: data)
            try Task.checkCancellation()
            if current.authenticated {
                let body = try JSONEncoder().encode(["Secret": challenge.secret])
                let result = try await send(["Users", "AuthenticateWithQuickConnect"], method: "POST", body: body)
                let login = try JSONDecoder().decode(Login.self, from: result)
                guard !login.accessToken.isEmpty, !login.user.id.isEmpty else {
                    throw ConnectionError.unrecognizedResponse
                }
                struct PublicInfo: Decodable {
                    let serverName: String
                    enum CodingKeys: String, CodingKey { case serverName = "ServerName" }
                }
                let info = try? await send(["System", "Info", "Public"])
                let name = info.flatMap { try? JSONDecoder().decode(PublicInfo.self, from: $0).serverName }
                return ServerSession(
                    baseURL: baseURL, serverName: name ?? baseURL.host ?? "Jellyfin", kind: .jellyfin,
                    userID: login.user.id, userName: login.user.name, token: login.accessToken, deviceID: deviceID
                )
            }
            try await Task.sleep(for: .seconds(2))
        }
        throw ConnectionError.quickConnectUnavailable
    }

    func authorize(_ code: String, account: ServerSession) async throws -> Bool {
        let data = try await send(["QuickConnect", "Authorize"], method: "POST", query: [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "userId", value: account.userID)
        ], account: account)
        return try JSONDecoder().decode(Bool.self, from: data)
    }

    private func send(
        _ path: [String], method: String = "GET", query: [URLQueryItem] = [],
        account: ServerSession? = nil, body: Data? = nil
    ) async throws -> Data {
        let server = MediaServer(session: account ?? ServerSession(
            baseURL: baseURL, serverName: "Jellyfin", kind: .jellyfin,
            userID: "", userName: "", token: "", deviceID: deviceID
        ))
        do {
            let request = try server.request(path: path, query: query, method: method, body: body)
            return try await server.send(request)
        } catch MediaServerError.http(404) {
            throw ConnectionError.quickConnectUnavailable
        }
    }
}
