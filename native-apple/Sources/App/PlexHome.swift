import Foundation
import SwiftUI

struct PlexHomeCredential: Codable, Equatable, Sendable {
    let cloudToken: String
    let serverIdentifier: String
}

extension ServerSession {
    var requiresPlexHomeSwitch: Bool { kind == .plex && plexHome != nil }
}

struct PlexHomeMember: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let requiresPIN: Bool
}

enum PlexHomeError: LocalizedError, Equatable {
    case linkRequired, pinRequired, wrongPIN, serverUnavailable, invalidResponse, http(Int)

    var errorDescription: String? {
        switch self {
        case .linkRequired: "Link this Plex account to access its Home profiles."
        case .pinRequired: "Enter the four-digit Plex Home PIN."
        case .wrongPIN: "Plex rejected the PIN. Try again."
        case .serverUnavailable: "This profile doesn’t have access to the selected Plex server."
        case .invalidResponse: "Moonfin couldn’t read the Plex Home response."
        case .http(let status): "Plex returned HTTP \(status)."
        }
    }
}

struct PlexHomeClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private struct MemberList: Decodable {
        struct Member: Decodable {
            let uuid: String?
            let title: String?
            let protected: Bool?
        }

        let users: [Member]
    }

    private struct SwitchResponse: Decodable { let authToken: String? }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable { let code: Int? }
        let errors: [Detail]
    }

    private static let homeURL = URL(string: "https://plex.tv/api/v2/home/users")!
    private static let resourcesURL = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")!

    let deviceID: String
    private let transport: Transport

    init(deviceID: String, transport: Transport? = nil) {
        self.deviceID = deviceID
        self.transport = transport ?? { try await MediaServer.response(for: $0) }
    }

    func members(on session: ServerSession) async throws -> [PlexHomeMember] {
        let credential = try credential(for: session)
        let request = request(Self.homeURL, token: credential.cloudToken)
        let data = try await send(request)
        let list = try JSONDecoder().decode(MemberList.self, from: data)
        var listed = Set<String>()
        return list.users.compactMap { user in
            guard let id = user.uuid, Self.validIdentifier(id),
                  let name = user.title, !name.isEmpty, listed.insert(id).inserted else { return nil }
            return PlexHomeMember(id: id, name: name, requiresPIN: user.protected == true)
        }
    }

    func switchProfile(_ member: PlexHomeMember, pin: String?, from session: ServerSession) async throws -> ServerSession {
        let credential = try credential(for: session)
        guard Self.validIdentifier(member.id) else { throw PlexHomeError.invalidResponse }
        if member.requiresPIN || pin != nil {
            guard let pin, pin.utf8.count == 4, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw PlexHomeError.pinRequired
            }
        }
        let endpoint = Self.homeURL.appendingPathComponent(member.id).appendingPathComponent("switch")
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw PlexHomeError.invalidResponse
        }
        components.queryItems = pin.map { [URLQueryItem(name: "pin", value: $0)] }
        guard let url = components.url else { throw PlexHomeError.invalidResponse }
        let switched = try await send(request(url, method: "POST", token: credential.cloudToken), isProfileSwitch: true)
        guard let token = try JSONDecoder().decode(SwitchResponse.self, from: switched).authToken,
              !token.isEmpty else { throw PlexHomeError.invalidResponse }
        try Task.checkCancellation()

        let resources = try await send(request(Self.resourcesURL, token: token))
        guard let server = try PlexLinkClient.servers(from: resources)
            .first(where: { $0.id == credential.serverIdentifier }) else {
            throw PlexHomeError.serverUnavailable
        }
        let account = PlexLinkClient.Account(uuid: member.id, title: member.name, username: nil)
        return try await PlexLinkClient(deviceID: deviceID, transport: transport)
            .connect(server, account: account, cloudToken: token, preferredURL: session.baseURL)
    }

    private func credential(for session: ServerSession) throws -> PlexHomeCredential {
        guard session.kind == .plex, let credential = session.plexHome,
              !credential.cloudToken.isEmpty, !credential.serverIdentifier.isEmpty else {
            throw PlexHomeError.linkRequired
        }
        return credential
    }

    private static func validIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
    }

    private func request(_ url: URL, method: String = "GET", token: String) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = method
        PlexLinkClient.configure(&request, deviceID: deviceID, token: token)
        return request
    }

    private func send(_ request: URLRequest, isProfileSwitch: Bool = false) async throws -> Data {
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            if isProfileSwitch, let result = try? JSONDecoder().decode(ErrorResponse.self, from: data),
               result.errors.contains(where: { $0.code == 1041 }) {
                throw PlexHomeError.wrongPIN
            }
            throw PlexHomeError.http(response.statusCode)
        }
        return data
    }
}

