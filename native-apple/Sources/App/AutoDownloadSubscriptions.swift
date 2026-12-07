#if os(iOS)
import Foundation
import SwiftUI

private struct AutoDownloadAuthorizationKey: EnvironmentKey {
    static let defaultValue: @MainActor (ServerSession) -> Bool = { _ in false }
}

extension EnvironmentValues {
    var authorizesAutoDownload: @MainActor (ServerSession) -> Bool {
        get { self[AutoDownloadAuthorizationKey.self] }
        set { self[AutoDownloadAuthorizationKey.self] = newValue }
    }
}

enum AutomaticDownloadKind: String, Codable, Hashable {
    case smart, followedSeries, globalSmart
}

struct AutoDownloadCheck: Codable, Hashable {
    let checkedAt: Date
    let queuedCount: Int
    let error: String?

    var result: String {
        if let error { return error }
        switch queuedCount {
        case 0: return String(localized: "Nothing new")
        case 1: return String(localized: "1 episode queued")
        default: return String(localized: "\(queuedCount) episodes queued")
        }
    }
}

struct AutoDownloadSubscription: Codable, Hashable, Identifiable {
    struct Identity: Hashable {
        let accountID: String
        let seriesID: String
        let createdAt: Date
    }

    let accountID: String
    let seriesID: String
    let title: String
    let quality: OfflineDownloadQuality
    let createdAt: Date
    var lastCheck: AutoDownloadCheck? = nil

    var id: String { seriesID }
    var identity: Identity { Identity(accountID: accountID, seriesID: seriesID, createdAt: createdAt) }
}

enum AutoDownloadPreferences {
    static let enabledKey = "autoDownloadEnabled"
    static let keepUnwatchedKey = "autoDownloadKeepUnwatched"
    static let keepUnwatchedChoices = [1, 2, 3, 5, 10, 0]
}

enum AutoDownloadRemovalDelay: Int, CaseIterable {
    case never = -1
    case immediately = 0
    case afterDay = 24
    case afterWeek = 168

    static let preferenceKey = "autoDownloadDeleteAfterHours"

    static func setting(_ stored: Int?) -> Self {
        stored.flatMap(Self.init(rawValue:)) ?? .never
    }

    var title: String {
        switch self {
        case .never: String(localized: "Never")
        case .immediately: String(localized: "Right after watching")
        case .afterDay: String(localized: "1 day after watching")
        case .afterWeek: String(localized: "1 week after watching")
        }
    }

    func allowsRemoval(played: Bool, lastPlayedAt: Date?, now: Date) -> Bool {
        guard played, self != .never else { return false }
        if self == .immediately { return true }
        return lastPlayedAt.map { now.timeIntervalSince($0) >= TimeInterval(rawValue) * 3600 } ?? false
    }
}

struct AutoDownloadEpisode: Decodable, Identifiable {
    let media: SmartDownloadEpisode
    private let added: Date?
    private let availableSources: Bool
    private let hasPositiveRuntime: Bool
    private let isPlaceholder: Bool

    var id: String { media.id }

    private enum Fields: String, CodingKey {
        case created = "DateCreated", sources = "MediaSources", virtual = "IsVirtualItem", placeholder = "IsPlaceholder"
    }

    init(from decoder: Decoder) throws {
        media = try SmartDownloadEpisode(from: decoder)
        let fields = try decoder.container(keyedBy: Fields.self)
        let sources = (try? fields.decode([SmartDownloadEpisode.Source].self, forKey: .sources)) ?? []
        added = SmartDownloadEpisode.serverDate(try? fields.decode(String.self, forKey: .created))
            ?? SmartDownloadEpisode.serverDate(media.premiereDate)
        availableSources = !fields.contains(.sources) || !sources.isEmpty
        let runtimes = sources.compactMap(\.runtimeTicks)
        hasPositiveRuntime = media.runtimeTicks.map { $0 > 0 } ?? (runtimes.isEmpty || runtimes.contains { $0 > 0 })
        isPlaceholder = media.isMissing == true || media.locationType?.caseInsensitiveCompare("virtual") == .orderedSame
            || (try? fields.decode(Bool.self, forKey: .virtual)) == true
            || (try? fields.decode(Bool.self, forKey: .placeholder)) == true
    }

    func arrived(since cutoff: Date, now: Date) -> Bool {
        guard media.season != 0, !isPlaceholder, availableSources, hasPositiveRuntime,
              let added, added >= cutoff else { return false }
        let premiere = SmartDownloadEpisode.serverDate(media.premiereDate)
        return premiere.map { $0 <= now.addingTimeInterval(300) } ?? true
    }
}

enum AutoDownloadPlanner {
    static let defaultKeepUnwatched = 3

    static func plan(episodes: [AutoDownloadEpisode], followedAt: Date, now: Date,
                     downloadedIDs: Set<String>, inFlightIDs: Set<String>, keepUnwatched: Int) -> [AutoDownloadEpisode] {
        var seen = Set<String>()
        let unwatched = episodes.filter {
            !$0.id.isEmpty && $0.media.playback?.played != true && seen.insert($0.id).inserted
        }
        let held = downloadedIDs.union(inFlightIDs)
        let occupied = unwatched.filter { held.contains($0.id) }.count
        let available = unwatched.filter { !held.contains($0.id) && $0.arrived(since: followedAt, now: now) }
            .sorted {
                ($0.media.season ?? Int.max, $0.media.number ?? Int.max, $0.id) <
                ($1.media.season ?? Int.max, $1.media.number ?? Int.max, $1.id)
            }
        guard keepUnwatched > 0 else { return available }
        return Array(available.prefix(max(0, keepUnwatched - occupied)))
    }
}

