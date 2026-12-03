import Foundation
import SwiftUI

struct ServerAdministrationClient: Sendable {
    private let server: MediaServer
    private let send: @Sendable (URLRequest) async throws -> Data

    init(session: ServerSession, send: (@Sendable (URLRequest) async throws -> Data)? = nil) {
        let server = MediaServer(session: session)
        self.server = server
        self.send = send ?? { try await server.send($0) }
    }

    func hasAccess() async -> Bool {
        (try? await isAdministrator()) == true
    }

    var isEmby: Bool { server.session.kind == .emby }
    var currentDeviceID: String { server.session.deviceID }
    var currentUserID: String { server.session.userID }
    var currentAccountID: String { server.session.accountID }
    var providerKind: ServerKind { server.session.kind }

    func administrationRequest(
        path: [String], query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil,
        accept: String = "application/json", contentType: String? = nil
    ) async throws -> Data {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        var request = try server.request(path: path, query: query, method: method, body: body)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        return try await send(request)
    }

    func load() async throws -> ServerAdministrationSnapshot {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        let isEmby = server.session.kind == .emby
        let users = isEmby ? ["Users", "Query"] : ["Users"]
        let folders = isEmby ? ["Library", "VirtualFolders", "Query"] : ["Library", "VirtualFolders"]
        let activity = URLQueryItem(name: isEmby ? "ActiveWithinSeconds" : "activeWithinSeconds", value: "960")
        let visibleTasks = URLQueryItem(name: isEmby ? "IsHidden" : "isHidden", value: "false")

        async let system = read(AdministrationSystem.self, path: ["System", "Info"])
        async let userList = section(AdministrationUser.self, path: users)
        async let libraryList = section(AdministrationLibrary.self, path: folders)
        async let sessions = section(AdministrationSession.self, path: ["Sessions"], query: [activity])
        async let tasks = section(AdministrationTask.self, path: ["ScheduledTasks"], query: [visibleTasks])
        return try await ServerAdministrationSnapshot(
            system: system, users: userList, libraries: libraryList, sessions: sessions, scheduledTasks: tasks
        )
    }

    func task(id: String) async throws -> AdministrationTask {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        return try await read(AdministrationTask.self, path: ["ScheduledTasks", id])
    }

    func setTaskRunning(_ running: Bool, id: String) async throws {
        guard try await isAdministrator() else { throw MediaServerError.http(403) }
        let request = try server.request(path: ["ScheduledTasks", "Running", id], method: running ? "POST" : "DELETE")
        _ = try await send(request)
    }

    func updateTaskTriggers(id: String, previous: [AdministrationTaskTrigger], proposed: [AdministrationTaskTrigger]) async throws {
        let latest = try await task(id: id)
        guard (latest.triggers ?? []) == previous else { throw AdministrationTaskError.staleSchedule }
        let request = try server.request(path: ["ScheduledTasks", id, "Triggers"], method: "POST",
                                         body: JSONEncoder().encode(proposed))
        _ = try await send(request)
    }

    private func isAdministrator() async throws -> Bool {
        guard server.session.kind != .plex else { return false }
        let userID = server.session.kind == .emby ? server.session.userID : "Me"
        var request = try server.request(path: ["Users", userID])
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data = try await send(request)
        let account = try JSONDecoder().decode(AdministrationAccount.self, from: data)
        return account.policy?.isAdministrator == true && account.policy?.isDisabled != true
    }

    private func read<T: Decodable>(_ type: T.Type, path: [String], query: [URLQueryItem] = []) async throws -> T {
        let request = try server.request(path: path, query: query)
        let data = try await send(request)
        return try JSONDecoder().decode(type, from: data)
    }

    private func section<T: Decodable & Sendable>(
        _ type: T.Type,
        path: [String],
        query: [URLQueryItem] = []
    ) async -> AdministrationSection<T> {
        do {
            let response = try await read(AdministrationIndex<T>.self, path: path, query: query)
            return AdministrationSection(values: response.items, error: nil)
        } catch {
            return AdministrationSection(values: [], error: error.localizedDescription)
        }
    }

    private struct AdministrationIndex<Item: Decodable>: Decodable {
        let items: [Item]

        private enum CodingKeys: String, CodingKey { case items = "Items" }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let values = try? container.decode([Item].self) {
                items = values
            } else {
                items = try decoder.container(keyedBy: CodingKeys.self).decode([Item].self, forKey: .items)
            }
        }
    }

    private struct AdministrationAccount: Decodable {
        let policy: AdministrationPolicy?
        enum CodingKeys: String, CodingKey { case policy = "Policy" }
    }
}

struct ServerAdministrationSnapshot: Sendable {
    let system: AdministrationSystem
    let users: AdministrationSection<AdministrationUser>
    let libraries: AdministrationSection<AdministrationLibrary>
    let sessions: AdministrationSection<AdministrationSession>
    let scheduledTasks: AdministrationSection<AdministrationTask>
}

