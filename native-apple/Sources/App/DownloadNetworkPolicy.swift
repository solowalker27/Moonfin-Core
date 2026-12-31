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

struct ManualDownloadRemovalPreferences {
    static let storageKey = "downloads.askBeforeRemovingWatched"
    private var viewers: Set<String>

    init(data: Data) {
        viewers = Set((try? JSONDecoder().decode([String].self, from: data)) ?? [])
    }

    var data: Data { (try? JSONEncoder().encode(viewers.sorted())) ?? Data() }

    func asks(for viewer: String) -> Bool { viewers.contains(viewer) }

    mutating func setAsks(_ enabled: Bool, for viewer: String) {
        if enabled { viewers.insert(viewer) } else { viewers.remove(viewer) }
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

    private func askBeforeRemovingWatched(_ account: ServerSession) -> Binding<Bool> {
        let revision = accounts.activeProfileRevision
        return Binding {
            ManualDownloadRemovalPreferences(data: manualRemovalData).asks(for: account.accountID)
        } set: { value in
            guard scopedAccount == account, accounts.activeProfileRevision == revision else { return }
            var preferences = ManualDownloadRemovalPreferences(data: manualRemovalData)
            preferences.setAsks(value, for: account.accountID)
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
                    Picker("Remove Watched Downloads", selection: askBeforeRemovingWatched(account)) {
                        Text("Never").tag(false)
                        Text("Ask me").tag(true)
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
