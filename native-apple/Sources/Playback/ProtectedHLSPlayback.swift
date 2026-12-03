import AVFoundation
import Network

@MainActor
final class ProtectedHLSPlayback {
    let item: AVPlayerItem
    private let task: Task<Void, Never>

    private init(url: URL, isLive: Bool, task: Task<Void, Never>) {
        item = AVPlayerItem(url: url)
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = isLive
        self.task = task
    }

    deinit { task.cancel() }

    func close() { task.cancel() }

    static func prepare(url: URL, request: PlaybackRequest) async throws -> ProtectedHLSPlayback? {
        guard request.serverKind == .jellyfin || request.serverKind == .emby,
              url.pathExtension.lowercased() == "m3u8", let base = request.serverURL,
              let origin = ServerClientCertificateOrigin(base), ServerClientCertificateOrigin(url) == origin,
              let transport = try MediaServer.clientCertificateTransport(for: URLRequest(url: url)) else { return nil }

        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let parameters = NWParametersBuilder.parameters { TCP() }.localEndpoint(endpoint).requiredInterfaceType(.loopback)
        let listener = try NetworkListener<TCP>(using: parameters)
        let service = try ProtectedHLSService(origin: origin, masterURL: url, isLive: request.isLive,
                                              transport: transport, authorization: request.authorization)
        let (ports, state) = AsyncThrowingStream<UInt16, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listener.onStateUpdate { listener, event in
            switch event {
            case .ready:
                if let port = listener.port { state.yield(port.rawValue) }
                state.finish()
            case .failed(let error), .waiting(let error): state.finish(throwing: error)
            case .cancelled: state.finish(throwing: CancellationError())
            default: break
            }
        }
        let server = Task.detached {
            do {
                try await listener.run { connection in
                    guard let port = listener.port else { return }
                    await service.accept(connection, localAuthority: "127.0.0.1:\(port.rawValue)")
                }
            } catch {
                state.finish(throwing: error)
            }
            state.finish()
        }
        do {
            var iterator = ports.makeAsyncIterator()
            guard let port = try await iterator.next(),
                  let localURL = URL(string: "http://127.0.0.1:\(port)\(service.masterPath)") else {
                throw URLError(.cannotConnectToHost)
            }
            try Task.checkCancellation()
            return ProtectedHLSPlayback(url: localURL, isLive: request.isLive, task: server)
        } catch {
            server.cancel()
            throw error
        }
    }
}

private struct ProtectedHLSService: Sendable {
    private static let maximumSegmentSize: Int64 = 128 * 1024 * 1024
    private static let playlistTypes: Set<String> = ["application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl"]
    private static let segmentTypes: Set<String> = [
        "video/mp2t", "video/mp4", "audio/mp4", "application/mp4", "audio/aac", "audio/mpeg", "audio/ac3",
        "audio/eac3", "text/vtt", "image/jpeg", "image/png", "application/octet-stream"
    ]
    private static let readChunk = 64 * 1024

    let origin: ServerClientCertificateOrigin
    let transport: ServerHTTPTransport
    let authorization: String
    let masterPath: String
    private let routes: ProtectedHLSRoutes

    init(origin: ServerClientCertificateOrigin, masterURL: URL, isLive: Bool,
         transport: ServerHTTPTransport, authorization: String) throws {
        self.origin = origin
        self.transport = transport
        self.authorization = authorization
        let prefix = "/\(UUID().uuidString)/"
        masterPath = prefix + "master.m3u8"
        routes = ProtectedHLSRoutes(prefix: prefix, masterPath: masterPath,
                                   url: try ProtectedHLSPlaylist.strippingCredentials(from: masterURL), isLive: isLive)
    }

