#if os(iOS)
import Foundation
import SwiftUI
import UIKit
import UserNotifications

struct DownloadNetworkPolicy {
    static let wifiOnlyKey = "downloadWiFiOnly"

    enum WiFiAvailability: Equatable {
        case unknown
        case unavailable
        case available
    }

    let wifiOnly: Bool
    let availability: WiFiAvailability

    var rejection: String? {
        guard wifiOnly else { return nil }
        switch availability {
        case .unknown: return String(localized: "Checking Wi-Fi. Try again in a moment.")
        case .unavailable: return String(localized: "Connect to Wi-Fi to start this download.")
        case .available: return nil
        }
    }

    func applyingRestriction(to request: URLRequest) -> URLRequest {
        guard wifiOnly else { return request }
        var restricted = request
        restricted.allowsCellularAccess = false
        return restricted
    }
}

struct DownloadTransportPreferences: Codable, Equatable, Sendable {
    var quality: OfflineDownloadQuality
    var wifiOnly: Bool
    var storageLimitMB: Int

    static func legacy(in defaults: UserDefaults) -> Self {
        Self(quality: .smartDefault(defaults.string(forKey: OfflineDownloadQuality.smartDefaultKey)),
             wifiOnly: defaults.bool(forKey: DownloadNetworkPolicy.wifiOnlyKey),
             storageLimitMB: max(0, defaults.integer(forKey: DownloadStoragePolicy.limitMBKey)))
    }
}

struct DownloadTransportPreferencesByAccount {
    static let storageKey = "downloadTransportPreferencesByAccount"

    private var values: [String: DownloadTransportPreferences]

    init(data: Data) {
        values = (try? JSONDecoder().decode([String: DownloadTransportPreferences].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(values)) ?? Data() }

    func effective(for accountID: String?, legacy: DownloadTransportPreferences) -> DownloadTransportPreferences {
        accountID.flatMap { values[$0] } ?? legacy
    }

    mutating func set(_ preferences: DownloadTransportPreferences, for accountID: String) {
        values[accountID] = preferences
    }

    @MainActor
    static func supports(_ accountID: String) -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone && accountID.hasPrefix(ServerKind.jellyfin.rawValue + "|")
    }

    @MainActor
    static func current(for accountID: String, in defaults: UserDefaults = .standard) -> DownloadTransportPreferences {
        let legacy = DownloadTransportPreferences.legacy(in: defaults)
        guard supports(accountID) else { return legacy }
        return Self(data: defaults.data(forKey: storageKey) ?? Data()).effective(for: accountID, legacy: legacy)
    }
}

enum ManualDownloadRemovalMode: Int, Codable, CaseIterable {
    case never = -1
    case ask = -2
    case immediately = 0
    case afterDay = 24
    case afterWeek = 168

    var title: String {
        if self == .ask { return String(localized: LocalizedStringResource("Ask me")) }
        return AutoDownloadRemovalDelay.setting(rawValue).title
    }

    var isTimed: Bool { rawValue >= 0 }
}

struct ManualDownloadRemovalPreferences {
    static let storageKey = "downloads.askBeforeRemovingWatched"

    struct Rule: Codable, Equatable {
        var mode = ManualDownloadRemovalMode.never
        var enabledAt: Date?
        var keptSeries: Set<String> = []

        func allowsRemoval(after playedAt: Date, downloadedAt: Date, now: Date) -> Bool {
            guard mode.isTimed, let enabledAt, playedAt > enabledAt, playedAt > downloadedAt else { return false }
            return now.timeIntervalSince(playedAt) >= TimeInterval(mode.rawValue) * 3600
        }
    }

    private var viewers: [String: Rule]

    init(data: Data) {
        if let rules = try? JSONDecoder().decode([String: Rule].self, from: data) {
            viewers = rules
        } else {
            let legacy = Set((try? JSONDecoder().decode([String].self, from: data)) ?? [])
            viewers = Dictionary(uniqueKeysWithValues: legacy.map { ($0, Rule(mode: .ask)) })
        }
    }

    var data: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(viewers)) ?? Data()
    }

    func rule(for viewer: String) -> Rule { viewers[viewer] ?? Rule() }

    func asks(for viewer: String) -> Bool { rule(for: viewer).mode == .ask }

    mutating func setRule(_ mode: ManualDownloadRemovalMode, for viewer: String, now: Date) {
        var rule = rule(for: viewer)
        if mode.isTimed && !rule.mode.isTimed { rule.enabledAt = now }
        rule.mode = mode
        viewers[viewer] = rule
    }

    mutating func setSeriesKept(_ keep: Bool, seriesID: String, for viewer: String) {
        var rule = rule(for: viewer)
        if keep { rule.keptSeries.insert(seriesID) } else { rule.keptSeries.remove(seriesID) }
        viewers[viewer] = rule
    }
}

struct ManualDownloadSeriesKeepButton: View {
    @Environment(Accounts.self) private var accounts: Accounts?
    @AppStorage(ManualDownloadRemovalPreferences.storageKey) private var removalData = Data()
    let seriesID: String
    let accountID: String

