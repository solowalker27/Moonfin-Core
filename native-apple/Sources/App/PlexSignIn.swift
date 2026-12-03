import Foundation
import SwiftUI

struct PlexLinkCode: Decodable {
    let id: Int
    let code: String
    let expiresIn: Int
    let authToken: String?

    var linkURL: URL? {
        guard var components = URLComponents(string: "https://plex.tv/link/") else { return nil }
        components.queryItems = [URLQueryItem(name: "pin", value: code)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }
}

struct PlexResource: Decodable, Identifiable {
    let clientIdentifier: String
    let name: String
    let provides: String?
    let accessToken: String?
    let httpsRequired: Bool?
    let connections: [Connection]?

    var id: String { clientIdentifier }

    struct Connection: Decodable {
        let uri: String
        let local: Bool?
        let relay: Bool?
    }

    var candidateURLs: [URL] {
        let ranked = (connections ?? []).enumerated().sorted {
            func rank(_ connection: Connection) -> Int {
                connection.relay == true ? 2 : connection.local == true ? 0 : 1
            }
            let lhs = rank($0.element)
            let rhs = rank($1.element)
            if lhs != rhs { return lhs < rhs }
            let secureL = $0.element.uri.lowercased().hasPrefix("https://")
            let secureR = $1.element.uri.lowercased().hasPrefix("https://")
            return secureL == secureR ? $0.offset < $1.offset : secureL
        }
        var seen = Set<URL>()
        return ranked.compactMap { entry in
            let connection = entry.element
            guard let components = URLComponents(string: connection.uri),
                  let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil,
                  components.query == nil, components.fragment == nil,
                  scheme == "https" || (scheme == "http" && httpsRequired != true && connection.local == true),
                  let url = components.url, seen.insert(url).inserted else { return nil }
            return url
        }
    }
}

struct PlexLinkClient {
    struct Account: Decodable {
        let uuid: String
        let title: String?
        let username: String?
    }

    struct Connections {
        let account: Account
        let servers: [PlexResource]
        let cloudToken: String
    }

    private struct Status: Decodable { let authToken: String? }
    private struct Identity: Decodable {
        let machineIdentifier: String
    }
    private struct IdentityResponse: Decodable {
        let identity: Identity
        enum CodingKeys: String, CodingKey { case identity = "MediaContainer" }
    }

    let deviceID: String
    private let transport: PlexHomeClient.Transport

    init(deviceID: String, transport: PlexHomeClient.Transport? = nil) {
        self.deviceID = deviceID
        self.transport = transport ?? { try await MediaServer.response(for: $0) }
    }

    func pinRequest() -> URLRequest {
        var request = cloudRequest(URL(string: "https://plex.tv/api/v2/pins")!)
        request.httpMethod = "POST"
        return request
    }

    func start() async throws -> PlexLinkCode {
        let result = try await send(pinRequest())
        return try JSONDecoder().decode(PlexLinkCode.self, from: result)
    }