struct PlexHomeProfilesView: View {
    let accounts: Accounts
    let server: ServerSession
    let onConnected: () -> Void

    @State private var profiles: [PlexHomeMember]?
    @State private var pendingProfile: PlexHomeMember?
    @State private var moonbaseProfile: ServerSession?
    @State private var pin = ""
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    private var client: PlexHomeClient { PlexHomeClient(deviceID: accounts.deviceID) }

    private var session: ServerSession {
        guard let active = accounts.active, active.plexHome?.serverIdentifier == server.plexHome?.serverIdentifier,
              active.requiresPlexHomeSwitch else { return server }
        return active
    }

    var body: some View {
        Form {
            if let profiles {
                if profiles.isEmpty {
                    ContentUnavailableView("No Plex Home Profiles", systemImage: "person.2",
                                           description: Text("Link a Plex account to update its Home profiles."))
                } else {
                    Section(server.serverName) {
                        ForEach(profiles) { profile in
                            Button {
                                selected(profile)
                            } label: {
                                Label(profile.name, systemImage: profile.requiresPIN ? "lock.person" : "person.crop.circle")
                            }
                            .disabled(operation != nil || pendingProfile != nil)
                            .accessibilityIdentifier("plex.home.profile.\(profile.id)")
                        }
                    }
                }
            } else if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Plex Home…")
            }
            if let profile = pendingProfile {
                Section("PIN for \(profile.name)") {
                    SecureField("Four-digit PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("plex.home.pin")
                    Button("Unlock", systemImage: "lock.open") {
                        switchProfile(profile, pin: pin)
                    }
                    .disabled(pin.utf8.count != 4 || operation != nil)
                    Button("Cancel", role: .cancel) {
                        pendingProfile = nil
                        pin = ""
                        error = nil
                    }
                    .disabled(operation != nil)
                }
            }
            if profiles != nil, let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            if operation != nil {
                ProgressView("Switching Plex Profile…")
            }
        }
        .navigationTitle("Plex Home")
        .task { await load() }
        .sheet(isPresented: Binding(get: { moonbaseProfile != nil }, set: { if !$0 { moonbaseProfile = nil } })) {
            if let moonbaseProfile {
                AccountPINUnlockView(account: moonbaseProfile, accounts: accounts) {
                    self.moonbaseProfile = nil
                    onConnected()
                }
            }
        }
        .onDisappear {
            operation?.cancel()
            pin = ""
        }
    }

    private func load() async {
        error = nil
        do {
            profiles = try await client.members(on: session)
        } catch where Task.isCancelled {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func selected(_ profile: PlexHomeMember) {
        error = nil
        if profile.requiresPIN {
            pin = ""
            pendingProfile = profile
        } else {
            switchProfile(profile, pin: nil)
        }
    }

    private func switchProfile(_ profile: PlexHomeMember, pin: String?) {
        guard operation == nil else { return }
        error = nil
        operation = Task {
            defer { operation = nil }
            do {
                let next = try await client.switchProfile(profile, pin: pin, from: session)
                try Task.checkCancellation()
                let outcome = try await accounts.addPasswordlessSession(next)
                self.pin = ""
                pendingProfile = nil
                if outcome == .accepted {
                    onConnected()
                } else {
                    moonbaseProfile = next
                }
            } catch where Task.isCancelled {
                return
            } catch PlexHomeError.wrongPIN {
                pendingProfile = profile
                self.pin = ""
                error = PlexHomeError.wrongPIN.localizedDescription
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
