import Security
import XCTest
@testable import MoonfinNative

final class ServerClientCertificateTests: XCTestCase {
    func testCertificateOriginsRequireHTTPSAndMatchHostAndPortExactly() throws {
        let known = try origin("https://MeDiA.example.com/jellyfin")
        XCTAssertEqual(known, try origin("https://media.example.com:443/elsewhere"))
        XCTAssertNotEqual(known, try origin("https://media.example.com:8443"))
        XCTAssertNotEqual(known, try origin("https://sibling.media.example.com"))
        XCTAssertNil(ServerClientCertificateOrigin(try XCTUnwrap(URL(string: "http://media.example.com"))))
        XCTAssertNil(ServerClientCertificateOrigin(try XCTUnwrap(URL(string: "https://user@media.example.com"))))
        XCTAssertNil(ServerClientCertificateOrigin(try XCTUnwrap(URL(string: "https://media.example.com:0"))))
    }

    func testNormalSignInDoesNotRequireAnImportedCertificate() async throws {
        let fixture = try Fixture()
        let session = try await MediaServer.signIn(baseURL: fixture.plain, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "cert-tests")
        XCTAssertEqual(session.userID, "synthetic-viewer")
        XCTAssertEqual(session.serverName, "Certificate Fixture")
    }

    func testProductionTransportStillRejectsThePrivateFixtureCA() async throws {
        let fixture = try Fixture()
        do {
            _ = try await MediaServer.response(for: URLRequest(url: fixture.optional.appending(path: "Peer")))
            XCTFail("The default production trust store must reject the disposable private CA.")
        } catch let error as URLError {
            XCTAssertTrue([.serverCertificateUntrusted, .serverCertificateHasUnknownRoot].contains(error.code))
        }
    }

    func testImportedIdentityAuthenticatesOnlyTheSelectedHTTPSOriginAndRemovalClosesTheSession() async throws {
        let fixture = try Fixture()
        let known = try XCTUnwrap(ServerClientCertificateOrigin(fixture.required))
        let unrelated = try XCTUnwrap(ServerClientCertificateOrigin(fixture.optional))
        let store = ServerClientCertificateStore(service: "org.moonfin.native.certificate-fixture." + UUID().uuidString)
        defer { try? store.remove(for: known) }
        let optionalRequest = URLRequest(url: fixture.optional.appending(path: "Peer"))
        let chosenRequest = URLRequest(url: fixture.required.appending(path: "Peer"))

        let noCertificate = fixture.session()
        defer { noCertificate.invalidateAndCancel() }
        do {
            _ = try await noCertificate.data(for: chosenRequest)
            XCTFail("The fixture requires a client certificate.")
        } catch { }

        try store.install(fixture.pkcs12, password: Fixture.password, for: known)
        XCTAssertTrue(try store.contains(known))
        XCTAssertFalse(try store.contains(unrelated))
        XCTAssertThrowsError(try store.install(fixture.pkcs12, password: "wrong", for: known))
        XCTAssertTrue(try store.contains(known), "An invalid replacement must leave the saved identity in place.")

        let reloaded = ServerClientCertificateStore(service: store.service)
        defer { try? reloaded.remove(for: known) }
        func makeSession(origin: ServerClientCertificateOrigin, credential: URLCredential) -> URLSession {
            fixture.session(origin: origin, credential: credential)
        }
        XCTAssertNil(try reloaded.transport(for: optionalRequest, makeSession: makeSession))
        XCTAssertNil(try reloaded.transport(for: URLRequest(url: fixture.plain), makeSession: makeSession))
        let transport = try XCTUnwrap(reloaded.transport(for: chosenRequest, makeSession: makeSession))

        let session = try await MediaServer.signIn(baseURL: fixture.required, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "cert-tests", transport: { request in
                let (data, response) = try await transport.data(for: request)
                guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                    throw MediaServerError.invalidResponse
                }
                return data
            })
        XCTAssertEqual(session.userID, "synthetic-viewer")
        XCTAssertEqual(session.serverName, "Certificate Fixture")

