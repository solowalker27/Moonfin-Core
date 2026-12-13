import Foundation

struct AchievementConfiguration: Decodable, Sendable {
    private let leaderboardEnabled: Bool?
    private let forcePrivacyMode: Bool?
    private let questsEnabled: Bool?

    enum CodingKeys: String, CodingKey {
        case leaderboardEnabled = "LeaderboardEnabled", forcePrivacyMode = "ForcePrivacyMode"
        case questsEnabled = "QuestsEnabled"
    }

    var showsLeaderboard: Bool { leaderboardEnabled != false && forcePrivacyMode != true }
    var showsQuests: Bool { questsEnabled != false }
}

struct AchievementQuest: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let description: String
    let icon: String
    let reward: Int
    let target: Int
    let current: Int
    let completed: Bool

    enum CodingKeys: String, CodingKey {
        case id = "Id", title = "Title", description = "Description", icon = "Icon"
        case reward = "Reward", target = "Target", current = "Current", completed = "Completed"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = data.text(.id)
        title = data.text(.title)
        description = data.text(.description)
        icon = data.text(.icon)
        reward = data.count(.reward)
        target = data.count(.target)
        current = data.count(.current)
        completed = (try? data.decode(Bool.self, forKey: .completed)) ?? false
    }

    var progress: Double { completed ? 1 : achievementProgress(current, target: target) }

    var symbol: String {
        if completed { return "checkmark.circle.fill" }
        switch icon {
        case "play_circle", "play_circle_filled": return "play.circle"
        case "schedule", "timer": return "clock"
        default: return achievementSymbol(icon, fallback: "target")
        }
    }
}

enum AchievementQuestPeriod: String, CaseIterable, Identifiable, Sendable {
    case daily, weekly

    var id: Self { self }
}

struct AchievementQuests: Decodable, Sendable {
    private(set) var daily: [AchievementQuest]
    private(set) var weekly: [AchievementQuest]
    private var allowances: [AchievementQuestPeriod: Int] = [:]

    enum CodingKeys: String, CodingKey {
        case daily = "Daily", weekly = "Weekly"
        case dailyAllowance = "DailyRerollsRemaining", weeklyAllowance = "WeeklyRerollsRemaining"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        daily = (try? data.decode(AchievementQuestRows.self, forKey: .daily).quests) ?? []
        weekly = (try? data.decode(AchievementQuestRows.self, forKey: .weekly).quests) ?? []
        if data.number(.dailyAllowance) != nil { allowances[.daily] = data.count(.dailyAllowance) }
        if data.number(.weeklyAllowance) != nil { allowances[.weekly] = data.count(.weeklyAllowance) }
    }

    var isEmpty: Bool { daily.isEmpty && weekly.isEmpty }
    var completedCount: Int { daily.filter(\.completed).count + weekly.filter(\.completed).count }

    func quests(for period: AchievementQuestPeriod) -> [AchievementQuest] {
        switch period {
        case .daily: daily
        case .weekly: weekly
        }
    }

    func rerollsRemaining(for period: AchievementQuestPeriod) -> Int? { allowances[period] }

    mutating func replace(_ period: AchievementQuestPeriod, with response: AchievementQuestRerollReply) {
        switch period {
        case .daily: daily = response.quests
        case .weekly: weekly = response.quests
        }
        allowances[period] = response.rerollsRemaining
    }

    mutating func markUsed(_ period: AchievementQuestPeriod) { allowances[period] = 0 }
}

struct AchievementQuestRerollReply: Decodable, Sendable {
    let quests: [AchievementQuest]
    let rerollsRemaining: Int

    enum CodingKeys: String, CodingKey { case quests = "Quests", rerollsRemaining = "RerollsRemaining" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        quests = try data.decode(AchievementQuestRows.self, forKey: .quests).quests
        rerollsRemaining = data.count(.rerollsRemaining)
    }
}

private struct AchievementQuestRows: Decodable {
    let quests: [AchievementQuest]

    private struct Entry: Decodable {
        let quest: AchievementQuest?

        init(from decoder: Decoder) {
            quest = try? AchievementQuest(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let entries = try [Entry](from: decoder)
        var seen = Set<String>()
        quests = entries.compactMap(\.quest).filter { !$0.id.isEmpty && !$0.title.isEmpty && seen.insert($0.id).inserted }
        if !entries.isEmpty, quests.isEmpty {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No valid quest rows."))
        }
    }
}

struct AchievementSummary: Decodable, Sendable {
    let unlocked: Int
    let total: Int
    let score: Int
    let currentWatchStreak: Int
    let bestWatchStreak: Int
    let percentage: Double

