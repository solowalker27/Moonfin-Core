import SwiftUI

struct SeerrIssueReportView: View {
    @Environment(\.dismiss) private var dismiss
    let client: SeerrClient
    let title: SeerrTitle
    let mediaID: Int
    let kind: SeerrKind
    let scopedReport: ScopedReport?
    let completion: () -> Void

    struct ScopedReport {
        let initialSeason: Int
        let initialEpisode: Int
        let isCurrent: @MainActor () -> Bool
        let prepare: @MainActor (SeerrIssueReport) async throws -> Void
        let verify: @MainActor (Data, SeerrIssueReport) async throws -> Void
    }

    init(client: SeerrClient, title: SeerrTitle, mediaID: Int, kind: SeerrKind,
         scopedReport: ScopedReport? = nil, completion: @escaping () -> Void) {
        self.client = client
        self.title = title
        self.mediaID = mediaID
        self.kind = kind
        self.scopedReport = scopedReport
        self.completion = completion
        _season = State(initialValue: scopedReport?.initialSeason ?? 0)
        _episode = State(initialValue: scopedReport?.initialEpisode ?? 0)
    }

    @State private var category = SeerrIssueCategory.video
    @State private var season = 0
    @State private var episode = 0
    @State private var message = ""
    @State private var error: String?
    @State private var sending = false
    @State private var attemptedScopedSubmission = false

