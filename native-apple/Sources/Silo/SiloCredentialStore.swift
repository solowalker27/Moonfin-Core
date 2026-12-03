import Foundation
import Security

struct SiloSavedAccount: Codable, Equatable, Identifiable, Sendable {
    let baseURL: URL
    let accountID: String
    let username: String

    var id: String { [baseURL.absoluteString, accountID].joined(separator: "|") }
}

struct SiloCredentials: Codable, Equatable, Sendable {
    let access: String
    let refresh: String
    let refreshAfter: Date
}

struct SiloCredentialStore: Sendable {
    private struct Entry: Codable {
        let account: SiloSavedAccount
        let credentials: SiloCredentials
    }

    private let service: String

    init(service: String = "org.moonfin.native.silo.accounts") {
        self.service = service
    }

    func accounts() throws -> [SiloSavedAccount] {
        var request = query()
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw ConnectionError.keychain(status) }
        guard let entries = result as? [Data] else { throw ConnectionError.unrecognizedResponse }
        return try entries.map { try JSONDecoder().decode(Entry.self, from: $0).account }
            .sorted { $0.username.localizedStandardCompare($1.username) == .orderedAscending }
    }

    func load(_ account: SiloSavedAccount) throws -> SiloCredentials? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ConnectionError.keychain(status) }
        guard let data = result as? Data else { throw ConnectionError.unrecognizedResponse }
        return try JSONDecoder().decode(Entry.self, from: data).credentials
    }

    func save(_ account: SiloSavedAccount, credentials: SiloCredentials) throws {
        let data = try JSONEncoder().encode(Entry(account: account, credentials: credentials))
        let key = query(account)
        let values = [kSecValueData as String: data]
        let status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ConnectionError.keychain(status) }
        var item = key
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem {
            let retried = SecItemUpdate(key as CFDictionary, values as CFDictionary)
            guard retried == errSecSuccess else { throw ConnectionError.keychain(retried) }
            return
        }
        guard added == errSecSuccess else { throw ConnectionError.keychain(added) }
    }

    func remove(_ account: SiloSavedAccount) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ConnectionError.keychain(status) }
    }

    private func query(_ account: SiloSavedAccount? = nil) -> [String: Any] {
        var result: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let account { result[kSecAttrAccount as String] = account.id }
        return result
    }
}