struct AutoDownloadSeriesControl: View {
    let library: DownloadLibrary
    let session: ServerSession
    let series: MediaItem
    @State private var choosingQuality = false
    @State private var managing = false
    @Environment(\.authorizesAutoDownload) private var authorizesAutoDownload

    private var subscription: AutoDownloadSubscription? {
        library.autoDownloadSubscription(seriesID: series.id, accountID: session.accountID)
    }

    var body: some View {
        Button {
            if subscription == nil { choosingQuality = true } else { managing = true }
        } label: {
            Label("Auto-download New Episodes", systemImage: subscription == nil ? "arrow.clockwise" : "checkmark.circle")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("detail.autoDownloadNewEpisodes")
        .accessibilityValue(subscription == nil ? "Off" : "On")
        .confirmationDialog("Auto-download New Episodes", isPresented: $choosingQuality, titleVisibility: .visible) {
            ForEach(OfflineDownloadQuality.allCases) { quality in
                Button(quality.title) {
                    guard authorizesAutoDownload(session),
                          library.followNewEpisodes(seriesID: series.id, title: series.name, accountID: session.accountID,
                                                    quality: quality) else { return }
                    Task {
                        await library.refreshFollowedEpisodes(session: session, onlySeriesID: series.id) {
                            authorizesAutoDownload(session)
                        }
                    }
                }
            }
        } message: {
            Text("Choose a quality for new episodes of this series. Transcoded episodes download while Moonfin is open.")
        }
        .sheet(isPresented: $managing) {
            NavigationStack {
                AutoDownloadSubscriptionView(library: library, session: session, seriesID: series.id)
            }
        }
    }
}

struct AutoDownloadSubscriptionsSection: View {
    let library: DownloadLibrary
    let session: ServerSession
    let subscriptions: [AutoDownloadSubscription]
    @AppStorage(AutoDownloadPreferences.enabledKey) private var enabled = true

    var body: some View {
        Section("Auto-download New Episodes") {
            ForEach(subscriptions) { subscription in
                NavigationLink {
                    AutoDownloadSubscriptionView(library: library, session: session, seriesID: subscription.seriesID)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(subscription.title)
                        Text(subscription.quality.title).font(.footnote).foregroundStyle(.secondary)
                        AutoDownloadCheckLabel(check: subscription.lastCheck)
                        if let error = library.autoDownloadError(seriesID: subscription.seriesID, accountID: session.accountID),
                           error != subscription.lastCheck?.error {
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("downloads.auto.\(subscription.seriesID)")
            }
            if enabled {
                AutoDownloadCheckButton(library: library, session: session)
                    .accessibilityIdentifier("downloads.auto.checkNow")
            } else {
                Text("Auto-download is paused in Download Settings.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct AutoDownloadSubscriptionView: View {
    let library: DownloadLibrary
    let session: ServerSession
    let seriesID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.authorizesAutoDownload) private var authorizesAutoDownload
    @AppStorage(AutoDownloadPreferences.enabledKey) private var enabled = true

    private var subscription: AutoDownloadSubscription? {
        library.autoDownloadSubscription(seriesID: seriesID, accountID: session.accountID)
    }

    var body: some View {
        Form {
            if let subscription {
                Section {
                    LabeledContent("Download Quality", value: subscription.quality.title)
                    AutoDownloadCheckLabel(check: subscription.lastCheck)
                    if let error = library.autoDownloadError(seriesID: seriesID, accountID: session.accountID),
                       error != subscription.lastCheck?.error {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                    if enabled {
                        AutoDownloadCheckButton(library: library, session: session, seriesID: seriesID)
                    } else {
                        Text("Auto-download is paused in Download Settings.").font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(subscription.title)
                } footer: {
                    if subscription.quality != .original {
                        Text("Transcoded episodes download while Moonfin is open.")
                    }
                }
                Section {
                    Button("Stop Auto-download", role: .destructive) {
                        guard authorizesAutoDownload(session) else { return }
                        if library.stopFollowingNewEpisodes(seriesID: seriesID, accountID: session.accountID) { dismiss() }
                    }
                    .accessibilityIdentifier("autoDownloads.stop")
                }
            }
        }
        .navigationTitle("Auto-download")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AutoDownloadCheckLabel: View {
    let check: AutoDownloadCheck?

    var body: some View {
        if let check {
            HStack {
                Text(check.result)
                Spacer()
                Text(check.checkedAt, style: .relative)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Last check \(check.checkedAt, style: .relative). \(check.result)"))
        } else {
            Text("Not checked yet").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct AutoDownloadCheckButton: View {
    let library: DownloadLibrary
    let session: ServerSession
    var seriesID: String? = nil
    @Environment(\.authorizesAutoDownload) private var authorizesAutoDownload

    private var checking: Bool { library.checkingFollowedEpisodes(for: session.accountID) }

    var body: some View {
        Button {
            Task {
                await library.refreshFollowedEpisodes(session: session, onlySeriesID: seriesID) {
                    authorizesAutoDownload(session)
                }
            }
        } label: {
            if checking {
                HStack {
                    ProgressView()
                    Text("Checking for new episodes")
                }
            } else {
                Label("Check Now", systemImage: "arrow.clockwise")
            }
        }
        .disabled(checking)
    }
}
#endif
