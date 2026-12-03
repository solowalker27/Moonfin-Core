import Darwin
import Foundation

struct DiscoveredMediaServer: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let address: URL
    let kind: ServerKind

    static func decode(_ datagram: Data, kind: ServerKind) -> Self? {
        struct Reply: Decodable {
            let address: String
            let identifier: String
            let name: String?

            enum CodingKeys: String, CodingKey {
                case address = "Address", identifier = "Id", name = "Name"
            }
        }
        guard kind == .jellyfin || kind == .emby,
              let reply = try? JSONDecoder().decode(Reply.self, from: datagram),
              !reply.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reply.identifier.utf8.count <= 256,
              reply.identifier.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              reply.address.contains("://"),
              let address = try? ServerAddress.parse(reply.address) else { return nil }
        let serverName = reply.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Self(id: "\(kind.rawValue)|\(reply.identifier)",
                    name: serverName.isEmpty ? kind.name : String(serverName.prefix(160)),
                    address: address, kind: kind)
    }
}

enum MediaServerDiscoveryError: LocalizedError {
    case udpUnavailable

    var errorDescription: String? {
        "Moonfin couldn’t send a discovery request. Allow Local Network access and use a build signed for multicast networking, or enter the server address."
    }
}

struct MediaServerDiscovery: Sendable {
    private let targets: [String]?
    private let port: UInt16
    private let listenFor: TimeInterval

    init(targets: [String]? = nil, port: UInt16 = 7359, listenFor: TimeInterval = 2.5) {
        self.targets = targets
        self.port = port
        self.listenFor = listenFor.isFinite ? min(10, max(0.05, listenFor)) : 2.5
    }

    func scan() async throws -> [DiscoveredMediaServer] {
        try Task.checkCancellation()
        let servers: [DiscoveredMediaServer] = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try receiveReplies() })
            }
        }
        try Task.checkCancellation()
        return servers
    }

    private func receiveReplies() throws -> [DiscoveredMediaServer] {
        let jellyfin = try datagramSocket()
        defer { close(jellyfin) }
        let emby = try datagramSocket()
        defer { close(emby) }
        // Use separate client ports, because the responses have the same shape and custom names.
        let queries: [(descriptor: Int32, kind: ServerKind, message: Data)] = [
            (jellyfin, .jellyfin, Data("who is JellyfinServer?".utf8)),
            (emby, .emby, Data("who is EmbyServer?".utf8))
        ]
        let destinations = destinationAddresses()
        guard !destinations.isEmpty else { throw MediaServerDiscoveryError.udpUnavailable }

        var descriptors = queries.map { pollfd(fd: $0.descriptor, events: Int16(POLLIN), revents: 0) }
        var servers: [String: DiscoveredMediaServer] = [:]
        var nextSend = DispatchTime.now().uptimeNanoseconds
        let deadline = nextSend + UInt64(listenFor * 1_000_000_000)

        while DispatchTime.now().uptimeNanoseconds < deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= nextSend {
                var sent = false
                for query in queries {
                    for destination in destinations {
                        if send(query.message, from: query.descriptor, to: destination) { sent = true }
                    }
                }
                guard sent else { throw MediaServerDiscoveryError.udpUnavailable }
                nextSend = now + 800_000_000
            }

            let wake = min(deadline, nextSend)
            guard wake > now else { break }
            let wait = Int32((wake - now + 999_999) / 1_000_000)
            let available = poll(&descriptors, nfds_t(descriptors.count), wait)
            if available < 0 {
                if errno == EINTR { continue }
                throw MediaServerDiscoveryError.udpUnavailable
            }
            guard available > 0 else { continue }
            for index in descriptors.indices where descriptors[index].revents & Int16(POLLIN) != 0 {
                for _ in 0..<64 {
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    let received = buffer.withUnsafeMutableBytes {
                        recv(queries[index].descriptor, $0.baseAddress, $0.count, MSG_DONTWAIT)
                    }
                    guard received > 0 else { break }
                    if let server = DiscoveredMediaServer.decode(Data(buffer.prefix(received)), kind: queries[index].kind),
                       servers[server.id] == nil {
                        servers[server.id] = server
                    }
                }
            }
        }

        return servers.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private func datagramSocket() throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { throw MediaServerDiscoveryError.udpUnavailable }
        var broadcast: Int32 = 1
        if setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            close(descriptor)
            throw MediaServerDiscoveryError.udpUnavailable
        }
        return descriptor
    }

    private func send(_ data: Data, from descriptor: Int32, to host: in_addr) -> Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = host
        let sent = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == data.count
    }

    private func destinationAddresses() -> [in_addr] {
        if let targets {
            return targets.compactMap { target in
                var address = in_addr()
                return inet_pton(AF_INET, target, &address) == 1 ? address : nil
            }
        }
        let broadcast = UInt32(INADDR_BROADCAST)
        var addresses = Set([broadcast])
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&interfaces) == 0 {
            defer { freeifaddrs(interfaces) }
            var current = interfaces
            while let pointer = current {
                let entry = pointer.pointee
                current = entry.ifa_next
                let required = UInt32(IFF_UP | IFF_BROADCAST)
                guard entry.ifa_flags & required == required, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                      let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                      let mask = entry.ifa_netmask, mask.pointee.sa_family == sa_family_t(AF_INET) else { continue }
                let ip = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                let netmask = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                addresses.insert(ip | ~netmask)
            }
        }
        return addresses.sorted().map { in_addr(s_addr: $0) }
    }
}