        let (file, _) = try await transport.download(for: chosenRequest)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try JSONDecoder().decode(Peer.self, from: Data(contentsOf: file)).authenticated)
        let (trackedFile, _) = try await transport.download(for: chosenRequest, progress: { _, _ in })
        defer { try? FileManager.default.removeItem(at: trackedFile) }
        XCTAssertTrue(try JSONDecoder().decode(Peer.self, from: Data(contentsOf: trackedFile)).authenticated)
        let (bytes, _) = try await transport.bytes(for: chosenRequest)
        var streamed = Data()
        for try await byte in bytes { streamed.append(byte) }
        XCTAssertTrue(try JSONDecoder().decode(Peer.self, from: streamed).authenticated)

        let (peerData, _) = try await noCertificate.data(for: optionalRequest)
        XCTAssertFalse(try JSONDecoder().decode(Peer.self, from: peerData).authenticated)
        let redirected = URLRequest(url: fixture.required.appending(path: "OtherPort"))
        let (_, redirectResponse) = try await transport.data(for: redirected)
        XCTAssertEqual((redirectResponse as? HTTPURLResponse)?.statusCode, 302)
        let (refusedFile, refusedRedirect) = try await transport.download(for: redirected, progress: { _, _ in })
        defer { try? FileManager.default.removeItem(at: refusedFile) }
        XCTAssertEqual((refusedRedirect as? HTTPURLResponse)?.statusCode, 302)

        try reloaded.remove(for: known)
        XCTAssertFalse(try reloaded.contains(known))
        XCTAssertNil(try reloaded.transport(for: chosenRequest, makeSession: makeSession))
        do {
            _ = try await transport.data(for: chosenRequest)
            XCTFail("Removing the identity must invalidate the authenticated connection.")
        } catch { }
    }

    #if os(iOS)
    @MainActor
    func testProtectedOfflineDownloadUsesTheSameScopedForegroundTransport() async throws {
        let fixture = try Fixture()
        let origin = try XCTUnwrap(ServerClientCertificateOrigin(fixture.required))
        let certificates = ServerClientCertificateStore.shared
        XCTAssertFalse(try certificates.contains(origin))
        try certificates.install(fixture.pkcs12, password: Fixture.password, for: origin)
        defer { try? certificates.remove(for: origin) }
        let request = URLRequest(url: fixture.required.appending(path: "Peer"))
        _ = try XCTUnwrap(certificates.transport(for: request) { origin, credential in
            fixture.session(origin: origin, credential: credential)
        })

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = FixtureBackgroundDownloads()
        let library = DownloadLibrary(folder: folder, background: background)
        library.download(itemID: "protected", title: "Certificate Fixture", accountID: "synthetic", request: request,
                         runtimeTicks: nil, mediaType: "Movie")
        XCTAssertTrue(background.started.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "pending-downloads.json").path))

        for _ in 0..<100 where library.items(for: "synthetic").isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let item = try XCTUnwrap(library.items(for: "synthetic").first)
        let data = try Data(contentsOf: library.file(for: item))
        XCTAssertTrue(try JSONDecoder().decode(Peer.self, from: data).authenticated)
        XCTAssertTrue(library.items(for: "other").isEmpty)

        let ordinary = URLRequest(url: fixture.optional.appending(path: "Peer"))
        library.download(itemID: "ordinary", title: "Other Port", accountID: "synthetic", request: ordinary,
                         runtimeTicks: nil, mediaType: "Movie")
        XCTAssertEqual(Array(background.started.values), [ordinary])
        library.cancel("synthetic|ordinary")
    }

    @MainActor
    private final class FixtureBackgroundDownloads: BackgroundDownloadTransport {
        private(set) var started: [UUID: URLRequest] = [:]
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { started[id] = request }
        func cancel(_ id: UUID) {}
    }
    #endif

    private func origin(_ input: String) throws -> ServerClientCertificateOrigin {
        try XCTUnwrap(ServerClientCertificateOrigin(try XCTUnwrap(URL(string: input))))
    }

    private struct Peer: Decodable { let authenticated: Bool }

    private struct Fixture {
        static let password = "only-a-disposable-fixture"
        let required: URL
        let optional: URL
        let plain: URL
        let anchor: SecCertificate
        let pkcs12: Data

        init() throws {
            let environment = ProcessInfo.processInfo.environment
            guard let required = environment["MOONFIN_MTLS_REQUIRED"], let optional = environment["MOONFIN_MTLS_OPTIONAL"],
                  let plain = environment["MOONFIN_MTLS_PLAIN"], let anchor = environment["MOONFIN_MTLS_ANCHOR"],
                  let bundle = environment["MOONFIN_MTLS_BUNDLE"] else {
                throw XCTSkip("Run with the disposable local TLS fixture.")
            }
            self.required = try XCTUnwrap(URL(string: required))
            self.optional = try XCTUnwrap(URL(string: optional))
            self.plain = try XCTUnwrap(URL(string: plain))
            let der = try Data(contentsOf: URL(fileURLWithPath: anchor))
            self.anchor = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
            pkcs12 = try Data(contentsOf: URL(fileURLWithPath: bundle))
        }

        func session(origin: ServerClientCertificateOrigin? = nil, credential: URLCredential? = nil) -> URLSession {
            let hosts = Set([required, optional].compactMap(ServerClientCertificateOrigin.init))
            return URLSession(configuration: .ephemeral,
                delegate: FixtureTrustDelegate(trusted: hosts, anchor: anchor, origin: origin, credential: credential),
                delegateQueue: nil)
        }
    }

    private final class FixtureTrustDelegate: ServerRedirects, @unchecked Sendable {
        let trusted: Set<ServerClientCertificateOrigin>
        let anchor: SecCertificate

        init(trusted: Set<ServerClientCertificateOrigin>, anchor: SecCertificate,
             origin: ServerClientCertificateOrigin?, credential: URLCredential?) {
            self.trusted = trusted
            self.anchor = anchor
            super.init(origin: origin, credential: credential)
        }

        override func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                                 completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let origin = ServerClientCertificateOrigin(protectionSpace: space),
                  trusted.contains(origin) else {
                super.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
                return
            }
            guard let trust = space.serverTrust, SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess, SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}
