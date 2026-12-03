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

    private static let allowed = Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
    private static let index = Data(#"[{"ImageType":"Backdrop","ImageIndex":1,"ImageTag":"current"}]"#.utf8)

    private func account(kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://server.example/base")!, serverName: "Server", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }
}
