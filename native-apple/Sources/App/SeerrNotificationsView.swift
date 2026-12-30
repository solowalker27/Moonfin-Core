import SwiftUI

extension EnvironmentValues {
    @Entry var seerrNotificationAccess: SeerrNotificationAccess? = nil
    @Entry var refreshSeerrNotificationAccess: () -> Void = {}
}

struct SeerrNotificationSettingsView: View {
    let access: SeerrNotificationAccess

    @AppStorage("seerr.pendingNotificationPreferences") private var pendingData = Data()
    @State private var preferences: SeerrNotificationPreferences?
    @State private var failure: String?
    @State private var saveTask: Task<Void, Never>?
    #if os(iOS)
    @State private var requestSystemPermission = false
    #endif

    private var scope: String { access.preferenceStorageScope }

    private var pending: SeerrNotificationPreferences? {
        (try? JSONDecoder().decode([String: SeerrNotificationPreferences].self, from: pendingData))?[scope]
    }

    var body: some View {
        Form {
            if preferences != nil {
                Section {
                    if access.user.canManageRequests {
                        setting("New Request Notifications", symbol: "person.badge.plus",
                                key: \.notifyOnNewRequests, identifier: "requests")
                    }
                    setting("Request Updates", symbol: "checkmark.bubble", key: \.notifyOnLibraryAdded, identifier: "libraryAdded")
                    setting("Issue Updates", symbol: "exclamationmark.bubble", key: \.notifyOnIssues, identifier: "issues")
                    setting("New Media Added", symbol: "rectangle.stack.badge.plus", key: \.notifyOnNewMedia, identifier: "newMedia")
                } footer: {
                    Text("Moonbase sends these alerts while Moonfin is open.")
                }
            }
            if let failure {
                Section {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                }
            } else if preferences == nil {
                ProgressView("Loading Notification Settings")
            }
        }
        .navigationTitle("Notification Settings")
        .task(id: scope) { await load() }
        .onDisappear { saveTask?.cancel() }
    }

    private func setting(_ title: LocalizedStringKey, symbol: String,
                         key: WritableKeyPath<SeerrNotificationPreferences, Bool>, identifier: String) -> some View {
        Toggle(isOn: Binding(get: { preferences?[keyPath: key] ?? false }, set: { enabled in
            guard var draft = preferences, draft[keyPath: key] != enabled else { return }
            #if os(iOS)
            if enabled { requestSystemPermission = true }
            #endif
            draft[keyPath: key] = enabled
            preferences = draft
            store(draft)
            flushChanges()
        })) {
            Label(title, systemImage: symbol)
        }
        .accessibilityIdentifier("seerr.notifications." + identifier)
    }

    private func load() async {
        failure = nil
        if let pending {
            preferences = pending
            flushChanges()
            return
        }
        do {
            let saved = try await access.client.preferences()
            if !Task.isCancelled { preferences = saved }
        } catch where !Task.isCancelled {
            failure = String(localized: "Could not load notification settings.")
        } catch {}
    }

    private func store(_ value: SeerrNotificationPreferences?) {
        var records = (try? JSONDecoder().decode([String: SeerrNotificationPreferences].self, from: pendingData)) ?? [:]
        records[scope] = value
        if let updated = try? JSONEncoder().encode(records) { pendingData = updated }
    }

    private func flushChanges() {
        guard saveTask == nil else { return }
        failure = nil
        saveTask = Task {
            defer { saveTask = nil }
            while !Task.isCancelled {
                #if os(iOS)
                if requestSystemPermission {
                    requestSystemPermission = false
                    await SeerrSystemNotifications.shared.requestAuthorizationIfNeeded()
                }
                #endif
                guard !Task.isCancelled, let draft = pending else { return }
                do {
                    try await access.client.save(draft)
                    if pending == draft { store(nil) }
                } catch where !Task.isCancelled {
                    failure = String(localized: "Could not save notification settings.")
                    return
                } catch { return }
            }
        }
    }
}

struct SeerrNotificationBanner: View {
    let event: SeerrNotificationEvent
    let opensDestination: Bool
    let dismiss: () -> Void
    let open: (SeerrNotificationRoute) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if event.title.isEmpty {
                    Label("Seerr Notification", systemImage: "bell")
                } else {
                    Label(event.title, systemImage: "bell")
                }
                Spacer(minLength: 8)
                Button("Dismiss Notification", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("seerr.notification.dismiss")
            }
            .font(.headline)
            if !event.body.isEmpty { Text(event.body).font(.subheadline) }
            if opensDestination, let route = event.route {
                Button("Open") { open(route) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("seerr.notification.open")
            }
        }
        .padding(16)
        .background(.regularMaterial, in: .rect(cornerRadius: 22))
    }
}

struct SeerrNotificationDestination: View {
    let route: SeerrNotificationRoute
    let access: SeerrNotificationAccess
    let isCurrent: @MainActor () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var watchlist = SeerrWatchlistState()
    @State private var issuesUser: SeerrIssueUser?
    @State private var issuesUnavailable = false

    var body: some View {
        NavigationStack {
            Group {
                switch route {
                case .item:
                    ContentUnavailableView("Title Unavailable", systemImage: "film")
                case .requests:
                    SeerrRequestsView(client: access.seerr, initialUser: access.user, watchlist: watchlist)
                case .issues:
                    if let issuesUser, isCurrent() {
                        SeerrIssuesView(client: access.seerr, user: issuesUser)
                    } else if issuesUnavailable {
                        ContentUnavailableView("Issues Unavailable", systemImage: "exclamationmark.bubble")
                    } else {
                        ProgressView("Loading Issues")
                    }
                case .media(let kind, let id):
                    SeerrTitleView(client: access.seerr,
                                   initial: SeerrTitle(tmdbID: id, kind: kind, name: String(localized: "Title Details")),
                                   issueUser: access.user, sharedWatchlist: watchlist)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("seerr.notification.route.close")
                }
            }
        }
        .task(id: route) {
            guard route == .issues, isCurrent() else { return }
            do {
                let viewer = try await access.seerr.send(.issueUser, as: SeerrIssueUser.self)
                guard !Task.isCancelled, isCurrent() else { return }
                guard viewer.id == access.user.id, viewer.canAccessIssues else {
                    issuesUnavailable = true
                    return
                }
                issuesUser = viewer
            } catch where !Task.isCancelled && isCurrent() {
                issuesUnavailable = true
            } catch {}
        }
    }
}