    var body: some View {
        if let accounts, let active = accounts.active, active.accountID == accountID,
           DownloadTransportPreferencesByAccount.supports(accountID), !accounts.kidsMode.isEnabled,
           !seriesID.isEmpty {
            let revision = accounts.activeProfileRevision
            let rule = ManualDownloadRemovalPreferences(data: removalData).rule(for: accountID)
            if rule.mode != .never {
                let kept = rule.keptSeries.contains(seriesID)
                Button {
                    guard accounts.active == active, accounts.activeProfileRevision == revision,
                          !accounts.kidsMode.isEnabled else { return }
                    var preferences = ManualDownloadRemovalPreferences(data: removalData)
                    let current = preferences.rule(for: accountID)
                    guard current.mode != .never, current.keptSeries.contains(seriesID) == kept else { return }
                    preferences.setSeriesKept(!kept, seriesID: seriesID, for: accountID)
                    removalData = preferences.data
                } label: {
                    if kept { Label("Allow Automatic Removal", systemImage: "pin.slash") }
                    else { Label("Keep Downloaded", systemImage: "pin") }
                }
                .accessibilityIdentifier("downloads.series.keep")
            }
        }
    }
}

struct DownloadSettingsView: View {
    @Environment(DownloadLibrary.self) private var downloads
    @Environment(Accounts.self) private var accounts
    @AppStorage(DownloadTransportPreferencesByAccount.storageKey) private var accountTransportData = Data()
    @AppStorage(ManualDownloadRemovalPreferences.storageKey) private var manualRemovalData = Data()
    @AppStorage(DownloadActivity.preferenceKey) private var reportActivity = true
    @AppStorage(DownloadNetworkPolicy.wifiOnlyKey) private var wifiOnly = false
    @AppStorage(DownloadStoragePolicy.limitMBKey) private var storageLimitMB = 0
    @AppStorage(DownloadQueuePolicy.preferenceKey) private var maximumConcurrent = DownloadQueuePolicy.defaultLimit
    @AppStorage(OfflineDownloadQuality.smartDefaultKey) private var smartDefaultQuality = OfflineDownloadQuality.original.rawValue
    @AppStorage(AutoDownloadPreferences.enabledKey) private var autoDownloadsEnabled = true
    @AppStorage(AutoDownloadBackgroundRefresh.enabledKey) private var backgroundRefreshEnabled = false
    @AppStorage(AutoDownloadPreferences.keepUnwatchedKey) private var keepUnwatched = AutoDownloadPlanner.defaultKeepUnwatched
    @AppStorage(AutoDownloadRemovalDelay.preferenceKey) private var removeWatched = AutoDownloadRemovalDelay.never

    private var scopedAccount: ServerSession? {
        guard let account = accounts.active, DownloadTransportPreferencesByAccount.supports(account.accountID),
              !accounts.kidsMode.isEnabled else { return nil }
        return account
    }

    private func transportBinding<Value>(_ field: WritableKeyPath<DownloadTransportPreferences, Value>,
                                         legacy: Binding<Value>) -> Binding<Value> {
        guard let account = scopedAccount else { return legacy }
        let revision = accounts.activeProfileRevision
        return Binding {
            let defaults = DownloadTransportPreferences(quality: .smartDefault(smartDefaultQuality),
                                                       wifiOnly: wifiOnly, storageLimitMB: storageLimitMB)
            return DownloadTransportPreferencesByAccount(data: accountTransportData)
                .effective(for: account.accountID, legacy: defaults)[keyPath: field]
        } set: { value in
            guard scopedAccount == account, accounts.activeProfileRevision == revision else { return }
            var updated = DownloadTransportPreferencesByAccount.current(for: account.accountID)
            updated[keyPath: field] = value
            var policies = DownloadTransportPreferencesByAccount(data: accountTransportData)
            policies.set(updated, for: account.accountID)
            accountTransportData = policies.data
        }
    }

    private func watchedDownloadRemoval(_ account: ServerSession) -> Binding<ManualDownloadRemovalMode> {
        let revision = accounts.activeProfileRevision
        return Binding {
            ManualDownloadRemovalPreferences(data: manualRemovalData).rule(for: account.accountID).mode
        } set: { value in
            guard scopedAccount == account, accounts.activeProfileRevision == revision else { return }
            var preferences = ManualDownloadRemovalPreferences(data: manualRemovalData)
            preferences.setRule(value, for: account.accountID, now: .now)
            manualRemovalData = preferences.data
        }
    }

    private var qualitySelection: Binding<OfflineDownloadQuality> {
        transportBinding(\.quality, legacy: Binding(get: { OfflineDownloadQuality.smartDefault(smartDefaultQuality) },
                                                     set: { smartDefaultQuality = $0.rawValue }))
    }

