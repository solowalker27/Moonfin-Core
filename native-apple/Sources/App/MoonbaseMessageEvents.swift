import Foundation

enum MoonbaseMessageEvents {
    private static let maximumLineLength = 8_192

    enum Event: Sendable {
        case inboxChanged
        case seerr(SeerrNotificationEvent)
    }

    static func request(for server: MediaServer, companion: PlexMoonbaseEndpoint? = nil) throws -> URLRequest {
        guard server.session.kind != .emby else { throw MediaServerError.invalidURL }
        let connection = MoonbaseFeatureConnection(server: server, companion: companion)
        var request = try connection.request(path: ["Moonfin", "Settings", "Stream"])
        request.timeoutInterval = 75
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    static func refreshesInbox(_ line: Data) -> Bool {
        guard case .inboxChanged = event(line) else { return false }
        return true
    }

    static func event(_ line: Data) -> Event? {
        guard line.count <= maximumLineLength, line.starts(with: "data:".utf8),
              let payload = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5))) as? [String: Any] else { return nil }
        return event(payload)
    }

    static func embyEvent(_ frame: Data) -> Event? {
        guard frame.count <= maximumLineLength,
              let envelope = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
              envelope["MessageType"] as? String == "MoonfinEvent",
              let payload = envelope["Data"] as? [String: Any] else { return nil }
        return event(payload)
    }

    private static func event(_ payload: [String: Any]) -> Event? {
        guard let type = (payload["type"] ?? payload["Type"]) as? String else { return nil }
        switch type {
        case "messagesChanged", "adminMessage": return .inboxChanged
        case "seerrNotification": return SeerrNotificationEvent(payload).map(Event.seerr)
        default: return nil
        }
    }

    static func listen(server: MediaServer, companion: PlexMoonbaseEndpoint? = nil,
                       receive: @escaping (Event) async -> Void) async {
        guard let request = try? request(for: server, companion: companion) else { return }
        while !Task.isCancelled {
            do {
                let (bytes, response) = if server.session.kind == .plex {
                    try await PlexMoonbaseCompanion.stream(for: request)
                } else {
                    try await MediaServer.stream(for: request)
                }
                switch response.statusCode {
                case 401, 403, 404, 405, 501: return
                case 200:
                    guard response.mimeType == "text/event-stream" else { return }
                    var line = Data()
                    var tooLong = false
                    for try await byte in bytes {
                        if Task.isCancelled { return }
                        if byte == 10 {
                            if !tooLong, let event = event(line) { await receive(event) }
                            line.removeAll(keepingCapacity: true)
                            tooLong = false
                        } else if line.count < maximumLineLength {
                            line.append(byte)
                        } else {
                            tooLong = true
                        }
                    }
                default: break
                }
            } catch is CancellationError {
                return
            } catch {
                // The foreground inbox poll also runs while the event stream reconnects.
            }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
    }
}
