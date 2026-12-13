import Foundation
import XCTest
@testable import MoonfinNative

final class TitleArtworkTests: XCTestCase {
    // Ports the Flutter artwork upload body and provider-specific deletion index contracts.
    func testArtworkUploadUsesBase64AndTheNativeImageMIMEType() async throws {
        let session = account(kind: .jellyfin)
        let admin = ServerAdministrationClient(session: session) { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
            if request.url?.path == "/base/Users/Me" { return Self.allowed }
            XCTAssertEqual(request.url?.path, "/base/Items/photo/Images/Logo")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "image/png")
            XCTAssertEqual(request.httpBody, Data([1, 2, 3]).base64EncodedData())
            return Data()
        }
        try await TitleArtworkClient(session: session, administration: admin)
            .upload(itemID: "photo", type: .logo, bytes: Data([1, 2, 3]), format: .png)
    }

    func testDeleteUsesTheCurrentTagAndEmbyIndexSpelling() async throws {
        let session = account(kind: .emby)
        let admin = ServerAdministrationClient(session: session) { request in
            switch request.url?.path {
            case "/base/Users/viewer": return Self.allowed
            case "/base/Items/title/Images": return Self.index
            case "/base/Items/title/Images/Backdrop":
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(request.url?.query, "Index=1")
                return Data()
            default: throw URLError(.unsupportedURL)
            }
        }
        let client = TitleArtworkClient(session: session, administration: admin)
        let index = try await client.images(itemID: "title")
        let entry = try XCTUnwrap(index.first)
        XCTAssertEqual(entry.type, .backdrop)
        XCTAssertEqual(entry.index, 1)
        try await client.remove(itemID: "title", entry: entry)
        do {
            try await client.remove(itemID: "title", entry: .init(type: .backdrop, index: 1, tag: "old"))
            XCTFail("A changed server image must be reviewed before removing it.")
        } catch TitleArtworkError.changed {}
    }

    func testDeniedAccountCannotModifyArtwork() async {
        let session = account(kind: .jellyfin)
        let admin = ServerAdministrationClient(session: session) { request in
            XCTAssertEqual(request.url?.path, "/base/Users/Me")
            return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
        }
        do {
            try await TitleArtworkClient(session: session, administration: admin)
                .upload(itemID: "photo", type: .primary, bytes: Data([1, 2, 3]), format: .jpeg)
            XCTFail("Server artwork changes require current administrator privileges.")
        } catch MediaServerError.http(403) {
        } catch { XCTFail(error.localizedDescription) }
    }

    func testBothProvidersApplyOnlyTheFreshSelectedURLAndCategory() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = account(kind: kind)
            let policy = kind == .emby ? "/base/Users/viewer" : "/base/Users/Me"
            let trace = Requests()
            let admin = ServerAdministrationClient(session: session) { request in
                await trace.append(request)
                switch request.url?.path {
                case policy: return Self.allowed
                case "/base/Users/viewer/Items/title": return Self.item
                case "/base/Items/title/RemoteImages": return Self.remote
                case "/base/Items/title/RemoteImages/Download": return Data()
                default: throw URLError(.unsupportedURL)
                }
            }
            let client = TitleArtworkClient(session: session, administration: admin)
            let choices = try await client.remoteImages(itemID: "title", type: .backdrop, isCurrent: { true })
            XCTAssertEqual(choices.providers, ["Fixture Provider", "Other Provider"])
            XCTAssertEqual(choices.images.count, 2)
            let choice = try XCTUnwrap(choices.images.last)
            XCTAssertEqual(choice.type, .backdrop)
            try await client.useRemoteImage(itemID: "title", image: choice, isCurrent: { true })
            let requests = await trace.recorded
            let check = [policy, "/base/Users/viewer/Items/title", policy, "/base/Items/title/RemoteImages"]
            XCTAssertEqual(requests.map { $0.url?.path }, check + check + [policy, "/base/Items/title/RemoteImages/Download"])
            XCTAssertTrue(requests.allSatisfy {
                $0.cachePolicy == .reloadIgnoringLocalCacheData && $0.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true
            })
            let get = try XCTUnwrap(requests.first { $0.url?.path.hasSuffix("/RemoteImages") == true })
            XCTAssertEqual(Self.query(get), ["Type": "Backdrop", "IncludeAllLanguages": "true"])
            let post = try XCTUnwrap(requests.last)
            XCTAssertEqual(post.httpMethod, "POST")
            XCTAssertNil(post.httpBody)
            XCTAssertEqual(Self.query(post), ["Type": "Backdrop", "ImageUrl": Self.selectedURL])
            XCTAssertTrue(post.url?.absoluteString.contains("%2B") == true)
        }
    }

    func testPreviewNeverGivesTheRemoteProviderItsServerCredentials() async throws {
        let session = account(kind: .jellyfin)
        let admin = ServerAdministrationClient(session: session) { request in
            switch request.url?.path {
            case "/base/Users/Me": return Self.allowed
            case "/base/Users/viewer/Items/title": return Self.item
            case "/base/Items/title/RemoteImages":
                return Data(#"""
                    {"Images":[
                      {"Url":"https://images.example.invalid/cover.png","ThumbnailUrl":"/base/Items/title/Images/Primary?width=96","ProviderName":"Provider"},
                      {"Url":"https://images.example.invalid/private.png?api_key=fixture-token","ProviderName":"Provider"},
                      {"Url":"https://user:password@images.example.invalid/cover.png","ProviderName":"Provider"},
                      {"Url":"file:///unrelated.png","ProviderName":"Provider"},
                      {"Url":"https://images.example.invalid/wrong-kind.png","Type":"Primary","ProviderName":"Provider"},
                      {"Url":"https://images.example.invalid/other.png","ThumbnailUrl":"https://images.example.invalid/private.png?api_key=fixture-token","ProviderName":"Provider"}
                    ]}
                    """#.utf8)
            default: throw URLError(.unsupportedURL)
            }
        }
        let client = TitleArtworkClient(session: session, administration: admin)
        let choices = try await client.remoteImages(itemID: "title", type: .backdrop, isCurrent: { true })
        XCTAssertEqual(choices.images.count, 2)
        let first = try XCTUnwrap(choices.images.first)
        let external = try XCTUnwrap(client.remotePreviewRequest(for: first, thumbnail: false))
        XCTAssertFalse(external.requiresServerAuthorization)
        XCTAssertNil(external.request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(external.request.url?.absoluteString.contains("fixture-token") == true)
        let inside = try XCTUnwrap(client.remotePreviewRequest(for: first, thumbnail: true))
        XCTAssertTrue(inside.requiresServerAuthorization)
        XCTAssertEqual(inside.request.url?.path, "/base/Items/title/Images/Primary")
        XCTAssertTrue(inside.request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        let last = try XCTUnwrap(choices.images.last)
        let fallback = try XCTUnwrap(client.remotePreviewRequest(for: last, thumbnail: true))
        XCTAssertFalse(fallback.requiresServerAuthorization)
        XCTAssertEqual(fallback.request.url?.path, "/other.png")
    }

    func testPreviewStopsReadingAsSoonAsItsSizeLimitIsExceeded() async throws {
        let declared = PreviewBytes(count: 20)
        let oversized = PreviewBytes(count: 20)
        let exactLimit = PreviewBytes(count: 8)
        do {
            _ = try await TitleArtworkClient.readPreviewData(AsyncStream(unfolding: { await declared.nextByte() }),
                                                             expectedLength: 20, limit: 8)
            XCTFail("An oversized declared response must be rejected before reading the body.")
        } catch TitleArtworkError.invalidImage {}
        do {
            _ = try await TitleArtworkClient.readPreviewData(AsyncStream(unfolding: { await oversized.nextByte() }),
                                                             expectedLength: -1, limit: 8)
            XCTFail("An unknown-length response must stop as soon as it exceeds the limit.")
        } catch TitleArtworkError.invalidImage {}
        let accepted = try await TitleArtworkClient.readPreviewData(AsyncStream(unfolding: { await exactLimit.nextByte() }),
                                                                   expectedLength: -1, limit: 8)
        let declaredRead = await declared.consumed
        let oversizedRead = await oversized.consumed
        XCTAssertEqual(declaredRead, 0)
        XCTAssertEqual(oversizedRead, 9)
        XCTAssertEqual(accepted.count, 8)
    }

    @MainActor
    func testRemoteArtworkRequiresTheCurrentProfileItemAndListingBeforeTheWrite() async throws {
        let session = account(kind: .emby)
        let controls = ItemScope()
        let trace = Requests()
        let admin = ServerAdministrationClient(session: session) { request in
            await trace.append(request)
            switch request.url?.path {
            case "/base/Users/viewer": return Self.allowed
            case "/base/Users/viewer/Items/title": return await controls.isValidItem ? Self.item : Data(#"{"Id":"other","Type":"Movie"}"#.utf8)
            case "/base/Items/title/RemoteImages":
                if await controls.retireOnRead { await controls.retire() }
                if await controls.useAlternateEncoding { return Self.remoteListing(url: Self.alternateURL) }
                return await controls.hasSelection ? Self.remote : Data(#"{"Images":[]}"#.utf8)
            default: throw URLError(.unsupportedURL)
            }
        }
        let client = TitleArtworkClient(session: session, administration: admin)
        let catalog = try await client.remoteImages(itemID: "title", type: .backdrop, isCurrent: { controls.current })
        let original = try XCTUnwrap(catalog.images.last)
        do {
            try await client.useRemoteImage(itemID: "other", image: original, isCurrent: { controls.current })
            XCTFail("Only the selected item can receive an image.")
        } catch TitleArtworkError.changed {}
        controls.hasSelection = false
        do {
            try await client.useRemoteImage(itemID: "title", image: original, isCurrent: { controls.current })
            XCTFail("The current list no longer offered this image.")
        } catch TitleArtworkError.changed {}
        controls.useAlternateEncoding = true
        do {
            try await client.useRemoteImage(itemID: "title", image: original, isCurrent: { controls.current })
            XCTFail("Similar Unicode spellings may denote distinct provider URLs.")
        } catch TitleArtworkError.changed {}
        controls.useAlternateEncoding = false
        controls.isValidItem = false
        do {
            _ = try await client.remoteImages(itemID: "title", type: .backdrop, isCurrent: { controls.current })
            XCTFail("The media server must return the exact authorized item.")
        } catch TitleMetadataError.invalidItem {}
        controls.isValidItem = true
        controls.hasSelection = true
        controls.retireOnRead = true
        do {
            try await client.useRemoteImage(itemID: "title", image: original, isCurrent: { controls.current })
            XCTFail("A previous profile cannot apply a pending selection.")
        } catch is CancellationError {}
        let requests = await trace.recorded
        XCTAssertEqual(requests.filter { $0.url?.path.hasSuffix("/RemoteImages") == true }.count, 4)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    private static func query(_ request: URLRequest) -> [String: String] {
        let values = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: values.compactMap { field in field.value.map { (field.name, $0) } })
    }

    @MainActor private final class ItemScope {
        var current = true
        var isValidItem = true
        var hasSelection = true
        var retireOnRead = false
        var useAlternateEncoding = false
        func retire() { current = false }
    }

    private actor Requests {
        private(set) var recorded: [URLRequest] = []
        func append(_ request: URLRequest) { recorded.append(request) }
    }

    private actor PreviewBytes {
        let count: Int
        private(set) var consumed = 0

        init(count: Int) { self.count = count }

        func nextByte() -> UInt8? {
            guard consumed < count else { return nil }
            consumed += 1
            return 0x42
        }
    }

    private static let allowed = Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
    private static let index = Data(#"[{"ImageType":"Backdrop","ImageIndex":1,"ImageTag":"current"}]"#.utf8)
    private static let item = Data(#"{"Id":"title","Type":"Movie"}"#.utf8)
    private static let selectedURL = "https://images.example.invalid/choic\u{E9}.png?signature=a+b%2Bc&width=1280"
    private static let alternateURL = "https://images.example.invalid/choice\u{301}.png?signature=a+b%2Bc&width=1280"
    private static let remote = remoteListing(url: selectedURL)

    private static func remoteListing(url: String) -> Data {
        Data(#"""
            {"Providers":["Fixture Provider","Other Provider",""],"Images":[
              {"Type":"Backdrop","ProviderName":"Other Provider","Url":"https://images.example.invalid/unselected.png"},
              {"Type":"Backdrop","ProviderName":"Fixture Provider","Language":"en","Url":"\#(url)"}
            ]}
            """#.utf8)
    }

    private func account(kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://server.example/base")!, serverName: "Server", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }
}
