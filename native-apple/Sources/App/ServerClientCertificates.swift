import Foundation
import Security

struct ServerClientCertificateOrigin: Hashable, Sendable {
    let host: String
    let port: Int

    var label: String {
        let authority = host.contains(":") ? "[\(host)]" : host
        return port == 443 ? "https://\(authority)" : "https://\(authority):\(port)"
    }

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host else { return nil }
        self.init(host: host, port: url.port ?? 443)
    }

    init?(protectionSpace: URLProtectionSpace) {
        guard protectionSpace.protocol?.lowercased() == "https", !protectionSpace.isProxy() else { return nil }
        self.init(host: protectionSpace.host, port: protectionSpace.port)
    }

    private init?(host rawHost: String, port: Int) {
        guard (1...65535).contains(port), !rawHost.isEmpty else { return nil }
        let unbracketed = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
            ? String(rawHost.dropFirst().dropLast()) : rawHost
        var components = URLComponents()
        components.scheme = "https"
        components.host = unbracketed.contains(":") ? "[\(unbracketed)]" : unbracketed
        guard let canonical = components.url?.host?.lowercased(), !canonical.isEmpty else { return nil }
        self.host = canonical.hasPrefix("[") && canonical.hasSuffix("]")
            ? String(canonical.dropFirst().dropLast()) : canonical
        self.port = port
    }
}

enum ServerClientCertificateError: LocalizedError {
    case invalidFile, invalidPassword, tooLarge, secureStorage

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Moonfin couldn’t read this certificate. Choose a .p12 or .pfx file with one client identity."
        case .invalidPassword: "That password doesn’t unlock this certificate."
        case .tooLarge: "Choose a certificate file under 2 MB."
        case .secureStorage: "Moonfin couldn’t update the certificate in Keychain."
        }
    }
}

final class ServerHTTPTransport: @unchecked Sendable {
    private let session: URLSession
    private let lock = NSLock()
    private var users = 0
    private var retired = false

    init(session: URLSession) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try beginRequest()
        defer { endRequest() }
        return try await session.data(for: request)
    }

    func bytes(for request: URLRequest, allowsRedirects: Bool = true) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try beginRequest()
        defer { endRequest() }
        // AsyncBytes uses a task delegate to receive authentication challenges.
        let delegate = session.delegate as? URLSessionTaskDelegate
        if !allowsRedirects {
            guard let authenticator = delegate as? ServerRedirects else { throw URLError(.badServerResponse) }
            return try await session.bytes(for: request, delegate: DirectRead(authenticator: authenticator))
        }
        return try await session.bytes(for: request, delegate: delegate)
    }

    func download(for request: URLRequest, progress: (@Sendable (Int64, Int64) -> Void)? = nil)
        async throws -> (URL, URLResponse) {
        try beginRequest()
        defer { endRequest() }
        guard let progress, let delegate = session.delegate as? ServerRedirects else {
            return try await session.download(for: request)
        }
        let cancellation = ServerDownloadCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: request)
                delegate.trackDownload(task, progress: progress, continuation: continuation)
                cancellation.start(task)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    // A task cannot be created once URLSession has been invalidated, even if a
    // caller already holds a reference. Let issued requests finish and reject
    // further ones through this transport when its certificate changes.
    func retire() {
        lock.withLock {
            guard !retired else { return }
            retired = true
            if users == 0 { session.finishTasksAndInvalidate() }
        }
    }

    private func beginRequest() throws {
        try lock.withLock {
            guard !retired else { throw URLError(.clientCertificateRequired) }
            users += 1
        }
    }

    private func endRequest() {
        lock.withLock {
            users -= 1
            if retired && users == 0 { session.finishTasksAndInvalidate() }
        }
    }

    private final class ServerDownloadCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var cancelled = false

        func start(_ task: URLSessionDownloadTask) {
            lock.withLock {
                self.task = task
                if cancelled { task.cancel() }
                else { task.resume() }
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                task?.cancel()
            }
        }
    }

    private final class DirectRead: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let authenticator: ServerRedirects

        init(authenticator: ServerRedirects) { self.authenticator = authenticator }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            authenticator.urlSession(session, task: task, didReceive: challenge, completionHandler: completionHandler)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

