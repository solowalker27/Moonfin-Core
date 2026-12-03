import CommonCrypto
import Foundation
import Security

enum AccountPINOutcome: Equatable {
    case accepted, required, rejected, invalidFormat, locked(until: Date)
    case serverUnavailable, authorizationFailed

    var message: String? {
        switch self {
        case .accepted: nil
        case .required: "Enter the current PIN."
        case .rejected: "That PIN is incorrect."
        case .invalidFormat: "Use four digits from 0 to 9."
        case .locked(let until): "Too many incorrect PINs. Try again after \(until.formatted(date: .omitted, time: .standard))."
        case .serverUnavailable: "Moonfin couldn’t reach the server to check or change this PIN."
        case .authorizationFailed: "The server rejected this saved sign-in. Sign in again to use this PIN."
        }
    }
}

struct AccountPINKeychain {
    var service = "org.moonfin.native.profile-pin"
    private static let kidsLockKey = "active-kids-mode"

    private struct Record: Codable {
        var salt: Data?
        var verifier: Data?
        var failures = 0
        var lockedUntil: Date?
        var serverBacked: Bool?
        var ownerAccountID: String?
    }

    static func isValid(_ pin: String) -> Bool {
        pin.utf8.count == 4 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    func hasPIN(for account: ServerSession) throws -> Bool {
        try load(for: account) != nil
    }

    func isServerBacked(for account: ServerSession) throws -> Bool {
        try load(for: account)?.serverBacked == true
    }

    func markServerBacked(for account: ServerSession) throws {
        var record = try load(for: account) ?? Record()
        guard record.serverBacked != true else { return }
        record.serverBacked = true
        try save(record, for: account)
    }

    func cacheLockout(until: Date, for account: ServerSession) throws {
        guard var record = try load(for: account) else { return }
        record.lockedUntil = max(record.lockedUntil ?? .distantPast, until)
        try save(record, for: account)
    }

    func verify(_ pin: String?, for account: ServerSession, now: Date = .now) throws -> AccountPINOutcome {
        guard let record = try load(for: account) else { return .accepted }
        return try verify(pin, record: record, key: account.accountID, now: now)
    }

    func kidsLockOwner() throws -> String? {
        guard let record = try load(for: Self.kidsLockKey) else { return nil }
        guard let owner = record.ownerAccountID, !owner.isEmpty, record.verifier != nil else {
            throw KidsModeError.unavailable
        }
        return owner
    }

    func setKidsLock(ownerAccountID: String, pin: String) throws {
        guard !ownerAccountID.isEmpty, Self.isValid(pin) else { throw KidsModeError.invalidPIN }
        guard try load(for: Self.kidsLockKey) == nil else { throw KidsModeError.alreadyEnabled }
        var record = try makeRecord(pin, serverBacked: false)
        record.ownerAccountID = ownerAccountID
        try write(record, key: Self.kidsLockKey, replacingExisting: false)
    }

    func unlockKidsMode(_ pin: String, now: Date) throws -> AccountPINOutcome {
        guard let record = try load(for: Self.kidsLockKey), record.ownerAccountID?.isEmpty == false else {
            throw KidsModeError.unavailable
        }
        let outcome = try verify(pin, record: record, key: Self.kidsLockKey, now: now)
        if outcome == .accepted { try clearKidsLock() }
        return outcome
    }

    func clearKidsLock() throws {
        try clear(key: Self.kidsLockKey)
    }

    private func verify(_ pin: String?, record existing: Record, key: String, now: Date) throws -> AccountPINOutcome {
        var record = existing
        guard let pin else { return .required }
        if let until = record.lockedUntil, until > now { return .locked(until: until) }
        guard Self.isValid(pin) else { return .invalidFormat }
        guard let salt = record.salt, let verifier = record.verifier else { return .serverUnavailable }

        let candidate = try Self.derivePIN(pin, salt: salt)
        let difference = zip(verifier, candidate).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        if difference == 0 {
            if record.failures > 0 || record.lockedUntil != nil {
                record.failures = 0
                record.lockedUntil = nil
                try write(record, key: key)
            }
            return .accepted
        }

        // Five guesses are free, then waits increase by 30 seconds up to 15 minutes.
        record.failures = min(record.failures + 1, 35)
        let wait = max(record.failures - 5, 0) * 30
        record.lockedUntil = wait > 0 ? now.addingTimeInterval(Double(wait)) : nil
        try write(record, key: key)
        return record.lockedUntil.map { .locked(until: $0) } ?? .rejected
    }

    func update(_ newPIN: String?, currentPIN: String? = nil, for account: ServerSession,
                now: Date = .now) throws -> AccountPINOutcome {
        guard newPIN.map(Self.isValid) ?? true else { return .invalidFormat }
        let result = try verify(currentPIN, for: account, now: now)
        guard result == .accepted else { return result }
        if let newPIN {
            try remember(newPIN, for: account, serverBacked: false)
        } else {
            try clear(for: account)
        }
        return .accepted
    }

    func clear(for account: ServerSession) throws {
        try clear(key: account.accountID)
    }

    private func clear(key: String) throws {
        let status = SecItemDelete(query(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ConnectionError.keychain(status) }
    }

    func remember(_ newPIN: String, for account: ServerSession, serverBacked: Bool) throws {
        try save(makeRecord(newPIN, serverBacked: serverBacked), for: account)
    }

    private func makeRecord(_ newPIN: String, serverBacked: Bool) throws -> Record {
        var salt = Data(count: 16)
        let count = salt.count
        let status = salt.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw ConnectionError.keychain(status) }
        let verifier = try Self.derivePIN(newPIN, salt: salt)
        return Record(salt: salt, verifier: verifier, serverBacked: serverBacked)
    }

    private func query(for key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private func load(for account: ServerSession) throws -> Record? {
        try load(for: account.accountID)
    }

    private func load(for key: String) throws -> Record? {
        var request = query(for: key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ConnectionError.keychain(status) }
        guard let data = item as? Data else { throw ConnectionError.unrecognizedResponse }
        let record = try JSONDecoder().decode(Record.self, from: data)
        let hasVerifier = record.salt?.count == 16 && record.verifier?.count == 32
        let serverOnly = record.serverBacked == true && record.salt == nil && record.verifier == nil
        guard hasVerifier || serverOnly, (0...35).contains(record.failures) else {
            throw ConnectionError.unrecognizedResponse
        }
        return record
    }

    private func save(_ record: Record, for account: ServerSession) throws {
        try write(record, key: account.accountID)
    }

    private func write(_ record: Record, key: String, replacingExisting: Bool = true) throws {
        let data = try JSONEncoder().encode(record)
        let attributes = [kSecValueData as String: data]
        var request = query(for: key)
        if replacingExisting {
            let status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
            if status == errSecSuccess { return }
            guard status == errSecItemNotFound else { throw ConnectionError.keychain(status) }
        }
        request[kSecValueData as String] = data
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(request as CFDictionary, nil)
        guard added == errSecSuccess else { throw ConnectionError.keychain(added) }
    }

    private static func derivePIN(_ pin: String, salt: Data) throws -> Data {
        let length = 32
        var verifier = Data(count: length)
        let status = verifier.withUnsafeMutableBytes { result in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count,
                                      saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 120_000,
                                      result.bindMemory(to: UInt8.self).baseAddress, length)
            }
        }
        guard status == kCCSuccess else { throw ConnectionError.keychain(status) }
        return verifier
    }
}
