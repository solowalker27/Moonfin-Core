import Foundation
import XCTest
@testable import MoonfinNative

final class RemoteControlTests: XCTestCase {
    func testSessionsAreRequestedForTheViewerAndOnlyControllableRemoteDevicesAreShown() async throws {
        let client = RemoteControlClient(server: server()) { request in
            XCTAssertEqual(request.url?.path, "/moon/Sessions")
            XCTAssertEqual(request.url?.query, "controllableByUserId=viewer")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-secret") == true)
            return Data("""
            [{"Id":"same","DeviceId":"local","SupportsRemoteControl":true},
             {"Id":"living","DeviceId":"tv","DeviceName":"Living Room","SupportsRemoteControl":true},
             {"Id":"living","DeviceId":"tv","DeviceName":"Duplicate","SupportsRemoteControl":true},
             {"Id":"idle","DeviceId":"inactive"},
             {"Id":"navigation","DeviceId":"other","Capabilities":{"SupportedCommands":["MoveUp"]}},
             {"DeviceId":"missing"}]
            """.utf8)
        }
        let devices = try await client.devices()
        XCTAssertEqual(devices.map(\.sessionID), ["living", "navigation"])
        XCTAssertEqual(devices.first?.name, "Living Room")
        XCTAssertTrue(devices.last?.supports(.navigate(.up)) == true)
        XCTAssertFalse(devices.last?.supports(.pause) == true)
    }

    func testSeeksAndVolumeUseTheAdvertisedServerContract() throws {
        let device = try decode("""
        {"Id":"a b","DeviceId":"tv","SupportsRemoteControl":true,
         "SupportedCommands":["SetVolume"],
         "NowPlayingItem":{"Id":"movie","Name":"Movie","RunTimeTicks":90000000},
         "PlayState":{"CanSeek":true,"PositionTicks":20000000}}
        """)
        let client = RemoteControlClient(server: server(kind: .emby))
        let list = try client.sessionsRequest()
        XCTAssertEqual(list.url?.query, "ControllableByUserId=viewer")
        let seek = try client.commandRequest(.seek(100_000_000), to: device)
        XCTAssertEqual(seek.httpMethod, "POST")
        XCTAssertEqual(seek.url?.path, "/moon/Sessions/a b/Playing/Seek")
        XCTAssertEqual(seek.url?.query, "seekPositionTicks=90000000")
        let volume = try client.commandRequest(.volume(62), to: device)
        XCTAssertEqual(volume.url?.path, "/moon/Sessions/a b/Command")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(volume.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["Name"] as? String, "SetVolume")
        XCTAssertEqual(body?["Arguments"] as? [String: String], ["Volume": "62"])
    }

