import Foundation
import XCTest
@testable import MoonfinNative

final class NativePlaybackNegotiationTests: XCTestCase {

    // test/playback/in_progress_recording_resolve_test.dart
    func testInProgressDVRUnpinsOnlyTheExactRecordingAfterNoCompatibleStream() async throws {
        let scope = try activeDVRRequest()
        let received = ActiveDVRCalls()
        let server = PlaybackServer(request: scope.request, baseURL: scope.base) { call in
            XCTAssertEqual(call.url?.path, "/jellyfin/Items/abcdabcdabcdabcdabcdabcdabcdabcd/PlaybackInfo")
            XCTAssertEqual(call.value(forHTTPHeaderField: "Authorization"), scope.request.authorization)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.httpBody)) as? [String: Any])
            XCTAssertEqual(fields["UserId"] as? String, "viewer")
            XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, false)
            let pin = fields["MediaSourceId"] as? String
            received.record(pin)
            let active: [String: Any] = [
                "Id": "active-source", "IsInfiniteStream": true, "SupportsDirectPlay": false,
                "TranscodingUrl": "/Videos/abcdabcd-abcd-abcd-abcd-abcdabcdabcd/master.m3u8?MediaSourceId=active-source&PlaySessionId=live-session",
            ]
            let plan = pin == nil ? ["PlaySessionId": "live-session", "MediaSources": [active]] :
                ["ErrorCode": "NoCompatibleStream", "MediaSources": []]
            return (try JSONSerialization.data(withJSONObject: plan), try Self.dvrResponse(call))
        }
        let stream = try await server.resolve()
        XCTAssertEqual(received.sources, [scope.request.itemID, nil])
        XCTAssertEqual(stream.sourceID, "active-source")
        XCTAssertEqual(stream.method, "Transcode")
        XCTAssertTrue(stream.usesServerEncoder)
        XCTAssertNil(stream.runtime)
        XCTAssertNil(stream.liveStreamID)
        XCTAssertEqual(query("api_key", from: stream.url), scope.request.accessToken)
    }

    func testInProgressDVRNeverUnpinsOnDenialOrChangesRecordingOrViewer() async throws {
        let scope = try activeDVRRequest()
        for badRoute in ["https://outside.example/Videos/abcdabcd-abcd-abcd-abcd-abcdabcdabcd/master.m3u8",
                         "/Videos/another-recording/master.m3u8",
                         "/Videos/abcdabcd-abcd-abcd-abcd-abcdabcdabcd/master.m3u8?MediaSourceId=wrong&PlaySessionId=after"] {
            let received = ActiveDVRCalls()
            let server = PlaybackServer(request: scope.request, baseURL: scope.base) { call in
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.httpBody)) as? [String: Any])
                received.record(fields["MediaSourceId"] as? String)
                if fields["MediaSourceId"] != nil {
                    let plan: [String: Any] = ["ErrorCode": "NoCompatibleStream", "MediaSources": []]
                    return (try JSONSerialization.data(withJSONObject: plan), try Self.dvrResponse(call))
                }
                let source: [String: Any] = ["Id": "active-source", "IsInfiniteStream": true, "TranscodingUrl": badRoute]
                let plan: [String: Any] = ["PlaySessionId": "after", "MediaSources": [source]]
                return (try JSONSerialization.data(withJSONObject: plan), try Self.dvrResponse(call))
            }
            do { _ = try await server.resolve(); XCTFail("The active rendition must address the authorized recording.") }
            catch {}
            XCTAssertEqual(received.sources, [scope.request.itemID, nil])
        }
        let denied = ActiveDVRCalls()
        let server = PlaybackServer(request: scope.request, baseURL: scope.base) { call in
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.httpBody)) as? [String: Any])
            denied.record(fields["MediaSourceId"] as? String)
            return (Data(), try Self.dvrResponse(call, status: 403))
        }
        do { _ = try await server.resolve(); XCTFail("An authorization rejection must not fall back.") }
        catch {}
        XCTAssertEqual(denied.sources, [scope.request.itemID])

        var changed = scope.request
        changed.accountID = "other-viewer"
        let stale = PlaybackServer(request: changed, baseURL: scope.base) { call in
            XCTFail("A different profile must never use the active recording proof.")
            return (Data(), try Self.dvrResponse(call, status: 403))
        }
        do { _ = try await stale.resolve(); XCTFail("The prior viewer is no longer selected.") }
        catch {}
    }

    private func activeDVRRequest() throws -> (base: URL, request: PlaybackRequest) {
        let base = URL(string: "https://fixture.invalid/jellyfin")!
        let session = ServerSession(baseURL: base, serverName: "Jellyfin", kind: .jellyfin, userID: "viewer",
                                    userName: "Viewer", token: "fixture", deviceID: "phone")
        let itemID = "abcdabcdabcdabcdabcdabcdabcdabcd"
        let detail = #"{"Id":"\#(itemID)","Name":"Growing DVR","Type":"Recording","Status":"InProgress","PlayAccess":"Full","TimerId":"timer","MediaSources":[{"Id":"\#(itemID)"}]}"#
        let recording = try JSONDecoder().decode(LiveTVRecordingDetails.self, from: Data(detail.utf8))
        let timer = try JSONDecoder().decode(LiveTVRecordingTimer.self, from: Data(#"{"Id":"timer","Status":"InProgress"}"#.utf8))
        let proof = try XCTUnwrap(JellyfinActiveRecording(recording: recording, timer: timer, session: session))
        let request = PlaybackRequest(title: "Growing DVR", itemID: itemID, serverURL: base, userID: session.userID,
                                      authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: false,
                                      deviceID: session.deviceID, serverKind: .jellyfin, accountID: session.accountID,
                                      activeRecording: proof)
        return (base, request)
    }

    private static func dvrResponse(_ call: URLRequest, status: Int = 200) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(call.url), statusCode: status, httpVersion: nil, headerFields: nil))
    }

    private final class ActiveDVRCalls: @unchecked Sendable {
        private let values = NSLock()
        private var requestedSources: [String?] = []

        var sources: [String?] { values.withLock { requestedSources } }

        func record(_ source: String?) {
            values.withLock { requestedSources.append(source) }
        }
    }

    // Ports chromecast_device_profile_test.dart and the native receiver's start-time contract.
    func testChromecastProfileCapsLegacyH264AndTheRequestedBitrate() async throws {
        for bitrate in [nil, 0, 5_000_000, 200_000_000] {
            let expected = bitrate == 5_000_000 ? 5_000_000 : 20_000_000
            let server = fixture(source: .init(directPlay: true), maximumBitrate: bitrate) { fields in
                let profile = try XCTUnwrap(fields["DeviceProfile"] as? [String: Any])
                XCTAssertEqual(profile["Name"] as? String, "Moonfin Chromecast")
                XCTAssertEqual(profile["MaxStreamingBitrate"] as? Int, expected)
                XCTAssertEqual(profile["MaxStaticBitrate"] as? Int, expected)
                XCTAssertEqual(fields["MaxStreamingBitrate"] as? Int, expected)
                let codecs = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]])
                let conditions = try XCTUnwrap(codecs.first?["Conditions"] as? [[String: Any]])
                XCTAssertEqual(conditions.first { ($0["Property"] as? String) == "VideoLevel" }?["Value"] as? String, "41")
                let profiles = try XCTUnwrap(conditions.first { ($0["Property"] as? String) == "VideoProfile" }?["Value"] as? String)
                XCTAssertFalse(profiles.contains("10"))
                let transcodes = try XCTUnwrap(profile["TranscodingProfiles"] as? [[String: Any]])
                XCTAssertEqual(transcodes.first?["VideoCodec"] as? String, "h264")
                XCTAssertEqual(transcodes.first?["AudioCodec"] as? String, "aac,mp3")
                XCTAssertEqual((profile["SubtitleProfiles"] as? [[String: Any]])?.count, 0)
            }
            let cast = try await server.resolveGoogleCast(at: 17.25)
            XCTAssertEqual(cast.media.contentType, "video/mp4")
            XCTAssertEqual(cast.media.position, 17.25)
            XCTAssertEqual(cast.media.url.path, "/jellyfin/Videos/library-film/stream")
            XCTAssertEqual(query("api_key", from: cast.media.url), "fixture-token")
            XCTAssertNil(query("StartTimeTicks", from: cast.media.url))
        }
    }

    func testChromecastReceivesHLSAndNeverReceivesAnUnownedStream() async throws {
        let hls = fixture(source: .init(encodePath: "/Videos/library-film/main.m3u8?VideoCodec=h264&AudioCodec=aac"))
        let supported = try await hls.resolveGoogleCast(at: 0)
        XCTAssertEqual(supported.media.contentType, "application/x-mpegURL")
        XCTAssertEqual(supported.media.url.path, "/jellyfin/Videos/library-film/main.m3u8")

        let outside = fixture(source: .init(encodePath: "https://outside.example/media.m3u8"))
        do {
            _ = try await outside.resolveGoogleCast(at: 0)
            XCTFail("The receiver must only get the authenticated server's own stream.")
        } catch is PlaybackFailure {}
    }

    func testTurningCastSubtitlesOffDoesNotNeedlesslyForceATranscode() async throws {
        var choices = PlaybackTrackSelection()
        choices.changeSource(to: "the-version")
        choices.subtitles = .off
        let server = fixture(source: .init(directPlay: true), trackSelection: choices) { fields in
            XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, true)
            XCTAssertEqual(fields["SubtitleStreamIndex"] as? Int, -1)
        }
        let media = try await server.resolveGoogleCast(at: 0).media
        XCTAssertEqual(query("Static", from: media.url), "true")
    }

    func testEmbyCastRetainsTheSourceAudioAndBurnedSubtitleSelection() async throws {
        var tracks = PlaybackTrackSelection()
        tracks.changeSource(to: "the-version")
        tracks.audioIndex = 2
        tracks.subtitles = .track(4)
        let server = fixture(source: .init(encodePath: "/Videos/library-film/main.m3u8?VideoCodec=h264&AudioCodec=aac"),
                             trackSelection: tracks, kind: .emby) { fields in
            XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, false)
            XCTAssertEqual(fields["EnableDirectStream"] as? Bool, false)
            XCTAssertEqual(fields["AudioStreamIndex"] as? Int, 2)
            XCTAssertEqual(fields["SubtitleStreamIndex"] as? Int, 4)
        }
        let media = try await server.resolveGoogleCast(at: 8).media
        XCTAssertEqual(media.contentType, "application/x-mpegURL")
        XCTAssertEqual(media.position, 8)
        XCTAssertEqual(query("AudioStreamIndex", from: media.url), "2")
        XCTAssertEqual(query("SubtitleStreamIndex", from: media.url), "4")
        XCTAssertEqual(query("SubtitleMethod", from: media.url), "Encode")
    }

    func testCastAvailabilityFollowsTheExactCurrentServerProfile() throws {
        let address = try XCTUnwrap(URL(string: "https://fixture.example/jellyfin"))
        let profile = ServerSession(baseURL: address, serverName: "Jellyfin", kind: .jellyfin,
                                    userID: "viewer", userName: "Fixture", token: "active-token", deviceID: "iphone")
        let different = ServerSession(baseURL: address, serverName: "Jellyfin", kind: .jellyfin,
                                      userID: "viewer", userName: "Fixture", token: "new-token", deviceID: "iphone")
        var request = PlaybackRequest(title: "Fixture", itemID: "video", serverURL: address, userID: profile.userID,
                                      authorization: profile.authorization, accessToken: profile.token, usesJellyfinEDL: false,
                                      deviceID: profile.deviceID, serverKind: profile.kind, accountID: profile.accountID)
        XCTAssertTrue(request.belongsToGoogleCastProfile(profile))
        XCTAssertFalse(request.belongsToGoogleCastProfile(different))
        request.isLive = true
        XCTAssertFalse(request.belongsToGoogleCastProfile(profile))
    }

    // Flutter's Apple playback profile uses fMP4 with H.264 as the default
    // encode and HEVC as a compatible stream copy, leaving legacy TS available.
    func testAutomaticJellyfinVideoOffersFragmentedMP4AndTheHDR10BaseLayer() async throws {
        let server = fixture(source: .init(directPlay: true)) { fields in
            XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, true)
            XCTAssertEqual(fields["EnableDirectStream"] as? Bool, true)
            let profile = try XCTUnwrap(fields["DeviceProfile"] as? [String: Any])
            let hls = try XCTUnwrap((profile["TranscodingProfiles"] as? [[String: Any]])?.first)
            XCTAssertEqual(hls["Container"] as? String, "mp4")
            XCTAssertEqual(hls["Protocol"] as? String, "hls")
            XCTAssertEqual(hls["VideoCodec"] as? String, "h264,hevc")
            XCTAssertEqual(hls["AudioCodec"] as? String, "aac,ac3,eac3")
            XCTAssertEqual(hls["MaxAudioChannels"] as? String, "8")
            let codecs = try XCTUnwrap(profile["CodecProfiles"] as? [[String: Any]])
            let hevc = try XCTUnwrap(codecs.first { ($0["Codec"] as? String) == "hevc" })
            let conditions = try XCTUnwrap(hevc["Conditions"] as? [[String: Any]])
            let range = try XCTUnwrap(conditions.first { ($0["Property"] as? String) == "VideoRangeType" })
            let values = try XCTUnwrap(range["Value"] as? String).split(separator: "|")
            XCTAssertTrue(values.contains("HDR10"))
            XCTAssertTrue(values.contains("HLG"))
            XCTAssertFalse(values.contains("DOVIWithEL"))
            XCTAssertFalse(values.contains("DOVIWithELHDR10Plus"))
            let originals = try XCTUnwrap(profile["DirectPlayProfiles"] as? [[String: Any]])
            XCTAssertFalse(originals.contains { ($0["Container"] as? String)?.split(separator: ",").contains("mkv") == true })
        }
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "DirectPlay")
        XCTAssertEqual(stream.url.path, "/jellyfin/Videos/library-film/stream")
        XCTAssertEqual(query("Static", from: stream.url), "true")
        XCTAssertEqual(query("MediaSourceId", from: stream.url), "the-version")
    }

    func testAnExplicitAuthorizedDirectStreamWinsOverAnAvailableEncode() async throws {
        let server = fixture(source: .init(directStream: true,
            remuxPath: "/Videos/library-film/stream.mp4?VideoCodec=copy&AudioCodec=copy",
            encodePath: "/Videos/library-film/main.m3u8?VideoCodec=h264&AudioCodec=aac"))
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "DirectStream")
        XCTAssertEqual(stream.url.path, "/jellyfin/Videos/library-film/stream.mp4")
        XCTAssertEqual(query("MediaSourceId", from: stream.url), "the-version")
        XCTAssertEqual(query("PlaySessionId", from: stream.url), "signed-session")
    }

    func testAnUnsafeDirectStreamOfferCannotReceiveTheServerCredentials() async throws {
        let server = fixture(source: .init(directStream: true,
            remuxPath: "https://outside.example/Videos/library-film/stream.mp4",
            encodePath: "/Videos/library-film/main.m3u8?VideoCodec=h264&AudioCodec=aac"))
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "Transcode")
        XCTAssertEqual(stream.url.host, "fixture.example")
        XCTAssertEqual(query("api_key", from: stream.url), "fixture-token")
    }

    func testAnExplicitCopyPlanReportsDirectStreamAndStillReleasesItsEncoderJob() async throws {
        let events = Events()
        let server = fixture(source: .init(encodePath:
            "/Videos/library-film/main.m3u8?VideoCodec=copy&AudioCodec=copy&SegmentContainer=mp4&TranscodeReasons=ContainerNotSupported"),
            events: events)
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "DirectStream")
        _ = await server.report(.start, stream: stream, seconds: 0, paused: false, muted: false)
        _ = await server.report(.stop, stream: stream, seconds: 7, paused: false, muted: false)
        let reports = await events.reports
        XCTAssertEqual(reports, ["DirectStream", "DirectStream"])
        let released = await events.releases
        XCTAssertEqual(released, ["signed-session"])
    }

    func testStockProviderCanConvertOnlyAudioWhileVideoRemainsOriginal() async throws {
        let server = fixture(source: .init(encodePath:
            "/Videos/library-film/main.m3u8?VideoCodec=copy&AudioCodec=aac&SegmentContainer=mp4&TranscodeReasons=ContainerNotSupported,AudioCodecNotSupported"))
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "Transcode")
        XCTAssertEqual(query("VideoCodec", from: stream.url), "copy")
        XCTAssertEqual(query("AudioCodec", from: stream.url), "aac")
        XCTAssertTrue(stream.allowsLegacyVideoFallback)
    }

    func testAnExplicitCopyRejectionCannotReportAnEncoderRouteAsRemux() async throws {
        let server = fixture(source: .init(directStream: true, encodePath:
            "/Videos/library-film/main.m3u8?VideoCodec=copy&AudioCodec=copy&AllowVideoStreamCopy=false"))
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "Transcode")
        XCTAssertTrue(stream.usesServerEncoder)
    }

    func testForcedCompatibilityPlaybackKeepsTheConservativeStereoFallback() async throws {
        let server = fixture(source: .init(directPlay: true, directStream: true,
            remuxPath: "/Videos/library-film/stream.mp4?VideoCodec=copy&AudioCodec=copy",
            encodePath: "/Videos/library-film/main.m3u8?VideoCodec=h264&AudioCodec=aac")) { fields in
                XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, false)
                XCTAssertEqual(fields["EnableDirectStream"] as? Bool, false)
                let profile = try XCTUnwrap(fields["DeviceProfile"] as? [String: Any])
                let hls = try XCTUnwrap((profile["TranscodingProfiles"] as? [[String: Any]])?.first)
                XCTAssertEqual(hls["Container"] as? String, "ts")
                XCTAssertEqual(hls["VideoCodec"] as? String, "h264")
                XCTAssertEqual(hls["AudioCodec"] as? String, "aac")
                XCTAssertEqual(hls["MaxAudioChannels"] as? String, "2")
            }
        let stream = try await server.resolve(forceTranscoding: true)
        XCTAssertEqual(stream.method, "Transcode")
        XCTAssertEqual(stream.url.pathExtension, "m3u8")
    }

    #if os(iOS)
    @MainActor
    func testChromecastSoundTargetsOnlyTheActiveReceiverAndPlaybackOwner() async throws {
        let server = fixture(source: .init(directPlay: true), accountID: "cast-profile")
        let receiver = GoogleCastAdapterFixture()
        let coordinator = GoogleCastCoordinator(adapter: receiver, serverFactory: { _, _ in server })
        let owner = GoogleCastCoordinator.Selection(accountID: "cast-profile", itemID: server.request.itemID, revision: UUID())
        let started = await coordinator.start(receiver.receivers[0], request: server.request, time: 12, owner: owner, isCurrent: { true })
        XCTAssertTrue(started)
        XCTAssertEqual(coordinator.progress.sound?.volume, 0.4)
        XCTAssertEqual(coordinator.progress.sound?.muted, false)

        await coordinator.command(.volume(1.5), owner: owner, isCurrent: { true })
        await coordinator.command(.mute(true), owner: owner, isCurrent: { true })
        XCTAssertEqual(receiver.commands, [.volume(1), .mute(true)])
        XCTAssertEqual(coordinator.progress.sound?.volume, 1)
        XCTAssertEqual(coordinator.progress.sound?.muted, true)

        let staleOwner = GoogleCastCoordinator.Selection(accountID: owner.accountID, itemID: owner.itemID, revision: UUID())
        await coordinator.command(.volume(.nan), owner: owner, isCurrent: { true })
        await coordinator.command(.mute(false), owner: staleOwner, isCurrent: { true })
        await coordinator.command(.volume(0.8), owner: owner, isCurrent: { false })
        receiver.progress?.sound = nil
        await coordinator.command(.mute(false), owner: owner, isCurrent: { true })
        receiver.progress?.sound = GoogleCastSound(volume: 1, muted: true)
        receiver.connectedReceiverID = "replacement-receiver"
        await coordinator.command(.mute(false), owner: owner, isCurrent: { true })
        XCTAssertEqual(receiver.commands, [.volume(1), .mute(true)])
    }

    @MainActor
    func testCastReceiverDepartureReleasesOnlyTheOwnedPlan() async throws {
        let events = Events()
        let server = fixture(source: .init(encodePath: "/Videos/library-film/main.m3u8?VideoCodec=h264&AudioCodec=aac"),
                             events: events, accountID: "cast-profile")
        let receiver = GoogleCastAdapterFixture()
        let coordinator = GoogleCastCoordinator(adapter: receiver, serverFactory: { _, _ in server })
        let owner = GoogleCastCoordinator.Selection(accountID: "cast-profile", itemID: server.request.itemID, revision: UUID())
        let started = await coordinator.start(receiver.receivers[0], request: server.request, time: 12, owner: owner, isCurrent: { true })
        XCTAssertTrue(started)
        receiver.connectedReceiverID = "replacement-receiver"

        let staleOwner = GoogleCastCoordinator.Selection(accountID: owner.accountID, itemID: owner.itemID, revision: UUID())
        await coordinator.observePlayback(for: staleOwner, isCurrent: { true })
        await coordinator.observePlayback(for: owner, isCurrent: { false })
        XCTAssertNotNil(coordinator.receiver(for: owner))
        let beforeDeparture = await events.releases
        XCTAssertTrue(beforeDeparture.isEmpty)

        await coordinator.observePlayback(for: owner, isCurrent: { true })
        await coordinator.observePlayback(for: owner, isCurrent: { true })
        XCTAssertNil(coordinator.receiver(for: owner))
        XCTAssertTrue(receiver.commands.isEmpty)
        let releases = await events.releases
        XCTAssertEqual(releases, ["signed-session"])
        let reports = await events.reports
        XCTAssertTrue(reports.isEmpty)
    }

    @MainActor private final class GoogleCastAdapterFixture: GoogleCastSessionAdapter {
        let receivers = [GoogleCastReceiver(id: "first-receiver", name: "First Receiver", model: nil)]
        var connectedReceiverID: String?
        var progress: GoogleCastProgress?
        var commands: [GoogleCastCommand] = []

        func beginDiscovery() {}
        func endDiscovery() {}

        func load(_ media: GoogleCastMedia, receiver: GoogleCastReceiver, isCurrent: @escaping @MainActor () -> Bool) async throws {
            XCTAssertTrue(isCurrent())
            connectedReceiverID = receiver.id
            progress = GoogleCastProgress(playing: true, position: media.position, sound: GoogleCastSound(volume: 0.4, muted: false))
        }

        func command(_ action: GoogleCastCommand, receiver: GoogleCastReceiver) async throws {
            XCTAssertEqual(receiver.id, connectedReceiverID)
            commands.append(action)
            let sound = try XCTUnwrap(progress?.sound)
            switch action {
            case .volume(let value): progress?.sound = GoogleCastSound(volume: value, muted: sound.muted)
            case .mute(let muted): progress?.sound = GoogleCastSound(volume: sound.volume, muted: muted)
            default: XCTFail("Unexpected playback command")
            }
        }
    }
    #endif

    private struct FictionalSource: Sendable {
        var directPlay = false
        var directStream = false
        var remuxPath: String?
        var encodePath: String?
    }

    private actor Events {
        var reports: [String] = []
        var releases: [String] = []

        func report(_ method: String) { reports.append(method) }
        func release(_ session: String) { releases.append(session) }
    }

    private func fixture(source: FictionalSource, events: Events = Events(),
                         maximumBitrate: Int? = nil, trackSelection: PlaybackTrackSelection? = nil,
                         kind: ServerKind = .jellyfin, accountID: String? = nil,
                         verify: @escaping @Sendable ([String: Any]) throws -> Void = { _ in }) -> PlaybackServer {
        let base = URL(string: "https://fixture.example/jellyfin")!
        let request = PlaybackRequest(title: "Synthetic Movie", itemID: "library-film", serverURL: base, userID: "viewer",
            authorization: "MediaBrowser Token=fixture-token", accessToken: "fixture-token", usesJellyfinEDL: true,
            mediaSourceID: "the-version", deviceID: "simulator", maxStreamingBitrate: maximumBitrate,
            serverKind: kind, accountID: accountID, trackSelection: trackSelection)
        return PlaybackServer(request: request, baseURL: base, transport: { http in
            let url = try XCTUnwrap(http.url)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Authorization"), "MediaBrowser Token=fixture-token")
            var response = Data()
            if url.path.hasSuffix("/PlaybackInfo") {
                XCTAssertEqual(url.path, "/jellyfin/Items/library-film/PlaybackInfo")
                let body = try XCTUnwrap(http.httpBody)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(fields["MediaSourceId"] as? String, "the-version")
                try verify(fields)
                var row: [String: Any] = ["Id": "the-version", "SupportsDirectPlay": source.directPlay,
                                          "SupportsDirectStream": source.directStream, "Container": source.directPlay ? "mp4" : "mkv"]
                row["DirectStreamUrl"] = source.remuxPath
                row["TranscodingUrl"] = source.encodePath
                response = try JSONSerialization.data(withJSONObject: ["MediaSources": [row], "PlaySessionId": "signed-session"])
            } else if url.path.hasSuffix("/ActiveEncodings") {
                XCTAssertEqual(http.httpMethod, "DELETE")
                let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                if let id = values?.first(where: { $0.name == "playSessionId" })?.value { await events.release(id) }
            } else if url.path.contains("Sessions/Playing") {
                let body = try XCTUnwrap(http.httpBody)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                if let method = payload["PlayMethod"] as? String { await events.report(method) }
            }
            return (response, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
    }

    private func query(_ name: String, from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == name })?.value
    }
}
