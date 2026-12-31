import Foundation
import Observation
import SwiftUI
#if os(tvOS)
import UIKit
#endif

struct LiveTVGuideWindow: Hashable {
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

struct LiveTVGuideProgramPage {
    static let batchSize = 50
    static let prefetchRows = 12

    struct Identity: Hashable {
        let accountID: String
        let window: LiveTVGuideWindow
        let recordingRevision: Int
        let lineupRevision: Int
    }

    struct Batch: Hashable {
        let identity: Identity
        let pageID: UUID
        let channelIDs: [String]
    }

    private(set) var identity: Identity
    private(set) var channels: [LiveTVItem]
    let id = UUID()
    private let authorizedIDs: Set<String>
    private(set) var cells: [String: [LiveTVGuideCell]] = [:]

    init(identity: Identity, channels: [LiveTVItem]) {
        self.identity = identity
        var channelIDs = Set<String>()
        self.channels = channels.filter { !$0.id.isEmpty && channelIDs.insert($0.id).inserted }
        authorizedIDs = channelIDs
    }

    var window: LiveTVGuideWindow { identity.window }
    var isComplete: Bool { cells.count == authorizedIDs.count }

    func favoriteChannelIDs(orderedBy sort: LiveTVChannelSort) -> [String] {
        sort.ordered(channels.filter(\.isFavorite)).map(\.id)
    }

    mutating func confirmFavorite(_ channel: LiveTVItem, lineupRevision: Int) -> Bool {
        guard let index = channels.firstIndex(where: { $0.id == channel.id }), channel.userData?.isFavorite != nil else {
            return false
        }
        channels[index].userData = channel.userData
        identity = Identity(accountID: identity.accountID, window: identity.window,
                            recordingRevision: identity.recordingRevision, lineupRevision: lineupRevision)
        return true
    }

    func nextBatch(in orderedIDs: [String], limit: Int? = nil) -> Batch? {
        var seen = Set<String>()
        let toLoad = orderedIDs.filter { authorizedIDs.contains($0) && cells[$0] == nil && seen.insert($0).inserted }
        let ids = Array(toLoad.prefix(limit ?? toLoad.count))
        guard !ids.isEmpty else { return nil }
        return Batch(identity: identity, pageID: id, channelIDs: ids)
    }

    mutating func merge(_ programs: [LiveTVProgram], from batch: Batch) -> Bool {
        guard batch.pageID == id, batch.identity == identity,
              batch.channelIDs.allSatisfy({ authorizedIDs.contains($0) && cells[$0] == nil }) else { return false }
        let byChannel = Dictionary(grouping: programs) { $0.channelID ?? "" }
        for channelID in batch.channelIDs {
            cells[channelID] = LiveTVGuideCell.build(byChannel[channelID] ?? [], channelID: channelID, in: window)
        }
        return true
    }
}

enum LiveTVGuideServerCategory: String, CaseIterable {
    case movies = "IsMovie"
    case series = "IsSeries"
    case sports = "IsSports"
    case news = "IsNews"
    case kids = "IsKids"

    var filter: LiveTVGuideFilter {
        switch self {
        case .movies: .movies
        case .series: .series
        case .sports: .sports
        case .news: .news
        case .kids: .kids
        }
    }
}

struct LiveTVGuideCategoryPage {
    private static let serverBatchSize = 200
    static let matchesPerPage = 24

    struct Identity: Hashable {
        let guide: LiveTVGuideProgramPage.Identity
        let sort: LiveTVChannelSort
        let filter: LiveTVGuideFilter
    }

    struct Batch: Hashable {
        let identity: Identity
        let pageID: UUID
        let channelIDs: [String]
    }

    enum QueryFailure: Error { case unsupportedFilter }

    let identity: Identity
    let id = UUID()
    let orderedChannelIDs: [String]
    private(set) var matchingChannelIDs = Set<String>()
    private var scanned = 0

    var hasScanned: Bool { scanned > 0 || orderedChannelIDs.isEmpty }

    var nextBatch: Batch? {
        let limit = identity.filter.serverCategory == nil ? LiveTVGuideProgramPage.batchSize : Self.serverBatchSize
        let ids = Array(orderedChannelIDs.dropFirst(scanned).prefix(limit))
        guard !ids.isEmpty else { return nil }
        return Batch(identity: identity, pageID: id, channelIDs: ids)
    }

    init(identity: Identity, orderedChannelIDs: [String]) {
        self.identity = identity
        var seen = Set<String>()
        self.orderedChannelIDs = orderedChannelIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    mutating func merge(_ programs: [LiveTVProgram], from batch: Batch) -> Bool {
        guard nextBatch == batch else { return false }
        let requested = Set(batch.channelIDs)
        let window = identity.guide.window
        for program in programs where identity.filter.includes(program) && !program.id.isEmpty {
            guard let channelID = program.channelID, requested.contains(channelID),
                  let start = program.start, let end = program.end,
                  start < end, start < window.end, end > window.start else { continue }
            matchingChannelIDs.insert(channelID)
        }
        scanned += batch.channelIDs.count
        return true
    }

    static func permitsOrdinaryFallback(for error: Error) -> Bool {
        guard case .http(let status)? = error as? MediaServerError else { return false }
        return [400, 404, 405, 501].contains(status)
    }
}

enum LiveTVGuideFilter: String, Hashable {
    case all, movies, series, sports, news, kids, premiere, favorites

    static func available(for provider: ServerKind) -> [Self] {
        switch provider {
        case .jellyfin, .emby: [.all, .movies, .series, .sports, .news, .kids, .premiere, .favorites]
        case .plex: [.all, .movies, .series, .premiere, .favorites]
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .all: LocalizedStringResource("All")
        case .movies: LocalizedStringResource("Movies")
        case .series: LocalizedStringResource("Series")
        case .sports: LocalizedStringResource("Sports")
        case .news: LocalizedStringResource("News")
        case .kids: LocalizedStringResource("Kids")
        case .premiere: LocalizedStringResource("Premiere")
        case .favorites: LocalizedStringResource("Favorites")
        }
    }

    var filtersPrograms: Bool { self != .all && self != .favorites }

    var serverCategory: LiveTVGuideServerCategory? {
        LiveTVGuideServerCategory.allCases.first { $0.filter == self }
    }

    func includes(_ program: LiveTVProgram) -> Bool {
        switch self {
        case .movies: program.isMovie == true
        case .series: program.isSeries == true
        case .sports: program.isSports == true
        case .news: program.isNews == true
        case .kids: program.isKids == true
        case .premiere: program.isPremiere == true
        case .all, .favorites: true
        }
    }
}

struct LiveTVGuideDateSelection: Identifiable {
    let id = UUID()
    let allowedDays: ClosedRange<Date>
    let initialDay: Date
    private let hour: Int
    private let calendar: Calendar

    init(window: LiveTVGuideWindow, now: Date, calendar: Calendar) {
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        let earliest = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -7, to: today) ?? today)
        let latest = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 14, to: today) ?? today)
        allowedDays = earliest...latest
        initialDay = min(latest, max(earliest, calendar.startOfDay(for: window.start)))
        hour = calendar.component(.hour, from: window.start)
    }

    var days: [Date] {
        let count = calendar.dateComponents([.day], from: allowedDays.lowerBound, to: allowedDays.upperBound).day ?? 0
        return (0...count)
            .compactMap { calendar.date(byAdding: .day, value: $0, to: allowedDays.lowerBound) }
            .map { calendar.startOfDay(for: $0) }
    }

    func window(on selectedDay: Date) -> LiveTVGuideWindow? {
        let day = calendar.startOfDay(for: selectedDay)
        guard allowedDays.contains(day),
              let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day,
                                        matchingPolicy: .nextTime, repeatedTimePolicy: .first),
              calendar.isDate(start, inSameDayAs: day) else { return nil }
        return LiveTVGuideWindow(start: start)
    }
}

private struct LiveTVGuideCalendarSheet: View {
    let selection: LiveTVGuideDateSelection
    let select: (LiveTVGuideWindow) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var day: Date
    #if os(tvOS)
    @FocusState private var focusedDay: Date?
    @FocusState private var confirmationFocused: Bool
    #endif

    init(selection: LiveTVGuideDateSelection, select: @escaping (LiveTVGuideWindow) -> Void) {
        self.selection = selection
        self.select = select
        _day = State(initialValue: selection.initialDay)
    }

    var body: some View {
        NavigationStack {
            #if os(iOS)
            ScrollView {
                DatePicker("Calendar", selection: $day, in: selection.allowedDays, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .frame(maxWidth: 520)
                    .padding()
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancelButton }
                ToolbarItem(placement: .confirmationAction) { doneButton }
            }
            #elseif os(tvOS)
            VStack {
                ScrollView { dateButtons }
                HStack {
                    cancelButton
                    doneButton.focused($confirmationFocused)
                }
                .buttonStyle(.bordered)
                .padding(.bottom)
            }
            .navigationTitle("Calendar")
            .defaultFocus($focusedDay, selection.initialDay)
            #endif
        }
        #if os(tvOS)
        .frame(idealWidth: 1120, idealHeight: 820)
        .presentationSizing(.fitted)
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { dismiss() }
            .accessibilityIdentifier("liveGuide.date.cancel")
    }

    private var doneButton: some View {
        Button("Done") {
            if let window = selection.window(on: day) { select(window) }
            dismiss()
        }
        .accessibilityIdentifier("liveGuide.date.done")
    }

