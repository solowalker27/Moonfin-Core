import SwiftUI

struct AchievementProfileScope {
    let session: ServerSession
    let revision: UUID

    @MainActor
    func allows(in accounts: Accounts) -> Bool {
        accounts.active == session && accounts.activeProfileRevision == revision && !accounts.kidsMode.isEnabled
    }
}

struct AchievementsView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    @Environment(Accounts.self) private var accounts
    @State private var overview: AchievementsOverview?
    @State private var loading = false
    @State private var attempted = false

    var body: some View {
        Group {
            if !profileScope.allows(in: accounts) {
                ContentUnavailableView("Achievements Unavailable", systemImage: "trophy")
            } else if let overview {
                overviewList(overview)
            } else if loading || !attempted {
                ProgressView("Loading Achievements")
            } else {
                ContentUnavailableView {
                    Label("Achievements Unavailable", systemImage: "trophy")
                } description: {
                    Text("The Achievement Badges plugin couldn’t load this profile.")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            }
        }
        .navigationTitle("Achievements")
        .task { await load() }
    }

    private func overviewList(_ overview: AchievementsOverview) -> some View {
        List {
            Section("Progress") {
                if let rank = overview.rank {
                    if let tier = rank.tier, !tier.name.isEmpty {
                        Label(tier.name, systemImage: "trophy.fill")
                            .font(.title3.weight(.semibold))
                            .accessibilityIdentifier("achievements.rank")
                    }
                    Text("\(rank.score.formatted()) points")
                        .accessibilityIdentifier("achievements.score")
                    if let next = rank.nextTier, let remaining = rank.remainingPoints {
                        ProgressView(value: rank.progress) {
                            Text("\(remaining.formatted()) points to \(next.name)")
                        }
                        .accessibilityIdentifier("achievements.rank.progress")
                    }
                } else if let summary = overview.summary {
                    Text("\(summary.score.formatted()) points")
                }
                if let summary = overview.summary {
                    if summary.total > 0 {
                        ProgressView(value: summary.progress) {
                            Text("\(summary.unlocked.formatted()) of \(summary.total.formatted()) badges")
                        }
                        .accessibilityIdentifier("achievements.badge.progress")
                    }
                    LabeledContent("Current Watch Streak", value: streakDescription(summary.currentWatchStreak))
                    LabeledContent("Best Watch Streak", value: streakDescription(summary.bestWatchStreak))
                }
            }

            Section {
                NavigationLink {
                    AchievementBadgesView(badges: overview.badges, client: client)
                } label: {
                    Label("Badges", systemImage: "rosette")
                }
                .accessibilityIdentifier("achievements.badges")

                if let quests = overview.quests, !quests.isEmpty {
                    NavigationLink {
                        AchievementQuestList(quests: quests, profileScope: profileScope)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Quests")
                                Text("\(quests.completedCount) completed")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "target")
                        }
                    }
                    .accessibilityIdentifier("achievements.quests")
                }

                NavigationLink {
                    AchievementRecapView(client: client)
                } label: {
                    Label("Recap", systemImage: "chart.bar.xaxis")
                }
                .accessibilityIdentifier("achievements.recap")

                if !overview.completion.isEmpty {
                    NavigationLink {
                        achievementLibraries(overview.completion)
                    } label: {
                        Label("Library Completion", systemImage: "rectangle.stack")
                    }
                    .accessibilityIdentifier("achievements.completion")
                }

                if configuration.showsLeaderboard, !overview.leaderboard.isEmpty {
                    NavigationLink {
                        achievementLeaderboard(overview.leaderboard)
                    } label: {
                        Label("Leaderboard", systemImage: "list.number")
                    }
                    .accessibilityIdentifier("achievements.leaderboard")
                }
            }
        }
        .refreshable { await load() }
    }

    private func streakDescription(_ days: Int) -> String {
        let unit = days == 1 ? "day" : "days"
        return "\(days.formatted()) \(unit)"
    }

    private func achievementLibraries(_ libraries: [AchievementLibraryCompletion.Row]) -> some View {
        List(libraries) { library in
            ProgressView(value: Double(library.percent), total: 100) {
                HStack {
                    Text(library.name)
                    Spacer()
                    Text((Double(library.percent) / 100).formatted(.percent))
                        .monospacedDigit()
                }
            }
        }
        .navigationTitle("Library Completion")
    }

    private func achievementLeaderboard(_ rows: [AchievementStanding]) -> some View {
        List {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, standing in
                LabeledContent {
                    Text("\(standing.score.formatted()) points")
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(index + 1). \(standing.name)")
                        if !standing.title.isEmpty {
                            Text(standing.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Leaderboard")
    }

    private func load() async {
        guard !loading, profileScope.allows(in: accounts) else { return }
        loading = true
        defer { loading = false }
        let updated = await client.overview(configuration: configuration)
        guard !Task.isCancelled, profileScope.allows(in: accounts) else { return }
        if let updated { overview = updated }
        attempted = true
    }
}

private struct AchievementQuestList: View {
    let quests: AchievementQuests
    let profileScope: AchievementProfileScope
    @Environment(Accounts.self) private var accounts

    var body: some View {
        Group {
            if profileScope.allows(in: accounts) {
                List {
                    if !quests.daily.isEmpty {
                        Section("Daily") { ForEach(quests.daily, content: row) }
                    }
                    if !quests.weekly.isEmpty {
                        Section("Weekly") { ForEach(quests.weekly, content: row) }
                    }
                }
            } else {
                ContentUnavailableView("Achievements Unavailable", systemImage: "trophy")
            }
        }
        .navigationTitle("Quests")
    }

    private func row(_ quest: AchievementQuest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(quest.title, systemImage: quest.symbol)
                    .font(.headline)
                Spacer(minLength: 8)
                Text("+\(quest.reward)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel(Text("\(quest.reward) points"))
                    .accessibilityIdentifier("achievements.quest.reward.\(quest.id)")
            }
            if !quest.description.isEmpty {
                Text(quest.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: quest.progress) {
                Text("\(quest.current) of \(quest.target)")
                    .font(.caption)
                    .monospacedDigit()
            }
            .accessibilityIdentifier("achievements.quest.progress.\(quest.id)")
            if quest.completed {
                Text("Completed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct AchievementBadgesView: View {
    let badges: [AchievementBadge]
    let client: AchievementsClient
    @State private var filter = AchievementBadgeFilter.all
    @State private var expandedCategories: Set<String> = []

    var body: some View {
        let groups = filter.groups(badges)
        List {
            Picker("Status", selection: $filter) {
                ForEach(AchievementBadgeFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("achievements.badge.filter")

            if groups.isEmpty {
                ContentUnavailableView("No Badges", systemImage: "rosette")
            }
            ForEach(groups) { group in
                let expanded = expandedCategories.contains(group.id)
                Section {
                    Button {
                        if expanded { expandedCategories.remove(group.id) } else { expandedCategories.insert(group.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name).font(.headline)
                                Text("\(group.unlocked.formatted()) of \(group.badges.count.formatted()) badges")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("achievements.category.\(group.name)")
                    if expanded {
                        ForEach(group.badges) { badge in
                            NavigationLink {
                                AchievementBadgeDetailView(client: client, badge: badge)
                            } label: {
                                badgeRow(badge)
                            }
                            .accessibilityIdentifier("achievements.badge.\(badge.id)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Badges")
    }

    private func badgeRow(_ badge: AchievementBadge) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(badge.displayTitle)
                if !badge.isSecret {
                    let details = [badge.rarity, badge.unlocked ? "Unlocked" : "Locked"].filter { !$0.isEmpty }
                    Text(details.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: badge.symbol).foregroundStyle(badge.unlocked ? Color.accentColor : .secondary)
        }
    }
}

private struct AchievementBadgeDetailView: View {
    let client: AchievementsClient
    let badge: AchievementBadge
    @State private var chase: AchievementChase?
    @State private var loading = false

    var body: some View {
        Form {
            Section {
                Label(badge.displayTitle, systemImage: badge.symbol).font(.headline)
                if let description = badge.visibleDescription { Text(description) }
                if !badge.isSecret {
                    if !badge.rarity.isEmpty { LabeledContent("Rarity", value: badge.rarity) }
                    LabeledContent("Points", value: badge.score.formatted())
                    if badge.unlocked, let date = badge.unlockedAt {
                        LabeledContent("Unlocked", value: date.formatted(date: .abbreviated, time: .omitted))
                    } else {
                        LabeledContent("Status", value: badge.unlocked ? "Unlocked" : "Locked")
                    }
                }
            }

            if badge.canShowChase {
                let current = chase?.current ?? badge.currentValue
                let target = chase?.target ?? badge.targetValue
                if target > 0 {
                    Section("Progress") {
                        ProgressView(value: achievementProgress(current, target: target)) {
                            Text("\(current.formatted()) / \(target.formatted())")
                        }
                        .accessibilityIdentifier("achievements.badge.currentProgress")
                    }
                }
                Section("Suggested Items to Watch") {
                    if let suggestions = chase?.items, !suggestions.isEmpty {
                        ForEach(suggestions) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                if !item.metadata.isEmpty {
                                    Text(item.metadata).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else if loading {
                        ProgressView()
                    } else {
                        Text("No Suggestions").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(badge.displayTitle)
        .task(id: badge.id) {
            guard badge.canShowChase else { return }
            loading = true
            let result = await client.chase(for: badge)
            guard !Task.isCancelled else { return }
            chase = result
            loading = false
        }
    }
}

@MainActor @Observable
final class AchievementRecapState {
    enum Status: Equatable {
        case loading, unavailable, ready(AchievementRecap)
    }

    var period = AchievementRecapPeriod.month {
        didSet {
            if period != oldValue {
                requestID = nil
                status = .loading
            }
        }
    }
    private(set) var status = Status.loading
    @ObservationIgnored private var requestID: UUID?

    func load(period: AchievementRecapPeriod, isCurrent: () -> Bool,
              read: (AchievementRecapPeriod) async -> AchievementRecap?) async {
        guard self.period == period, isCurrent(), !Task.isCancelled else { return }
        let request = UUID()
        requestID = request
        status = .loading
        let recap = await read(period)
        guard requestID == request, self.period == period, isCurrent(), !Task.isCancelled else { return }
        if let recap, recap.period == period { status = .ready(recap) }
        else { status = .unavailable }
    }
}

private struct AchievementRecapView: View {
    let client: AchievementsClient
    @Environment(Accounts.self) private var accounts
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var state = AchievementRecapState()

    private var isCurrent: Bool {
        !kidsModePolicy.enabled && accounts.active == client.server.session
    }

    var body: some View {
        @Bindable var state = state
        Group {
            if isCurrent {
                List {
                    Picker("Period", selection: $state.period) {
                        Text("Week").tag(AchievementRecapPeriod.week)
                        Text("Month").tag(AchievementRecapPeriod.month)
                        Text("Year").tag(AchievementRecapPeriod.year)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("achievements.recap.period")

                    switch state.status {
                    case .loading:
                        ProgressView()
                            .accessibilityLabel("Loading Recap")
                    case .unavailable:
                        ContentUnavailableView {
                            Label("Recap Unavailable", systemImage: "chart.bar.xaxis")
                        } description: {
                            Text("The server couldn’t load this activity recap.")
                        } actions: {
                            Button("Try Again") { Task { await load(state.period) } }
                        }
                    case .ready(let recap):
                        metrics(recap)
                        topList(recap.topGenres, label: Text("Genres"))
                        topList(recap.topDirectors, label: Text("Top directors"))
                        topList(recap.topActors, label: Text("Top actors"))
                    }
                }
                .refreshable { await load(state.period) }
            } else {
                ContentUnavailableView("Recap Unavailable", systemImage: "chart.bar.xaxis")
            }
        }
        .navigationTitle("Recap")
        .task(id: isCurrent ? state.period : nil) {
            await load(state.period)
        }
    }

    private func metrics(_ recap: AchievementRecap) -> some View {
        Section("Viewing Activity") {
            LabeledContent("Movies", value: recap.moviesWatched.formatted())
                .accessibilityIdentifier("achievements.recap.movies")
            LabeledContent("Episodes", value: recap.episodesWatched.formatted())
                .accessibilityIdentifier("achievements.recap.episodes")
            LabeledContent("Days Watched", value: recap.daysWatched.formatted())
                .accessibilityIdentifier("achievements.recap.days")
            LabeledContent("Badges Earned", value: recap.badgesUnlocked.formatted())
                .accessibilityIdentifier("achievements.recap.badges")
        }
    }

    @ViewBuilder
    private func topList(_ counts: [AchievementRecap.Count], label: Text) -> some View {
        if !counts.isEmpty {
            Section {
                ForEach(Array(counts.enumerated()), id: \.offset) { _, row in
                    LabeledContent(row.name, value: row.count.formatted())
                }
            } header: {
                label
            }
        }
    }

    private func load(_ period: AchievementRecapPeriod) async {
        await state.load(period: period, isCurrent: { isCurrent }, read: client.recap(for:))
    }
}
