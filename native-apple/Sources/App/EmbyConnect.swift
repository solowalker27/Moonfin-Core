import Foundation
import SwiftUI

struct EmbyConnectServer: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let accessKey: String
    let url: String?
    let localAddress: String?

    var candidateAddresses: [URL] {
        var addresses: [URL] = []
        for value in [url, localAddress].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }) where !value.isEmpty {
            let possibilities = value.contains("://") ? [value] : ["https://\(value)", "http://\(value)"]
            for guess in possibilities {
                guard var components = URLComponents(string: guess) else { continue }
                components.query = nil
                components.fragment = nil
                guard let address = components.url?.absoluteString,
                      let candidate = try? ServerAddress.parse(address),
                      !addresses.contains(candidate) else { continue }
                addresses.append(candidate)
            }
        }
        return addresses
    }
}

struct EmbyConnectSession: Sendable {
    let userID: String
    let userName: String
    let servers: [EmbyConnectServer]
}

enum EmbyConnectError: LocalizedError, Equatable {
    case invalidCredentials, invalidResponse, unavailable, http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidCredentials: "Emby Connect rejected the username or password."
        case .invalidResponse: "Moonfin couldn’t read the Emby Connect response."
        case .unavailable: "Moonfin couldn’t find a usable address for this Emby server."
        case .http(let status): "Emby Connect returned HTTP \(status)."
        }
    }
}

