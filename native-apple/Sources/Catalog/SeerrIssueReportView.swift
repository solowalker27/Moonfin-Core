import SwiftUI

struct SeerrIssueReportView: View {
    @Environment(\.dismiss) private var dismiss
    let client: SeerrClient
    let title: SeerrTitle
    let mediaID: Int
    let kind: SeerrKind
    let completion: () -> Void

    @State private var category = SeerrIssueCategory.video
    @State private var season = 0
    @State private var episode = 0
    @State private var message = ""
    @State private var error: String?
    @State private var sending = false

    private var seasons: [SeerrTitle.Season] { (title.seasons ?? []).filter { $0.seasonNumber > 0 } }
    private var seasonNumbers: [Int] {
        if !seasons.isEmpty { return seasons.map(\.seasonNumber) }
        guard let count = title.numberOfSeasons, (1...300).contains(count) else { return [] }
        return Array(1...count)
    }
    private var episodeCount: Int { seasons.first { $0.seasonNumber == season }?.episodeCount ?? 0 }
    private var canSubmit: Bool { !sending && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
                if kind == .tv, seasonNumbers.count == 1 { season = seasonNumbers[0] }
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
            _ = try await client.send(.reportIssue(report))
            completion()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
