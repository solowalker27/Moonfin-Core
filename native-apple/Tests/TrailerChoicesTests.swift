import Foundation
import XCTest
@testable import MoonfinNative

final class TrailerChoicesTests: XCTestCase {
    // test/ui/widgets/trailer_picker_test.dart
    func testLocalTrailersComeFirstAndEquivalentYoutubeLinksAreDeduplicated() throws {
        let source = MediaItem(id: "local", name: "Original Trailer", type: "Trailer", runtimeTicks: 900_000_000)
        let choices = TrailerChoice.make(local: [source], remote: [
            .init(name: "Official Trailer [Subtitled]", address: "https://www.youtube.com/watch?v=JtqIas3bYhg"),
            .init(name: "Duplicate", address: "https://youtu.be/JtqIas3bYhg?t=10"),
            .init(name: nil, address: "https://www.youtube.com/watch?v=x4ztgjvfU60")
        ])
        XCTAssertEqual(choices.map(\.title), ["Original Trailer", "Official Trailer", "Online Trailer"])
        XCTAssertEqual(choices.first?.item?.id, "local")
        XCTAssertTrue(choices[1].isSubtitled)
        XCTAssertEqual(choices[1].url?.absoluteString, "https://www.youtube.com/watch?v=JtqIas3bYhg")
    }

    func testRejectsNonWebOrCredentialedLinksAndKeepsOtherProviderLinks() {
        let choices = TrailerChoice.make(local: [], remote: [
            .init(name: "Scheme", address: "javascript:alert(1)"),
            .init(name: "Credential", address: "https://secret@example.test/video.mp4"),
            .init(name: "Short", address: "https://videos.example.test/preview.mp4")
        ])
        XCTAssertEqual(choices.map(\.title), ["Short"])
    }

    func testDecodeRemotesFromTheServerItemDto() throws {
        let payload = Data(#"{"Id":"m1","Name":"Film","Type":"Movie","RemoteTrailers":[{"Name":"Preview","Url":"https://example.test/preview.mp4"},{"Name":"Missing"}]}"#.utf8)
        let item = try JSONDecoder().decode(MediaItem.self, from: payload)
        XCTAssertEqual(TrailerChoice.make(local: [], remote: item.remoteTrailers ?? []).map(\.title), ["Preview"])
    }
}
