import Foundation

struct MoonbasePINClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    static let defaultTransport: Transport = { try await MediaServer.response(for: $0) }

    enum Status: Equatable {
        case enabled, disabled, unavailable, authorizationFailed
    }

    enum Verdict: Equatable {
        case accepted, rejected, noPIN, locked(seconds: Int), unavailable, authorizationFailed
    }

    let account: ServerSession
    var plexCompanion: PlexMoonbaseCompanion?
    var transport: Transport = MoonbasePINClient.defaultTransport

    private let path = ["Moonfin", "Pin"]

    func status() async throws -> Status {
        guard let reply = try await send(path) else { return .unavailable }
        switch reply.response.statusCode {
        case 200:
            guard let enabled = reply.payload?.enabled else { return .unavailable }
            return enabled ? .enabled : .disabled
        case 401, 403: return .authorizationFailed
        default: return .unavailable
        }
    }

    func permitsBackgroundAccess() async throws -> Bool {
        guard let reply = try await send(path) else { return false }
        switch reply.response.statusCode {
        case 200: return reply.payload?.enabled == false
        case 404: return true
        default: return false
        }
    }

    func verify(_ pin: String) async throws -> Verdict {
        guard let reply = try await send(path + ["Verify"], method: "POST", fields: ["pin": pin]) else {
            return .unavailable
        }
        switch reply.response.statusCode {
        case 200:
            guard let valid = reply.payload?.valid else { return .unavailable }
            return valid ? .accepted : .rejected
        case 401, 403: return .authorizationFailed
        case 404: return reply.payload?.error == "No PIN is set" ? .noPIN : .unavailable
        case 429: return retry(after: reply)
        default: return .unavailable
        }
    }

    func update(_ pin: String?, currentPIN: String?) async throws -> Verdict {
        var fields: [String: String] = [:]
        fields["pin"] = pin
        fields["currentPin"] = currentPIN
        guard let reply = try await send(path, method: pin == nil ? "DELETE" : "PUT", fields: fields) else {
            return .unavailable
        }
        switch reply.response.statusCode {
        case 200: return .accepted
        case 401: return .authorizationFailed
        case 403: return reply.payload?.error == "The current PIN is wrong" ? .rejected : .authorizationFailed
        case 429: return retry(after: reply)
        default: return .unavailable
        }
    }

    private func retry(after reply: Reply) -> Verdict {
        let header = reply.response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
        let seconds = reply.payload?.retryAfterSeconds ?? header ?? 30
        return .locked(seconds: seconds > 0 ? seconds : 30)
    }

    private struct Payload: Decodable {
        let enabled: Bool?
        let valid: Bool?
        let error: String?
        let retryAfterSeconds: Int?
    }

    private struct Reply {
        let response: HTTPURLResponse
        let payload: Payload?
    }

    private func send(_ path: [String], method: String = "GET", fields: [String: String]? = nil) async throws -> Reply? {
        guard !account.token.isEmpty else { return nil }
        let body = try fields.map { try JSONEncoder().encode($0) }
        do {
            let data: Data
            let response: HTTPURLResponse
            if account.kind == .plex {
                guard let plexCompanion, let reply = try await plexCompanion.send(path, method: method, body: body, account: account) else {
                    return nil
                }
                (data, response) = reply
            } else {
                var request = try MediaServer(session: account).request(path: path, method: method, body: body)
                if account.kind == .emby {
                    let authorization = "MediaBrowser" + account.authorization.dropFirst("Emby".count)
                    request.setValue(authorization, forHTTPHeaderField: "Authorization")
                }
                request.timeoutInterval = 5
                (data, response) = try await transport(request)
            }
            try Task.checkCancellation()
            return Reply(response: response, payload: try? JSONDecoder().decode(Payload.self, from: data))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}

struct MoonbaseAccountPIN {
    let client: MoonbasePINClient
    let pins: AccountPINKeychain

    private var account: ServerSession { client.account }

    func isRequired() async throws -> Bool {
        switch try await client.status() {
        case .enabled:
            try pins.markServerBacked(for: account)
        case .disabled:
            if try pins.isServerBacked(for: account) { try pins.clear(for: account) }
        case .unavailable, .authorizationFailed:
            break
        }
        return try pins.hasPIN(for: account)
    }

    func verify(_ pin: String, now: Date = .now) async throws -> AccountPINOutcome {
        guard AccountPINKeychain.isValid(pin) else { return .invalidFormat }
        switch try await client.verify(pin) {
        case .accepted:
            try pins.remember(pin, for: account, serverBacked: true)
            return .accepted
        case .rejected: return .rejected
        case .locked(let seconds): return try recordLockout(seconds, now: now)
        case .authorizationFailed:
            if try pins.isServerBacked(for: account) { return .authorizationFailed }
            return try pins.verify(pin, for: account, now: now)
        case .noPIN:
            if try pins.isServerBacked(for: account) {
                try pins.clear(for: account)
                return .accepted
            }
            let result = try pins.verify(pin, for: account, now: now)
            if result == .accepted, try await client.update(pin, currentPIN: nil) == .accepted {
                try pins.remember(pin, for: account, serverBacked: true)
            }
            return result
        case .unavailable:
            return try pins.verify(pin, for: account, now: now)
        }
    }

    func update(_ pin: String?, currentPIN: String?, now: Date = .now) async throws -> AccountPINOutcome {
        guard pin.map(AccountPINKeychain.isValid) ?? true else { return .invalidFormat }
        guard currentPIN.map(AccountPINKeychain.isValid) ?? true else { return .invalidFormat }
        let serverBacked = try pins.isServerBacked(for: account)
        if !serverBacked {
            let result = try pins.verify(currentPIN, for: account, now: now)
            guard result == .accepted else { return result }
            if pin == nil {
                try pins.clear(for: account)
                return .accepted
            }
        } else if currentPIN == nil {
            return .required
        }

        switch try await client.update(pin, currentPIN: serverBacked ? currentPIN : nil) {
        case .accepted:
            if let pin {
                try pins.remember(pin, for: account, serverBacked: true)
            } else {
                try pins.clear(for: account)
            }
            return .accepted
        case .rejected: return .rejected
        case .locked(let seconds): return try recordLockout(seconds, now: now)
        case .authorizationFailed where serverBacked: return .authorizationFailed
        case .unavailable, .authorizationFailed, .noPIN:
            guard !serverBacked, let pin else { return .serverUnavailable }
            try pins.remember(pin, for: account, serverBacked: false)
            return .accepted
        }
    }

    private func recordLockout(_ seconds: Int, now: Date) throws -> AccountPINOutcome {
        let until = now.addingTimeInterval(Double(seconds))
        try pins.cacheLockout(until: until, for: account)
        return .locked(until: until)
    }
}
