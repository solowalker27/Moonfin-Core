import XCTest
@testable import MoonfinNative

final class HomeRowImageTypeTests: XCTestCase {
    func testPerRowChoicesRoundTripForTheSameProfileWithoutChangingOrderOrExposingAnotherProfile() {
        let rows = [HomeLayout.resume, HomeLayout.latest, HomeLayout.nextUp]
        var layout = HomeLayout()
        layout.setEnabled(false, row: HomeLayout.nextUp, accountID: "one")
        let visible = layout.enabledRows(defaults: rows, accountID: "one")
        layout.setImageType(.banner, row: HomeLayout.resume, accountID: "one")
        layout.setImageType(.thumb, row: HomeLayout.latest, accountID: "one")
        layout.setImageType(.poster, row: HomeLayout.resume, accountID: "two")
        var restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.imageType(row: HomeLayout.resume, accountID: "one"), .banner)
        XCTAssertEqual(restored.imageType(row: HomeLayout.latest, accountID: "one"), .thumb)
        XCTAssertEqual(restored.imageType(row: HomeLayout.resume, accountID: "two"), .poster)
        XCTAssertNil(restored.imageType(row: HomeLayout.latest, accountID: "two"))
        XCTAssertEqual(restored.enabledRows(defaults: rows, accountID: "one"), visible)
        restored.setImageType(nil, row: HomeLayout.resume, accountID: "one")
        XCTAssertNil(restored.imageType(row: HomeLayout.resume, accountID: "one"))
        XCTAssertEqual(restored.imageType(row: HomeLayout.latest, accountID: "one"), .thumb)
    }

    // Flutter home_row_card_image_test.dart separates Classic from Modern/Carousel and square audio artwork.
    func testExplicitRowImagesApplyOnlyToClassicCatalogCards() {
        for type in NativeHomeRowImageType.allCases {
            XCTAssertEqual(NativeHomeRowsStyle.classic.effectiveImageType(type, isAudio: false), type)
            XCTAssertNil(NativeHomeRowsStyle.classic.effectiveImageType(type, isAudio: true))
            XCTAssertNil(NativeHomeRowsStyle.modern.effectiveImageType(type, isAudio: false))
            XCTAssertNil(NativeHomeRowsStyle.carousel.effectiveImageType(type, isAudio: false))
        }
        XCTAssertLessThan(NativeHomeRowImageType.poster.aspectRatio, NativeHomeRowImageType.thumb.aspectRatio)
        XCTAssertGreaterThan(NativeHomeRowImageType.banner.aspectRatio, 5)
    }

    func testJellyfinAndEmbyArtworkUseTheirAuthorizedTagsAndPreservePosterFallbacks() throws {
        let item = MediaItem(id: "art", name: "Artwork", type: "Movie",
            imageTags: ["Primary": "poster-tag", "Thumb": "thumb-tag", "Banner": "banner-tag"],
            backdropImageTags: ["backdrop-tag"])
        for kind in [ServerKind.jellyfin, .emby] {
            let server = makeServer(kind)
            for (shape, type, tag) in [(NativeHomeRowImageType.poster, "Primary", "poster-tag"),
                                       (.thumb, "Thumb", "thumb-tag"), (.banner, "Banner", "banner-tag")] {
                let image = try XCTUnwrap(server.homeRowArtwork(for: item, type: shape))
                XCTAssertEqual(image.host, "catalog.example.test")
                XCTAssertEqual(image.path, "/proxy/Items/art/Images/\(type)")
                let query = URLComponents(url: image, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertTrue(query.contains(URLQueryItem(name: kind.artworkTokenParameter, value: "fixture-token")))
                XCTAssertTrue(query.contains(URLQueryItem(name: "tag", value: tag)))
            }
            var missingBanner = item
            missingBanner.imageTags?.removeValue(forKey: "Banner")
            XCTAssertEqual(server.homeRowArtwork(for: missingBanner, type: .banner)?.path, "/proxy/Items/art/Images/Thumb")
            missingBanner.imageTags?.removeValue(forKey: "Thumb")
            XCTAssertEqual(server.homeRowArtwork(for: missingBanner, type: .thumb)?.path, "/proxy/Items/art/Images/Backdrop/0")
            missingBanner.backdropImageTags = nil
            XCTAssertEqual(server.homeRowArtwork(for: missingBanner, type: .thumb)?.path, "/proxy/Items/art/Images/Primary")
        }
    }

    private func makeServer(_ kind: ServerKind) -> MediaServer {
        let session = ServerSession(baseURL: URL(string: "https://catalog.example.test/proxy")!, serverName: "Catalog Fixture",
            kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "test-device")
        return MediaServer(session: session)
    }
}
