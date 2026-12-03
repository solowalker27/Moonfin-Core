import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlaybackInformationTests: XCTestCase {
    // test/playback/playback_info_sections_test.dart
    func testEncodedTranscodingReasonsAreDeduplicatedAndStreamCredentialsAreExcluded() throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.net/emby/master.m3u8?transcodereasons=VideoCodecNotSupported%2CAudioCodecNotSupported%2Caudiocodecnotsupported&VideoCodec=h264&AudioCodec=aac&VideoBitrate=3808000&api_key=probe-secret"))
        let information = PlaybackInformation(method: "Transcode", streamURL: url)
        XCTAssertEqual(information.methodTitle, "Transcoding")
        XCTAssertEqual(information.transcodeReasons, ["Video codec is unsupported", "Audio codec is unsupported"])
        XCTAssertEqual(information.output?.videoCodec, "H.264")
        XCTAssertEqual(information.output?.audioCodec, "AAC")
        XCTAssertEqual(information.output?.videoBitRate, 3_808_000)
        XCTAssertFalse(String(describing: information).contains("probe-secret"))
        XCTAssertFalse(String(describing: information).contains("media.example.net"))
    }

    func testResolverDescribesTheSelectedVersionAndIgnoresMalformedTrackDetails() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.net/jellyfin"))
        let request = PlaybackRequest(title: "Movie", itemID: "film", serverURL: url, userID: "viewer",
                                      authorization: "test", accessToken: "probe-secret", usesJellyfinEDL: false,
                                      mediaSourceID: "hdr", serverKind: .jellyfin)
        let server = PlaybackServer(request: request, baseURL: url, transport: { request in
            let address = try XCTUnwrap(request.url)
            let data = Data("""
            {"MediaSources":[
              {"Id":"sdr","Container":"mp4","SupportsDirectPlay":true},
              {"Id":"HDR","Container":"mkv","SupportsDirectPlay":true,"Bitrate":68000000,
               "Size":62500000000,"Path":"/private/folder/clip.mkv","MediaStreams":[
                {"Type":"Video","Index":0,"Codec":"hevc","Profile":"Main 10","Width":3840,"Height":2160,
                 "RealFrameRate":23.976025,"VideoRange":"HDR","VideoRangeType":"HDR10"},
                {"Type":"Audio","Index":1,"Codec":"truehd","Channels":8,"Language":"eng","Title":"TrueHD Atmos 7.1"},
                {"Type":"Subtitle","Index":2,"Codec":"pgssub","Language":"ger","IsForced":true},
                {"Type":"Video","Index":"bad","Codec":false,"Width":"bad"}]}]}
            """.utf8)
            return (data, try XCTUnwrap(HTTPURLResponse(url: address, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let stream = try await server.resolve()
        let information = try XCTUnwrap(stream.information)
        XCTAssertEqual(information.methodTitle, "Direct Play")
        XCTAssertEqual(information.container, "MKV")
        XCTAssertEqual(information.bitRate, 68_000_000)
        XCTAssertEqual(information.size, 62_500_000_000)
        XCTAssertEqual(information.video?.codec, "HEVC")
        XCTAssertEqual(information.video?.resolution, "3840 × 2160")
        XCTAssertEqual(information.video?.frameRate ?? 0, 23.976, accuracy: 0.001)
        XCTAssertEqual(information.video?.range, "HDR10")
        XCTAssertEqual(information.audio.map(\.channels), [8])
        XCTAssertEqual(information.audio.first?.title, "TrueHD Atmos 7.1")
        XCTAssertEqual(information.subtitles.map(\.isForced), [true])
        XCTAssertFalse(String(describing: information).contains("/private/folder"))
    }

    func testAVAssetSuppliesLocalVideoInformationWithoutAPlaybackInfoResponse() async throws {
        let local = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let information = await PlaybackInformation(method: "DirectPlay", localURL: local)
            .addingAssetTracks(AVURLAsset(url: local))
        XCTAssertEqual(information.container, "MP4")
        XCTAssertEqual(information.video?.codec, "H.264")
        XCTAssertEqual(information.video?.resolution, "960 × 540")
        XCTAssertEqual(information.video?.frameRate, 24)
    }
}