    func testCommandsRequireSupportAndRejectTheLocalDeviceAndUnsafeIDs() throws {
        let client = RemoteControlClient(server: server())
        let nav = try decode(#"{"Id":"session","DeviceId":"tv","SupportedCommands":["MoveUp"]}"#)
        XCTAssertThrowsError(try client.commandRequest(.navigate(.down), to: nav))
        XCTAssertThrowsError(try client.commandRequest(.volume(30), to: nav))
        let local = try decode(#"{"Id":"session","DeviceId":"local","SupportsRemoteControl":true}"#)
        XCTAssertThrowsError(try client.commandRequest(.pause, to: local))
        let invalid = try decode(#"{"Id":"..","DeviceId":"tv","SupportsRemoteControl":true}"#)
        XCTAssertThrowsError(try client.commandRequest(.stop, to: invalid))
    }

    func testRemoteSearchCommandsCarryExactSessionEnvelopesAndKeepUnknownClientsStandard() throws {
        let moonfin = try decode(#"{"Id":"selected-tv","DeviceId":"tv","Client":"Moonfin for tvOS","SupportedCommands":["GoToSearch","SendString"]}"#)
        let other = try decode(#"{"Id":"other","DeviceId":"other-tv","Client":"NotMoonfin","Capabilities":{"SupportedCommands":["GoToSearch","SendString"]}}"#)
        let partial = try decode(#"{"Id":"partial","DeviceId":"third-tv","Client":"Moonfin","SupportedCommands":["GoToSearch"]}"#)
        let inputID = UUID()
        let phrase = "élève 日本語 🦞"
        XCTAssertEqual(moonfin.searchMode, .replacement)
        XCTAssertEqual(other.searchMode, .explicit)
        XCTAssertNil(partial.searchMode)

        for kind in [ServerKind.jellyfin, .emby] {
            let client = RemoteControlClient(server: server(kind: kind))
            let requested: [(RemoteControlCommand, String, [String: String]?)] = [
                (.openSearch(inputID), "GoToSearch", ["MoonfinInputId": inputID.uuidString]),
                (.replaceSearch(phrase, inputID: inputID, revision: 1), "SendString",
                 ["String": phrase, "MoonfinInputId": inputID.uuidString, "MoonfinRevision": "1"]),
                (.replaceSearch("", inputID: inputID, revision: 2), "SendString",
                 ["String": "", "MoonfinInputId": inputID.uuidString, "MoonfinRevision": "2"]),
            ]
            for (command, name, arguments) in requested {
                let request = try client.commandRequest(command, to: moonfin)
                XCTAssertEqual(request.url?.path, "/moon/Sessions/selected-tv/Command")
                XCTAssertEqual(request.httpMethod, "POST")
                let envelope = try JSONDecoder().decode(SearchEnvelope.self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(envelope, .init(name: name, arguments: arguments))
            }
            let open = try client.commandRequest(.openSearch(nil), to: other)
            XCTAssertEqual(try JSONDecoder().decode(SearchEnvelope.self, from: XCTUnwrap(open.httpBody)),
                           .init(name: "GoToSearch", arguments: [:]))
            let send = try client.commandRequest(.sendSearch(phrase), to: other)
            XCTAssertEqual(send.url?.path, "/moon/Sessions/other/Command")
            XCTAssertEqual(try JSONDecoder().decode(SearchEnvelope.self, from: XCTUnwrap(send.httpBody)),
                           .init(name: "SendString", arguments: ["String": phrase]))
            XCTAssertThrowsError(try client.commandRequest(.openSearch(inputID), to: partial))
            XCTAssertThrowsError(try client.commandRequest(.replaceSearch(phrase, inputID: inputID, revision: 1), to: other))
            XCTAssertThrowsError(try client.commandRequest(.sendSearch(phrase), to: moonfin))
        }
    }

    @MainActor
    func testRemoteSearchRefusesReusedSessionsLostCapabilitiesAndRetiredProfiles() async throws {
        let selected = RemoteDevice.ID(session: "selected", device: "tv")
        let inputID = UUID()
        let candidates = [
            #"{"Id":"selected","DeviceId":"different","Client":"Moonfin","SupportedCommands":["GoToSearch","SendString"]}"#,
            #"{"Id":"selected","DeviceId":"tv","Client":"Moonfin","SupportedCommands":["GoToSearch"]}"#,
            #"{"Id":"selected","DeviceId":"tv","Client":"Other","SupportedCommands":["GoToSearch","SendString"]}"#,
            #"{"Id":"selected","DeviceId":"tv","Client":"Moonfin","SupportedCommands":["GoToSearch","SendString"]}"#,
        ]
        for (index, candidate) in candidates.enumerated() {
            var active = true
            var requests: [String] = []
            let client = RemoteControlClient(server: server()) { request in
                requests.append(request.httpMethod ?? "")
                if index == candidates.count - 1 { active = false }
                return Data("[\(candidate)]".utf8)
            }
            do {
                try await client.sendSearch(.openSearch(inputID), to: selected, mode: .replacement, allowed: { active })
                XCTFail("Search targeted a retired profile or changed receiver")
            } catch {}
            XCTAssertEqual(requests, ["GET"])
        }
    }

    @MainActor
    func testRemoteSearchRejectsAnAmbiguousSessionEvenWhenTheSelectedDeviceIsListedFirst() async {
        var posts = 0
        let client = RemoteControlClient(server: server()) { request in
            if request.httpMethod == "POST" { posts += 1 }
            return Data("""
            [{"Id":"selected","DeviceId":"tv","Client":"Moonfin","SupportedCommands":["GoToSearch","SendString"]},
             {"Id":"selected","DeviceId":"reused","Client":"Moonfin","SupportedCommands":["GoToSearch","SendString"]}]
            """.utf8)
        }
        do {
            try await client.sendSearch(.openSearch(UUID()), to: .init(session: "selected", device: "tv"),
                                        mode: .replacement, allowed: { true })
            XCTFail("An ambiguous session was permitted")
        } catch {}
        XCTAssertEqual(posts, 0)
    }

    @MainActor
    func testSearchSenderSerializesCoalescesAndSendsAnEmptyReplacement() async throws {
        let inputID = UUID()
        var requests: [RemoteControlCommand] = []
        var first: CheckedContinuation<Void, Never>?
        let sender = RemoteSearchSender(mode: .replacement, inputID: inputID) { command in
            requests.append(command)
            if requests.count == 2 { await withCheckedContinuation { first = $0 } }
        }
        sender.setText("al")
        let initial = Task { try await sender.flush() }
        for _ in 0..<100 where first == nil { await Task.yield() }
        guard let first else {
            sender.close()
            return XCTFail("The initial SendString did not reach the fixture")
        }
        sender.setText("ali")
        sender.setText("élève 日本語 🦞")
        let final = Task { try await sender.flush() }
        await Task.yield()
        XCTAssertEqual(requests, [.openSearch(inputID), .replaceSearch("al", inputID: inputID, revision: 1)])
        first.resume()
        try await initial.value
        try await final.value
        sender.setText("")
        try await sender.flush()
        XCTAssertEqual(requests, [.openSearch(inputID), .replaceSearch("al", inputID: inputID, revision: 1),
                                  .replaceSearch("élève 日本語 🦞", inputID: inputID, revision: 2),
                                  .replaceSearch("", inputID: inputID, revision: 3)])
    }

    @MainActor
    func testSenderKeepsTheNewestReplacementOnRetryAndNeverRetriesExplicitInsertion() async throws {
        var replacement: [RemoteControlCommand] = []
        let inputID = UUID()
        let live = RemoteSearchSender(mode: .replacement, inputID: inputID) { command in
            replacement.append(command)
            if replacement.count == 2 { throw MediaServerError.http(503) }
        }
        live.setText("old")
        do { try await live.flush(); XCTFail("Expected fixture failure") } catch {}
        live.setText("new")
        try await live.flush()
        XCTAssertEqual(replacement, [.openSearch(inputID), .replaceSearch("old", inputID: inputID, revision: 1),
                                     .replaceSearch("new", inputID: inputID, revision: 2)])

        var oneShot: [RemoteControlCommand] = []
        let explicit = RemoteSearchSender(mode: .explicit) { command in
            oneShot.append(command)
            if command == .sendSearch("first") { throw MediaServerError.http(503) }
        }
        explicit.setText("first")
        try await explicit.flush()
        XCTAssertEqual(oneShot, [.openSearch(nil)])
        do { try await explicit.finish(text: "first"); XCTFail("Expected fixture failure") } catch {}
        try await explicit.finish(text: "second")
        XCTAssertEqual(oneShot, [.openSearch(nil), .sendSearch("first")])
    }

    @MainActor
    func testClosingTheSenderDropsQueuedTextEvenIfAnOldRequestReturns() async {
        var commands: [RemoteControlCommand] = []
        var open: CheckedContinuation<Void, Never>?
        let inputID = UUID()
        let sender = RemoteSearchSender(mode: .replacement, inputID: inputID) { command in
            commands.append(command)
            await withCheckedContinuation { open = $0 }
        }
        sender.setText("retired")
        let pending = Task { try await sender.flush() }
        for _ in 0..<100 where open == nil { await Task.yield() }
        guard let open else {
            sender.close()
            return XCTFail("GoToSearch did not reach the fixture")
        }
        sender.close()
        open.resume()
        do { try await pending.value; XCTFail("Expected the retired input to stop") } catch {}
        XCTAssertEqual(commands, [.openSearch(inputID)])
    }

    private struct SearchEnvelope: Decodable, Equatable {
        let name: String
        let arguments: [String: String]?
        enum CodingKeys: String, CodingKey { case name = "Name", arguments = "Arguments" }
    }

    private func server(kind: ServerKind = .jellyfin) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://server.example/moon")!, serverName: "Server",
            kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-secret", deviceID: "local"))
    }

    private func decode(_ json: String) throws -> RemoteDevice {
        try JSONDecoder().decode(RemoteDevice.self, from: Data(json.utf8))
    }
}
