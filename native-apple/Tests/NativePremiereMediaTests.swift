import Foundation
import XCTest
@testable import MoonfinNative

final class NativePremiereMediaTests: XCTestCase {
    func testPremiereDisplaysOnlyRatingsOnTheServersActualScales() throws {
        let rated = try item(from: #"{"Id":"movie","Name":"Movie","Type":"Movie","CommunityRating":7.8,"CriticRating":82}"#)
        let ratings = try XCTUnwrap(NativeTitleRatings(item: rated))
        XCTAssertEqual(ratings.community, 7.8)
        XCTAssertEqual(ratings.critic, 82)

        let unrated = try item(from: #"{"Id":"movie","Name":"Movie","Type":"Movie","CommunityRating":0,"CriticRating":101}"#)
        XCTAssertNil(NativeTitleRatings(item: unrated))

        let incomplete = try item(from: #"{"Id":"movie","Name":"Movie","Type":"Movie","CommunityRating":7.8,"CriticRating":"unavailable"}"#)
        XCTAssertEqual(NativeTitleRatings(item: incomplete)?.community, 7.8)
        XCTAssertNil(NativeTitleRatings(item: incomplete)?.critic)
    }

    // Flutter premiere_detail_content_test.dart exposes the selected version's audio in its own section.
    func testTechnicalDetailsNeverMixTracksBetweenMediaVersions() throws {
        let movie = try item(from: #"""
        {"Id":"movie","Name":"Movie","Type":"Movie","MediaSources":[
            {"Id":"uhd","Container":"mkv","Bitrate":18000000,"Size":87654321,"MediaStreams":[
                {"Type":"Video","Index":0,"Codec":"hevc","Width":3840,"Height":2160,"VideoRangeType":"HDR10"},
                {"Type":"Audio","Index":1,"Codec":"truehd","Language":"eng","Channels":8,"ChannelLayout":"7.1"},
                {"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng","IsForced":true},
                {"Type":"Attachment","Index":3,"Codec":"ttf"}]},
            {"Id":"hd","Container":"mp4","Bitrate":6000000,"MediaStreams":[
                {"Type":"Video","Index":0,"Codec":"h264","Width":1920,"Height":1080},
                {"Type":"Audio","Index":1,"Codec":"aac","Language":"fra","Channels":2}]}
        ]}
        """#)
        let automatic = try XCTUnwrap(NativeTitleMediaDetails(item: movie, sourceID: nil))
        XCTAssertEqual(automatic.container, "MKV")
        XCTAssertEqual(automatic.bitRate, 18_000_000)
        XCTAssertEqual(automatic.size, 87_654_321)
        XCTAssertEqual(automatic.video.first?.resolution, "3840 × 2160")
        XCTAssertEqual(automatic.audio.first?.codec, "Dolby TrueHD")
        XCTAssertEqual(automatic.audio.first?.channelLayout, "7.1")
        XCTAssertEqual(automatic.subtitles.first?.isForced, true)
        XCTAssertEqual(automatic.tracks.count, 3)

        let hd = try XCTUnwrap(NativeTitleMediaDetails(item: movie, sourceID: "hd"))
        XCTAssertEqual(hd.container, "MP4")
        XCTAssertEqual(hd.video.first?.resolution, "1920 × 1080")
        XCTAssertEqual(hd.audio.first?.language, "fra")
        XCTAssertTrue(hd.subtitles.isEmpty)
    }

    func testItemTracksSupplementOnlyTheDefaultVersion() throws {
        let movie = try item(from: #"""
        {"Id":"movie","Name":"Movie","Type":"Movie",
         "MediaStreams":[{"Type":"Audio","Index":7,"Codec":"ac3","Language":"eng"}],
         "MediaSources":[{"Id":"default","Container":"mkv"},{"Id":"different","Container":"mp4"}]}
        """#)
        XCTAssertEqual(NativeTitleMediaDetails(item: movie, sourceID: nil)?.audio.map(\.id), [7])
        XCTAssertEqual(NativeTitleMediaDetails(item: movie, sourceID: "default")?.audio.map(\.id), [7])
        XCTAssertEqual(NativeTitleMediaDetails(item: movie, sourceID: "different")?.audio, [])

        let empty = try item(from: #"{"Id":"movie","Name":"Movie","Type":"Movie"}"#)
        XCTAssertNil(NativeTitleMediaDetails(item: empty, sourceID: nil))
    }

    private func item(from fixture: String) throws -> MediaItem {
        try JSONDecoder().decode(MediaItem.self, from: Data(fixture.utf8))
    }
}
