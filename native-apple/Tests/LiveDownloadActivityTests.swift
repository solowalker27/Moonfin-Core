#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LiveDownloadActivityTests: XCTestCase {
    func testConvertedBytesKeepDashboardIdentityAndConcurrentServerBookmark() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVITY_SERVER_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let titleID = environment["MOONFIN_ACTIVITY_SERVER_ITEM"],
              let ownerID = environment["MOONFIN_ACTIVITY_SERVER_USER"],
              let token = environment["MOONFIN_ACTIVITY_SERVER_TOKEN"],
              let provider = environment["MOONFIN_ACTIVITY_SERVER_KIND"], let kind = ServerKind(rawValue: provider),
              DownloadActivity.supports(kind) else {
            throw XCTSkip("Run with the disposable stock download activity fixture.")
        }
        let owner = ServerSession(baseURL: url, serverName: "Fixture", kind: kind,
                                  userID: ownerID, userName: "fixture-viewer", token: token, deviceID: "moonfin-fixture")
        let server = MediaServer(session: owner)
        let item = try await server.item(titleID)
        let source = try XCTUnwrap(item.mediaSources?.first?.id)
        let initial: Int64 = kind == .emby ? 680_000_001 : 80_000_001
        let latest: Int64 = kind == .emby ? 1_200_000_003 : 120_000_003

        func actualPlayback(_ event: PlaybackServer.PlaybackEvent, ticks: Int64) async throws {
            let payload = try JSONSerialization.data(withJSONObject: [
                "ItemId": titleID, "MediaSourceId": source, "PlaySessionId": "fixture-real-playback",
                "PositionTicks": ticks, "PlayMethod": "DirectPlay",
            ])
            _ = try await server.send(server.request(path: event.rawValue.split(separator: "/").map(String.init),
                                                     method: "POST", body: payload))
        }
        func watchedData() async throws -> NSDictionary {
            let request = try server.request(path: ["Users", owner.userID, "Items", titleID])
            let data = try await server.send(request)
            let item = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(item["UserData"] as? NSDictionary)
        }
        func dashboard() async throws -> [[String: Any]] {
            let data = try await server.send(server.request(path: ["Sessions"]))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }

        try await actualPlayback(.start, ticks: initial)
        try await actualPlayback(.progress, ticks: initial)
        let originalBookmark = try await watchedData()
        XCTAssertEqual((originalBookmark["PlaybackPositionTicks"] as? NSNumber)?.int64Value, initial)
        XCTAssertEqual(originalBookmark["Played"] as? Bool, false)

        var events: [URLRequest] = []
        let activity = DownloadActivity(enabled: { true }, activeSession: { owner }, wait: { _ in
            try await Task.sleep(for: .seconds(1))
        }, send: { request in
            _ = try await MediaServer.sendRequest(request)
            events.append(request)
        })
        let conversion = try server.downloadRequest(for: titleID, mediaSourceID: source, quality: .mobile360p)
        let run = try XCTUnwrap(activity.begin(request: conversion, accountID: owner.accountID, itemID: titleID,
            title: item.name, type: item.type, runtimeTicks: item.runtimeTicks, quality: .mobile360p,
            policy: .init(wifiOnly: false, availability: .unknown)))
        defer { run.finish() }
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(run.request.url), resolvingAgainstBaseURL: false)?.queryItems)
        let device = try XCTUnwrap(query.first { $0.name == "DeviceId" }?.value)
        let session = try XCTUnwrap(query.first { $0.name == "PlaySessionId" }?.value)
        let download = Task {
            try await MediaServer.download(run.request) { _, _ in
                Task { @MainActor in run.receivedMedia() }
            }
        }
        defer { download.cancel() }
        try await until { !events.isEmpty }
        let startBookmark = try await watchedData()
        XCTAssertEqual(startBookmark, originalBookmark)
        let active = try await dashboard()
        let reporting = try XCTUnwrap(active.first { $0["DeviceId"] as? String == device })
        XCTAssertEqual((reporting["NowPlayingItem"] as? [String: Any])?["Id"] as? String, titleID)
        XCTAssertEqual((reporting["PlayState"] as? [String: Any])?["PlayMethod"] as? String, "Transcode")

        try await actualPlayback(.progress, ticks: latest)
        let edited = try await watchedData()
        XCTAssertEqual((edited["PlaybackPositionTicks"] as? NSNumber)?.int64Value, latest)
        try await until { events.count >= 2 }
        let afterProgress = try await watchedData()
        XCTAssertEqual(afterProgress, edited)
        let (file, response) = try await download.value
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let content = try FileHandle(forReadingFrom: file)
        defer { try? content.close() }
        let header = try XCTUnwrap(content.read(upToCount: 16))
        XCTAssertTrue(String(decoding: header, as: UTF8.self).contains("ftyp"))
        run.finish()
        try await until { events.last?.url?.lastPathComponent == "Stopped" }
        let afterStop = try await watchedData()
        XCTAssertEqual(afterStop, edited)
        let final = try await dashboard()
        XCTAssertNil(final.first { $0["DeviceId"] as? String == device }?["NowPlayingItem"])
        XCTAssertNotNil(final.first { $0["DeviceId"] as? String == owner.deviceID }?["NowPlayingItem"])
        XCTAssertEqual(events.first?.url?.lastPathComponent, "Playing")
        XCTAssertEqual(events.filter { $0.url?.lastPathComponent == "Stopped" }.count, 1)
        for event in events {
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(event.httpBody)) as? [String: Any])
            XCTAssertEqual(payload["PlaySessionId"] as? String, session)
            XCTAssertEqual((payload["PositionTicks"] as? NSNumber)?.int64Value, initial)
            XCTAssertNil(payload["ItemId"])
        }
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<120 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(condition())
    }
}
#endif
