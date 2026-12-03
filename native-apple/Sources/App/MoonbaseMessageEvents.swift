import Foundation

enum MoonbaseMessageEvents {
    private static let maximumLineLength = 8_192

    static func request(for server: MediaServer) throws -> URLRequest {
        var request = try server.request(path: ["Moonfin", "Settings", "Stream"])
        request.timeoutInterval = 75
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    static func refreshesInbox(_ line: Data) -> Bool {
        guard line.count <= maximumLineLength, line.starts(with: "data:".utf8),
              let payload = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5))) as? [String: Any],
              let type = (payload["type"] ?? payload["Type"]) as? String else { return false }
        return type == "messagesChanged" || type == "adminMessage"
    }

    static func listen(server: MediaServer, refresh: @escaping () async -> Void) async {
        guard let request = try? request(for: server) else { return }
        while !Task.isCancelled {
            do {
                let (bytes, response) = try await MediaServer.stream(for: request)
                switch response.statusCode {
                case 401, 403, 404, 405, 501: return
                case 200:
                    guard response.mimeType == "text/event-stream" else { return }
                    var line = Data()
                    var tooLong = false
                    for try await byte in bytes {
                        if Task.isCancelled { return }
                        if byte == 10 {
                            if !tooLong && refreshesInbox(line) { await refresh() }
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