struct AdministrationSection<Value: Sendable>: Sendable {
    let values: [Value]
    let error: String?
}

struct AdministrationSystem: Decodable, Sendable {
    let serverName: String?
    let version: String?
    let operatingSystem: String?
    let hasPendingRestart: Bool?

    enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
        case version = "Version"
        case operatingSystem = "OperatingSystem"
        case hasPendingRestart = "HasPendingRestart"
    }
}

private struct AdministrationPolicy: Decodable, Sendable {
    let isAdministrator: Bool?
    let isDisabled: Bool?

    enum CodingKeys: String, CodingKey {
        case isAdministrator = "IsAdministrator"
        case isDisabled = "IsDisabled"
    }
}

struct AdministrationUser: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let imageTag: String?
    private let activity: String?
    private let policy: AdministrationPolicy?

    var isAdministrator: Bool { policy?.isAdministrator == true }
    var isDisabled: Bool { policy?.isDisabled == true }
    var lastActivity: Date? { parseAdministrationDate(activity) }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case imageTag = "PrimaryImageTag"
        case activity = "LastActivityDate"
        case policy = "Policy"
    }
}

struct AdministrationLibrary: Decodable, Identifiable, Sendable {
    private let itemID: String?
    private let alternateID: String?
    let name: String
    let collectionType: String?
    let locations: [String]?

    var serverID: String? { [itemID, alternateID].compactMap { $0 }.first { !$0.isEmpty } }
    var id: String { serverID ?? name }

    enum CodingKeys: String, CodingKey {
        case itemID = "ItemId"
        case alternateID = "Id"
        case name = "Name"
        case collectionType = "CollectionType"
        case locations = "Locations"
    }
}

struct AdministrationSession: Decodable, Identifiable, Sendable {
    let id: String
    let userName: String?
    let deviceName: String?
    let client: String?
    private let nowPlaying: NowPlaying?
    private let state: PlayState?
    private let transcoding: Transcoding?

    var title: String? { nowPlaying?.name }
    var isPaused: Bool { state?.isPaused == true }

    var playMethod: String? {
        guard nowPlaying != nil else { return nil }
        if (transcoding?.isVideoDirect == true || transcoding?.videoCodec == nil),
           transcoding?.isAudioDirect == true {
            return "Remux"
        }
        if transcoding?.isVideoDirect == true { return "Direct Stream" }
        switch state?.method {
        case "Transcode": return "Transcode"
        case "DirectPlay", "DirectStream": return "Direct Play"
        default: return nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case userName = "UserName"
        case deviceName = "DeviceName"
        case client = "Client"
        case nowPlaying = "NowPlayingItem"
        case state = "PlayState"
        case transcoding = "TranscodingInfo"
    }

    private struct NowPlaying: Decodable, Sendable {
        let name: String?
        enum CodingKeys: String, CodingKey { case name = "Name" }
    }

    private struct PlayState: Decodable, Sendable {
        let method: String?
        let isPaused: Bool?

        enum CodingKeys: String, CodingKey {
            case method = "PlayMethod"
            case isPaused = "IsPaused"
        }
    }

    private struct Transcoding: Decodable, Sendable {
        let isVideoDirect: Bool?
        let isAudioDirect: Bool?
        let videoCodec: String?

        enum CodingKeys: String, CodingKey {
            case isVideoDirect = "IsVideoDirect"
            case isAudioDirect = "IsAudioDirect"
            case videoCodec = "VideoCodec"
        }
    }
}

struct AdministrationTask: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let key: String?
    let state: String?
    let progress: Double?
    let description: String?
    let triggers: [AdministrationTaskTrigger]?
    private let lastResult: TaskResult?

    var lastStatus: String? { lastResult.map { $0.status ?? "Completed" } }
    var lastStarted: Date? { parseAdministrationDate(lastResult?.startTime) }
    var lastEnded: Date? { parseAdministrationDate(lastResult?.endTime) }
    var lastDuration: Duration? {
        guard let lastStarted, let lastEnded, lastEnded >= lastStarted else { return nil }
        return .seconds(lastEnded.timeIntervalSince(lastStarted))
    }

    var lastError: String? {
        let message = lastResult?.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        return message?.isEmpty == false ? message : nil
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case key = "Key"
        case state = "State"
        case progress = "CurrentProgressPercentage"
        case description = "Description"
        case triggers = "Triggers"
        case lastResult = "LastExecutionResult"
    }

    private struct TaskResult: Decodable, Sendable {
        let status: String?
        let startTime: String?
        let endTime: String?
        let errorMessage: String?
        enum CodingKeys: String, CodingKey {
            case status = "Status", startTime = "StartTimeUtc", endTime = "EndTimeUtc", errorMessage = "ErrorMessage"
        }
    }
}