final class ServerClientCertificateStore: @unchecked Sendable {
    static let shared = ServerClientCertificateStore()
    static let maximumFileSize = 2 * 1024 * 1024

    let service: String
    private let lock = NSLock()
    private var sessions: [ServerClientCertificateOrigin: ServerHTTPTransport] = [:]

    // The envelope stays in device-only Keychain storage. Security opens it
    // in memory for URLSession, so replacing or removing a server's item
    // doesn't add or delete identities elsewhere in the device's Keychain.
    private struct Envelope: Codable {
        let pkcs12: Data
        let password: String

        func credential() throws -> URLCredential {
            var options: [String: Any] = [kSecImportExportPassphrase as String: password]
            #if os(iOS)
            options[kSecImportToMemoryOnly as String] = true
            #endif
            var imported: CFArray?
            let status = SecPKCS12Import(pkcs12 as CFData, options as CFDictionary, &imported)
            if status == errSecAuthFailed { throw ServerClientCertificateError.invalidPassword }
            guard status == errSecSuccess, let items = imported as? [[String: Any]] else {
                throw ServerClientCertificateError.invalidFile
            }
            let identities = items.filter { item in
                guard let identity = item[kSecImportItemIdentity as String] else { return false }
                return CFGetTypeID(identity as CFTypeRef) == SecIdentityGetTypeID()
            }
            guard identities.count == 1, let value = identities[0][kSecImportItemIdentity as String] else {
                throw ServerClientCertificateError.invalidFile
            }
            let identity = value as! SecIdentity
            var leaf: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf else {
                throw ServerClientCertificateError.invalidFile
            }
            let chain = (identities[0][kSecImportItemCertChain as String] as? [SecCertificate]) ?? []
            let intermediates = chain.filter { SecCertificateCopyData($0) as Data != SecCertificateCopyData(leaf) as Data }
            return URLCredential(identity: identity, certificates: intermediates.isEmpty ? nil : intermediates,
                                 persistence: .forSession)
        }
    }

    init(service: String = "org.moonfin.native.server-client-certificates") {
        self.service = service
    }

    func install(_ data: Data, password: String, for origin: ServerClientCertificateOrigin) throws {
        guard !data.isEmpty else { throw ServerClientCertificateError.invalidFile }
        guard data.count <= Self.maximumFileSize else { throw ServerClientCertificateError.tooLarge }
        let envelope = Envelope(pkcs12: data, password: password)
        _ = try envelope.credential()
        let stored = try JSONEncoder().encode(envelope)
        try lock.withLock {
            let query = item(for: origin)
            let attributes = [kSecValueData as String: stored]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                var entry = query
                entry[kSecValueData as String] = stored
                entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(entry as CFDictionary, nil)
                if status == errSecDuplicateItem {
                    status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                }
            }
            guard status == errSecSuccess else { throw ServerClientCertificateError.secureStorage }
            sessions.removeValue(forKey: origin)?.retire()
        }
    }

    func contains(_ origin: ServerClientCertificateOrigin) throws -> Bool {
        let status = SecItemCopyMatching(item(for: origin) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw ServerClientCertificateError.secureStorage }
        return true
    }

    func remove(for origin: ServerClientCertificateOrigin) throws {
        try lock.withLock {
            let status = SecItemDelete(item(for: origin) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw ServerClientCertificateError.secureStorage
            }
            sessions.removeValue(forKey: origin)?.retire()
        }
    }

    func transport(for request: URLRequest,
                   makeSession: (ServerClientCertificateOrigin, URLCredential) -> URLSession) throws -> ServerHTTPTransport? {
        guard let url = request.url, let origin = ServerClientCertificateOrigin(url) else { return nil }
        return try lock.withLock {
            if let session = sessions[origin] { return session }
            var query = item(for: origin)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &value)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = value as? Data else {
                throw ServerClientCertificateError.secureStorage
            }
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            let session = ServerHTTPTransport(session: makeSession(origin, try envelope.credential()))
            sessions[origin] = session
            return session
        }
    }

    private func item(for origin: ServerClientCertificateOrigin) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: origin.label]
    }
}