    #if os(tvOS)
    private var dateButtons: some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 88), spacing: 12), count: 7)
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(selection.days, id: \.self) { date in
                Button {
                    day = date
                    confirmationFocused = true
                } label: {
                    VStack(spacing: 2) {
                        Text(date, format: .dateTime.weekday(.abbreviated))
                            .font(.caption)
                        Text(date, format: .dateTime.day())
                            .font(.headline.monospacedDigit())
                        Text(date, format: .dateTime.month(.abbreviated))
                            .font(.caption)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .overlay(alignment: .topTrailing) {
                    if day == date {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .padding(8)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .focused($focusedDay, equals: date)
                .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .accessibilityIdentifier("liveGuide.date.day")
                .accessibilityAddTraits(day == date ? .isSelected : [])
            }
        }
        .frame(maxWidth: 1050)
        .padding()
        .frame(maxWidth: .infinity)
    }
    #endif
}

#if os(iOS)
enum LiveTVGuideLayout: String {
    case list, grid

    static let defaultValue: Self = .list

    static func allowsChoice(in size: CGSize, playerGuide: Bool) -> Bool {
        !playerGuide && size.width > 0 && size.width < size.height
    }

    var alternate: Self { self == .list ? .grid : .list }
    var symbol: String { self == .list ? "list.bullet" : "rectangle.split.3x3" }

    var title: Text {
        switch self {
        case .list: Text(verbatim: [String(localized: "Now"), String(localized: "Next")].formatted(.list(type: .and)))
        case .grid: Text("Guide Timeline")
        }
    }
}

struct LiveTVGuideLayoutPreferences {
    static let storageKey = "liveTVGuideLayoutByAccount"
    private var profiles: [String: String]

    init(data: Data = Data()) {
        profiles = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(profiles)) ?? Data() }

    func layout(for accountID: String) -> LiveTVGuideLayout {
        profiles[accountID].flatMap(LiveTVGuideLayout.init(rawValue:)) ?? .defaultValue
    }

    mutating func set(_ layout: LiveTVGuideLayout, for accountID: String) {
        profiles[accountID] = layout.rawValue
    }
}

struct LiveTVGuideNowNext {
    let current: LiveTVProgram?
    let next: LiveTVProgram?
    let progress: Double?
    let remainingMinutes: Int?

    init(cells: [LiveTVGuideCell], channelID: String, filter: LiveTVGuideFilter, at now: Date) {
        let programs = cells.compactMap(\.program).filter(filter.includes)
        let schedule = LiveTVOnNowSchedule(programs: programs, channelID: channelID, at: now)
        current = schedule.current
        next = schedule.next
        if let start = current?.start, let end = current?.end {
            progress = now.timeIntervalSince(start) / end.timeIntervalSince(start)
            let minutes = Int(end.timeIntervalSince(now) / 60)
            remainingMinutes = minutes > 0 ? minutes : nil
        } else {
            progress = nil
            remainingMinutes = nil
        }
    }
}

