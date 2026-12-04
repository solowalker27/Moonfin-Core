import Foundation
import XCTest
@testable import MoonfinNative

final class TitleStudiosTests: XCTestCase {
    func testAuthenticatedDetailsPreserveStudioIdentifiersAndExactBrowseNames() throws {
        let title = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"shared","Name":"Feature","Type":"Movie","Studios":[
                {"Id":"jellyfin-studio","Name":"Orion & Sons"},
                {"Name":"Working Title"},
                {"Id":"","Name":"Horizon"},
                {"Name":"Orion & Sons"},
                {"Id":"blank","Name":"  "}
            ]}
            """.utf8))

        let studios = TitleStudios.browseItems(from: title)
        XCTAssertEqual(studios.map(\.name), ["Orion & Sons", "Working Title", "Horizon"])
        XCTAssertEqual(studios.map(\.type), ["Studio", "Studio", "Studio"])
        guard studios.count == 3 else { return }
        XCTAssertEqual(studios.first?.id, "jellyfin-studio")
        XCTAssertFalse(studios[1].id.isEmpty)
        XCTAssertFalse(studios[2].id.isEmpty)
        XCTAssertNotEqual(studios[1].id, studios[2].id)
        XCTAssertEqual(studios, TitleStudios.browseItems(from: title))
    }

    func testPlexStudioNameWithoutIdentifierUsesDeterministicDestination() throws {
        let payload = Data("""
            {"MediaContainer":{"Metadata":[{"ratingKey":"900","title":"Title","type":"movie","studio":"A24"}]}}
            """.utf8)
        let item = try XCTUnwrap(PlexCatalog.decodePage(payload, endpoint: .detail("900")).items.first)
        let result = TitleStudios.browseItems(from: item)
        XCTAssertEqual(result.first?.name, "A24")
        XCTAssertEqual(result.first?.type, "Studio")
        XCTAssertFalse(result.first?.id.isEmpty ?? true)
        XCTAssertEqual(result.first?.id, TitleStudios.browseItems(from: item).first?.id)
        XCTAssertEqual(TitleStudios.browseItems(from: MediaItem(id: "other", name: "Other", type: "Movie")), [])
    }

    func testOnlyModernAndSpotlightOfferDedicatedStudioNavigation() {
        for style in [NativeDetailStyle.modern, .spotlight] {
            XCTAssertEqual(NativeTitleSection.available(for: style, itemType: "Movie", loaded: [.studios],
                allowsExpandedInformation: true), [.studios])
            XCTAssertEqual(NativeTitleSection.available(for: style, itemType: "Movie", loaded: [.studios],
                allowsExpandedInformation: false), [])
        }
        XCTAssertEqual(NativeTitleSection.available(for: .frost, itemType: "Movie", loaded: [.studios],
            allowsExpandedInformation: true), [.overview, .details])
    }
}