    private var seasons: [SeerrTitle.Season] { (title.seasons ?? []).filter { $0.seasonNumber > 0 } }
    private var seasonNumbers: [Int] {
        if !seasons.isEmpty { return seasons.map(\.seasonNumber) }
        guard let count = title.numberOfSeasons, (1...300).contains(count) else { return [] }
        return Array(1...count)
    }
    private var episodeCount: Int { seasons.first { $0.seasonNumber == season }?.episodeCount ?? 0 }
    private var canSubmit: Bool {
        !sending && !attemptedScopedSubmission && (scopedReport?.isCurrent() ?? true)
            && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Title", value: title.name)
                    Picker("Category", selection: $category) {
                        ForEach(SeerrIssueCategory.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("seerr.issue.category")
                    if kind == .tv && !seasonNumbers.isEmpty {
                        Picker("Season", selection: $season) {
                            Text("All Seasons").tag(0)
                            ForEach(seasonNumbers, id: \.self) { number in
                                Text(seasons.first { $0.seasonNumber == number }?.name ?? "Season \(number)").tag(number)
                            }
                        }
                        .accessibilityIdentifier("seerr.issue.season")
                    }
                    if season > 0 {
                        if (1...500).contains(episodeCount) {
                            Picker("Episode", selection: $episode) {
                                Text("All Episodes").tag(0)
                                ForEach(1...episodeCount, id: \.self) { number in
                                    Text("Episode \(number)").tag(number)
                                }
                            }
                            .accessibilityIdentifier("seerr.issue.episode")
                        } else {
                            TextField("Episode Number", value: $episode, format: .number)
                                .accessibilityIdentifier("seerr.issue.episode")
                        }
                    }
                }
                Section("What’s Wrong?") {
                    TextField("Describe the issue", text: $message, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("seerr.issue.reportMessage")
                }
                if sending { ProgressView("Sending Report") }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .navigationTitle("Report an Issue")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { Task { await send() } }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("seerr.issue.reportSend")
                }
            }
            .interactiveDismissDisabled(sending)
            .task {
                if kind == .tv, seasonNumbers.count == 1, scopedReport == nil || season == 0 { season = seasonNumbers[0] }
            }
            .onChange(of: season) { episode = 0 }
        }
    }

    private func send() async {
        guard canSubmit else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            let report = SeerrIssueReport(mediaID: mediaID, kind: kind, category: category,
                                          message: message, season: season, episode: episode)
            if let scopedReport {
                try await scopedReport.prepare(report)
                try Task.checkCancellation()
                guard scopedReport.isCurrent() else { return }
                attemptedScopedSubmission = true
                let response = try await client.send(.reportIssue(report))
                try Task.checkCancellation()
                guard scopedReport.isCurrent() else { return }
                try await scopedReport.verify(response, report)
                guard scopedReport.isCurrent(), !Task.isCancelled else { return }
            } else {
                _ = try await client.send(.reportIssue(report))
            }
            completion()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if os(iOS)
@MainActor
struct JellyfinLocalSeerrIssueSource {
    let access: SeerrDiscoverShelfAccess
    let target: JellyfinLocalSeerrIssueIdentity
    let title: SeerrTitle
    let mediaID: Int

    static func load(item: MediaItem, server: MediaServer, isCurrent: @MainActor () -> Bool) async throws -> Self? {
        if ["Movie", "Series"].contains(item.type), JellyfinLocalSeerrIssueIdentity(item: item) == nil { return nil }
        let client = SeerrClient(server: server)
        let revision = SeerrAccountState.shared.authorizationID(for: client.accountScope)
        func authorizes() -> Bool {
            !Task.isCancelled && isCurrent() && !SeerrAccountState.shared.blocks(client.accountScope)
                && SeerrAccountState.shared.authorizationID(for: client.accountScope) == revision
        }
        guard authorizes(), let user = try await client.confirmedJellyfinSeerrUser(isCurrent: authorizes),
              user.canCreateIssues, let access = SeerrDiscoverShelfAccess(client: client, user: user, revision: revision),
              let target = try await JellyfinLocalSeerrIssueIdentity.resolve(item, server: server, isCurrent: authorizes),
              authorizes() else { return nil }
        let detail = try await client.send(.detail(kind: target.kind, id: target.tmdbID), as: SeerrTitleDetails.self)
        guard authorizes(), let mediaID = target.issueMediaID(for: detail.title) else { return nil }
        return Self(access: access, target: target, title: detail.title, mediaID: mediaID)
    }

    func formScope(isCurrent: @escaping @MainActor () -> Bool) -> SeerrIssueReportView.ScopedReport {
        let authorizes: @MainActor () -> Bool = { access.isCurrent(isCurrent) }
        return .init(initialSeason: target.season, initialEpisode: target.episode, isCurrent: authorizes,
                     prepare: { try await prepare($0, isCurrent: authorizes) },
                     verify: { try await verify($0, report: $1, isCurrent: authorizes) })
    }

    private func prepare(_ report: SeerrIssueReport, isCurrent: @MainActor () -> Bool) async throws {
        let client = access.client
        guard isCurrent(), report.kind == target.kind, report.mediaID == mediaID,
              let user = try await client.confirmedJellyfinSeerrUser(isCurrent: isCurrent),
              user.id == access.user.id, user.canCreateIssues else { throw LocalIssueError.unavailable }
        let item = try await client.server.item(target.itemID)
        guard isCurrent(), item.id == target.itemID, item.type == target.itemType,
              try await JellyfinLocalSeerrIssueIdentity.resolve(item, server: client.server, isCurrent: isCurrent) == target,
              isCurrent() else { throw LocalIssueError.unavailable }

        let detail = try await client.send(.detail(kind: target.kind, id: target.tmdbID), as: SeerrTitleDetails.self)
        guard isCurrent(), target.issueMediaID(for: detail.title) == mediaID,
              try await authorizesLocation(report, server: client.server, isCurrent: isCurrent),
              isCurrent() else { throw LocalIssueError.unavailable }
    }

    private func authorizesLocation(_ report: SeerrIssueReport, server: MediaServer,
                                    isCurrent: @MainActor () -> Bool) async throws -> Bool {
        guard report.season >= 0, report.episode >= 0 else { return false }
        if target.kind == .movie { return report.season == 0 && report.episode == 0 }
        if report.season == 0 { return report.episode == 0 }
        if report.season == target.season && (report.episode == target.episode || report.episode == 0) { return true }

        let seasons = try await server.page(.seasons(target.libraryTitleID)).items.filter {
            $0.type == "Season" && $0.seriesID == target.libraryTitleID && $0.indexNumber == report.season
        }
        guard isCurrent(), !Task.isCancelled, seasons.count == 1, let season = seasons.first, !season.id.isEmpty else { return false }
        if report.episode == 0 { return true }
        let episodes = try await server.page(.episodes(seriesID: target.libraryTitleID, seasonID: season.id)).items
        return isCurrent() && !Task.isCancelled && episodes.count {
            $0.type == "Episode" && $0.seriesID == target.libraryTitleID && $0.seasonID == season.id
                && $0.parentIndexNumber == report.season && $0.indexNumber == report.episode
        } == 1
    }

    private func verify(_ response: Data, report: SeerrIssueReport, isCurrent: @MainActor () -> Bool) async throws {
        struct ReportID: Decodable { let id: Int }
        guard isCurrent(), let id = try? access.client.decode(ReportID.self, data: response).id, id > 0 else {
            throw LocalIssueError.receiptUnavailable
        }
        if let returned = try? access.client.decode(SeerrIssue.self, data: response),
           returned.confirmsLocalReport(report, issueID: id, userID: access.user.id, tmdbID: target.tmdbID) { return }
        let issue = try await access.client.send(.issue(id: id), as: SeerrIssue.self)
        guard isCurrent(), issue.confirmsLocalReport(report, issueID: id, userID: access.user.id, tmdbID: target.tmdbID) else {
            throw LocalIssueError.receiptUnavailable
        }
    }

    private enum LocalIssueError: LocalizedError {
        case unavailable
        case receiptUnavailable

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "Issue Reporting Unavailable")
            case .receiptUnavailable: String(localized: "Issue Receipt Unavailable")
            }
        }
    }
}
#endif