    func accept(_ peer: NetworkConnection<TCP>, localAuthority: String) async {
        guard case .hostPort(host: .ipv4(.loopback), port: _) = peer.remoteEndpoint,
              await routes.admitConnection() else { return }
        defer { Task { await routes.finishedConnection() } }

        do {
            let request = try await readRequest(from: peer, localAuthority: localAuthority)
            guard let url = await routes.url(for: request.path) else {
                try await peer.send(headers(status: "404 Not Found", type: nil, length: 0), endOfStream: true)
                return
            }
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await fetch(url, request: request, peer: peer) }
                group.addTask {
                    // HTTP responses close the connection. EOF or another request ends the current fetch.
                    _ = try await peer.receive(atLeast: 1, atMost: 1)
                    throw CancellationError()
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        } catch {
            // Closing the local connection also stops the corresponding authenticated fetch.
        }
    }

    private func readRequest(from peer: NetworkConnection<TCP>, localAuthority: String) async throws -> ProtectedHLSLocalRequest {
        try await withThrowingTaskGroup(of: ProtectedHLSLocalRequest.self) { group in
            group.addTask {
                var bytes = Data()
                while bytes.count < ProtectedHLSLocalRequest.maximumSize {
                    let remaining = ProtectedHLSLocalRequest.maximumSize - bytes.count
                    let chunk = try await peer.receive(atLeast: 1, atMost: remaining).content
                    guard !chunk.isEmpty else { throw URLError(.badURL) }
                    bytes.append(chunk)
                    if bytes.range(of: ProtectedHLSLocalRequest.separator) != nil {
                        return try ProtectedHLSLocalRequest(bytes, localAuthority: localAuthority)
                    }
                }
                throw URLError(.badURL)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let request = try await group.next() else { throw CancellationError() }
            return request
        }
    }

    private func fetch(_ url: URL, request: ProtectedHLSLocalRequest, peer: NetworkConnection<TCP>) async throws {
        let expectsPlaylist = url.pathExtension.lowercased() == "m3u8"
        var upstream = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        upstream.httpMethod = request.isHead && !expectsPlaylist ? "HEAD" : "GET"
        upstream.setValue(authorization, forHTTPHeaderField: "Authorization")
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let range = expectsPlaylist ? nil : request.range
        upstream.setValue(range, forHTTPHeaderField: "Range")
        let (body, raw) = try await transport.bytes(for: upstream, allowsRedirects: false)
        defer { body.task.cancel() }
        guard let response = raw as? HTTPURLResponse,
              let finalURL = response.url, ServerClientCertificateOrigin(finalURL) == origin,
              let mime = response.mimeType?.lowercased(),
              response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
            throw URLError(.badServerResponse)
        }
        try await withTaskCancellationHandler {
            if expectsPlaylist || Self.playlistTypes.contains(mime) {
                guard response.statusCode == 200, Self.playlistTypes.contains(mime) else { throw URLError(.badServerResponse) }
                let playlist = try await readPlaylist(body, response: response)
                let rewritten = try await routes.rewrite(playlist, from: finalURL)
                let header = headers(status: "200 OK", type: "application/vnd.apple.mpegurl", length: Int64(rewritten.count))
                try await peer.send(header, endOfStream: request.isHead)
                if !request.isHead { try await peer.send(rewritten, endOfStream: true) }
            } else {
                guard Self.segmentTypes.contains(mime) else { throw URLError(.badServerResponse) }
                try await sendSegment(body, response: response, mime: mime, range: range, request: request, to: peer)
            }
        } onCancel: {
            body.task.cancel()
        }
    }

