import SwiftUI

struct SeerrIssuesView: View {
    let client: SeerrClient
    let user: SeerrIssueUser

    @State private var filter = SeerrIssueFilter.open
    @State private var issues: [SeerrIssue] = []
    @State private var titles: [String: SeerrTitle] = [:]
    @State private var nextOffset: Int?
    @State private var counts: SeerrIssueCounts?
    @State private var selected: SeerrIssue?
    @State private var requestID: UUID?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Picker("Status", selection: $filter) {
                    ForEach(SeerrIssueFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("seerr.issues.filter")
                if let open = counts?.open, let resolved = counts?.closed {
                    LabeledContent("Open", value: open.formatted())
                    LabeledContent("Resolved", value: resolved.formatted())
                }
            }
            Section {
                ForEach(issues) { issue in
                    Button {
                        selected = issue
                    } label: {
                        issueRow(issue)
                    }
                    .accessibilityIdentifier("seerr.issue.\(issue.id)")
                    .task(id: issue.media?.cacheKey) { await loadTitle(for: issue) }
                }
                if requestID != nil { ProgressView("Loading Issues") }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load(filter, offset: nextOffset ?? 0) } }
                } else if let nextOffset, requestID == nil {
                    Button("Load More Issues") { Task { await load(filter, offset: nextOffset) } }
                } else if issues.isEmpty && requestID == nil {
                    ContentUnavailableView("No Issues", systemImage: "exclamationmark.bubble")
                }
            }
        }
        .navigationTitle("Issues")
        .task(id: filter) {
            issues = []
            nextOffset = nil
            await refresh()
        }
        .refreshable { await refresh() }
        .sheet(item: $selected) { issue in
            NavigationStack {
                SeerrIssueThreadView(client: client, user: user, initial: issue, title: title(for: issue)) {
                    Task { await refresh() }
                }
            }
        }
    }

    private func issueRow(_ issue: SeerrIssue) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title(for: issue)?.name ?? issue.media?.displayTitle ?? "Issue \(issue.id)")
                    .font(.headline)
                Text([issue.category.title, issue.status?.title, issue.problemLocation].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: issue.category.symbol)
        }
    }

    private func title(for issue: SeerrIssue) -> SeerrTitle? {
        issue.media?.cacheKey.flatMap { titles[$0] }
    }

    private func loadTitle(for issue: SeerrIssue) async {
        guard let media = issue.media, let kind = media.kind, let id = media.tmdbId, id > 0,
              let key = media.cacheKey, titles[key] == nil else { return }
        if let title = try? await client.send(.detail(kind: kind, id: id), as: SeerrTitle.self), !Task.isCancelled {
            titles[key] = title
        }
    }

    private func refresh() async {
        let current = filter
        async let status = loadCounts()
        await load(current, offset: 0)
        await status
    }

    private func loadCounts() async {
        guard user.canViewAllIssues else { return }
        if let updated = try? await client.send(.issueCounts, as: SeerrIssueCounts.self), !Task.isCancelled {
            counts = updated
        }
    }

    private func load(_ requestedFilter: SeerrIssueFilter, offset: Int) async {
        let id = UUID()
        requestID = id
        error = nil
        defer { if requestID == id { requestID = nil } }
        do {
            let page = try await client.send(.issues(filter: requestedFilter, offset: offset), as: SeerrIssuePage.self)
            guard !Task.isCancelled, requestID == id, filter == requestedFilter else { return }
            let existing = offset > 0 ? issues : []
            var seen = Set(existing.map(\.id))
            issues = existing + page.results.filter { seen.insert($0.id).inserted }
            nextOffset = page.nextOffset(from: offset)
        } catch where !Task.isCancelled && requestID == id && filter == requestedFilter {
            self.error = error.localizedDescription
        } catch {}
    }
}

private struct SeerrIssueThreadView: View {
    @Environment(\.dismiss) private var dismiss
    let client: SeerrClient
    let user: SeerrIssueUser
    let didUpdate: () -> Void

    @State private var issue: SeerrIssue
    @State private var title: SeerrTitle?
    @State private var fetched = false
    @State private var loading = false
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var reply = ""
    @State private var message: String?