func parseAdministrationDate(_ value: String?) -> Date? {
    guard let value else { return nil }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

enum AdministrationTaskError: LocalizedError {
    case staleSchedule

    var errorDescription: String? { "The server’s schedule changed. Review the latest schedule and try again." }
}

struct ServerAdministrationView: View {
    let session: ServerSession
    @State private var summary: ServerAdministrationSnapshot?
    @State private var error: String?
    @State private var refreshing = false
    @State private var refreshCount = 0

    var body: some View {
        List {
            if let summary {
                Section("Server") {
                    LabeledContent("Name", value: summary.system.serverName ?? session.serverName)
                    if let version = summary.system.version {
                        LabeledContent("Version", value: version)
                    }
                    if let operatingSystem = summary.system.operatingSystem {
                        LabeledContent("Operating System", value: operatingSystem)
                    }
                    if summary.system.hasPendingRestart == true {
                        Label("Restart Pending", systemImage: "arrow.clockwise")
                    }
                }
                Section("Operations") {
                    let client = ServerAdministrationClient(session: session)
                    NavigationLink {
                        AdministrationActivityView(client: client, session: session)
                    } label: {
                        Label("Activity Log", systemImage: "clock.arrow.circlepath")
                    }
                    NavigationLink {
                        AdministrationLogsView(client: client)
                    } label: {
                        Label("Server Logs", systemImage: "doc.text")
                    }
                    NavigationLink {
                        AdministrationAPIKeysView(client: client)
                    } label: {
                        Label("API Keys", systemImage: "key")
                    }
                    NavigationLink {
                        AdministrationDevicesView(client: client)
                    } label: {
                        Label("Devices", systemImage: "laptopcomputer.and.iphone")
                    }
                    NavigationLink {
                        AdministrationUsersView(client: client)
                    } label: {
                        Label("Manage Users", systemImage: "person.2")
                    }
                    NavigationLink {
                        AdministrationLibrariesView(client: client)
                    } label: {
                        Label("Manage Libraries", systemImage: "rectangle.stack")
                    }
                    NavigationLink {
                        AdministrationPluginsView(client: client)
                    } label: {
                        Label("Plugins", systemImage: "puzzlepiece.extension")
                    }
                }
                section("Active Sessions", entries: summary.sessions, empty: "No recent sessions.") { session in
                    VStack(alignment: .leading) {
                        Text(session.userName ?? session.deviceName ?? "Unknown Device")
                        Text([session.deviceName, session.client].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let title = session.title {
                            Label(title, systemImage: session.isPaused ? "pause.fill" : "play.fill")
                        }
                        if let method = session.playMethod {
                            Text(method)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                section("Libraries", entries: summary.libraries, empty: "No libraries.") { library in
                    VStack(alignment: .leading) {
                        Text(library.name)
                        if let locations = library.locations, !locations.isEmpty {
                            Text(locations.joined(separator: "\n"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                section("Users", entries: summary.users, empty: "No users.") { user in
                    LabeledContent(user.name) {
                        if user.isDisabled {
                            Text("Disabled")
                        } else if user.isAdministrator {
                            Text("Administrator")
                        }
                    }
                }
                section("Scheduled Tasks", entries: summary.scheduledTasks, empty: "No scheduled tasks.") { task in
                    NavigationLink {
                        AdministrationTaskView(client: ServerAdministrationClient(session: session), initial: task)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.name)
                            if task.state == "Running", let progress = task.progress, progress.isFinite {
                                ProgressView(value: min(100, max(0, progress)), total: 100) {
                                    Text("Running")
                                }
                            } else if let status = task.lastStatus ?? task.state {
                                Text(status)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                if let date = task.lastEnded {
                                    Text("Last run \(date, format: .relative(presentation: .numeric))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else if let error {
                ContentUnavailableView("Administration Unavailable", systemImage: "server.rack", description: Text(error))
            } else {
                ProgressView("Loading Server Administration…")
            }
        }
        .navigationTitle("Server Administration")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { refreshCount += 1 }
                    .disabled(refreshing)
            }
        }
        .task(id: refreshCount) { await refresh() }
        #if os(iOS)
        .refreshable { await refresh() }
        #endif
    }

    private func section<Item: Identifiable & Sendable, Content: View>(
        _ title: String,
        entries: AdministrationSection<Item>,
        empty: String,
        @ViewBuilder row: @escaping (Item) -> Content
    ) -> some View {
        Section(title) {
            if let error = entries.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            } else if entries.values.isEmpty {
                Text(empty).foregroundStyle(.secondary)
            } else {
                ForEach(entries.values, content: row)
            }
        }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let dashboard = try await ServerAdministrationClient(session: session).load()
            try Task.checkCancellation()
            summary = dashboard
            error = nil
        } catch where Task.isCancelled {
            return
        } catch {
            summary = nil
            self.error = error.localizedDescription
        }
    }
}
