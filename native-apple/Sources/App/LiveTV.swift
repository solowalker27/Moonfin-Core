import Foundation
import SwiftUI

struct LiveTVProgram: Decodable, Identifiable {
    let id: String
    let name: String
    let episodeTitle: String?
    let season: Int?
    let episode: Int?
    let overview: String?
    let startDate: String?
    let endDate: String?
    let timerID: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", episodeTitle = "EpisodeTitle", season = "ParentIndexNumber"
        case episode = "IndexNumber", overview = "Overview", startDate = "StartDate", endDate = "EndDate"
        case timerID = "TimerId"
    }

    var title: String {
        let detail = episodeTitle?.replacingOccurrences(of: #"\""#, with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let number = if let season, let episode { "(S\(season):E\(episode))" } else { "" }
        let suffix = [detail == name ? "" : detail, number].filter { !$0.isEmpty }.joined(separator: " ")
        return suffix.isEmpty ? name : "\(name) · \(suffix)"
    }

    var start: Date? { parse(startDate) }
    var end: Date? { parse(endDate) }

    func isAiring(at date: Date) -> Bool {
        guard let start, let end else { return false }
        return start <= date && date < end
    }

    private func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }
}

private struct LiveTVItem: Decodable, Identifiable {
    let id: String
    let name: String
    let channelNumber: String?
    let currentProgram: LiveTVProgram?
    let runtimeTicks: Int64?
    let startDate: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", channelNumber = "ChannelNumber", currentProgram = "CurrentProgram"
        case runtimeTicks = "RunTimeTicks", startDate = "StartDate"
    }

    var label: String {
        guard let channelNumber, !channelNumber.isEmpty else { return name }
        return "\(channelNumber)  \(name)"
    }
}

private struct LiveTVClient {
    private struct Response<Item: Decodable>: Decodable {
        let items: [Item]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    let session: ServerSession
    private var server: MediaServer { MediaServer(session: session) }

    func channels() async throws -> [LiveTVItem] {
        try await items("Channels", query: [URLQueryItem(name: "AddCurrentProgram", value: "true")])
    }

    func programs(channelID: String) async throws -> [LiveTVProgram] {
        let now = Date.now
        let end = now.addingTimeInterval(24 * 60 * 60)
        let programs: [LiveTVProgram] = try await items("Programs", query: [
            URLQueryItem(name: "ChannelIds", value: channelID),
            URLQueryItem(name: "MinEndDate", value: now.ISO8601Format()),
            URLQueryItem(name: "MaxStartDate", value: end.ISO8601Format()),
            URLQueryItem(name: "Fields", value: "Overview")
        ])
        return programs.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    func recordings() async throws -> [LiveTVItem] {
        try await items("Recordings")
    }

    func timers() async throws -> [LiveTVItem] {
        try await items("Timers")
    }

    func record(_ programID: String) async throws {
        let request = try server.request(path: ["LiveTv", "Timers", "Defaults"], query: [
            URLQueryItem(name: "ProgramId", value: programID)
        ])
        let data: Data
        do {
            let defaults = try await server.send(request)
            var values = try JSONSerialization.jsonObject(with: defaults) as? [String: Any] ?? [:]
            values["ProgramId"] = values["ProgramId"] ?? programID
            data = try JSONSerialization.data(withJSONObject: values)
        } catch {
            try Task.checkCancellation()
            data = try JSONEncoder().encode(["ProgramId": programID])
        }
        let create = try server.request(path: ["LiveTv", "Timers"], method: "POST", body: data)
        _ = try await server.send(create)
    }

    func cancel(_ timerID: String) async throws {
        let request = try server.request(path: ["LiveTv", "Timers", timerID], method: "DELETE")
        _ = try await server.send(request)
    }

    private func items<T: Decodable>(_ list: String, query: [URLQueryItem] = []) async throws -> [T] {
        let request = try server.request(path: ["LiveTv", list], query: query + [
            URLQueryItem(name: "UserId", value: session.userID)
        ])
        return try await JSONDecoder().decode(Response<T>.self, from: server.send(request)).items
    }
}

struct LiveTVView: View {
    let session: ServerSession
    let play: (_ id: String, _ title: String, _ runtimeTicks: Int64?, _ isLive: Bool) -> Void
    private var client: LiveTVClient { LiveTVClient(session: session) }

