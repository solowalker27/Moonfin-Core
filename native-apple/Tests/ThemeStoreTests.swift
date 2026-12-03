import XCTest
@testable import MoonfinNative

final class ThemeStoreTests: XCTestCase {
    func testCatalogKeepsOnlyDistinctThemeFilesWithinTheRepository() throws {
        let data = Data(#"""
        {"themes":[
          {"id":"one","displayName":"One","file":"themes/one.theme.json"},
          {"id":"one","displayName":"Duplicate","file":"themes/duplicate.theme.json"},
          {"id":"two","file":"themes/two.theme.json"},
          {"id":"foreign","file":"https://other.test/theme.json"},
          {"id":"tour","file":"themes/../secret.json"},
          {"id":"encoded","file":"themes/%2E%2E/secret.json"},
          {"id":"query","file":"themes/one.json?token=x"},
          {"id":"moonfin","file":"themes/builtin.json"},
          {"id":5,"file":"themes/malformed.json"}
        ]}
        """#.utf8)
        let entries = try ThemeStoreClient.decodeCatalog(data)
        XCTAssertEqual(entries.map(\.id), ["one", "two"])
        XCTAssertEqual(entries.last?.displayName, "two")
        XCTAssertEqual(try ThemeStoreClient().themeRequest(for: entries[0]).url?.absoluteString,
                       "https://raw.githubusercontent.com/Moonfin-Client/Themes/main/themes/one.theme.json")
    }

    func testRemoteFileCannotReplaceADifferentThemeOrUseAnUnknownSchema() async throws {
        let entry = CommunityThemeEntry(id: "store_a", displayName: "Theme", description: nil, file: "themes/test.json")
        for data in [Self.themeData(id: "another"), Self.themeData(schema: 999)] {
            let client = ThemeStoreClient { request in
                let url = try XCTUnwrap(request.url)
                return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
            }
            do {
                _ = try await client.theme(for: entry)
                XCTFail("An unexpected theme was accepted")
            } catch {
                XCTAssertEqual(error as? ThemeStoreError, .invalidTheme)
            }
        }
    }

    func testParsesFlutterHexAndKeepsNativeTintReadable() throws {
        XCTAssertEqual(ThemeColor(hex: "#abc")?.argb, 0xFFAABBCC)
        XCTAssertEqual(ThemeColor(hex: "#80AA44FF")?.argb, 0x80AA44FF)
        XCTAssertNil(ThemeColor(hex: "#12345G"))
        let theme = try JSONDecoder().decode(CommunityTheme.self, from: Self.themeData())
        XCTAssertTrue(theme.usesDarkAppearance)
        let background = try XCTUnwrap(ThemeColor(hex: "#1C1C1E"))
        XCTAssertGreaterThanOrEqual(theme.nativeTint.contrast(with: background), 4.5)
        XCTAssertEqual(theme.nativeTint.argb >> 24, 255)
    }

    // test/data/services/theme_store_service_test.dart
    func testSavedThemeAndSelectionSurviveRelaunchAndRemovalClearsSelection() throws {
        let theme = try JSONDecoder().decode(CommunityTheme.self, from: Self.themeData())
        var library = ThemeStoreLibrary()
        library.install(theme, apply: false)
        XCTAssertNil(library.active)
        XCTAssertEqual(library.themes, [theme])
        library.select(theme.id)
        var reopened = ThemeStoreLibrary(data: library.data)
        XCTAssertEqual(reopened.active, theme)
        reopened.remove(theme.id)
        XCTAssertNil(ThemeStoreLibrary(data: reopened.data).active)
        XCTAssertTrue(ThemeStoreLibrary(data: reopened.data).themes.isEmpty)
        XCTAssertTrue(ThemeStoreLibrary(data: Data([0xFF])).themes.isEmpty)
    }

    private static func themeData(id: String = "store_a", schema: Int = 1) -> Data {
        Data("""
        {"schemaVersion":\(schema),"id":"\(id)","displayName":"Theme",
         "colors":{"background":"#282A36","surface":"#21222C","accent":"#141527"}}
        """.utf8)
    }
}
