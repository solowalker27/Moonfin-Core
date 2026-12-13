import Foundation

struct AchievementsOverview: Sendable {
    let summary: AchievementSummary?
    let rank: AchievementRank?
    let badges: [AchievementBadge]
    let quests: AchievementQuests?
    let completion: [AchievementLibraryCompletion.Row]
    let leaderboard: [AchievementStanding]
}

enum AchievementQuestRerollResult: Sendable {
    case rerolled(AchievementQuestRerollReply), alreadyUsed, unavailable, failed
}

struct AchievementsClient: Sendable {
    enum Endpoint {
        case publicConfig, loginPing, summary, rank, badges, quests, completion, leaderboard, records, watchClock, serverStats
        case chase(String), recap(AchievementRecapPeriod), rerollQuests(AchievementQuestPeriod)
    }

    let server: MediaServer
    var transport: @Sendable (URLRequest) async throws -> Data = MediaServer.sendRequest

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
        case .quests: path = user + ["quests"]
        case .records: path = user + ["records"]
        case .watchClock: path = user + ["watch-clock"]
        case .serverStats: path = root + ["server", "stats"]
        case .rerollQuests(let period):
            path = user + ["quests", period.rawValue, "reroll"]
            method = "POST"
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
        async let quests = configuration.showsQuests ? read(.quests, as: AchievementQuests.self) : nil
        async let completion = read(.completion, as: AchievementLibraryCompletion.self)
        async let leaderboard = configuration.showsLeaderboard ? read(.leaderboard, as: [AchievementStanding].self) : nil
        let result = await (summary: summary, rank: rank, badges: badges, quests: quests,
                            completion: completion, leaderboard: leaderboard)
        guard result.summary != nil || result.rank != nil || result.badges != nil else { return nil }
        var seen: Set<String> = []
        return AchievementsOverview(summary: result.summary, rank: result.rank,
                                    badges: (result.badges ?? []).filter { !$0.id.isEmpty && seen.insert($0.id).inserted },
                                    quests: result.quests, completion: result.completion?.rows ?? [],
                                    leaderboard: (result.leaderboard ?? []).filter { !$0.id.isEmpty && !$0.name.isEmpty })
    }

    func chase(for badge: AchievementBadge) async -> AchievementChase? {
        guard badge.canShowChase else { return nil }
        return await read(.chase(badge.id), as: AchievementChase.self)
    }

    func recap(for period: AchievementRecapPeriod) async -> AchievementRecap? {
        await read(.recap(period), as: AchievementRecap.self)
    }

    func stats(configuration: AchievementConfiguration) async -> AchievementStats {
        async let records = read(.records, as: AchievementStatCounters.self)
        async let watchClock = read(.watchClock, as: AchievementStatCounters.self)
        async let server = configuration.showsServerStats ? read(.serverStats, as: AchievementServerStats.self) : nil
        return await AchievementStats(records: records, watchClock: watchClock, server: server)
    }

    func rerollQuests(for period: AchievementQuestPeriod) async -> AchievementQuestRerollResult {
        guard !Task.isCancelled else { return .failed }
        do {
            let data = try await transport(request(.rerollQuests(period)))
            return .rerolled(try JSONDecoder().decode(AchievementQuestRerollReply.self, from: data))
        } catch MediaServerError.http(429) {
            return .alreadyUsed
        } catch MediaServerError.http(404) {
            return .unavailable
        } catch {
            return .failed
        }
    }

    private func read<Value: Decodable & Sendable>(_ endpoint: Endpoint, as type: Value.Type) async -> Value? {
        guard !Task.isCancelled, let request = try? request(endpoint), let data = try? await transport(request) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private extension AchievementsClient.Endpoint {
    var isProbe: Bool {
        if case .publicConfig = self { return true }
        return false
    }
}