    var body: some View {
        LiveTVList(title: "Live TV", empty: "No Channels", load: client.channels) {
            Section("DVR") {
                NavigationLink {
                    LiveTVList(title: "Recordings", empty: "No Recordings", load: client.recordings) {
                        EmptyView()
                    } row: { recording in
                        Button(recording.name, systemImage: "play.circle") {
                            play(recording.id, recording.name, recording.runtimeTicks, false)
                        }
                    }
                } label: {
                    Label("Recordings", systemImage: "record.circle")
                }
                NavigationLink {
                    LiveTVList(title: "Scheduled Recordings", empty: "No Scheduled Recordings", load: client.timers) {
                        EmptyView()
                    } row: { timer in
                        RecordingTimerRow(client: client, timer: timer)
                    }
                } label: {
                    Label("Scheduled Recordings", systemImage: "calendar")
                }
            }
        } row: { channel in
            NavigationLink {
                LiveTVList(title: channel.name, empty: "No Upcoming Programs", load: {
                    try await client.programs(channelID: channel.id)
                }) {
                    Button("Watch Live", systemImage: "play.fill") { tune(channel) }
                } row: { program in
                    NavigationLink {
                        LiveTVProgramView(client: client, program: program) { tune(channel) }
                    } label: {
                        ProgramLabel(program: program)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.label).font(.headline)
                    if let program = channel.currentProgram {
                        Text(program.title).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func tune(_ channel: LiveTVItem) {
        play(channel.id, channel.name, nil, true)
    }
}

private struct LiveTVList<Item: Identifiable, Header: View, Row: View>: View {
    let title: String
    let empty: String
    let load: () async throws -> [Item]
    @ViewBuilder let header: () -> Header
    @ViewBuilder let row: (Item) -> Row
    @State private var loaded: [Item]?
    @State private var error: String?

    var body: some View {
        List {
            header()
            if let error {
                VStack(alignment: .leading, spacing: 12) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await reload() } }
                }
            } else if let loaded {
                if loaded.isEmpty {
                    ContentUnavailableView(empty, systemImage: "tv")
                }
                ForEach(loaded, content: row)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .task {
            if loaded == nil { await reload() }
        }
        #if os(iOS)
        .refreshable { await reload() }
        #endif
    }

    private func reload() async {
        error = nil
        do {
            loaded = try await load()
        } catch where Task.isCancelled {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ProgramLabel: View {
    let program: LiveTVProgram

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(program.title).font(.headline)
            if let start = program.start, let end = program.end, start < end {
                Text(start..<end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct LiveTVProgramView: View {
    let client: LiveTVClient
    let program: LiveTVProgram
    let tune: () -> Void
    @State private var scheduled = false
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        List {
            ProgramLabel(program: program)
            if let overview = program.overview, !overview.isEmpty {
                Text(overview)
            }
            if program.isAiring(at: .now) {
                Button("Watch Live", systemImage: "play.fill", action: tune)
            }
            if scheduled || program.timerID?.isEmpty == false {
                Label("Recording Scheduled", systemImage: "checkmark.circle")
            } else if let end = program.end, end > .now {
                Button("Record", systemImage: "record.circle") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await client.record(program.id)
                            scheduled = true
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
                .disabled(saving)
            }
        }
        .navigationTitle(program.name)
        .alert("Recording", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }
}

private struct RecordingTimerRow: View {
    let client: LiveTVClient
    let timer: LiveTVItem
    @State private var confirmation = false
    @State private var cancelled = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        if !cancelled {
            Button(timer.name, systemImage: "calendar.badge.minus") { confirmation = true }
                .disabled(saving)
                .confirmationDialog("Cancel this recording?", isPresented: $confirmation, titleVisibility: .visible) {
                    Button("Cancel Recording", role: .destructive) {
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                try await client.cancel(timer.id)
                                cancelled = true
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                }
                .alert("Scheduled Recording", isPresented: Binding(
                    get: { error != nil }, set: { if !$0 { error = nil } }
                )) {
                    Button("OK", role: .cancel) { error = nil }
                } message: { Text(error ?? "") }
        }
    }
}