    private func readPlaylist(_ body: URLSession.AsyncBytes, response: HTTPURLResponse) async throws -> Data {
        let maximumSize = ProtectedHLSPlaylist.maximumSize
        guard response.expectedContentLength <= maximumSize else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in body {
            guard data.count < maximumSize else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    private func sendSegment(_ body: URLSession.AsyncBytes, response: HTTPURLResponse, mime: String, range: String?,
                             request: ProtectedHLSLocalRequest, to peer: NetworkConnection<TCP>) async throws {
        let length = response.expectedContentLength
        guard (0...Self.maximumSegmentSize).contains(length) else { throw URLError(.badServerResponse) }
        let contentRange = try range.map { try ProtectedHLSLocalRequest.HTTPByteRange($0).validate(response) }
        guard contentRange != nil || response.statusCode == 200 else { throw URLError(.badServerResponse) }
        let header = headers(status: contentRange == nil ? "200 OK" : "206 Partial Content", type: mime,
                             length: length, range: contentRange)
        try await peer.send(header, endOfStream: request.isHead || length == 0)
        guard !request.isHead, length > 0 else { return }

        var sent: Int64 = 0
        var buffer = Data(capacity: Self.readChunk)
        for try await byte in body {
            guard sent < length else { throw URLError(.badServerResponse) }
            buffer.append(byte)
            sent += 1
            if buffer.count == Self.readChunk || sent == length {
                try await peer.send(buffer, endOfStream: sent == length)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        guard sent == length else { throw URLError(.badServerResponse) }
    }

    private func headers(status: String, type: String?, length: Int64, range: String? = nil) -> Data {
        var response = "HTTP/1.1 \(status)\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Length: \(length)\r\n"
        if let type { response += "Content-Type: \(type)\r\n" }
        if let range { response += "Content-Range: \(range)\r\nAccept-Ranges: bytes\r\n" }
        return Data((response + "\r\n").utf8)
    }
}

actor ProtectedHLSRoutes {
    private let prefix: String
    private let isLive: Bool
    private var paths: [URL: String]
    private var urls: [String: URL]
    private var mediaExpiration: [URL: ContinuousClock.Instant] = [:]
    private var activeConnections = 0

    init(prefix: String, masterPath: String, url: URL, isLive: Bool) {
        self.prefix = prefix
        self.isLive = isLive
        self.paths = [url: masterPath]
        self.urls = [masterPath: url]
    }

    func admitConnection() -> Bool {
        guard activeConnections < 16 else { return false }
        activeConnections += 1
        return true
    }

    func finishedConnection() { activeConnections -= 1 }

    func url(for path: String) -> URL? { urls[path] }

    func rewrite(_ playlist: Data, from upstream: URL, now: ContinuousClock.Instant = .now) throws -> Data {
        if isLive { discardExpiredMedia(at: now) }
        var pending: [URL: String] = [:]
        var referencedMedia: Set<URL> = []
        let rewritten = try ProtectedHLSPlaylist.rewrite(playlist, relativeTo: upstream) { url in
            if isLive, url.pathExtension.lowercased() != "m3u8" { referencedMedia.insert(url) }
            if let path = paths[url] ?? pending[url] { return path }
            guard urls.count + pending.count < 24_000 else { throw URLError(.dataLengthExceedsMaximum) }
            let suffix = url.pathExtension.lowercased()
            let knownTypes: Set<String> = ["m3u8", "ts", "mp4", "m4s", "m4a", "aac", "mp3", "ac3", "vtt", "jpg", "jpeg", "png"]
            let path = prefix + UUID().uuidString + (knownTypes.contains(suffix) ? "." + suffix : ".media")
            pending[url] = path
            return path
        }
        for (url, path) in pending {
            paths[url] = path
            urls[path] = url
        }
        if isLive {
            // A segment may still be in an AVFoundation playlist snapshot after
            // it rolls out of the newest playlist. Keep its URL through that window.
            let deadline = now + Self.mediaRetention(for: playlist)
            for url in referencedMedia {
                mediaExpiration[url] = max(mediaExpiration[url] ?? deadline, deadline)
            }
            mediaExpiration[upstream] = nil
        }
        return rewritten
    }

    private func discardExpiredMedia(at now: ContinuousClock.Instant) {
        let expired = mediaExpiration.filter { $0.value <= now }.keys
        for url in expired {
            mediaExpiration[url] = nil
            if let path = paths.removeValue(forKey: url) { urls[path] = nil }
        }
    }

    private static func mediaRetention(for playlist: Data) -> Duration {
        var window: Double = 0
        var maximumSegment: Double = 0
        for line in String(decoding: playlist, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("#EXTINF:") {
            let value = line.dropFirst(8).prefix(while: { $0 != "," })
            guard let seconds = Double(value), seconds.isFinite, seconds > 0 else { continue }
            window += seconds
            maximumSegment = max(maximumSegment, seconds)
        }
        return .seconds(min(86_400, max(180, window + maximumSegment)))
    }
}