    func wait(for code: PlexLinkCode) async throws -> Connections {
        let deadline = ContinuousClock.now + .seconds(min(max(0, code.expiresIn), 30 * 60))
        let endpoint = URL(string: "https://plex.tv/api/v2/pins")!.appendingPathComponent(String(code.id))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(2))
            let result = try await send(cloudRequest(endpoint))
            if let token = try JSONDecoder().decode(Status.self, from: result).authToken, !token.isEmpty {
                let accountURL = URL(string: "https://plex.tv/api/v2/user")!
                let serversURL = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")!
                async let accountData = send(cloudRequest(accountURL, token: token))
                async let serversData = send(cloudRequest(serversURL, token: token))
                return try await Connections(account: JSONDecoder().decode(Account.self, from: accountData),
                                             servers: Self.servers(from: serversData), cloudToken: token)
            }
        }
        throw PlexLinkError.expired
    }

    static func servers(from data: Data) throws -> [PlexResource] {
        try JSONDecoder().decode([PlexResource].self, from: data).filter {
            ($0.provides?.split(separator: ",").contains("server") ?? false) &&
                $0.accessToken?.isEmpty == false && !$0.candidateURLs.isEmpty
        }
    }

    func connect(
        _ resource: PlexResource, account: Account, cloudToken: String, preferredURL: URL? = nil
    ) async throws -> ServerSession {
        guard let token = resource.accessToken, !token.isEmpty else { throw PlexLinkError.unreachable }
        var candidates = resource.candidateURLs
        if let preferredURL, let index = candidates.firstIndex(of: preferredURL) {
            let preferred = candidates.remove(at: index)
            candidates.insert(preferred, at: 0)
        }
        for address in candidates {
            try Task.checkCancellation()
            let endpoint = address.appendingPathComponent("identity")
            // Verify PMS identity without sending this account’s server token.
            var request = cloudRequest(endpoint)
            request.timeoutInterval = 3
            guard let data = try? await send(request),
                  let actual = try? JSONDecoder().decode(IdentityResponse.self, from: data).identity.machineIdentifier,
                  actual == resource.id else { continue }
            return ServerSession(baseURL: address, serverName: resource.name, kind: .plex,
                                 userID: account.uuid, userName: account.title ?? account.username ?? "Plex",
                                 token: token, deviceID: deviceID,
                                 plexHome: PlexHomeCredential(cloudToken: cloudToken, serverIdentifier: resource.id))
        }
        throw PlexLinkError.unreachable
    }

    static func configure(_ request: inout URLRequest, deviceID: String, token: String? = nil) {
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(deviceID, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue("Moonfin", forHTTPHeaderField: "X-Plex-Product")
        request.setValue(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1",
                         forHTTPHeaderField: "X-Plex-Version")
        request.setValue("Apple", forHTTPHeaderField: "X-Plex-Device")
        #if os(tvOS)
        request.setValue("tvOS", forHTTPHeaderField: "X-Plex-Platform")
        #else
        request.setValue("iOS", forHTTPHeaderField: "X-Plex-Platform")
        #endif
        if let token, !token.isEmpty { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
    }

    private func cloudRequest(_ url: URL, token: String? = nil) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 12)
        Self.configure(&request, deviceID: deviceID, token: token)
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return data
    }
}

enum PlexLinkError: LocalizedError {
    case expired, unreachable

    var errorDescription: String? {
        switch self {
        case .expired: "The Plex link code expired. Try again for a new code."
        case .unreachable: "Moonfin couldn’t reach this Plex server. Check that it’s running and accessible."
        }
    }
}

struct PlexSignInView: View {
    let accounts: Accounts
    let onConnected: () -> Void
    @State private var code: PlexLinkCode?
    @State private var discovered: PlexLinkClient.Connections?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    private var client: PlexLinkClient { PlexLinkClient(deviceID: accounts.deviceID) }

    var body: some View {
        Form {
            if let discovered {
                Section("Plex Servers") {
                    if discovered.servers.isEmpty {
                        Text("Your Plex account doesn’t have access to a media server.")
                    }
                    ForEach(discovered.servers) { server in
                        Button(server.name, systemImage: "server.rack") {
                            run {
                                let session = try await client.connect(
                                    server, account: discovered.account, cloudToken: discovered.cloudToken
                                )
                                try Task.checkCancellation()
                                try accounts.add(session)
                                onConnected()
                            }
                        }
                        .disabled(operation != nil)
                    }
                }
            } else if let code {
                Section("Link Moonfin") {
                    Text(code.code).font(.largeTitle.monospaced().bold())
                    #if os(iOS)
                    if let url = code.linkURL {
                        Link("Open Plex to Link", destination: url)
                    }
                    #endif
                    Text("Enter this code at plex.tv/link while signed into Plex.")
                        .foregroundStyle(.secondary)
                }
            }
            if operation != nil {
                ProgressView(code != nil && discovered == nil ? "Waiting for Plex…" : "Connecting…")
                Button("Cancel", role: .cancel) {
                    operation?.cancel()
                }
            } else {
                Button(discovered == nil ? "Get Link Code" : "Use a Different Plex Account", systemImage: "link") {
                    begin()
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("Connect to Plex")
        .onDisappear { operation?.cancel() }
    }

    private func begin() {
        code = nil
        discovered = nil
        run {
            let pin = try await client.start()
            try Task.checkCancellation()
            code = pin
            discovered = try await client.wait(for: pin)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        error = nil
        operation = Task {
            defer { operation = nil }
            do { try await action() }
            catch where Task.isCancelled { if discovered == nil { code = nil } }
            catch { self.error = error.localizedDescription }
        }
    }
}
