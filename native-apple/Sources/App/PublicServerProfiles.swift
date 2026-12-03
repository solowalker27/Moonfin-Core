import Foundation

struct PublicServerProfile: Identifiable, Sendable {
    let id: String
    let name: String
    let hasPassword: Bool
    let avatarURL: URL?
}

struct PublicServerProfilesClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    let baseURL: URL
    let kind: ServerKind
    let deviceID: String
    var transport: Transport = { request in
        let (data, response) = try await MediaServer.response(for: request)
        return (data, response.statusCode)
    }

    func load() async throws -> [PublicServerProfile] {
        guard kind != .plex else { return [] }
        let path = ["Users", "Public"]
        var server = anonymousServer(at: baseURL)
        var (data, status) = try await transport(server.request(path: path))
        if status == 404, kind == .emby, baseURL.lastPathComponent.lowercased() != "emby" {
            try Task.checkCancellation()
            server = anonymousServer(at: baseURL.appendingPathComponent("emby"))
            (data, status) = try await transport(server.request(path: path))
        }
        guard (200..<300).contains(status) else { throw MediaServerError.http(status) }
        let profiles = try JSONDecoder().decode([Profile].self, from: data)
        var identifiers = Set<String>()
        return profiles.compactMap { profile in
            guard !profile.id.isEmpty, !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  profile.policy?.isHidden != true, identifiers.insert(profile.id).inserted else { return nil }
            let avatarURL = profile.imageTag.flatMap { tag in
                try? server.request(path: ["Users", profile.id, "Images", "Primary"],
                                    query: [URLQueryItem(name: "tag", value: tag)]).url
            }
            return PublicServerProfile(id: profile.id, name: profile.name,
                                       hasPassword: profile.hasPassword, avatarURL: avatarURL)
        }
    }

    private func anonymousServer(at url: URL) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: url, serverName: kind.name, kind: kind,
                                          userID: "", userName: "", token: "", deviceID: deviceID))
    }

    private struct Profile: Decodable {
        struct Policy: Decodable {
            let isHidden: Bool?
            enum CodingKeys: String, CodingKey { case isHidden = "IsHidden" }
        }

        let id: String
        let name: String
        let hasPassword: Bool
        let imageTag: String?
        let policy: Policy?

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", hasPassword = "HasPassword", primaryImageTag = "PrimaryImageTag"
            case imageTags = "ImageTags", policy = "Policy"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? values.decode(String.self, forKey: .id)) ??
                (try? values.decode(Int64.self, forKey: .id)).map(String.init) ?? ""
            name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
            hasPassword = try values.decodeIfPresent(Bool.self, forKey: .hasPassword) ?? true
            let directTag = try values.decodeIfPresent(String.self, forKey: .primaryImageTag)
            let tags = try values.decodeIfPresent([String: String].self, forKey: .imageTags)
            imageTag = directTag ?? tags?["Primary"]
            policy = try values.decodeIfPresent(Policy.self, forKey: .policy)
        }
    }
}
