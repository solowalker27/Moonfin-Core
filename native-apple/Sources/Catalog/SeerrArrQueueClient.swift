import Foundation

struct SeerrArrQueueClient: Sendable {
    enum Endpoint {
        case capability
        case queue(SeerrArrTarget)
        case remove(SeerrArrProvider, queueID: Int)
    }

    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    private var connection: MoonbaseFeatureConnection { MoonbaseFeatureConnection(server: server, companion: companion) }

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        let root = ["Moonfin", "Seerr"]
        switch endpoint {
        case .capability:
            var request = try connection.request(path: ["Moonfin", "Ping"])
            if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
                request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
            }
            request.timeoutInterval = 10
            return request
        case .queue(let target):
            guard target.providerID > 0 else { throw MediaServerError.invalidURL }
            return try connection.request(path: root + [target.provider.title, "Queue"],
                                      query: [URLQueryItem(name: target.queryKey, value: String(target.providerID))])
        case .remove(let provider, let queueID):
            guard queueID > 0 else { throw MediaServerError.invalidURL }
            return try connection.request(path: root + [provider.title, "Queue", String(queueID)], method: "DELETE")
        }
    }

    func isAvailable() async -> Bool {
        guard let data = try? await connection.send(request(.capability)),
              let capability = try? SeerrClient(server: server).decode(SeerrArrQueueCapability.self, data: data) else { return false }
        return capability.available
    }

    func queue(for target: SeerrArrTarget) async -> SeerrArrQueue? {
        guard let data = try? await connection.send(request(.queue(target))),
              let queue = try? SeerrClient(server: server).decode(SeerrArrQueue.self, data: data),
              queue.provider == target.provider else { return nil }
        return queue
    }

    func remove(_ itemID: Int, from queue: SeerrArrQueue) async throws {
        guard let provider = queue.provider, queue.removableItem?.id == itemID else {
            throw MediaServerError.http(403)
        }
        let (data, response) = try await connection.response(for: request(.remove(provider, queueID: itemID)))
        guard (200..<300).contains(response.statusCode)
                || Self.itemAlreadyGone(status: response.statusCode, data: data) else {
            throw MediaServerError.http(response.statusCode)
        }
    }

    static func itemAlreadyGone(status: Int, data: Data) -> Bool {
        struct RemovalError: Decodable { let error: String }
        guard status == 404, let error = try? JSONDecoder().decode(RemovalError.self, from: data) else { return false }
        let message = error.error.lowercased()
        return message.contains("no longer in the radarr queue") || message.contains("no longer in the sonarr queue")
    }
}
