import Foundation
import SwiftUI

struct LiveTVGuideWindow: Equatable {
    static let interval: TimeInterval = 30 * 60
    static let duration: TimeInterval = 3 * 60 * 60

    let start: Date
    var end: Date { start.addingTimeInterval(Self.duration) }

    init(start: Date) { self.start = start }

    init(containing date: Date, calendar: Calendar = .current) {
        let hour = calendar.dateInterval(of: .hour, for: date)?.start ?? date
        start = date.timeIntervalSince(hour) >= Self.interval ? hour.addingTimeInterval(Self.interval) : hour
    }

    func shifted(by windows: Int) -> Self {
        Self(start: start.addingTimeInterval(Double(windows) * Self.duration))
    }
}

struct LiveTVGuideCell: Identifiable {
    let start: Date
    let end: Date
    let program: LiveTVProgram?
    var id: Date { start }

    static func build(_ programs: [LiveTVProgram], channelID: String, in window: LiveTVGuideWindow) -> [Self] {
        let valid = programs.compactMap { program -> (LiveTVProgram, Date, Date)? in
            guard program.channelID == channelID, let start = program.start, let end = program.end,
                  start < end, end > window.start, start < window.end else { return nil }
            return (program, start, end)
        }.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.2 == rhs.2 ? lhs.0.id < rhs.0.id : lhs.2 < rhs.2
        }
        var cells: [Self] = []
        var cursor = window.start
        var seen = Set<String>()
        for (program, programStart, programEnd) in valid {
            let start = max(cursor, programStart)
            let end = min(window.end, programEnd)
            guard end > start, seen.insert(program.id).inserted else { continue }
            if cursor < start { cells.append(Self(start: cursor, end: start, program: nil)) }
            cells.append(Self(start: start, end: end, program: program))
            cursor = end
        }
        if cursor < window.end { cells.append(Self(start: cursor, end: window.end, program: nil)) }
        return cells
    }
}

struct LiveTVGuideProgramWatch {
    enum Action: Equatable {
        case watchLive, watchChannelLive

        var title: LocalizedStringResource {
            switch self {
            case .watchLive: LocalizedStringResource("Watch Live")
            case .watchChannelLive: LocalizedStringResource("Watch Channel Live")
            }
        }
    }

    enum Unavailable: LocalizedError, Equatable {
        case profile, channel

        var errorDescription: String? {
            switch self {
            case .profile: String(localized: "The active profile changed.")
            case .channel: String(localized: "This channel is no longer available.")
            }
        }
    }

    let channelID: String
    let authorized: @MainActor () -> Bool
    let tune: @MainActor (LiveTVItem) -> Void

    func action(for program: LiveTVProgram, at date: Date) -> Action? {
        guard !program.id.isEmpty, !channelID.isEmpty, program.channelID == channelID,
              let start = program.start, let end = program.end, start < end else { return nil }
        return start <= date && date < end ? .watchLive : .watchChannelLive
    }

    @MainActor
    func requireAuthorization() throws {
        try Task.checkCancellation()
        guard authorized() else { throw Unavailable.profile }
    }

    @MainActor
    func confirmedChannel(in channels: () async throws -> [LiveTVItem]) async throws -> LiveTVItem {
        try requireAuthorization()
        guard !channelID.isEmpty else { throw Unavailable.channel }
        let matching = try await channels().filter { $0.id == channelID }
        try requireAuthorization()
        guard matching.count == 1, let channel = matching.first else { throw Unavailable.channel }
        return channel
    }

    @MainActor
    func watch(_ program: LiveTVProgram, channels: () async throws -> [LiveTVItem]) async throws {
        try requireAuthorization()
        guard action(for: program, at: .now) != nil else { throw Unavailable.channel }
        try await watchChannel(in: channels)
    }

    @MainActor
    func watchChannel(in channels: () async throws -> [LiveTVItem]) async throws {
        let channel = try await confirmedChannel(in: channels)
        try requireAuthorization()
        tune(channel)
    }
}

