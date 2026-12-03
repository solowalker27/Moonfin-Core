import AVFoundation
import UniformTypeIdentifiers

/// Authenticated, range-addressable media using the same HTTPS session as the server API.
struct CertificateProgressiveResource: Sendable {
    static let chunkSize = Int64(256 * 1024)

    private let url: URL
    private let origin: ServerClientCertificateOrigin
    private let transport: ServerHTTPTransport

    struct RangeResponse {
        let length: Int64
        let count: Int
        let contentType: String
        let validator: String?

        init(_ response: HTTPURLResponse, requested: ClosedRange<Int64>) throws {
            let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            guard response.statusCode == 206, encoding == nil || encoding == "identity",
                  let value = response.value(forHTTPHeaderField: "Content-Range"),
                  value.lowercased().hasPrefix("bytes "),
                  let mime = response.mimeType, let type = UTType(mimeType: mime),
                  type.conforms(to: .movie) || type.conforms(to: .audio) else {
                throw URLError(.badServerResponse)
            }
            let range = value.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
            guard range.count == 2, let total = Int64(range[1]), total > 0 else { throw URLError(.badServerResponse) }
            let offsets = range[0].split(separator: "-", omittingEmptySubsequences: false)
            guard offsets.count == 2, let lower = Int64(offsets[0]), let upper = Int64(offsets[1]),
                  lower >= 0, lower == requested.lowerBound, lower <= upper,
                  upper == min(requested.upperBound, total - 1),
                  upper - lower < CertificateProgressiveResource.chunkSize else { throw URLError(.badServerResponse) }
            let count = Int(upper - lower + 1)
            guard response.expectedContentLength == -1 || response.expectedContentLength == count else {
                throw URLError(.badServerResponse)
            }
            length = total
            self.count = count
            contentType = type.identifier
            validator = response.value(forHTTPHeaderField: "ETag") ?? response.value(forHTTPHeaderField: "Last-Modified")
        }
    }

    init?(url: URL) throws {
        guard let origin = ServerClientCertificateOrigin(url),
              let transport = try MediaServer.clientCertificateTransport(for: URLRequest(url: url)) else { return nil }
        self.url = url
        self.origin = origin
        // Retain this generation so replacement or removal of the identity retires this asset's transport.
        self.transport = transport
    }

    func read(_ range: ClosedRange<Int64>) async throws -> (data: Data, range: RangeResponse) {
        try Task.checkCancellation()
        guard range.lowerBound >= 0, range.upperBound - range.lowerBound < Self.chunkSize else {
            throw URLError(.badServerResponse)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (body, rawResponse) = try await transport.bytes(for: request)
        defer { body.task.cancel() }
        guard let response = rawResponse as? HTTPURLResponse, let finalURL = response.url,
              ServerClientCertificateOrigin(finalURL) == origin else { throw URLError(.badServerResponse) }
        let metadata = try RangeResponse(response, requested: range)
        let data = try await withTaskCancellationHandler {
            var received = Data(capacity: metadata.count)
            for try await byte in body {
                guard received.count < metadata.count else { throw URLError(.badServerResponse) }
                received.append(byte)
            }
            try Task.checkCancellation()
            guard received.count == metadata.count else { throw URLError(.badServerResponse) }
            return received
        } onCancel: {
            body.task.cancel()
        }
        return (data, metadata)
    }
}

/// AVFoundation requires a non-HTTP scheme to delegate progressive reads to the app.
@MainActor
final class CertificateProgressivePlayback: NSObject, AVAssetResourceLoaderDelegate {
    let item: AVPlayerItem
    private let assetURL: URL
    private let resource: CertificateProgressiveResource
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var metadata: CertificateProgressiveResource.RangeResponse?

    static func isEligible(url: URL, method: String, isLive: Bool, serverURL: URL?) -> Bool {
        guard !isLive, method == "DirectPlay" || method == "DirectStream", let serverURL,
              let origin = ServerClientCertificateOrigin(serverURL), ServerClientCertificateOrigin(url) == origin else { return false }
        return !["m3u", "m3u8", "mpd"].contains(url.pathExtension.lowercased())
    }

    init?(url: URL, method: String, isLive: Bool, serverURL: URL?) throws {
        guard Self.isEligible(url: url, method: method, isLive: isLive, serverURL: serverURL),
              let resource = try CertificateProgressiveResource(url: url),
              let assetURL = URL(string: "moonfin-media://asset/\(UUID().uuidString)") else { return nil }
        self.resource = resource
        self.assetURL = assetURL
        let asset = AVURLAsset(url: assetURL)
        item = AVPlayerItem(asset: asset)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: .main)
    }

    deinit {
        for task in requests.values { task.cancel() }
    }

    func cancelRequests() {
        for task in requests.values { task.cancel() }
        requests.removeAll()
    }

    nonisolated func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                                    shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        MainActor.assumeIsolated {
            guard request.request.url == assetURL else { return false }
            let identifier = ObjectIdentifier(request)
            requests[identifier] = Task { [weak self] in
                do {
                    try await self?.provideData(to: request)
                    if !Task.isCancelled, !request.isCancelled { request.finishLoading() }
                } catch {
                    if !Task.isCancelled, !request.isCancelled { request.finishLoading(with: error) }
                }
                self?.requests[identifier] = nil
            }
            return true
        }
    }

    nonisolated func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                                    didCancel request: AVAssetResourceLoadingRequest) {
        MainActor.assumeIsolated { requests.removeValue(forKey: ObjectIdentifier(request))?.cancel() }
    }

    private func provideData(to request: AVAssetResourceLoadingRequest) async throws {
        let data = request.dataRequest
        let initialOffset = data?.requestedOffset ?? 0
        let offset = max(initialOffset, data?.currentOffset ?? 0)
        let requestedLength = data?.requestedLength ?? 0
        let (end, overflow) = initialOffset.addingReportingOverflow(Int64(requestedLength))
        guard offset >= 0, initialOffset >= 0, requestedLength >= 0, !overflow else { throw URLError(.badServerResponse) }

        let requestedEnd = data?.requestsAllDataToEndOfResource == true ? Int64.max : end
        var next = offset
        repeat {
            try Task.checkCancellation()
            if let metadata {
                fill(request.contentInformationRequest, metadata: metadata)
                guard data != nil, next < min(requestedEnd, metadata.length) else { return }
            }
            let chunk = min(Self.chunkSize, max(1, requestedEnd - next))
            let upper = next + min(chunk - 1, Int64.max - next)
            let result = try await resource.read(next...upper)
            try Task.checkCancellation()
            if let metadata {
                guard metadata.length == result.range.length, metadata.contentType == result.range.contentType,
                      metadata.validator == result.range.validator else { throw URLError(.badServerResponse) }
            } else {
                metadata = result.range
                fill(request.contentInformationRequest, metadata: result.range)
            }
            guard let data, next < requestedEnd else { return }
            data.respond(with: result.data)
            next += Int64(result.data.count)
        } while true
    }

    private static let chunkSize = CertificateProgressiveResource.chunkSize

    private func fill(_ request: AVAssetResourceLoadingContentInformationRequest?,
                      metadata: CertificateProgressiveResource.RangeResponse) {
        request?.contentType = metadata.contentType
        request?.contentLength = metadata.length
        request?.isByteRangeAccessSupported = true
    }
}
