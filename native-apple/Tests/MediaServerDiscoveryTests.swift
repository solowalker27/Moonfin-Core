import Darwin
import Foundation
import XCTest
@testable import MoonfinNative

final class MediaServerDiscoveryTests: XCTestCase {
    // Jellyfin and Emby both return Address / Name / Id JSON. The query socket
    // distinguishes them even when a server has a custom name.
    func testUsesTheDiscoveryProtocolInsteadOfGuessingFromTheServerName() throws {
        let packet = Data(#"{"Address":"http://192.0.2.10:8096/browser/","Name":"Family TV","Id":"fixture"}"#.utf8)
        let server = try XCTUnwrap(DiscoveredMediaServer.decode(packet, kind: .emby))
        XCTAssertEqual(server.kind, .emby)
        XCTAssertEqual(server.name, "Family TV")
        XCTAssertEqual(server.address.absoluteString, "http://192.0.2.10:8096/browser")
        XCTAssertEqual(server.id, "emby|fixture")
        XCTAssertEqual(DiscoveredMediaServer.decode(packet, kind: .jellyfin)?.id, "jellyfin|fixture")
    }

    func testRejectsDiscoveryPacketsWithoutSafeAddressesOrIdentifiers() {
        for value in [
            #"{"Address":"https://user:password@media.example.com","Id":"bad"}"#,
            #"{"Address":"ftp://media.example.com","Id":"bad"}"#,
            #"{"Address":"http://media.example.com","Id":""}"#,
            #"{"Address":"media.example.com:8096","Id":"bad"}"#,
            #"{"Address":"http://media.example.com","Name":"Server"}"#,
            "not json"
        ] {
            XCTAssertNil(DiscoveredMediaServer.decode(Data(value.utf8), kind: .jellyfin), value)
        }
    }

    func testFindsBothProtocolsThroughActualUDPRequests() async throws {
        let fixture = try UDPDiscoveryFixture()
        let client = MediaServerDiscovery(targets: ["127.0.0.1"], port: fixture.port, listenFor: 0.5)
        let responder = fixture.respond()
        let servers = try await client.scan()
        await responder.value
        XCTAssertEqual(servers.map(\.id).sorted(), ["emby|fixture", "jellyfin|fixture"])
        XCTAssertEqual(servers.map(\.name).sorted(), ["Family TV", "Living Room"])
    }
}

private final class UDPDiscoveryFixture: @unchecked Sendable {
    let socket: Int32
    let port: UInt16

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { throw URLError(.cannotConnectToHost) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let name = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) }
        }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        let timeoutLength = socklen_t(MemoryLayout<timeval>.size)
        guard result == 0, name == 0,
              setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, timeoutLength) == 0 else {
            close(socket)
            throw URLError(.cannotConnectToHost)
        }
        self.socket = socket
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close(socket) }

    func respond() -> Task<Void, Never> {
        Task.detached {
            var answered = Set<String>()
            while answered.count < 2 {
                var source = sockaddr_in()
                var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
                var buffer = [UInt8](repeating: 0, count: 512)
                let count = buffer.withUnsafeMutableBytes { bytes in
                    withUnsafeMutablePointer(to: &source) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(self.socket, bytes.baseAddress, bytes.count, 0, $0, &sourceLength)
                        }
                    }
                }
                guard count > 0 else { return }
                let query = String(decoding: buffer.prefix(count), as: UTF8.self)
                let reply: String
                switch query {
                case "who is JellyfinServer?":
                    reply = #"{"Id":"fixture","Name":"Family TV","Address":"http://127.0.0.1:8096"}"#
                case "who is EmbyServer?":
                    reply = #"{"Id":"fixture","Name":"Living Room","Address":"http://127.0.0.1:8097"}"#
                default:
                    XCTFail("Unexpected discovery query")
                    return
                }
                answered.insert(query)
                _ = Data(reply.utf8).withUnsafeBytes { bytes in
                    withUnsafePointer(to: &source) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(self.socket, bytes.baseAddress, bytes.count, 0, $0, sourceLength)
                        }
                    }
                }
            }
        }
    }
}