enum LiveTVGuideFavoriteState: Equatable {
    case unknown
    case confirmed(Bool)
    case awaitingReadback(Bool)

    mutating func beginChange(to desired: Bool, current: Bool) -> Bool {
        guard case .confirmed = self else { return false }
        if current == desired {
            self = .confirmed(current)
            return false
        }
        self = .awaitingReadback(desired)
        return true
    }

    @discardableResult
    mutating func acceptReadback(_ current: Bool) -> Bool {
        if case .awaitingReadback(let desired) = self, current != desired { return false }
        self = .confirmed(current)
        return true
    }
}

struct LiveTVGuideFavoriteRow: View {
    private enum Operation: Hashable {
        case load, readback, set(Bool)
    }

    let client: LiveTVClient
    let scope: LiveTVGuideProgramWatch
    let onFavoriteChanged: (() -> Void)?

    @State private var favorite = LiveTVGuideFavoriteState.unknown
    @State private var operation: Operation? = .load
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch favorite {
            case .unknown:
                if operation != nil {
                    ProgressView("Loading Channel Favorite")
                } else {
                    refreshButton
                }
            case .confirmed(let isFavorite):
                Button { operation = .set(!isFavorite) } label: {
                    if isFavorite {
                        Label("Unfavorite Channel", systemImage: "heart.fill")
                    } else {
                        Label("Favorite Channel", systemImage: "heart")
                    }
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("playback.guide.favoriteChannel")
                .accessibilityValue(isFavorite ? "Favorite" : "Not a favorite")
            case .awaitingReadback:
                Text("Favorite change pending").foregroundStyle(.secondary)
                refreshButton
            }
        }
        .alert("Favorite Channel", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .task(id: operation) {
            guard let operation else { return }
            defer { self.operation = nil }
            do {
                switch operation {
                case .load: try await readFavorite(notify: false)
                case .readback: try await readFavorite(notify: true)
                case .set(let desired): try await setFavorite(desired)
                }
            } catch where Task.isCancelled {
                return
            } catch {
                if case .awaitingReadback = favorite { return }
                self.error = error.localizedDescription
            }
        }
    }

    private var refreshButton: some View {
        Button("Refresh Favorite Status", systemImage: "arrow.clockwise") { operation = .readback }
            .disabled(operation != nil)
            .accessibilityIdentifier("playback.guide.refreshFavorite")
    }

    private func readFavorite(notify: Bool) async throws {
        let channel = try await scope.confirmedChannel(in: client.channels)
        try scope.requireAuthorization()
        if favorite.acceptReadback(channel.isFavorite), notify { onFavoriteChanged?() }
    }

    private func setFavorite(_ desired: Bool) async throws {
        let channel = try await scope.confirmedChannel(in: client.channels)
        try scope.requireAuthorization()
        if favorite.beginChange(to: desired, current: channel.isFavorite) {
            try await client.setChannelFavorite(channel.id, enabled: desired)
            try await readFavorite(notify: true)
        } else if case .confirmed = favorite {
            onFavoriteChanged?()
        }
    }
}

struct LiveTVGuideView: View {
    let client: LiveTVClient
    var currentChannelID: String? = nil
    var authorizesChannelWatch: (() -> Bool)? = nil
    var recordingRevision = 0
    var lineupRevision = 0
    var onRecordingChanged: (() -> Void)? = nil
    var onFavoriteChanged: (() -> Void)? = nil
    let tune: (LiveTVItem) -> Void

    @State private var window = LiveTVGuideWindow(containing: .now)
    @State private var page: Page?
    @State private var error: String?
    @State private var guideChannels: [LiveTVItem]?
    @State private var loadedLineupRevision: Int?
    @State private var gapChannelID: String?
    @State private var gapError: String?
    @AppStorage(LiveTVChannelSortPreferences.storageKey) private var channelSortData = Data()

    private var channelSort: LiveTVChannelSort {
        LiveTVChannelSortPreferences(data: channelSortData).order(for: client.session.accountID)
    }