struct EmbyConnectClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let loginURL = URL(string: "https://connect.emby.media/service/user/authenticate")!
    private static let serversURL = URL(string: "https://connect.emby.media/service/servers")!

    let deviceID: String
    private let transport: Transport

    init(deviceID: String, transport: Transport? = nil) {
        self.deviceID = deviceID
        self.transport = transport ?? { try await MediaServer.response(for: $0) }
    }

    func signIn(username: String, password: String) async throws -> EmbyConnectSession {
        let credentials = [("nameOrEmail", username), ("rawpw", password)]
        var signInRequest = request(Self.loginURL)
        signInRequest.httpMethod = "POST"
        signInRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        signInRequest.httpBody = Data(credentials.map { "\($0.0)=\(Self.formEncoded($0.1))" }.joined(separator: "&").utf8)
        var (signInData, response) = try await transport(signInRequest)
        if response.statusCode == 415 {
            // The cloud API also documents JSON for this endpoint. Only retry content negotiation.
            signInRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            signInRequest.httpBody = try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: credentials))
            (signInData, response) = try await transport(signInRequest)
        }
        if [400, 401].contains(response.statusCode) { throw EmbyConnectError.invalidCredentials }
        try Self.checkStatus(response)

        guard let account = try Self.payload(signInData) as? [String: Any] else {
            throw EmbyConnectError.invalidResponse
        }
        let profile = (account["User"] ?? account["user"]) as? [String: Any] ?? account
        guard let token = Self.string(account, "AccessToken", "accessToken", "ConnectAccessToken", "connectAccessToken"),
              Self.headerSafe(token),
              let userID = Self.string(profile, "Id", "UserId", "ConnectUserId", "connectUserId") else {
            throw EmbyConnectError.invalidResponse
        }
        let url = try Self.url(Self.serversURL, query: [URLQueryItem(name: "userId", value: userID)])
        var serverRequest = request(url)
        serverRequest.setValue(token, forHTTPHeaderField: "X-Connect-UserToken")
        let (serverData, serverResponse) = try await transport(serverRequest)
        try Self.checkStatus(serverResponse)

        let result = try Self.payload(serverData)
        let envelope = result as? [String: Any]
        guard let servers = (result as? [[String: Any]]) ?? ((envelope?["Items"] ?? envelope?["Servers"]) as? [[String: Any]]) else {
            throw EmbyConnectError.invalidResponse
        }
        var discovered = Set<String>()
        let choices = servers.compactMap { fields -> EmbyConnectServer? in
            guard let id = Self.string(fields, "SystemId"),
                  let key = Self.string(fields, "AccessKey", "ConnectAccessKey", "UserAccessToken"), Self.headerSafe(key),
                  discovered.insert(id).inserted else { return nil }
            return EmbyConnectServer(
                id: id, name: Self.string(fields, "Name") ?? "Emby", accessKey: key,
                url: Self.string(fields, "Url", "Address"), localAddress: Self.string(fields, "LocalAddress", "LocalAddress1")
            )
        }
        return EmbyConnectSession(
            userID: userID, userName: Self.string(profile, "Name", "Username") ?? username, servers: choices
        )
    }

    func connect(_ server: EmbyConnectServer, from account: EmbyConnectSession) async throws -> ServerSession {
        guard account.servers.contains(server), Self.headerSafe(server.accessKey) else {
            throw EmbyConnectError.invalidResponse
        }
        var lastError: Error = EmbyConnectError.unavailable
        for address in server.candidateAddresses {
            for base in Self.exchangeBaseAddresses(for: address) {
                try Task.checkCancellation()
                do {
                    return try await exchange(server, from: account, base: base)
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
        }
        throw lastError
    }

    private func exchange(_ server: EmbyConnectServer, from account: EmbyConnectSession, base: URL) async throws -> ServerSession {
        let address = base.appendingPathComponent("Connect").appendingPathComponent("Exchange")
        let url = try Self.url(address, query: [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "ConnectUserId", value: account.userID)
        ])
        var exchangeRequest = request(url)
        exchangeRequest.setValue(server.accessKey, forHTTPHeaderField: "X-Emby-Token")
        let anonymous = ServerSession(
            baseURL: base, serverName: server.name, kind: .emby,
            userID: "", userName: "", token: "", deviceID: deviceID
        )
        exchangeRequest.setValue(anonymous.authorization, forHTTPHeaderField: "X-Emby-Authorization")
        let (data, response) = try await transport(exchangeRequest)
        try Self.checkStatus(response)
        guard let result = try Self.payload(data) as? [String: Any],
              let localID = Self.string(result, "LocalUserId", "localUserId"),
              let token = Self.string(result, "AccessToken", "accessToken"), Self.headerSafe(token) else {
            throw EmbyConnectError.invalidResponse
        }
        return ServerSession(
            baseURL: base, serverName: server.name, kind: .emby,
            userID: localID, userName: account.userName, token: token, deviceID: deviceID
        )
    }

    private func request(_ url: URL) -> URLRequest {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Moonfin/\(version)", forHTTPHeaderField: "X-Application")
        return request
    }

    private static func exchangeBaseAddresses(for address: URL) -> [URL] {
        guard var components = URLComponents(url: address, resolvingAgainstBaseURL: false) else { return [address] }
        components.path = "/emby"
        guard let fallback = components.url, fallback != address else { return [address] }
        return [address, fallback]
    }

    private static func url(_ base: URL, query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw EmbyConnectError.invalidResponse
        }
        components.queryItems = query
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw EmbyConnectError.invalidResponse }
        return url
    }

    private static func payload(_ data: Data) throws -> Any {
        let payload = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        if let text = payload as? String { return try JSONSerialization.jsonObject(with: Data(text.utf8)) }
        return payload
    }

    private static func string(_ payload: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = payload[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    private static func headerSafe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func formEncoded(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? ""
    }

    private static func checkStatus(_ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else { throw EmbyConnectError.http(response.statusCode) }
    }
}

struct EmbyConnectSignInView: View {
    let accounts: Accounts
    let onConnected: () -> Void

    @State private var username = ""
    @State private var password = ""
    @State private var linked: EmbyConnectSession?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    private var client: EmbyConnectClient { EmbyConnectClient(deviceID: accounts.deviceID) }

    var body: some View {
        Form {
            if let linked {
                Section("Emby Servers") {
                    if linked.servers.isEmpty {
                        Text("Your Emby Connect account has no linked servers.")
                    }
                    ForEach(linked.servers) { server in
                        Button(server.name, systemImage: "server.rack") {
                            run {
                                let session = try await client.connect(server, from: linked)
                                try Task.checkCancellation()
                                try accounts.add(session)
                                onConnected()
                            }
                        }
                        .disabled(operation != nil)
                    }
                }
                Button("Use a Different Emby Account") { self.linked = nil }
                    .disabled(operation != nil)
            } else {
                Section("Emby Connect Account") {
                    TextField("Username or Email", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                        .accessibilityIdentifier("emby.connect.username")
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("emby.connect.password")
                    Button("Sign In", systemImage: "person.crop.circle.badge.checkmark", action: signIn)
                        .disabled(operation != nil || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                        .accessibilityIdentifier("emby.connect.signIn")
                }
            }
            if operation != nil {
                ProgressView(linked == nil ? "Signing In…" : "Connecting…")
                Button("Cancel", role: .cancel) { operation?.cancel() }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
        }
        .navigationTitle("Emby Connect")
        .onDisappear {
            operation?.cancel()
            password = ""
        }
    }

    private func signIn() {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = password
        run {
            let session = try await client.signIn(username: username, password: password)
            try Task.checkCancellation()
            linked = session
            self.password = ""
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        error = nil
        operation = Task {
            defer { operation = nil }
            do {
                try await action()
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