    enum CodingKeys: String, CodingKey {
        case unlocked = "Unlocked", total = "Total", score = "Score", percentage = "Percentage"
        case currentWatchStreak = "CurrentWatchStreak", bestWatchStreak = "BestWatchStreak"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        unlocked = data.count(.unlocked)
        total = data.count(.total)
        score = data.count(.score)
        currentWatchStreak = data.count(.currentWatchStreak)
        bestWatchStreak = data.count(.bestWatchStreak)
        percentage = data.number(.percentage) ?? (total > 0 ? 100 * Double(unlocked) / Double(total) : 0)
    }

    var progress: Double { achievementFraction(percentage / 100) }
}

struct AchievementRank: Decodable, Sendable {
    struct Tier: Decodable, Sendable {
        let name: String
        let minimumScore: Int

        enum CodingKeys: String, CodingKey { case name = "Name", minimumScore = "MinScore" }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            name = data.text(.name)
            minimumScore = data.count(.minimumScore)
        }
    }

    let score: Int
    let tier: Tier?
    let nextTier: Tier?
    let progress: Double

    enum CodingKeys: String, CodingKey {
        case score = "Score", tier = "Tier", nextTier = "NextTier", progressToNext = "ProgressToNext"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        score = data.count(.score)
        tier = try? data.decode(Tier.self, forKey: .tier)
        nextTier = try? data.decode(Tier.self, forKey: .nextTier)
        progress = achievementFraction((data.number(.progressToNext) ?? (nextTier == nil ? 100 : 0)) / 100)
    }

    var remainingPoints: Int? { nextTier.map { max(0, $0.minimumScore - score) } }
}

struct AchievementBadge: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let description: String
    let icon: String
    let category: String
    let rarity: String
    let unlocked: Bool
    let unlockedAt: Date?
    let currentValue: Int
    let targetValue: Int

    enum CodingKeys: String, CodingKey {
        case id = "Id", title = "Title", description = "Description", icon = "Icon", category = "Category", rarity = "Rarity"
        case unlocked = "Unlocked", unlockedAt = "UnlockedAt", currentValue = "CurrentValue", targetValue = "TargetValue"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = data.text(.id)
        title = data.text(.title)
        description = data.text(.description)
        icon = data.text(.icon)
        category = data.text(.category)
        rarity = data.text(.rarity)
        currentValue = data.count(.currentValue)
        targetValue = data.count(.targetValue)
        unlocked = (try? data.decode(Bool.self, forKey: .unlocked)) ?? false
        let timestamp = data.text(.unlockedAt)
        unlockedAt = try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }

    var isSecret: Bool { !unlocked && title.trimmingCharacters(in: .whitespacesAndNewlines) == "???" }
    private var hidesDescription: Bool {
        !unlocked && description.trimmingCharacters(in: .whitespacesAndNewlines) == "???"
    }
    var displayTitle: String {
        if isSecret { return "Hidden achievement" }
        return title.isEmpty ? "Achievement" : title
    }
    var visibleDescription: String? { isSecret || hidesDescription || description.isEmpty ? nil : description }
    var canShowChase: Bool { !unlocked && !isSecret && !hidesDescription && !id.isEmpty }
    var progress: Double { unlocked ? 1 : achievementProgress(currentValue, target: targetValue) }
    var score: Int {
        switch rarity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "uncommon": 20
        case "rare": 35
        case "epic": 60
        case "legendary": 100
        case "mythic": 150
        default: 10
        }
    }

    var symbol: String {
        if isSecret { return "questionmark.circle" }
        return achievementSymbol(icon, fallback: "rosette")
    }
}

enum AchievementBadgeFilter: String, CaseIterable, Identifiable {
    case all = "All", unlocked = "Unlocked", locked = "Locked"

    struct Group: Identifiable {
        let name: String
        let badges: [AchievementBadge]
        var id: String { name }
        var unlocked: Int { badges.filter(\.unlocked).count }
    }

    var id: Self { self }

    func groups(_ badges: [AchievementBadge]) -> [Group] {
        let matching = badges.filter { badge in
            switch self {
            case .all: true
            case .unlocked: badge.unlocked
            case .locked: !badge.unlocked
            }
        }
        let categories = Dictionary(grouping: matching) { $0.category.isEmpty ? "Other" : $0.category }
        return categories.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Group(name: $0, badges: categories[$0] ?? []) }
    }
}