    private struct LoadIdentity: Hashable {
        let windowStart: Date
        let recordingRevision: Int
        let lineupRevision: Int
    }

    private struct Page {
        let window: LiveTVGuideWindow
        let channels: [LiveTVItem]
        let cells: [String: [LiveTVGuideCell]]
    }

    #if os(tvOS)
    private let labelWidth: CGFloat = 240
    private let columnWidth: CGFloat = 224
    private let rowHeight: CGFloat = 120
    #else
    private let labelWidth: CGFloat = 114
    private let columnWidth: CGFloat = 116
    private let rowHeight: CGFloat = 80
    #endif

    private var scheduleWidth: CGFloat { columnWidth * CGFloat(LiveTVGuideWindow.duration / LiveTVGuideWindow.interval) }

    var body: some View {
        VStack(spacing: 0) {
            PickerRow(window: $window)
            if let page, page.window == window {
                if page.channels.isEmpty {
                    ContentUnavailableView("No Live TV Channels", systemImage: "tv")
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            timelineHeader(window: page.window)
                            ForEach(channelSort.ordered(page.channels)) { channel in
                                channelRow(channel, cells: page.cells[channel.id] ?? [])
                            }
                        }
                        .overlay(alignment: .topLeading) { nowLine(in: page.window) }
                        .padding(.horizontal)
                        .padding(.bottom)
                    }
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Guide Unavailable", systemImage: "tv")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await load(window, refreshChannels: true) } }
                }
            } else {
                Spacer()
                ProgressView("Loading Guide")
                Spacer()
            }
        }
        .navigationTitle("Program Guide")
        .toolbar {
            ToolbarItem {
                Menu("Sort Channels", systemImage: "arrow.up.arrow.down") {
                    ForEach(LiveTVChannelSort.allCases) { order in
                        Button {
                            var preferences = LiveTVChannelSortPreferences(data: channelSortData)
                            preferences.set(order, for: client.session.accountID)
                            channelSortData = preferences.data
                        } label: {
                            if channelSort == order {
                                Label { Text(order.title) } icon: { Image(systemName: "checkmark") }
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("liveGuide.sort")
            }
        }
        .task(id: LoadIdentity(windowStart: window.start, recordingRevision: recordingRevision,
                               lineupRevision: lineupRevision)) {
            await load(window, refreshChannels: loadedLineupRevision != lineupRevision)
        }
        .task(id: gapChannelID) {
            guard let selected = gapChannelID, let authorizesChannelWatch else { return }
            defer { gapChannelID = nil }
            let action = LiveTVGuideProgramWatch(channelID: selected, authorized: authorizesChannelWatch, tune: tune)
            do {
                try await action.watchChannel(in: client.channels)
            } catch where Task.isCancelled {
                return
            } catch {
                gapError = error.localizedDescription
            }
        }
        .alert("Live TV Channel", isPresented: Binding(
            get: { gapError != nil }, set: { if !$0 { gapError = nil } }
        )) {
            Button("OK", role: .cancel) { gapError = nil }
        } message: { Text(gapError ?? "") }
    }

    private func timelineHeader(window: LiveTVGuideWindow) -> some View {
        HStack(spacing: 0) {
            Text("Channel")
                .font(.headline)
                .frame(width: labelWidth, alignment: .leading)
            ForEach(0..<6) { offset in
                Text(window.start.addingTimeInterval(Double(offset) * LiveTVGuideWindow.interval),
                     format: .dateTime.hour().minute())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: columnWidth, alignment: .leading)
            }
        }
        .frame(height: 42)
    }

    private func channelRow(_ channel: LiveTVItem, cells: [LiveTVGuideCell]) -> some View {
        HStack(spacing: 0) {
            Button { tune(channel) } label: {
                Text(channel.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .accessibilityHint("Watch live")
            .accessibilityIdentifier("liveGuide.channel." + channel.id)
            .accessibilityAddTraits(currentChannelID == channel.id ? .isSelected : [])
            .frame(width: labelWidth, height: rowHeight)
            .padding(.trailing, 4)
            .frame(width: labelWidth)
            ForEach(cells) { cell in
                let width = CGFloat(cell.end.timeIntervalSince(cell.start) / LiveTVGuideWindow.interval) * columnWidth
                Group {
                    if let program = cell.program {
                        NavigationLink {
                            LiveTVProgramView(client: client, program: program, tune: { tune(channel) },
                                              requiresFreshSchedule: currentChannelID != nil,
                                              guideWatch: authorizesChannelWatch.map {
                                                  LiveTVGuideProgramWatch(channelID: channel.id, authorized: $0, tune: tune)
                                              }, onGuideRecordingChanged: onRecordingChanged,
                                              onGuideFavoriteChanged: onFavoriteChanged)
                        } label: {
                            Text(program.title)
                                .font(.footnote.weight(.medium))
                                .lineLimit(2)
                                .padding(5)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(program.title), \(channel.name)")
                        .accessibilityValue(Text(cell.start..<cell.end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened)))
                        .background(.fill.secondary)
                    } else {
                        gapCell(cell, channel: channel, width: width)
                            .background(.fill.quaternary)
                    }
                }
                .frame(width: width, height: rowHeight - 4)
                .clipShape(.rect(cornerRadius: 7))
                .padding(.trailing, 2)
                .frame(width: width)
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    @ViewBuilder
    private func gapCell(_ cell: LiveTVGuideCell, channel: LiveTVItem, width: CGFloat) -> some View {
        let label = Color.clear.overlay(alignment: .leading) {
            if width > 58 { Text("No Program").font(.caption).foregroundStyle(.secondary).padding(5) }
        }
        if authorizesChannelWatch != nil, !channel.id.isEmpty {
            Button { gapChannelID = channel.id } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(gapChannelID != nil)
            .accessibilityLabel(Text(channel.label))
            .accessibilityValue(Text("No Program"))
            .accessibilityHint("Watch Channel Live")
            .accessibilityIdentifier("liveGuide.gap.\(channel.id).\(cell.start.timeIntervalSince1970)")
        } else {
            label
        }
    }

    private func nowLine(in window: LiveTVGuideWindow) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(window.start)
            if elapsed >= 0, timeline.date < window.end {
                Rectangle()
                    .fill(.tint)
                    .frame(width: 2)
                    .offset(x: labelWidth + CGFloat(elapsed / LiveTVGuideWindow.duration) * scheduleWidth)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func load(_ requested: LiveTVGuideWindow, refreshChannels: Bool = false) async {
        error = nil
        do {
            let channels: [LiveTVItem]
            if let guideChannels, !refreshChannels {
                channels = guideChannels
            } else {
                channels = try await client.channels()
            }
            let programs = try await client.guide(channelIDs: channels.map(\.id), in: requested)
            try Task.checkCancellation()
            guard window == requested else { return }
            let byChannel = Dictionary(grouping: programs) { $0.channelID ?? "" }
            guideChannels = channels
            loadedLineupRevision = lineupRevision
            page = Page(window: requested, channels: channels, cells: Dictionary(channels.map { channel in
                (channel.id, LiveTVGuideCell.build(byChannel[channel.id] ?? [], channelID: channel.id, in: requested))
            }, uniquingKeysWith: { first, _ in first }))
        } catch where Task.isCancelled {
        } catch {
            if window == requested { self.error = error.localizedDescription }
        }
    }
}

private struct PickerRow: View {
    @Binding var window: LiveTVGuideWindow

    var body: some View {
        HStack {
            Button("Earlier", systemImage: "chevron.left") { window = window.shifted(by: -1) }
                .labelStyle(.iconOnly)
            Text(window.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .font(.headline)
                .frame(maxWidth: .infinity)
            Button("Now") { window = LiveTVGuideWindow(containing: .now) }
            Button("Later", systemImage: "chevron.right") { window = window.shifted(by: 1) }
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .padding()
    }
}