    private var allowsBackgroundRefresh: Bool {
        if autoDownloadsEnabled { return true }
        guard let session = accounts.active, GlobalSmartDownloadClient.supports(session.kind) else { return false }
        return downloads.hasBackgroundAutomaticDownloadWork(for: session.accountID, followEnabled: false,
                                                            smartQuality: qualitySelection.wrappedValue)
    }

    private var concurrencySelection: Binding<Int> {
        Binding(get: { DownloadQueuePolicy.effectiveLimit(maximumConcurrent) }, set: { limit in
            maximumConcurrent = limit
            downloads.downloadConcurrencyChanged()
        })
    }

    var body: some View {
        Form {
            Section {
                Picker("Default Download Quality", selection: qualitySelection) {
                    ForEach(OfflineDownloadQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.defaultQuality")
            } header: {
                Text("Quality")
            } footer: {
                Text("Smart Downloads uses this quality for new episodes. Transcoded episodes download while Moonfin is open.")
            }
            if let session = accounts.active, GlobalSmartDownloadClient.supports(session.kind) {
                GlobalSmartDownloadSettingsSection(accountID: session.accountID)
            }
            Section("Network") {
                Toggle("Wi-Fi Only Downloads", isOn: transportBinding(\.wifiOnly, legacy: $wifiOnly))
                    .accessibilityIdentifier("settings.downloads.wifiOnly")
            }
            Section("Transfers") {
                Picker("Concurrent Downloads", selection: concurrencySelection) {
                    ForEach(DownloadQueuePolicy.options, id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.maximumConcurrent")
                if let kind = accounts.active?.kind, DownloadActivity.supports(kind) {
                    Toggle(isOn: $reportActivity) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Show Downloads on the Server")
                            Text("Let server administrators see transcoded downloads in the server dashboard.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings.downloads.reportActivity")
                }
            }
            let storage = transportBinding(\.storageLimitMB, legacy: $storageLimitMB)
            Section("Storage") {
                Picker("Storage Limit", selection: storage) {
                    ForEach(DownloadStoragePolicy.options(including: storage.wrappedValue), id: \.self) { amount in
                        Text(storageLimitTitle(amount)).tag(amount)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.storageLimit")
                if let account = scopedAccount {
                    Picker("Remove Watched Downloads", selection: watchedDownloadRemoval(account)) {
                        ForEach(ManualDownloadRemovalMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("settings.downloads.removeWatchedAsk")
                }
                DownloadNotificationAccessRow()
            }
            Section {
                Toggle("Auto-download New Episodes", isOn: $autoDownloadsEnabled)
                    .accessibilityIdentifier("settings.downloads.auto.enabled")
                Toggle("Background App Refresh", isOn: $backgroundRefreshEnabled)
                    .disabled(!allowsBackgroundRefresh)
                    .accessibilityIdentifier("settings.downloads.auto.background")
                Picker("Unwatched Episodes to Keep", selection: $keepUnwatched) {
                    ForEach(AutoDownloadPreferences.keepUnwatchedChoices, id: \.self) { count in
                        Text(count == 0 ? String(localized: "Keep All") : count.formatted()).tag(count)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.auto.keepUnwatched")
                Picker("Delete Watched Episodes", selection: $removeWatched) {
                    ForEach(AutoDownloadRemovalDelay.allCases, id: \.self) { delay in
                        Text(delay.title).tag(delay)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.auto.removeWatched")
            } footer: {
                Text("Pausing keeps your followed series and saved episodes. Background checks use Original quality and require a saved profile that opens without a PIN. iOS chooses when to check.")
            }
            if let account = scopedAccount {
                let revision = accounts.activeProfileRevision
                Section {
                    NavigationLink("Download Settings Sync") {
                        MoonbaseDownloadPolicyView(session: account) {
                            scopedAccount == account && accounts.activeProfileRevision == revision
                        }
                    }
                    .accessibilityIdentifier("settings.downloads.sync")
                }
            }
        }
        .navigationTitle("Download Settings")
    }

    private func storageLimitTitle(_ amount: Int) -> String {
        guard amount > 0 else { return String(localized: "No Limit") }
        let capacity = (Double(amount) / 1_024).formatted(.number.precision(.fractionLength(0...3)))
        return String(localized: "\(capacity) GB")
    }
}
private struct DownloadNotificationAccessRow: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        Group {
            if let status, DownloadStorageAlerts.allowsPosting(status) {
                LabeledContent("Download Notifications", value: "Allowed")
                    .accessibilityIdentifier("settings.downloads.notifications.allowed")
            } else if status == .notDetermined {
                Button("Enable Download Notifications") {
                    Task {
                        await SeerrSystemNotifications.shared.requestAuthorizationIfNeeded()
                        await readAuthorization()
                    }
                }
                .accessibilityIdentifier("settings.downloads.notifications.permission")
            } else if status != nil {
                Button("Open Notification Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                .accessibilityIdentifier("settings.downloads.notifications.permission")
            } else {
                LabeledContent("Download Notifications") { ProgressView() }
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await readAuthorization() }
        }
    }

    private func readAuthorization() async {
        let current = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        if !Task.isCancelled { status = current }
    }
}
#endif