struct AchievementChase: Decodable, Sendable {
    struct Item: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let type: String
        let year: Int
        let runtimeMinutes: Int

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", type = "Type", year = "Year", runtimeMinutes = "RunTimeMinutes"
        }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            id = data.text(.id)
            name = data.text(.name)
            type = data.text(.type)
            year = data.count(.year)
            runtimeMinutes = data.count(.runtimeMinutes)
        }

        var metadata: String {
            [
                type.isEmpty ? nil : type,
                year > 0 ? String(year) : nil,
                runtimeMinutes > 0 ? "\(runtimeMinutes.formatted()) min" : nil
            ].compactMap { $0 }.joined(separator: " · ")
        }
    }

    let current: Int
    let target: Int
    let items: [Item]

    enum CodingKeys: String, CodingKey { case progress = "Progress", items = "Items" }
    private enum ProgressKeys: String, CodingKey { case current = "Current", target = "Target" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let progress = try? data.nestedContainer(keyedBy: ProgressKeys.self, forKey: .progress)
        current = progress?.count(.current) ?? 0
        target = progress?.count(.target) ?? 0
        items = ((try? data.decode([Item].self, forKey: .items)) ?? []).filter { !$0.id.isEmpty && !$0.name.isEmpty }
    }
}

struct AchievementLibraryCompletion: Decodable, Sendable {
    struct Row: Identifiable, Sendable {
        let name: String
        let percent: Int
        var id: String { name }
    }

    let rows: [Row]

    enum CodingKeys: String, CodingKey { case libraries = "LibraryCompletionPercents" }

    private struct Percent: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let number = try? decoder.singleValueContainer().decode(Double.self)
            value = number.flatMap { $0.isFinite ? Int(min(100, max(0, $0.rounded()))) : nil }
        }
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let libraries = (try? data.decode([String: Percent].self, forKey: .libraries)) ?? [:]
        rows = libraries.compactMap { name, percent in percent.value.map { Row(name: name, percent: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct AchievementStanding: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let score: Int
    let title: String

    enum CodingKeys: String, CodingKey {
        case id = "UserId", name = "UserName", score = "Score", title = "CustomTitle"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = data.text(.id)
        name = data.text(.name)
        score = data.count(.score)
        title = data.text(.title)
    }
}

enum AchievementRecapPeriod: String, CaseIterable, Decodable, Identifiable, Sendable {
    case week, month, year

    var id: Self { self }
}

struct AchievementRecap: Decodable, Equatable, Sendable {
    struct Count: Decodable, Equatable, Sendable {
        let name: String
        let count: Int

        enum CodingKeys: String, CodingKey { case name = "Name", count = "Count" }

        init(from decoder: Decoder) {
            let row = try? decoder.container(keyedBy: CodingKeys.self)
            name = row?.text(.name).trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            count = row?.count(.count) ?? 0
        }
    }

    let period: AchievementRecapPeriod
    let moviesWatched: Int
    let episodesWatched: Int
    let daysWatched: Int
    let badgesUnlocked: Int
    let topGenres: [Count]
    let topDirectors: [Count]
    let topActors: [Count]

    enum CodingKeys: String, CodingKey {
        case period = "Period", moviesWatched = "MoviesWatched", episodesWatched = "EpisodesWatched"
        case daysWatched = "DaysWatched", badgesUnlocked = "BadgesUnlocked"
        case topGenres = "TopGenres", topDirectors = "TopDirectors", topActors = "TopActors"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        period = try data.decode(AchievementRecapPeriod.self, forKey: .period)
        moviesWatched = data.count(.moviesWatched)
        episodesWatched = data.count(.episodesWatched)
        daysWatched = data.count(.daysWatched)
        badgesUnlocked = data.count(.badgesUnlocked)
        topGenres = data.recapCounts(.topGenres)
        topDirectors = data.recapCounts(.topDirectors)
        topActors = data.recapCounts(.topActors)
    }
}

func achievementProgress(_ current: Int, target: Int) -> Double {
    target > 0 ? achievementFraction(Double(current) / Double(target)) : 0
}

private func achievementSymbol(_ icon: String, fallback: String) -> String {
    switch icon {
    case "bolt": return "bolt.fill"
    case "movie", "local_movies", "theaters": return "film"
    case "tv", "live_tv": return "tv"
    case "rocket", "rocket_launch": return "paperplane.fill"
    case "stars", "star", "grade": return "star.fill"
    case "local_fire_department", "whatshot": return "flame.fill"
    case "military_tech": return "medal.fill"
    default: return fallback
    }
}

private func achievementFraction(_ value: Double) -> Double { min(1, max(0, value)) }

private extension KeyedDecodingContainer {
    func text(_ key: Key) -> String { (try? decode(String.self, forKey: key)) ?? "" }

    func number(_ key: Key) -> Double? {
        let value = (try? decode(Double.self, forKey: key)) ?? Double(text(key))
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    func recapCounts(_ key: Key) -> [AchievementRecap.Count] {
        ((try? decode([AchievementRecap.Count].self, forKey: key)) ?? []).filter { !$0.name.isEmpty }
    }

    func count(_ key: Key) -> Int {
        if let value = try? decode(Int.self, forKey: key) { return max(0, value) }
        return max(0, number(key).flatMap { Int(exactly: $0.rounded()) } ?? 0)
    }
}
