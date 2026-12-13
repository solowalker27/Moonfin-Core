import Foundation

struct AchievementsOverview: Sendable {
    let summary: AchievementSummary?
    let rank: AchievementRank?
    let badges: [AchievementBadge]
    let completion: [AchievementLibraryCompletion.Row]
    let leaderboard: [AchievementStanding]
}

struct AchievementsClient: Sendable {
    enum Endpoint {
        case publicConfig, loginPing, summary, rank, badges, completion, leaderboard
        case chase(String), recap(AchievementRecapPeriod)
    }

    let server: MediaServer

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        let session = server.session
        guard session.kind == .jellyfin, !session.token.isEmpty, !session.userID.isEmpty else {
            throw MediaServerError.invalidURL
        }
        let root = ["Plugins", "AchievementBadges"]
        let user = root + ["users", session.userID]
        let path: [String]
        var method = "GET"
        var query: [URLQueryItem] = []
        switch endpoint {
        case .publicConfig: path = root + ["public-config"]
        case .loginPing:
            path = user + ["login-ping"]
            method = "POST"
        case .summary: path = user + ["summary"]
        case .rank: path = user + ["rank"]
        case .badges: path = user
        case .completion: path = user + ["library-completion"]
        case .leaderboard:
            path = root + ["leaderboard"]
            query = [URLQueryItem(name: "limit", value: "10")]
        case .recap(let period):
            path = user + ["recap"]
            query = [URLQueryItem(name: "period", value: period.rawValue)]
        case .chase(let id):
            guard !id.isEmpty else { throw MediaServerError.invalidURL }
            path = user + ["chase", id]
            query = [URLQueryItem(name: "limit", value: "10")]
        }
        var request = try server.request(path: path, query: query, method: method)
        request.timeoutInterval = endpoint.isProbe ? 8 : 15
        return request
    }

    func configuration() async -> AchievementConfiguration? {
        await read(.publicConfig, as: AchievementConfiguration.self)
    }

    func recordLogin() async {
        _ = try? await server.send(request(.loginPing))
    }

    func overview(configuration: AchievementConfiguration) async -> AchievementsOverview? {
        async let summary = read(.summary, as: AchievementSummary.self)
        async let rank = read(.rank, as: AchievementRank.self)
        async let badges = read(.badges, as: [AchievementBadge].self)
        async let completion = read(.completion, as: AchievementLibraryCompletion.self)
        async let leaderboard = configuration.showsLeaderboard ? read(.leaderboard, as: [AchievementStanding].self) : nil
        let result = await (summary, rank, badges, completion, leaderboard)
        guard result.0 != nil || result.1 != nil || result.2 != nil else { return nil }
        var seen: Set<String> = []
        return AchievementsOverview(summary: result.0, rank: result.1,
                                    badges: (result.2 ?? []).filter { !$0.id.isEmpty && seen.insert($0.id).inserted },
                                    completion: result.3?.rows ?? [],
                                    leaderboard: (result.4 ?? []).filter { !$0.id.isEmpty && !$0.name.isEmpty })
    }

    func chase(for badge: AchievementBadge) async -> AchievementChase? {
        guard badge.canShowChase else { return nil }
        return await read(.chase(badge.id), as: AchievementChase.self)
    }

    func recap(for period: AchievementRecapPeriod) async -> AchievementRecap? {
        await read(.recap(period), as: AchievementRecap.self)
    }

    private func read<Value: Decodable & Sendable>(_ endpoint: Endpoint, as type: Value.Type) async -> Value? {
        guard let request = try? request(endpoint), let data = try? await server.send(request) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private extension AchievementsClient.Endpoint {
    var isProbe: Bool {
        if case .publicConfig = self { return true }
        return false
    }
}
