import Foundation
import XCTest
@testable import MoonfinNative

final class ReaderAppearanceTests: XCTestCase {
    // lib/data/models/reader_settings.dart and lib/data/services/reader_settings_store.dart
    func testReadingPreferencesRoundTripAndCorruptStorageUsesDefaults() {
        let style = ReaderAppearance(theme: .paper, typeface: .serif, sizePercent: 140, lineSpacing: .relaxed,
                                     margins: .wide, bold: true, justified: true)
        XCTAssertEqual(ReaderAppearance(data: style.data), style)
        XCTAssertEqual(ReaderAppearance(data: Data("corrupt".utf8)), ReaderAppearance())
    }

    func testTextSizeClampsToTheFlutterReadersRange() {
        XCTAssertEqual(ReaderAppearance(sizePercent: 12).sizePercent, 80)
        XCTAssertEqual(ReaderAppearance(sizePercent: 210).sizePercent, 180)
        let decoded = ReaderAppearance(data: Data(#"{"sizePercent":10000}"#.utf8))
        XCTAssertEqual(decoded.sizePercent, 180)
    }

    func testSelectedThemeAndLayoutApplyWithoutReplacingTheBookContent() {
        let style = ReaderAppearance(theme: .night, typeface: .monospaced, sizePercent: 150,
                                     lineSpacing: .relaxed, margins: .wide, bold: true, justified: true)
        let chapter = Data("""
          <html xmlns="http://www.w3.org/1999/xhtml"><head><title>First</title></head>
          <body><p>Moonfin illustrated chapter</p><img src="../images/cover.png"/></body></html>
          """.utf8)
        let rendered = String(decoding: style.apply(to: chapter), as: UTF8.self)
        for value in ["background: #000000", "font-size: 27px", "line-height: 1.95", "40px",
                      "monospace", "font-weight: bold", "text-align: justify", "viewport",
                      "Moonfin illustrated chapter", "../images/cover.png"] {
            XCTAssertTrue(rendered.contains(value), value)
        }
    }

    func testOriginalStylePreservesThePublishersViewportAndColors() {
        let original = Data("""
          <html><head><meta name="viewport" content="width=800"/>
          <style>body { color: rebeccapurple; }</style></head><body>Page</body></html>
          """.utf8)
        let rendered = String(decoding: ReaderAppearance().apply(to: original), as: UTF8.self)
        XCTAssertEqual(rendered.components(separatedBy: "name=\"viewport\"").count, 2)
        XCTAssertTrue(rendered.contains("width=800"))
        XCTAssertTrue(rendered.contains("color: rebeccapurple"))
        XCTAssertFalse(rendered.contains("!important"))
    }
}