    init(client: SeerrClient, user: SeerrIssueUser, initial: SeerrIssue, title: SeerrTitle?, didUpdate: @escaping () -> Void) {
        self.client = client
        self.user = user
        self.didUpdate = didUpdate
        _issue = State(initialValue: initial)
        _title = State(initialValue: title)
    }

    var body: some View {
        Form {
            Section {
                if let title {
                    NavigationLink {
                        SeerrTitleView(client: client, initial: title, issueUser: user)
                    } label: {
                        Label(title.name, systemImage: issue.category.symbol)
                    }
                } else {
                    Label(issue.media?.displayTitle ?? "Issue \(issue.id)", systemImage: issue.category.symbol)
                }
                LabeledContent("Category", value: issue.category.title)
                LabeledContent("Status", value: issue.status?.title ?? "Unknown")
                if let location = issue.problemLocation { LabeledContent("Affected Episodes", value: location) }
                if let reporter = issue.createdBy { LabeledContent("Reported By", value: reporter.displayTitle) }
                if let date = issue.date { LabeledContent("Reported", value: date.formatted(date: .abbreviated, time: .omitted)) }
            }
            Section("Comments") {
                if issue.comments.isEmpty { Text("No Comments").foregroundStyle(.secondary) }
                ForEach(issue.comments) { comment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            if let author = comment.user { Text(author.displayTitle).font(.headline) }
                            Spacer()
                            if let date = comment.date {
                                Text(date, format: .dateTime.month().day()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let message = comment.message { Text(message) }
                    }
                }
                if fetched && user.canChange(issue) {
                    TextField("Write a Comment", text: $reply, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("seerr.issue.comment.field")
                    Button("Send Comment", systemImage: "paperplane") {
                        Task { await change(.comment(issueID: issue.id, message: reply), clearReply: true) }
                    }
                    .disabled(editing || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("seerr.issue.comment.send")
                }
            }
            if fetched && user.canChange(issue) {
                Section {
                    if let status = issue.status {
                        Button(status == .open ? "Resolve Issue" : "Reopen Issue",
                               systemImage: status == .open ? "checkmark.circle" : "arrow.counterclockwise") {
                            Task {
                                await change(.issueStatus(issueID: issue.id, status: status == .open ? .resolved : .open))
                            }
                        }
                        .disabled(editing)
                        .accessibilityIdentifier("seerr.issue.changeStatus")
                    }
                    if user.canDelete(issue) {
                        Button("Delete Issue", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                            .disabled(editing)
                            .accessibilityIdentifier("seerr.issue.delete")
                    }
                }
            }
            if loading || editing { ProgressView() }
            if !fetched && !loading {
                Button("Reload Issue") { Task { await load() } }
            }
        }
        .navigationTitle("Issue")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Delete this issue?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Issue", role: .destructive) { Task { await delete() } }
        }
        .alert("Issue", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func load() async {
        guard !loading, !editing else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await client.send(.issue(id: issue.id), as: SeerrIssue.self)
            guard !Task.isCancelled else { return }
            issue = result
            fetched = true
            if title == nil, let media = result.media, let id = media.tmdbId, let kind = media.kind {
                let found = try? await client.send(.detail(kind: kind, id: id), as: SeerrTitle.self)
                if !Task.isCancelled { title = found }
            }
        } catch where !Task.isCancelled {
            message = error.localizedDescription
        } catch {}
    }

    private func change(_ action: SeerrClient.Endpoint, clearReply: Bool = false) async {
        guard !editing, fetched, user.canChange(issue) else { return }
        editing = true
        defer { editing = false }
        do {
            let updated = try await client.send(action, as: SeerrIssue.self)
            issue = (try? await client.send(.issue(id: updated.id), as: SeerrIssue.self)) ?? updated
            if clearReply { reply = "" }
            didUpdate()
        } catch {
            message = error.localizedDescription
        }
    }

    private func delete() async {
        guard !editing, fetched, user.canDelete(issue) else { return }
        editing = true
        defer { editing = false }
        do {
            _ = try await client.send(.deleteIssue(id: issue.id))
            didUpdate()
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