private struct LiveTVGuideNowNextCard: View {
    let channel: LiveTVItem
    let showing: LiveTVGuideNowNext
    let artworkURL: URL?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            LiveTVChannelLogo(url: artworkURL)
                .frame(width: 68)
            VStack(alignment: .leading, spacing: 6) {
                Text(channel.label)
                    .font(.headline)
                    .lineLimit(2)
                if let current = showing.current {
                    Text("On Now").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(current.title).font(.subheadline).lineLimit(2)
                    if let progress = showing.progress {
                        ProgressView(value: progress).accessibilityHidden(true)
                    }
                    if let remaining = showing.remainingMinutes {
                        LabeledContent("Remaining") {
                            Text(Duration.seconds(remaining * 60),
                                 format: .units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                if let next = showing.next, let start = next.start {
                    HStack(spacing: 6) {
                        Text("Next").fontWeight(.semibold)
                        Text(start, format: .dateTime.hour().minute())
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(next.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .contentShape(.rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

private struct LiveTVGuideFilterPicker: View {
    @Binding var selection: LiveTVGuideFilter
    let options: [LiveTVGuideFilter]
    let identifier: String
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .compact {
            menu
        } else {
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                menu
            }
        }
    }

    private var menu: some View {
        picker.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var picker: some View {
        Picker("Filter", selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(option.title).tag(option)
            }
        }
        .accessibilityIdentifier(identifier)
        .accessibilityValue(Text(selection.title))
    }
}
#endif

struct LiveTVGuideFocusDetails: Equatable {
    enum Target: Hashable {
        case channel(String)
        case cell(channelID: String, start: Date, programID: String?)

        var channelID: String {
            switch self {
            case .channel(let channelID), .cell(let channelID, _, _): channelID
            }
        }
    }

    struct Airing: Hashable {
        let programID: String
        let channelID: String
        let time: Range<Date>

        func matches(_ program: LiveTVProgram) -> Bool {
            program.id == programID && program.channelID == channelID
                && program.start == time.lowerBound && program.end == time.upperBound
        }
    }

    enum Recording: Equatable {
        case single, series
    }

    let title: String
    let channel: String
    let time: Range<Date>?
    let episode: String?
    let overview: String?
    let recording: Recording?
    let airing: Airing?

    init?(target: Target, channels: [LiveTVItem], cells: [LiveTVGuideCell], filter: LiveTVGuideFilter = .all, at now: Date) {
        guard !target.channelID.isEmpty else { return nil }
        let matchingChannels = channels.filter { $0.id == target.channelID }
        guard matchingChannels.count == 1, let channel = matchingChannels.first else { return nil }

        func visibleProgram(in cell: LiveTVGuideCell) -> LiveTVProgram? {
            guard let program = cell.program, filter.includes(program) else { return nil }
            return program
        }

        let program: LiveTVProgram?
        switch target {
        case .channel:
            program = cells.first { $0.start <= now && now < $0.end }.flatMap(visibleProgram)
        case .cell(_, let start, let programID):
            let matchingCells = cells.filter { $0.start == start && visibleProgram(in: $0)?.id == programID }
            guard matchingCells.count == 1, let cell = matchingCells.first else { return nil }
            program = visibleProgram(in: cell)
        }

        title = program?.name ?? channel.name
        self.channel = channel.label
        if let program {
            guard program.channelID == channel.id, !program.id.isEmpty,
                  let start = program.start, let end = program.end, start < end else { return nil }
            time = start..<end
            airing = Airing(programID: program.id, channelID: channel.id, time: start..<end)
            episode = program.episodeLine.isEmpty ? nil : program.episodeLine
            overview = program.overview?.isEmpty == false ? program.overview : nil
            if program.seriesTimerID?.isEmpty == false {
                recording = .series
            } else {
                recording = program.timerID?.isEmpty == false ? .single : nil
            }
        } else {
            time = nil
            airing = nil
            episode = nil
            overview = nil
            recording = nil
        }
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
        try await watch(program, channel: { try await confirmedChannel(in: channels) })
    }

    @MainActor
    func watch(_ program: LiveTVProgram, channel read: () async throws -> LiveTVItem) async throws {
        try requireAuthorization()
        guard action(for: program, at: .now) != nil else { throw Unavailable.channel }
        let channel = try await read()
        try requireAuthorization()
        guard channel.id == channelID else { throw Unavailable.channel }
        tune(channel)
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

@MainActor @Observable
final class LiveTVChannelFavoriteCoordinator {
    enum Operation: Hashable {
        case load, readback, set(Bool)
    }

    private(set) var favorite = LiveTVGuideFavoriteState.unknown
    private(set) var operation: Operation? = .load
    var error: String?

    func select() {
        guard operation == nil else { return }
        if case .confirmed(let isFavorite) = favorite {
            operation = .set(!isFavorite)
        } else {
            operation = .readback
        }
    }

    func refresh() {
        guard operation == nil else { return }
        operation = .readback
    }

    func perform(_ operation: Operation, client: LiveTVClient, scope: LiveTVGuideProgramWatch) async -> Bool {
        let updated = await perform(operation, read: {
            let channel = try await scope.confirmedChannel {
                try await client.channels(cachePolicy: .reloadIgnoringLocalCacheData)
            }
            try scope.requireAuthorization()
            return channel
        }, write: { channel, desired in
            try await client.setChannelFavorite(channel.id, enabled: desired)
        })
        return updated != nil
    }

    func perform(_ operation: Operation, client: LiveTVClient, scope: LiveTVStandaloneGuideRecordingScope) async -> LiveTVItem? {
        await perform(operation, read: {
            try await client.standaloneGuideFavoriteChannel(in: scope)
        }, write: { _, desired in
            try await client.setStandaloneGuideChannelFavorite(in: scope, enabled: desired)
        })
    }

    private func perform(_ operation: Operation, read: () async throws -> LiveTVItem,
                         write: (LiveTVItem, Bool) async throws -> Void) async -> LiveTVItem? {
        guard self.operation == operation else { return nil }
        defer { self.operation = nil }
        do {
            if case .set(let desired) = operation {
                let channel = try await read()
                guard favorite.beginChange(to: desired, current: channel.isFavorite) else {
                    if case .confirmed = favorite { return channel }
                    return nil
                }
                try await write(channel, desired)
            }
            let channel = try await read()
            let confirmed = favorite.acceptReadback(channel.isFavorite)
            return operation != .load && confirmed ? channel : nil
        } catch where Task.isCancelled {
            return nil
        } catch {
            if case .awaitingReadback = favorite { return nil }
            self.error = error.localizedDescription
            return nil
        }
    }
}

struct LiveTVGuideFavoriteRow: View {
    enum Source {
        case player(LiveTVGuideProgramWatch, (() -> Void)?)
        case standalone(LiveTVStandaloneGuideRecordingScope, ((LiveTVItem) -> Void)?)

        var identifierPrefix: String {
            switch self {
            case .player: "playback.guide."
            case .standalone: "liveGuide.standalone."
            }
        }
    }

    let client: LiveTVClient
    let source: Source

    @State private var coordinator = LiveTVChannelFavoriteCoordinator()

    private var keepsButtonFocusableDuringWrite: Bool {
        #if os(tvOS)
        if case .standalone = source { return true }
        #endif
        return false
    }

    private var displayedFavorite: Bool? {
        if case .confirmed(let current) = coordinator.favorite { return current }
        // Keep the confirmed label and focus target until the requested change has a readback.
        if keepsButtonFocusableDuringWrite, case .set? = coordinator.operation,
           case .awaitingReadback(let requested) = coordinator.favorite { return !requested }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let isFavorite = displayedFavorite {
                Button(action: coordinator.select) {
                    if isFavorite {
                        Label("Unfavorite Channel", systemImage: "heart.fill")
                    } else {
                        Label("Favorite Channel", systemImage: "heart")
                    }
                }
                .disabled(coordinator.operation != nil && !keepsButtonFocusableDuringWrite)
                .accessibilityIdentifier(source.identifierPrefix + "favoriteChannel")
                .accessibilityValue(isFavorite ? "Favorite" : "Not a favorite")
            } else if case .awaitingReadback = coordinator.favorite {
                Text("Favorite change pending").foregroundStyle(.secondary)
                refreshButton
            } else if coordinator.operation != nil {
                ProgressView("Loading Channel Favorite")
            } else {
                refreshButton
            }
        }
        .alert("Favorite Channel", isPresented: Binding(
            get: { coordinator.error != nil }, set: { if !$0 { coordinator.error = nil } }
        )) {
            Button("OK", role: .cancel) { coordinator.error = nil }
        } message: { Text(coordinator.error ?? "") }
        .task(id: coordinator.operation) {
            guard let operation = coordinator.operation else { return }
            switch source {
            case .player(let scope, let onChange):
                if await coordinator.perform(operation, client: client, scope: scope) {
                    onChange?()
                }
            case .standalone(let scope, let onChange):
                if let channel = await coordinator.perform(operation, client: client, scope: scope),
                   !Task.isCancelled, scope.authorized() {
                    onChange?(channel)
                }
            }
        }
    }

    private var refreshButton: some View {
        Button("Refresh Favorite Status", systemImage: "arrow.clockwise", action: coordinator.refresh)
            .disabled(coordinator.operation != nil)
            .accessibilityIdentifier(source.identifierPrefix + "refreshFavorite")
    }
}

#if os(tvOS)
struct LiveTVGuidePlaybackReturn: Equatable {
    let scope: HomeLiveTV.Scope
    let entryChannelID: String
    let channelID: String
}

struct LiveTVGuideLastTunedChannel {
    static let storageKey = "liveTVGuideLastTunedChannelByAccount"
    private var channels: [String: String]

    init(data: Data) {
        channels = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(channels)) ?? Data() }

    func channel(for session: ServerSession) -> String? {
        channels[session.accountID]
    }

    mutating func record(_ channelID: String, for session: ServerSession) -> Bool {
        guard !channelID.isEmpty, channel(for: session) != channelID else { return false }
        channels[session.accountID] = channelID
        return true
    }
}
#endif

struct LiveTVGuideView: View {
    let client: LiveTVClient
    var currentChannelID: String? = nil
    var authorizesChannelWatch: (() -> Bool)? = nil
    var authorizesFilteredChannelWatch: (() -> Bool)? = nil
    var recordingRevision = 0
    var lineupRevision = 0
    var onRecordingChanged: (() -> Void)? = nil
    var onFavoriteChanged: (() -> Void)? = nil
    var playRecording: ((LiveTVItem, Int64) -> Void)? = nil
    var watchRecordingInPlayer: LiveTVGuideRecordingWatch? = nil
    #if os(tvOS)
    var liveChannelRetired = false
    var onFocusedDetailsChanged: ((LiveTVGuideFocusDetails?) -> Void)? = nil
    @FocusState private var focusedTarget: LiveTVGuideFocusDetails.Target?
    @State private var positionedPlaybackChannelID: String?
    @Namespace private var playbackGuideScheduleFocus
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @Environment(\.tvGuidePlaybackReturn) private var tvGuidePlaybackReturn
    @State private var standalonePlaybackEntryChannelID: String?
    @State private var standaloneReturnFocusChannelID: String?
    @AppStorage(LiveTVGuideLastTunedChannel.storageKey) private var lastTunedChannelData = Data()
    @State private var resolvedStandaloneEntryFocus = false
    @State private var standaloneProgram: StandaloneProgramSelection?
    @State private var pendingFavoriteRemoval: StandaloneFavoriteRemoval?
    @State private var restoresFavoritesFilterOnReturn = false
    @FocusState private var focusedGuideFilter: LiveTVGuideFilter?

    private struct StandaloneFavoriteRemoval {
        let channel: LiveTVItem
        let accountID: String
        let window: LiveTVGuideWindow
    }

    private struct StandaloneProgramSelection {
        let channel: LiveTVItem
        let program: LiveTVProgram
        let start: Date
        let window: LiveTVGuideWindow
        let filter: LiveTVGuideFilter
    }
    #endif
    let tune: (LiveTVItem) -> Void

    @State private var standaloneRecordingRevision = 0
    @State private var window = LiveTVGuideWindow(containing: .now)
    @State private var page: LiveTVGuideProgramPage?
    @State private var error: String?
    @State private var guideChannels: [LiveTVItem]?
    @State private var loadedLineupRevision: Int?
    @State private var standaloneFavoriteRevision = 0
    @State private var loadingPage: UUID?
    @State private var nextBatch: LiveTVGuideProgramPage.Batch?
    @State private var categoryPage: LiveTVGuideCategoryPage?
    @State private var nextCategoryBatch: LiveTVGuideCategoryPage.Batch?
    @State private var unsupportedCategoryScopes: [LiveTVGuideServerCategory: LiveTVGuideProgramPage.Identity] = [:]
    @State private var continuationError: String?
    @State private var filter = LiveTVGuideFilter.all
    @State private var channelWatch: ChannelWatch?
    @State private var watchError: String?
    @AppStorage(LiveTVChannelSortPreferences.storageKey) private var channelSortData = Data()
    @Environment(\.calendar) private var calendar
    @State private var dateSelection: LiveTVGuideDateSelection?
    #if os(tvOS)
    @FocusState private var calendarFocused: Bool
    @FocusState private var recordingsFocused: Bool
    @Environment(\.resetFocus) private var resetGuideFocus
    @Namespace private var recordingsShortcutFocus
    @State private var showsGuideRecordings = false
    @State private var restoresRecordingShortcutOnReturn = false
    #endif
    #if os(iOS)
    @AppStorage(LiveTVGuideLayoutPreferences.storageKey) private var guideLayoutData = Data()
    @ScaledMetric(relativeTo: .subheadline) private var scaledTabletTimelineText: CGFloat = 1
    @State private var standaloneGridPosition = ScrollPosition()
    @State private var standaloneGridOffset = CGPoint.zero
    @State private var tabletGuideProgram: TabletGuideSelection?
    @State private var tabletGuideShowsDetails = false

    private struct TabletGuideSelection {
        let channel: LiveTVItem
        let program: LiveTVProgram
        let target: LiveTVGuideFocusDetails.Target
        let scope: TabletGuideScope
    }

    private struct TabletGuideScope: Equatable {
        let accountID: String
        let window: LiveTVGuideWindow
        let filter: LiveTVGuideFilter
    }

    private var tabletGuideScope: TabletGuideScope {
        .init(accountID: client.session.accountID, window: window, filter: filter)
    }

    private var supportsStandaloneTabletGuide: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && client.session.kind == .jellyfin
            && currentChannelID == nil && authorizesChannelWatch == nil && authorizesFilteredChannelWatch?() == true
    }

    private var guideLayout: LiveTVGuideLayout {
        LiveTVGuideLayoutPreferences(data: guideLayoutData).layout(for: client.session.accountID)
    }
    #endif

    private var openCalendar: (() -> Void)? {
        guard currentChannelID == nil, let authorized = filteredChannelAuthorization, authorized() else { return nil }
        #if os(tvOS)
        guard client.session.kind == .jellyfin else { return nil }
        #endif
        return {
            guard authorized() else { return }
            dateSelection = LiveTVGuideDateSelection(window: window, now: .now, calendar: calendar)
        }
    }

    #if os(tvOS)
    private var canOpenRecordings: Bool {
        client.session.kind == .jellyfin && (currentChannelID != nil || playRecording != nil)
            && filteredChannelAuthorization?() == true
    }

    private var openRecordings: (() -> Void)? {
        guard canOpenRecordings else { return nil }
        return {
            guard canOpenRecordings else { return }
            restoresRecordingShortcutOnReturn = currentChannelID != nil
            showsGuideRecordings = true
        }
    }

    private var prefersRecordingShortcutOnReturn: Bool {
        liveChannelRetired && restoresRecordingShortcutOnReturn && canOpenRecordings
    }
    #endif

    private var channelSort: LiveTVChannelSort {
        LiveTVChannelSortPreferences(data: channelSortData).order(for: client.session.accountID)
    }

    private enum ProgramRead: Hashable {
        case all(LiveTVChannelSort)
        case favorites(LiveTVChannelSort)
        case category(LiveTVGuideFilter, LiveTVChannelSort)
        case complete

        var firstPageSort: LiveTVChannelSort? {
            if case .all(let sort) = self { return sort }
            return nil
        }

        var batchLimit: Int? {
            if case .favorites = self { return LiveTVGuideProgramPage.batchSize }
            return nil
        }

        func channelIDs(in page: LiveTVGuideProgramPage) -> [String] {
            switch self {
            case .all(let sort) where page.channels.count > LiveTVGuideProgramPage.batchSize:
                sort.ordered(page.channels).prefix(LiveTVGuideProgramPage.batchSize).map(\.id)
            case .favorites(let sort):
                page.favoriteChannelIDs(orderedBy: sort)
            case .all, .category, .complete:
                page.channels.map(\.id)
            }
        }
    }

    private struct LoadIdentity: Hashable {
        let page: LiveTVGuideProgramPage.Identity
        let read: ProgramRead
    }

    private var currentLineupRevision: Int { lineupRevision + standaloneFavoriteRevision }

    private var loadIdentity: LoadIdentity {
        let identity = LiveTVGuideProgramPage.Identity(accountID: client.session.accountID, window: window,
                                                       recordingRevision: recordingRevision + standaloneRecordingRevision,
                                                       lineupRevision: currentLineupRevision)
        if currentChannelID == nil, filteredChannelAuthorization != nil {
            if filter == .all { return LoadIdentity(page: identity, read: .all(channelSort)) }
            if filter == .favorites { return LoadIdentity(page: identity, read: .favorites(channelSort)) }
            #if os(iOS)
            if client.supportsGuideCategories, filter == .premiere {
                return LoadIdentity(page: identity, read: .category(filter, channelSort))
            }
            if client.supportsGuideCategories, let category = filter.serverCategory,
               unsupportedCategoryScopes[category] != identity {
                return LoadIdentity(page: identity, read: .category(filter, channelSort))
            }
            #elseif os(tvOS)
            if filter == .premiere, tvGuideFilterOptions.contains(.premiere) {
                return LoadIdentity(page: identity, read: .category(filter, channelSort))
            }
            if tvGuideFilterOptions.contains(filter), let category = filter.serverCategory,
               unsupportedCategoryScopes[category] != identity {
                return LoadIdentity(page: identity, read: .category(filter, channelSort))
            }
            #endif
        }
        return LoadIdentity(page: identity, read: .complete)
    }

    private struct ChannelWatch: Equatable {
        let channelID: String
        var refreshIfUnavailable = false
    }

    private var filteredChannelAuthorization: (() -> Bool)? {
        authorizesChannelWatch ?? authorizesFilteredChannelWatch
    }

    private var allowsGuideRead: Bool { filteredChannelAuthorization?() != false }

    private var revalidatesFavoriteChannel: Bool {
        #if os(tvOS)
        filteredChannelAuthorization != nil
        #else
        authorizesChannelWatch != nil
        #endif
    }

    private var visiblePage: LiveTVGuideProgramPage? {
        guard let page, page.window == window else { return nil }
        if filter == .all {
            return page.isComplete || error == nil ? page : nil
        }
        guard loadedLineupRevision == currentLineupRevision else { return nil }
        if case .favorites(let sort) = loadIdentity.read {
            return page.favoriteChannelIDs(orderedBy: sort).allSatisfy { page.cells[$0] != nil } ? page : nil
        }
        if let categoryPage = currentCategoryPage(for: page) {
            return categoryPage.matchingChannelIDs.allSatisfy { page.cells[$0] != nil } ? page : nil
        }
        return page.isComplete ? page : nil
    }

    #if os(iOS)
    private var timelineTextScale: CGFloat { supportsStandaloneTabletGuide ? max(1, scaledTabletTimelineText) : 1 }
    private var labelWidth: CGFloat { min(220, 114 * timelineTextScale) }
    private var columnWidth: CGFloat { 116 * timelineTextScale }
    private var rowHeight: CGFloat { 80 * timelineTextScale }
    private var timeHeaderHeight: CGFloat { 42 * timelineTextScale }
    #elseif os(tvOS)
    private let labelWidth: CGFloat = 240
    private let columnWidth: CGFloat = 224
    private let rowHeight: CGFloat = 120
    private let timeHeaderHeight: CGFloat = 42
    #else
    private let labelWidth: CGFloat = 114
    private let columnWidth: CGFloat = 116
    private let rowHeight: CGFloat = 80
    private let timeHeaderHeight: CGFloat = 42
    #endif

    private var scheduleWidth: CGFloat { columnWidth * CGFloat(LiveTVGuideWindow.duration / LiveTVGuideWindow.interval) }

    var body: some View {
        Group {
            #if os(iOS)
            if currentChannelID == nil, filteredChannelAuthorization != nil {
                GeometryReader { geometry in
                    guideContents(offersLayout: LiveTVGuideLayout.allowsChoice(in: geometry.size, playerGuide: false),
                                  showsTabletPreview: supportsStandaloneTabletGuide && geometry.size.width >= 700
                                    && geometry.size.width >= geometry.size.height)
                }
            } else {
                guideContents()
            }
            #else
            guideContents()
                #if os(tvOS)
                .defaultFocus($recordingsFocused, prefersRecordingShortcutOnReturn, priority: .userInitiated)
                .focusScope(recordingsShortcutFocus)
                .onAppear(perform: restoreFavoritesFilterFocus)
                #endif
            #endif
        }
        .navigationTitle("Program Guide")
        .toolbar {
            ToolbarItem {
                #if os(tvOS)
                LiveTVGuideTVSortMenu(selection: channelSort, select: changeChannelSort)
                    .fixedSize(horizontal: true, vertical: false)
                #else
                Menu("Sort Channels", systemImage: "arrow.up.arrow.down") {
                    ForEach(LiveTVChannelSort.allCases) { order in
                        Button { changeChannelSort(order) } label: {
                            if channelSort == order {
                                Label { Text(order.title) } icon: { Image(systemName: "checkmark") }
                            } else {
                                Text(order.title)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("liveGuide.sort")
                #endif
            }
        }
        .task(id: loadIdentity) {
            await load(window, refreshChannels: loadedLineupRevision != currentLineupRevision)
        }
        .task(id: nextBatch) { await loadNextBatch(nextBatch) }
        .task(id: nextCategoryBatch) { await loadNextCategoryBatch(nextCategoryBatch) }
        .task(id: channelWatch) {
            guard let selection = channelWatch, let authorized = filteredChannelAuthorization else { return }
            defer { channelWatch = nil }
            let action = LiveTVGuideProgramWatch(channelID: selection.channelID, authorized: authorized, tune: tuneFromChannelRow)
            do {
                try await action.watchChannel(in: client.channels)
            } catch where Task.isCancelled {
                return
            } catch {
                if selection.refreshIfUnavailable, error as? LiveTVGuideProgramWatch.Unavailable == .channel {
                    loadedLineupRevision = nil
                    await load(window, refreshChannels: true)
                }
                if !Task.isCancelled { watchError = error.localizedDescription }
            }
        }
        .alert("Live TV Channel", isPresented: Binding(
            get: { watchError != nil }, set: { if !$0 { watchError = nil } }
        )) {
            Button("OK", role: .cancel) { watchError = nil }
        } message: { Text(watchError ?? "") }
        #if os(iOS)
        .onChange(of: window) { _, _ in
            standaloneGridPosition = ScrollPosition()
            standaloneGridOffset = .zero
        }
        .onChange(of: tabletGuideScope) { _, _ in clearOutdatedTabletGuideSelection() }
        .onChange(of: tabletGuideShowsDetails) { _, _ in clearOutdatedTabletGuideSelection() }
        .navigationDestination(isPresented: $tabletGuideShowsDetails) {
            if supportsStandaloneTabletGuide, let selection = tabletGuideProgram {
                programDetails(selection.program, channel: selection.channel)
            } else {
                ContentUnavailableView("Guide Unavailable", systemImage: "tv")
            }
        }
        #endif
        .sheet(item: $dateSelection, onDismiss: {
            #if os(tvOS)
            Task { @MainActor in
                await Task.yield()
                if openCalendar != nil { calendarFocused = true }
            }
            #endif
        }) { selection in
            LiveTVGuideCalendarSheet(selection: selection) { requested in
                guard filteredChannelAuthorization?() == true else { return }
                window = requested
            }
        }
        #if os(tvOS)
        .navigationDestination(isPresented: Binding(
            get: { standaloneProgram != nil },
            set: { if !$0 { closeStandaloneProgram() } }
        )) {
            if let selection = standaloneProgram {
                programDetails(selection.program, channel: selection.channel, closeStandalone: closeStandaloneProgram)
            }
        }
        .navigationDestination(isPresented: $showsGuideRecordings) {
            if canOpenRecordings {
                LiveTVSavedRecordingsView(client: client, play: playRecording, watchInPlayer: watchRecordingInPlayer)
            }
        }
        .onChange(of: focusedTarget) { _, target in
            if target != nil, restoresFavoritesFilterOnReturn, standaloneProgram == nil {
                restoreFavoritesFilterFocus()
            }
        }
        .onChange(of: window) { _, _ in
            if pendingFavoriteRemoval != nil {
                pendingFavoriteRemoval = nil
                restoresFavoritesFilterOnReturn = false
                loadedLineupRevision = nil
            }
        }
        .onChange(of: showsGuideRecordings) { wasOpen, isOpen in
            guard wasOpen, !isOpen else { return }
            Task { @MainActor in
                await Task.yield()
                guard !showsGuideRecordings, canOpenRecordings else { return }
                if prefersRecordingShortcutOnReturn {
                    resetGuideFocus(in: recordingsShortcutFocus)
                } else {
                    recordingsFocused = true
                }
            }
        }
        .onChange(of: recordingsFocused) { _, focused in
            if focused && !showsGuideRecordings { restoresRecordingShortcutOnReturn = false }
        }
        .background {
            if let onFocusedDetailsChanged {
                TimelineView(.explicit(focusRefreshDates)) { _ in
                    Color.clear
                        .onChange(of: focusedDetails(at: .now), initial: true) { _, details in
                            onFocusedDetailsChanged(details)
                        }
                }
            }
        }
        .onDisappear { onFocusedDetailsChanged?(nil) }
        .onChange(of: tvPlaybackIsPresented) { wasPresented, isPresented in
            if wasPresented, !isPresented { restoreStandalonePlaybackFocus() }
        }
        #endif
    }

    private func tuneFromChannelRow(_ channel: LiveTVItem) {
        #if os(tvOS)
        if currentChannelID == nil, client.session.kind == .jellyfin, authorizesFilteredChannelWatch?() == true {
            standalonePlaybackEntryChannelID = channel.id
        }
        #endif
        tune(channel)
    }

    #if os(tvOS)
    private func closeStandaloneProgram() {
        guard let selection = standaloneProgram else { return }
        if let removal = pendingFavoriteRemoval, removal.channel.id == selection.channel.id,
           removal.accountID == client.session.accountID, removal.window == window, selection.filter == .favorites {
            restoresFavoritesFilterOnReturn = true
        } else {
            focusedTarget = nil
        }
        standaloneProgram = nil
        Task { @MainActor in
            await Task.yield()
            guard standaloneProgram == nil, window == selection.window, filter == selection.filter,
                  authorizesFilteredChannelWatch?() == true else { return }
            if restoresFavoritesFilterOnReturn {
                restoreFavoritesFilterFocus()
                return
            }
            guard let page = visiblePage, displayedChannels(in: page).contains(where: { $0.id == selection.channel.id }),
                  page.cells[selection.channel.id]?.contains(where: {
                      $0.start == selection.start && $0.program?.id == selection.program.id
                  }) == true else { return }
            focusedTarget = .cell(channelID: selection.channel.id, start: selection.start, programID: selection.program.id)
        }
    }

    private func restoreFavoritesFilterFocus() {
        guard restoresFavoritesFilterOnReturn, standaloneProgram == nil, filter == .favorites,
              currentChannelID == nil, authorizesFilteredChannelWatch?() == true,
              focusedGuideFilter != .favorites else { return }
        focusedGuideFilter = .favorites
    }

    private func finishFavoriteRemoval() {
        guard let removal = pendingFavoriteRemoval else { return }
        pendingFavoriteRemoval = nil
        restoresFavoritesFilterOnReturn = false
        guard removal.accountID == client.session.accountID, removal.window == window else { return }
        applyConfirmedStandaloneFavorite(removal.channel)
    }

    private func restoreStandalonePlaybackFocus() {
        guard let entry = standalonePlaybackEntryChannelID else { return }
        standalonePlaybackEntryChannelID = nil
        guard authorizesFilteredChannelWatch?() == true, let page = visiblePage else { return }
        let visible = displayedChannels(in: page)
        if let returned = tvGuidePlaybackReturn, returned.entryChannelID == entry,
           returned.scope.session == client.session, visible.contains(where: { $0.id == returned.channelID }) {
            standaloneReturnFocusChannelID = returned.channelID
        } else if visible.contains(where: { $0.id == entry }) {
            standaloneReturnFocusChannelID = entry
        }
    }
    #endif

    private func changeChannelSort(_ order: LiveTVChannelSort) {
        var preferences = LiveTVChannelSortPreferences(data: channelSortData)
        preferences.set(order, for: client.session.accountID)
        channelSortData = preferences.data
    }

    private func guideContents(offersLayout: Bool = false, showsTabletPreview: Bool = false) -> some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if showsTabletPreview {
                guideFilters(offersLayout: offersLayout)
                tabletProgramPreview
                guideWindowControls(offersLayout: offersLayout)
            } else {
                guideWindowControls(offersLayout: offersLayout)
                guideFilters(offersLayout: offersLayout)
            }
            #elseif os(tvOS)
            if let authorized = filteredChannelAuthorization, authorized() {
                if currentChannelID == nil, authorizesFilteredChannelWatch != nil {
                    standaloneFocusedProgram
                }
                tvGuideWindowControls(authorized: authorized)
            } else {
                PickerRow(window: $window)
            }
            #else
            PickerRow(window: $window)
            #endif
            if !allowsGuideRead {
                ContentUnavailableView("Guide Unavailable", systemImage: "tv")
            } else if let page = visiblePage {
                #if os(iOS)
                schedule(page, showsNowNext: offersLayout && guideLayout == .list)
                #else
                schedule(page)
                #endif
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
    }

    #if os(iOS)
    private func guideWindowControls(offersLayout: Bool) -> some View {
        PickerRow(window: $window, openCalendar: openCalendar) {
            guard currentChannelID == nil, allowsGuideRead, !offersLayout || guideLayout == .grid else { return }
            standaloneGridPosition.scrollTo(x: 0, y: standaloneGridOffset.y)
        }
    }

    @ViewBuilder
    private func guideFilters(offersLayout: Bool) -> some View {
        if allowsGuideRead {
            HStack {
                LiveTVGuideFilterPicker(selection: $filter, options: LiveTVGuideFilter.available(for: client.session.kind),
                                        identifier: currentChannelID == nil ? "liveGuide.standalone.filter" : "liveGuide.filter")
                if offersLayout {
                    Button("Layout", systemImage: guideLayout.alternate.symbol) {
                        guard filteredChannelAuthorization?() == true else { return }
                        var preferences = LiveTVGuideLayoutPreferences(data: guideLayoutData)
                        preferences.set(guideLayout.alternate, for: client.session.accountID)
                        guideLayoutData = preferences.data
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("liveGuide.standalone.layout")
                    .accessibilityValue(guideLayout.title)
                }
            }
            .disabled(channelWatch != nil)
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private var tabletPreviewPage: LiveTVGuideProgramPage? {
        guard supportsStandaloneTabletGuide, let page = visiblePage, page.identity == loadIdentity.page,
              loadedLineupRevision == currentLineupRevision else { return nil }
        return page
    }

    private var tabletProgramPreview: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            if let details = tabletPreview(at: context.date) {
                LiveTVGuideFocusedProgram(details: details, accessibilityPrefix: "liveGuide.standalone.preview",
                                          showsRecordingStatus: false)
                    .padding(12)
                    .frame(minHeight: 88, alignment: .leading)
                    .background(.thinMaterial, in: .rect(cornerRadius: 14))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("liveGuide.standalone.preview")
                    .padding(.horizontal)
            }
        }
    }

    private func tabletPreview(at now: Date) -> LiveTVGuideFocusDetails? {
        guard let page = tabletPreviewPage else { return nil }
        let channels = displayedChannels(in: page)
        if let selection = tabletGuideProgram, selection.scope == tabletGuideScope,
           let details = LiveTVGuideFocusDetails(target: selection.target, channels: channels,
                                                cells: page.cells[selection.channel.id] ?? [], filter: filter, at: now),
           details.airing?.matches(selection.program) == true {
            return details
        }
        guard let first = channels.first else { return nil }
        return LiveTVGuideFocusDetails(target: .channel(first.id), channels: channels,
                                      cells: page.cells[first.id] ?? [], filter: filter, at: now)
    }

    private func selectTabletGuideProgram(_ program: LiveTVProgram, channel: LiveTVItem,
                                         target: LiveTVGuideFocusDetails.Target) {
        guard !tabletGuideShowsDetails, let page = tabletPreviewPage,
              let details = LiveTVGuideFocusDetails(target: target, channels: displayedChannels(in: page),
                                                   cells: page.cells[channel.id] ?? [], filter: filter, at: .now),
              details.airing?.matches(program) == true else { return }
        tabletGuideProgram = .init(channel: channel, program: program, target: target, scope: tabletGuideScope)
        tabletGuideShowsDetails = true
    }

    private func clearOutdatedTabletGuideSelection() {
        if !tabletGuideShowsDetails, let selection = tabletGuideProgram, selection.scope != tabletGuideScope {
            tabletGuideProgram = nil
        }
    }
    #endif

    #if os(tvOS)
    private static let tvGuideGenreOptions: [LiveTVGuideFilter] = [.sports, .news, .kids, .premiere]

    private var tvGuideFilterOptions: [LiveTVGuideFilter] {
        guard currentChannelID == nil else { return [.all, .favorites] }
        switch client.session.kind {
        case .jellyfin, .emby:
            return [.all, .favorites, .movies, .series] + Self.tvGuideGenreOptions
        case .plex: return [.all, .favorites]
        }
    }

    @ViewBuilder
    private func tvGuideWindowControls(authorized: @escaping () -> Bool) -> some View {
        let rail = tvFilterRail(authorized: authorized).padding(.leading)
        let recordingsIdentifier = currentChannelID == nil ? "liveGuide.standalone.recordings" : "liveGuide.player.recordings"
        let windowControls = PickerRow(window: $window, openCalendar: openCalendar, calendarFocus: $calendarFocused,
                                       recordings: openRecordings.map { ($0, $recordingsFocused, recordingsIdentifier) })
        if tvGuideFilterOptions.count > 2 || canOpenRecordings {
            let singleLineRail = rail.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    singleLineRail
                    ScrollView(.horizontal) {
                        singleLineRail.padding(.trailing)
                    }
                    .scrollIndicators(.hidden)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                windowControls.focusSection()
            }
        } else {
            HStack(spacing: 0) {
                rail
                windowControls
            }
        }
    }

    private struct GuideFocusObserver: ViewModifier {
        let onFocus: () -> Void
        @Environment(\.isFocused) private var isFocused

        func body(content: Content) -> some View {
            content.onChange(of: isFocused, initial: true) { _, focused in
                if focused { onFocus() }
            }
        }
    }

    private func tvFilterRail(authorized: @escaping () -> Bool) -> some View {
        let options = tvGuideFilterOptions
        let genres = options.filter { Self.tvGuideGenreOptions.contains($0) }
        return HStack(spacing: 8) {
            ForEach(options.filter { !Self.tvGuideGenreOptions.contains($0) }, id: \.self) { option in
                Button {
                    guard authorized() else { return }
                    finishFavoriteRemoval()
                    filter = option
                } label: {
                    Label {
                        Text(option.title)
                    } icon: {
                        Image(systemName: filter == option ? "checkmark.circle.fill" : "circle")
                    }
                    .modifier(GuideFocusObserver {
                        if option == .favorites, restoresFavoritesFilterOnReturn, standaloneProgram == nil {
                            finishFavoriteRemoval()
                        }
                    })
                }
                .accessibilityLabel(Text(option.title))
                .accessibilityAddTraits(filter == option ? .isSelected : [])
                .accessibilityIdentifier("liveGuide.tvFilter." + option.rawValue)
                .focused($focusedGuideFilter, equals: option)
            }
            if !genres.isEmpty {
                tvGuideGenreMenu(genres, authorized: authorized)
            }
        }
        .buttonStyle(.bordered)
        .disabled(channelWatch != nil)
        .focusSection()
    }

    private func tvGuideGenreMenu(_ options: [LiveTVGuideFilter], authorized: @escaping () -> Bool) -> some View {
        let active = options.first { $0 == filter }
        return Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    guard authorized() else { return }
                    filter = option
                } label: {
                    if option == active {
                        Label { Text(option.title) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Label {
                if let active { Text(active.title) } else { Text("Genres") }
            } icon: {
                Image(systemName: active == nil ? "line.3.horizontal.decrease" : "checkmark.circle.fill")
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Genres")
        .accessibilityValue(active.map { Text($0.title) } ?? Text(verbatim: ""))
        .accessibilityAddTraits(active == nil ? [] : .isSelected)
        .accessibilityIdentifier("liveGuide.tvFilter.genres")
    }

    private struct StandaloneArtworkIdentity: Hashable {
        let load: LoadIdentity
        let airing: LiveTVGuideFocusDetails.Airing
    }

    private var standaloneFocusedProgram: some View {
        TimelineView(.explicit(focusRefreshDates)) { _ in
            if let details = standaloneFocusedDetails(at: .now) {
                HStack(spacing: 20) {
                    LiveTVGuideFocusedProgram(details: details, accessibilityPrefix: "liveGuide.standalone.focus")
                    if let airing = details.airing {
                        let artwork = StandaloneArtworkIdentity(load: loadIdentity, airing: airing)
                        LiveTVGuideArtwork(client: client, airing: airing, title: details.title) {
                            loadIdentity == artwork.load && standaloneFocusedDetails(at: .now)?.airing == airing
                        }
                        .id(artwork)
                    }
                }
                .frame(minHeight: 184, alignment: .leading)
            } else {
                Color.clear.frame(height: 184).accessibilityHidden(true)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func standaloneFocusedDetails(at now: Date) -> LiveTVGuideFocusDetails? {
        guard authorizesFilteredChannelWatch?() == true, let focusedTarget, let page = visiblePage,
              page.identity == loadIdentity.page, loadedLineupRevision == currentLineupRevision else { return nil }
        return LiveTVGuideFocusDetails(target: focusedTarget, channels: displayedChannels(in: page),
                                       cells: page.cells[focusedTarget.channelID] ?? [], filter: filter, at: now)
    }

    private var focusRefreshDates: [Date] {
        let now = Date.now
        guard let page, page.window == window, case .channel(let channelID) = focusedTarget else {
            return [now]
        }
        // Only a channel focus changes its indicated airing as the grid clock advances.
        let boundaries = (page.cells[channelID] ?? []).flatMap { [$0.start, $0.end] }
        return [now] + Set(boundaries.filter { $0 > now }).sorted()
    }

    private func focusedDetails(at now: Date) -> LiveTVGuideFocusDetails? {
        guard authorizesChannelWatch?() == true, let focusedTarget, let page, page.window == window,
              loadedLineupRevision == currentLineupRevision else { return nil }
        return LiveTVGuideFocusDetails(target: focusedTarget, channels: page.channels,
                                       cells: page.cells[focusedTarget.channelID] ?? [], at: now)
    }
    #endif

    private func displayedChannels(in page: LiveTVGuideProgramPage) -> [LiveTVItem] {
        let ordered = LiveTVChannelLineup.visible(channelSort.ordered(page.channels),
                                                  query: "", favoritesOnly: filter == .favorites)
        if filter.filtersPrograms {
            let categoryMatches = currentCategoryPage(for: page)?.matchingChannelIDs
            return ordered.filter { channel in
                (categoryMatches?.contains(channel.id) != false)
                    && page.cells[channel.id]?.contains { $0.program.map(filter.includes) == true } == true
            }
        }
        if filter == .all {
            return Array(ordered.prefix { page.cells[$0.id] != nil })
        }
        return ordered
    }

    @ViewBuilder
    private func schedule(_ page: LiveTVGuideProgramPage, showsNowNext: Bool = false) -> some View {
        let channels = displayedChannels(in: page)
        if channels.isEmpty {
            if filter == .all, !page.channels.isEmpty {
                ProgressView("Loading Guide")
            } else {
                ContentUnavailableView(filter == .favorites && !page.channels.isEmpty ? "No Favorite Channels" : "No Live TV Channels",
                                       systemImage: "tv")
            }
        } else {
            #if os(iOS)
            if showsNowNext {
                nowNextList(page, channels: channels)
            } else {
                guideGrid(page, channels: channels)
            }
            #else
            guideGrid(page, channels: channels)
            #endif
        }
    }

    @ViewBuilder
    private func guideGrid(_ page: LiveTVGuideProgramPage, channels: [LiveTVItem]) -> some View {
        let prefetchIDs = prefetchChannelIDs(page, channels: channels)
        #if os(iOS)
        let pinsTimeHeader = currentChannelID == nil
        let railOffset = pinsTimeHeader ? standaloneGridOffset.x : 0
        let nowLineTopInset = pinsTimeHeader ? timeHeaderHeight + standaloneGridOffset.y : 0
        #else
        let pinsTimeHeader = false
        let railOffset: CGFloat = 0
        let nowLineTopInset: CGFloat = 0
        #endif
        let railInset = pinsTimeHeader ? LiveTVGuideChannelRail.horizontalInset : nil
        let rail = LiveTVGuideChannelRail(offset: railOffset)
        let header = timelineHeader(window: page.window, rail: rail)
        let rows = Group {
            ForEach(channels) { channel in
                channelRow(channel, cells: page.cells[channel.id] ?? [], rail: rail)
                    #if os(tvOS)
                    .id(channel.id)
                    #endif
                    .onScrollVisibilityChange(threshold: 0.25) { visible in
                        if visible && prefetchIDs.contains(channel.id) { requestNextBatch(page, near: channel.id) }
                    }
            }
            if !prefetchIDs.isEmpty { continuationFooter(page) }
        }
        let grid = ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: pinsTimeHeader ? .sectionHeaders : []) {
                if pinsTimeHeader {
                    Section {
                        rows
                    } header: {
                        header.background(.background)
                    }
                } else {
                    header
                    rows
                }
            }
            .overlay(alignment: .topLeading) {
                nowLine(in: page.window, railOffset: railOffset).padding(.top, nowLineTopInset)
            }
            .padding(.horizontal, railInset)
            .padding(.bottom)
        }
        .accessibilityIdentifier(currentChannelID == nil ? "liveGuide.standalone.schedule" : "liveGuide.schedule")
        #if os(iOS)
        if pinsTimeHeader {
            grid.scrollPosition($standaloneGridPosition)
                .onScrollGeometryChange(for: CGPoint.self) { geometry in
                    CGPoint(x: max(0, geometry.contentOffset.x + geometry.contentInsets.leading),
                            y: max(0, geometry.contentOffset.y + geometry.contentInsets.top))
                } action: { _, offset in
                    standaloneGridOffset = offset
                }
        } else {
            grid
        }
        #else
        if let currentChannelID {
            let playingRow = channels.first { $0.id == currentChannelID }?.id
            ScrollViewReader { proxy in
                grid
                    .defaultFocus($focusedTarget, playingRow.map { .channel($0) }, priority: .userInitiated)
                    .focusScope(playbackGuideScheduleFocus)
                    .task(id: playingRow) {
                        guard let playingRow, positionedPlaybackChannelID != playingRow else { return }
                        await Task.yield()
                        guard !Task.isCancelled, allowsGuideRead else { return }
                        if playingRow != channels.first?.id { proxy.scrollTo(playingRow, anchor: .topLeading) }
                        positionedPlaybackChannelID = playingRow
                    }
            }
        } else {
            let identity = loadIdentity
            ScrollViewReader { proxy in
                grid
                    .task(id: identity) {
                        await focusLastTunedChannel(in: page, matching: identity, using: proxy)
                    }
                    .task(id: standaloneReturnFocusChannelID) {
                        guard let channelID = standaloneReturnFocusChannelID else { return }
                        proxy.scrollTo(channelID)
                        await Task.yield()
                        guard !Task.isCancelled, authorizesFilteredChannelWatch?() == true else { return }
                        focusedTarget = .channel(channelID)
                        standaloneReturnFocusChannelID = nil
                    }
            }
        }
        #endif
    }

    #if os(tvOS)
    private func focusLastTunedChannel(
        in page: LiveTVGuideProgramPage, matching identity: LoadIdentity, using proxy: ScrollViewProxy
    ) async {
        guard !resolvedStandaloneEntryFocus, page.identity == identity.page, loadIdentity == identity,
              client.session.kind == .jellyfin, authorizesFilteredChannelWatch?() == true else { return }
        resolvedStandaloneEntryFocus = true
        guard standaloneProgram == nil, !showsGuideRecordings, channelWatch == nil, !tvPlaybackIsPresented,
              standalonePlaybackEntryChannelID == nil, standaloneReturnFocusChannelID == nil, focusedTarget == nil,
              let channelID = LiveTVGuideLastTunedChannel(data: lastTunedChannelData).channel(for: client.session),
              displayedChannels(in: page).contains(where: { $0.id == channelID }) else { return }
        let initialFilterFocus = focusedGuideFilter
        await Task.yield()
        guard !Task.isCancelled, loadIdentity == identity, authorizesFilteredChannelWatch?() == true,
              standaloneProgram == nil, !showsGuideRecordings, channelWatch == nil, !tvPlaybackIsPresented,
              focusedTarget == nil, focusedGuideFilter == initialFilterFocus,
              let current = visiblePage, current.id == page.id,
              displayedChannels(in: current).contains(where: { $0.id == channelID }) else { return }
        proxy.scrollTo(channelID)
        focusedTarget = .channel(channelID)
    }
    #endif

    #if os(iOS)
    private func nowNextList(_ page: LiveTVGuideProgramPage, channels: [LiveTVItem]) -> some View {
        let prefetchIDs = prefetchChannelIDs(page, channels: channels)
        return TimelineView(.periodic(from: .now, by: 15)) { timeline in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(channels) { channel in
                        let showing = LiveTVGuideNowNext(cells: page.cells[channel.id] ?? [], channelID: channel.id,
                                                        filter: filter, at: timeline.date)
                        Button {
                            channelWatch = ChannelWatch(channelID: channel.id, refreshIfUnavailable: true)
                        } label: {
                            LiveTVGuideNowNextCard(channel: channel, showing: showing,
                                                   artworkURL: client.channelArtwork(channel))
                        }
                        .buttonStyle(.plain)
                        .disabled(channelWatch != nil)
                        .accessibilityHint("Watch Channel Live")
                        .accessibilityIdentifier("liveGuide.nowNext." + channel.id)
                        .onScrollVisibilityChange(threshold: 0.25) { visible in
                            if visible && prefetchIDs.contains(channel.id) { requestNextBatch(page, near: channel.id) }
                        }
                    }
                    if !prefetchIDs.isEmpty { continuationFooter(page) }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .accessibilityIdentifier("liveGuide.standalone.nowNext")
        }
    }
    #endif

    private func prefetchChannelIDs(_ page: LiveTVGuideProgramPage, channels: [LiveTVItem]) -> Set<String> {
        guard loadIdentity.page == page.identity, !page.isComplete else { return [] }
        if loadIdentity.read.firstPageSort == nil, currentCategoryPage(for: page)?.nextBatch == nil { return [] }
        return Set(channels.suffix(LiveTVGuideProgramPage.prefetchRows).map(\.id))
    }

    @ViewBuilder
    private func continuationFooter(_ page: LiveTVGuideProgramPage) -> some View {
        if let continuationError {
            VStack(alignment: .leading, spacing: 8) {
                Text(continuationError).font(.subheadline).foregroundStyle(.secondary)
                Button("Retry") {
                    self.continuationError = nil
                    requestNextBatch(page)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 8)
        } else if nextBatch != nil || nextCategoryBatch != nil {
            ProgressView("Loading Guide").padding(.vertical, 8)
        }
    }

    private func timelineHeader(window: LiveTVGuideWindow, rail: LiveTVGuideChannelRail) -> some View {
        HStack(spacing: 0) {
            Text("Channel")
                .font(.headline)
                .frame(width: labelWidth, alignment: .leading)
                .frame(height: timeHeaderHeight)
                .modifier(rail)
            ForEach(0..<6) { offset in
                Text(window.start.addingTimeInterval(Double(offset) * LiveTVGuideWindow.interval),
                     format: .dateTime.hour().minute())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: columnWidth, alignment: .leading)
            }
        }
        .frame(height: timeHeaderHeight)
    }

    private func standaloneRecordingScope(for channelID: String) -> LiveTVStandaloneGuideRecordingScope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard currentChannelID == nil, client.session.kind == .jellyfin,
              let authorized = filteredChannelAuthorization else { return nil }
        return .init(channelID: channelID, authorized: authorized)
    }

    @ViewBuilder private func programLink(_ program: LiveTVProgram, in cell: LiveTVGuideCell, channel: LiveTVItem) -> some View {
        #if os(tvOS)
        if let scope = standaloneRecordingScope(for: channel.id) {
            Button {
                guard scope.authorized(), standaloneProgram == nil else { return }
                let removalMatchesChannel = pendingFavoriteRemoval?.channel.id == channel.id
                finishFavoriteRemoval()
                guard !removalMatchesChannel || filter != .favorites else { return }
                standaloneProgram = .init(channel: channel, program: program, start: cell.start, window: window, filter: filter)
            } label: {
                programCellTitle(program)
                    .modifier(GuideFocusObserver {
                        if pendingFavoriteRemoval?.channel.id == channel.id { restoreFavoritesFilterFocus() }
                    })
            }
        } else {
            legacyProgramLink(program, channel: channel)
        }
        #elseif os(iOS)
        if supportsStandaloneTabletGuide {
            let target = LiveTVGuideFocusDetails.Target.cell(channelID: channel.id, start: cell.start, programID: program.id)
            let selected = tabletGuideProgram?.target == target && tabletGuideProgram?.scope == tabletGuideScope
            Button {
                selectTabletGuideProgram(program, channel: channel, target: target)
            } label: {
                programCellTitle(program)
                    .background(selected ? Color.accentColor.opacity(0.16) : Color.clear)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            legacyProgramLink(program, channel: channel)
        }
        #else
        legacyProgramLink(program, channel: channel)
        #endif
    }

    private func programCellTitle(_ program: LiveTVProgram) -> some View {
        Text(program.title)
            .font(.footnote.weight(.medium))
            .lineLimit(2)
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func legacyProgramLink(_ program: LiveTVProgram, channel: LiveTVItem) -> some View {
        NavigationLink {
            programDetails(program, channel: channel)
        } label: {
            programCellTitle(program)
        }
    }

    private func programDetails(_ program: LiveTVProgram, channel: LiveTVItem, closeStandalone: (() -> Void)? = nil) -> some View {
        LiveTVProgramView(client: client, program: program, tune: { tune(channel) },
                          requiresFreshSchedule: currentChannelID != nil,
                          guideWatch: authorizesChannelWatch.map {
                              LiveTVGuideProgramWatch(channelID: channel.id, authorized: $0, tune: tune)
                          }, standaloneRecordingScope: standaloneRecordingScope(for: channel.id),
                          tuneStandaloneGuideChannel: tune,
                          closeStandaloneGuide: closeStandalone, onGuideRecordingChanged: {
                              if currentChannelID == nil { standaloneRecordingRevision += 1 }
                              onRecordingChanged?()
                          }, onGuideFavoriteChanged: onFavoriteChanged,
                          onStandaloneGuideFavoriteChanged: applyConfirmedStandaloneFavorite)
    }

    private func applyConfirmedStandaloneFavorite(_ channel: LiveTVItem) {
        guard standaloneRecordingScope(for: channel.id)?.authorized() == true,
              let index = guideChannels?.firstIndex(where: { $0.id == channel.id }),
              var page, page.window == window, page.identity.accountID == client.session.accountID,
              page.confirmFavorite(channel, lineupRevision: currentLineupRevision + 1) else { return }
        #if os(tvOS)
        if let selection = standaloneProgram, selection.channel.id == channel.id, selection.window == window,
           selection.filter == .favorites, filter == .favorites {
            if !channel.isFavorite {
                // Keep the hidden entry row until the Guide has regained focus after Menu.
                pendingFavoriteRemoval = .init(channel: channel, accountID: client.session.accountID, window: window)
                return
            }
            if pendingFavoriteRemoval?.channel.id == channel.id { pendingFavoriteRemoval = nil }
        }
        #endif
        guideChannels?[index].userData = channel.userData
        standaloneFavoriteRevision += 1
        loadedLineupRevision = currentLineupRevision
        self.page = page
    }

    private func channelRow(_ channel: LiveTVItem, cells: [LiveTVGuideCell], rail: LiveTVGuideChannelRail) -> some View {
        HStack(spacing: 0) {
            Button {
                if (filter == .favorites && revalidatesFavoriteChannel)
                    || (filter.filtersPrograms && filteredChannelAuthorization != nil) {
                    channelWatch = ChannelWatch(channelID: channel.id, refreshIfUnavailable: true)
                } else {
                    tuneFromChannelRow(channel)
                }
            } label: {
                Text(channel.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            #if os(tvOS)
            .focused($focusedTarget, equals: .channel(channel.id))
            #endif
            .disabled(channelWatch != nil)
            .accessibilityHint("Watch live")
            .accessibilityIdentifier("liveGuide.channel." + channel.id)
            .accessibilityAddTraits(currentChannelID == channel.id ? .isSelected : [])
            .frame(width: labelWidth, height: rowHeight)
            .padding(.trailing, 4)
            .frame(width: labelWidth)
            .modifier(rail)
            ForEach(cells) { cell in
                let width = CGFloat(cell.end.timeIntervalSince(cell.start) / LiveTVGuideWindow.interval) * columnWidth
                Group {
                    if let program = cell.program, filter.includes(program) {
                        programLink(program, in: cell, channel: channel)
                        .buttonStyle(.borderless)
                        #if os(tvOS)
                        .focused($focusedTarget, equals: .cell(channelID: channel.id, start: cell.start,
                                                               programID: program.id))
                        #endif
                        .accessibilityLabel("\(program.title), \(channel.name)")
                        .accessibilityValue(Text(cell.start..<cell.end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened)))
                        .background(.fill.secondary)
                    } else {
                        placeholderCell(cell, channel: channel, width: width)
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
    private func placeholderCell(_ cell: LiveTVGuideCell, channel: LiveTVItem, width: CGFloat) -> some View {
        let filteredProgram = cell.program
        let label = Color.clear.overlay(alignment: .leading) {
            if filteredProgram == nil, width > 58 {
                Text("No Program").font(.caption).foregroundStyle(.secondary).padding(5)
            }
        }
        if filteredChannelAuthorization != nil, !channel.id.isEmpty {
            Button {
                channelWatch = ChannelWatch(
                    channelID: channel.id,
                    refreshIfUnavailable: filteredProgram != nil || authorizesChannelWatch == nil
                )
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            #if os(tvOS)
            .focused($focusedTarget, equals: .cell(channelID: channel.id, start: cell.start, programID: nil))
            #endif
            .disabled(channelWatch != nil)
            .accessibilityLabel(Text(channel.label))
            .accessibilityValue(filteredProgram == nil
                                ? Text("No Program")
                                : Text(cell.start..<cell.end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened)))
            .accessibilityHint("Watch Channel Live")
            .accessibilityIdentifier(filteredProgram.map { "liveGuide.filtered.\(channel.id).\($0.id)" }
                                     ?? "liveGuide.gap.\(channel.id).\(cell.start.timeIntervalSince1970)")
        } else {
            label
        }
    }

    private func nowLine(in window: LiveTVGuideWindow, railOffset: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(window.start)
            let timeOffset = CGFloat(elapsed / LiveTVGuideWindow.duration) * scheduleWidth
            if elapsed >= 0, timeline.date < window.end, timeOffset >= railOffset {
                Rectangle()
                    .fill(.tint)
                    .frame(width: 2)
                    .offset(x: labelWidth + timeOffset)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func load(_ requested: LiveTVGuideWindow, refreshChannels: Bool = false) async {
        let identity = loadIdentity
        guard identity.page.window == requested, allowsGuideRead else { return }
        let token = UUID()
        loadingPage = token
        nextBatch = nil
        nextCategoryBatch = nil
        continuationError = nil
        error = nil
        defer {
            if loadingPage == token { loadingPage = nil }
        }

        do {
            let channels: [LiveTVItem]
            if let guideChannels, !refreshChannels {
                channels = guideChannels
            } else {
                channels = try await client.channels()
            }
            try Task.checkCancellation()
            guard loadingPage == token, loadIdentity == identity, allowsGuideRead else { return }

            var loaded: LiveTVGuideProgramPage
            if let page, !refreshChannels, page.identity == identity.page,
               page.isComplete || identity.read != .complete {
                loaded = page
            } else {
                loaded = LiveTVGuideProgramPage(identity: identity.page, channels: channels)
            }

            if case .category(let filter, let sort) = identity.read,
               loaded.channels.count > LiveTVGuideProgramPage.batchSize, !loaded.isComplete {
                let scope = LiveTVGuideCategoryPage.Identity(guide: identity.page, sort: sort, filter: filter)
                var filteredPage: LiveTVGuideCategoryPage
                if let categoryPage, !refreshChannels, categoryPage.identity == scope {
                    filteredPage = categoryPage
                } else {
                    filteredPage = LiveTVGuideCategoryPage(identity: scope, orderedChannelIDs: sort.ordered(loaded.channels).map(\.id))
                }
                if !filteredPage.hasScanned {
                    try await loadCategoryPage(&filteredPage, rawPage: &loaded) {
                        loadingPage == token && loadIdentity == identity && allowsGuideRead
                    }
                }
                categoryPage = filteredPage
            } else {
                let requestedIDs = identity.read.channelIDs(in: loaded)
                while let batch = loaded.nextBatch(in: requestedIDs, limit: identity.read.batchLimit) {
                    let programs = try await client.guide(channelIDs: batch.channelIDs, in: requested) {
                        loadingPage == token && loadIdentity == identity && allowsGuideRead
                    }
                    try Task.checkCancellation()
                    guard loadingPage == token, loadIdentity == identity, allowsGuideRead,
                          loaded.merge(programs, from: batch) else { return }
                }
            }

            guideChannels = channels
            loadedLineupRevision = identity.page.lineupRevision
            page = loaded
        } catch LiveTVGuideCategoryPage.QueryFailure.unsupportedFilter {
            if loadingPage == token, loadIdentity == identity, allowsGuideRead,
               case .category(let filter, _) = identity.read, let category = filter.serverCategory {
                unsupportedCategoryScopes[category] = identity.page
            }
        } catch where Task.isCancelled || error is CancellationError {
        } catch {
            if loadingPage == token, loadIdentity == identity, allowsGuideRead { self.error = error.localizedDescription }
        }
    }

    private func requestNextBatch(_ visiblePage: LiveTVGuideProgramPage, near channelID: String? = nil) {
        let identity = loadIdentity
        guard let page, page.id == visiblePage.id,
              identity.page == page.identity, allowsGuideRead,
              loadingPage == nil, nextBatch == nil, nextCategoryBatch == nil, continuationError == nil else { return }
        if let categoryPage = currentCategoryPage(for: page) {
            if let channelID {
                let includes = categoryPage.identity.filter.includes
                let displayed = categoryPage.orderedChannelIDs.filter { id in
                    categoryPage.matchingChannelIDs.contains(id)
                        && page.cells[id]?.contains { $0.program.map(includes) == true } == true
                }
                guard displayed.suffix(LiveTVGuideProgramPage.prefetchRows).contains(channelID) else { return }
            }
            nextCategoryBatch = categoryPage.nextBatch
            return
        }
        guard let sort = identity.read.firstPageSort else { return }
        let orderedIDs = sort.ordered(page.channels).map(\.id)
        if let channelID {
            let loadedIDs = orderedIDs.prefix { page.cells[$0] != nil }
            guard loadedIDs.suffix(LiveTVGuideProgramPage.prefetchRows).contains(channelID) else { return }
        }
        nextBatch = page.nextBatch(in: orderedIDs, limit: LiveTVGuideProgramPage.batchSize)
    }

    private func loadNextBatch(_ batch: LiveTVGuideProgramPage.Batch?) async {
        let identity = loadIdentity
        guard let batch, identity.read.firstPageSort != nil, identity.page == batch.identity,
              nextBatch == batch, loadingPage == nil, allowsGuideRead else { return }
        defer {
            if nextBatch == batch { nextBatch = nil }
        }

        do {
            let programs = try await client.guide(channelIDs: batch.channelIDs, in: batch.identity.window) {
                loadIdentity == identity && nextBatch == batch && allowsGuideRead
            }
            try Task.checkCancellation()
            guard loadIdentity == identity, nextBatch == batch, allowsGuideRead,
                  var current = page, current.merge(programs, from: batch) else { return }
            page = current
        } catch where Task.isCancelled {
        } catch {
            if loadIdentity == identity, nextBatch == batch, allowsGuideRead {
                continuationError = error.localizedDescription
            }
        }
    }

    private func currentCategoryPage(for page: LiveTVGuideProgramPage) -> LiveTVGuideCategoryPage? {
        let identity = loadIdentity
        guard !page.isComplete, page.identity == identity.page, case .category(let filter, let sort) = identity.read,
              let categoryPage, categoryPage.identity == .init(guide: identity.page, sort: sort, filter: filter) else {
            return nil
        }
        return categoryPage
    }

    private func loadNextCategoryBatch(_ batch: LiveTVGuideCategoryPage.Batch?) async {
        let identity = loadIdentity
        guard let batch, var rawPage = page, var filteredPage = currentCategoryPage(for: rawPage), filteredPage.nextBatch == batch,
              nextCategoryBatch == batch, loadingPage == nil, allowsGuideRead else { return }
        defer {
            if nextCategoryBatch == batch { nextCategoryBatch = nil }
        }
        do {
            try await loadCategoryPage(&filteredPage, rawPage: &rawPage) {
                loadIdentity == identity && nextCategoryBatch == batch && allowsGuideRead
            }
            categoryPage = filteredPage
            page = rawPage
        } catch LiveTVGuideCategoryPage.QueryFailure.unsupportedFilter {
            if loadIdentity == identity, nextCategoryBatch == batch, allowsGuideRead,
               let category = batch.identity.filter.serverCategory {
                unsupportedCategoryScopes[category] = identity.page
            }
        } catch where Task.isCancelled || error is CancellationError {
        } catch {
            if loadIdentity == identity, nextCategoryBatch == batch, allowsGuideRead {
                continuationError = error.localizedDescription
            }
        }
    }

    private func loadCategoryPage(_ filteredPage: inout LiveTVGuideCategoryPage, rawPage: inout LiveTVGuideProgramPage,
                                  authorized: () -> Bool) async throws {
        let target = filteredPage.matchingChannelIDs.count + LiveTVGuideCategoryPage.matchesPerPage
        let category = filteredPage.identity.filter.serverCategory
        while filteredPage.matchingChannelIDs.count < target, let batch = filteredPage.nextBatch {
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            let programs: [LiveTVProgram]
            if let category {
                do {
                    programs = try await client.guide(channelIDs: batch.channelIDs, in: rawPage.window,
                                                      category: category, authorized: authorized)
                } catch {
                    try Task.checkCancellation()
                    guard authorized() else { throw CancellationError() }
                    if LiveTVGuideCategoryPage.permitsOrdinaryFallback(for: error) {
                        throw LiveTVGuideCategoryPage.QueryFailure.unsupportedFilter
                    }
                    throw error
                }
            } else {
                try await loadRawSchedule(for: batch.channelIDs, page: &rawPage, authorized: authorized)
                programs = batch.channelIDs.flatMap { rawPage.cells[$0, default: []].compactMap(\.program) }
            }
            try Task.checkCancellation()
            guard authorized(), filteredPage.merge(programs, from: batch) else { throw CancellationError() }
        }

        guard category != nil else { return }
        // A category response does not distinguish omitted airings from empty time ranges.
        let matched = filteredPage.orderedChannelIDs.filter { filteredPage.matchingChannelIDs.contains($0) }
        try await loadRawSchedule(for: matched, page: &rawPage, authorized: authorized)
    }

    private func loadRawSchedule(for channelIDs: [String], page: inout LiveTVGuideProgramPage,
                                 authorized: () -> Bool) async throws {
        while let batch = page.nextBatch(in: channelIDs, limit: LiveTVGuideProgramPage.batchSize) {
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            let programs = try await client.guide(channelIDs: batch.channelIDs, in: page.window, authorized: authorized)
            try Task.checkCancellation()
            guard authorized(), page.merge(programs, from: batch) else { throw CancellationError() }
        }
    }
}

private struct LiveTVGuideChannelRail: ViewModifier {
    static let horizontalInset: CGFloat = 16

    let offset: CGFloat

    func body(content: Content) -> some View {
        content
            .background(alignment: .leading) {
                if offset > 0 {
                    Rectangle()
                        .fill(.background)
                        .padding(.leading, -Self.horizontalInset)
                }
            }
            .offset(x: offset)
            .zIndex(offset > 0 ? 1 : 0)
    }
}

#if os(tvOS)
private struct LiveTVGuideTVSortMenu: UIViewRepresentable {
    let selection: LiveTVChannelSort
    let select: (LiveTVChannelSort) -> Void

    final class Coordinator {
        var menuSelection: LiveTVChannelSort?
        var select: ((LiveTVChannelSort) -> Void)?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.title = String(localized: "Sort By")
        let button = UIButton(configuration: configuration)
        button.showsMenuAsPrimaryAction = true
        // The SwiftUI TV toolbar synthesizes the accessible name from the visible caption.
        button.accessibilityLabel = String(localized: "Sort Channels")
        button.accessibilityIdentifier = "liveGuide.sort"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.select = select
        // Keep the presented menu and its focus across live guide updates.
        guard coordinator.menuSelection != selection else { return }
        coordinator.menuSelection = selection

        let actions = LiveTVChannelSort.allCases.map { order in
            UIAction(title: String(localized: order.title), state: selection == order ? .on : .off) { [weak coordinator] _ in
                coordinator?.select?(order)
            }
        }
        button.menu = UIMenu(options: .singleSelection, children: actions)
    }
}
#endif

private struct PickerRow: View {
    @Binding var window: LiveTVGuideWindow
    var openCalendar: (() -> Void)? = nil
    var resetCurrentWindowScroll: (() -> Void)? = nil
    #if os(tvOS)
    var calendarFocus: FocusState<Bool>.Binding? = nil
    var recordings: (open: () -> Void, focus: FocusState<Bool>.Binding, identifier: String)? = nil
    #endif

    var body: some View {
        HStack {
            Button("Earlier", systemImage: "chevron.left") { window = window.shifted(by: -1) }
                .labelStyle(.iconOnly)
            Group {
                if let openCalendar {
                    calendarButton(action: openCalendar)
                } else {
                    date
                }
            }
            .frame(maxWidth: .infinity)
            Button("Now") {
                let requested = LiveTVGuideWindow(containing: .now)
                if window == requested {
                    resetCurrentWindowScroll?()
                } else {
                    window = requested
                }
            }
            Button("Later", systemImage: "chevron.right") { window = window.shifted(by: 1) }
                .labelStyle(.iconOnly)
            #if os(tvOS)
            if let recordings {
                Button(action: recordings.open) {
                    Label("Recordings", systemImage: "record.circle")
                        .fixedSize(horizontal: true, vertical: false)
                }
                .accessibilityIdentifier(recordings.identifier)
                .focused(recordings.focus)
            }
            #endif
        }
        .buttonStyle(.bordered)
        .padding()
    }

    @ViewBuilder
    private func calendarButton(action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Label {
                date
            } icon: {
                Image(systemName: "calendar")
            }
        }
        .accessibilityLabel("Calendar")
        .accessibilityValue(date)
        .accessibilityIdentifier("liveGuide.standalone.date")
        #if os(tvOS)
        if let calendarFocus {
            button.focused(calendarFocus)
        } else {
            button
        }
        #else
        button
        #endif
    }

    private var date: Text {
        Text(window.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
            .font(.headline)
    }
}

#if os(tvOS)
private struct LiveTVGuideArtwork: View {
    let client: LiveTVClient
    let airing: LiveTVGuideFocusDetails.Airing
    let title: String
    let isCurrent: () -> Bool
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image, isCurrent() {
                Image(image, scale: 1, label: Text(title))
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityIdentifier("liveGuide.standalone.focus.artwork")
            } else {
                Color.clear.accessibilityHidden(true)
            }
        }
        .frame(width: 288, height: 176, alignment: .trailing)
        .task {
            image = nil
            do {
                try await Task.sleep(for: .milliseconds(500))
                let artwork = try await client.focusedArtwork(for: airing, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                image = artwork
            } catch {
                // The guide already has the programme details when its artwork is unavailable.
            }
        }
    }
}
#endif
