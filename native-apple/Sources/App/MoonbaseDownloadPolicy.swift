#if os(iOS)
import CoreFoundation
import SwiftUI

@MainActor
struct MoonbaseDownloadPolicyClient {
    struct Policy: Equatable {
        var quality: String?
        var wifiOnly: Bool?
        var storageLimitMB: Int?

        private static let qualityKey = "defaultDownloadQuality"
        private static let wifiKey = "downloadWifiOnly"
        private static let storageKey = "downloadStorageLimitMb"

        init(quality: String? = nil, wifiOnly: Bool? = nil, storageLimitMB: Int? = nil) {
            self.quality = quality
            self.wifiOnly = wifiOnly
            self.storageLimitMB = storageLimitMB
        }

        init(json: [String: Any]) throws {
            quality = try Self.field(Self.qualityKey, in: json) { $0 as? String }
            wifiOnly = try Self.field(Self.wifiKey, in: json) {
                guard let number = $0 as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                return number.boolValue
            }
            storageLimitMB = try Self.field(Self.storageKey, in: json) {
                guard let number = $0 as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let count = number as? Int, (0...Int(Int32.max)).contains(count) else { return nil }
                return count
            }
        }

        private static func field<T>(_ key: String, in json: [String: Any], cast: (Any) -> T?) throws -> T? {
            let keys = json.keys.filter { $0.caseInsensitiveCompare(key) == .orderedSame }
            guard keys.count <= 1 else { throw MediaServerError.invalidResponse }
            guard let key = keys.first, let value = json[key], !(value is NSNull) else { return nil }
            guard let typed = cast(value) else { throw MediaServerError.invalidResponse }
            return typed
        }

        var json: [String: Any] {
            var result: [String: Any] = [:]
            result[Self.qualityKey] = quality
            result[Self.wifiKey] = wifiOnly
            result[Self.storageKey] = storageLimitMB
            return result
        }

        var qualityIsUnsupported: Bool {
            quality != nil && quality.flatMap(OfflineDownloadQuality.init(rawValue:)) == nil
        }

        func inheriting(_ fallback: Self) -> Self {
            Self(quality: quality ?? fallback.quality, wifiOnly: wifiOnly ?? fallback.wifiOnly,
                 storageLimitMB: storageLimitMB ?? fallback.storageLimitMB)
        }

        func applying(to local: DownloadTransportPreferences) -> DownloadTransportPreferences {
            .init(quality: quality.flatMap(OfflineDownloadQuality.init(rawValue:)) ?? local.quality,
                  wifiOnly: wifiOnly ?? local.wifiOnly, storageLimitMB: storageLimitMB ?? local.storageLimitMB)
        }

        func changes(to local: DownloadTransportPreferences) -> Self {
            Self(quality: !qualityIsUnsupported && quality != local.quality.rawValue ? local.quality.rawValue : nil,
                 wifiOnly: wifiOnly != local.wifiOnly ? local.wifiOnly : nil,
                 storageLimitMB: storageLimitMB != local.storageLimitMB ? local.storageLimitMB : nil)
        }

        func contains(_ fields: Self) -> Bool { fields.inheriting(self) == self }
    }

    struct Snapshot: Equatable {
        let revision: Int64?
        let global: Policy
        let mobile: Policy

        var effective: Policy { mobile.inheriting(global) }
    }

    let server: MediaServer

    private static let settings = ["Moonfin", "Settings"]

    func supportsSync(whileCurrent: () -> Bool) async throws -> Bool {
        let ping = try await read(["Moonfin", "Ping"], whileCurrent: whileCurrent)
        return MoonbaseHomeJSON.boolean("installed", in: ping) == true
            && MoonbaseHomeJSON.boolean("settingsSyncEnabled", in: ping) == true
    }

    func snapshot(whileCurrent: () -> Bool) async throws -> Snapshot {
        let original = try await readProfiles(whileCurrent: whileCurrent)
        let resolved: Policy
        do {
            let json = try await read(Self.settings + ["Resolved", "mobile"], whileCurrent: whileCurrent)
            resolved = try Policy(json: json)
        } catch MediaServerError.http(404) where original.revision == nil {
            resolved = Policy()
        }
        guard resolved == original.effective,
              original == (try await readProfiles(whileCurrent: whileCurrent)) else { throw SyncError.changed }
        return original
    }

    func submit(_ patch: Policy, reviewing reviewed: Snapshot, willSubmit: () -> Void,
                whileCurrent: () -> Bool) async throws {
        guard reviewed == (try await snapshot(whileCurrent: whileCurrent)) else { throw SyncError.changed }
        try checkScope(whileCurrent)
        let body = try JSONSerialization.data(withJSONObject: ["clientId": "moonfin-native-apple", "profile": patch.json])
        let request = try server.request(path: Self.settings + ["Profile", "mobile"], method: "POST", body: body)
        willSubmit()
        let receipt = try await receive(request, whileCurrent: whileCurrent)
        guard MoonbaseHomeJSON.boolean("success", in: receipt) == true else { throw SyncError.unconfirmed }
    }

    func verify(_ patch: Policy, whileCurrent: () -> Bool) async throws {
        let confirmed = try await snapshot(whileCurrent: whileCurrent)
        guard confirmed.mobile.contains(patch), confirmed.effective.contains(patch) else { throw SyncError.unconfirmed }
    }

    private func readProfiles(whileCurrent: () -> Bool) async throws -> Snapshot {
        let response: [String: Any]
        do {
            response = try await read(Self.settings, whileCurrent: whileCurrent)
        } catch MediaServerError.http(404) {
            return Snapshot(revision: nil, global: Policy(), mobile: Policy())
        }
        func profile(_ name: String) throws -> Policy {
            let keys = response.keys.filter { $0.caseInsensitiveCompare(name) == .orderedSame }
            guard keys.count <= 1 else { throw MediaServerError.invalidResponse }
            guard let key = keys.first, let value = response[key], !(value is NSNull) else { return Policy() }
            guard let json = value as? [String: Any] else { throw MediaServerError.invalidResponse }
            return try Policy(json: json)
        }
        guard let revision = MoonbaseHomeJSON.positiveRevision(in: response) else { throw MediaServerError.invalidResponse }
        return Snapshot(revision: revision, global: try profile("global"), mobile: try profile("mobile"))
    }

    private func read(_ path: [String], whileCurrent: () -> Bool) async throws -> [String: Any] {
        try await receive(server.request(path: path), whileCurrent: whileCurrent)
    }

    private func receive(_ prepared: URLRequest, whileCurrent: () -> Bool) async throws -> [String: Any] {
        try checkScope(whileCurrent)
        guard let url = prepared.url, PlaybackHTTP.sameOrigin(url, server.session.baseURL) else { throw MediaServerError.invalidURL }
        var request = prepared
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        try checkScope(whileCurrent)
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                        limit: 4 * 1_024 * 1_024, oversizedError: MediaServerError.invalidResponse)
        try checkScope(whileCurrent)
        return try MoonbaseHomeJSON.object(data)
    }

    private func checkScope(_ whileCurrent: () -> Bool) throws {
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty else {
            throw MediaServerError.http(403)
        }
    }

    enum SyncError: LocalizedError {
        case changed, unconfirmed

        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "Moonbase download settings changed. Review them again.")
            case .unconfirmed: String(localized: "Moonbase couldn’t confirm the published download settings.")
            }
        }
    }
}

struct MoonbaseDownloadPolicyView: View {
    private typealias Client = MoonbaseDownloadPolicyClient

    private struct Review {
        let local: DownloadTransportPreferences
        let patch: Client.Policy
        let snapshot: Client.Snapshot
    }

    private enum Action {
        case read, review, publish(Review), verify(Client.Policy)
    }

    let session: ServerSession
    let isOwnerCurrent: @MainActor () -> Bool

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DownloadTransportPreferencesByAccount.storageKey) private var accountData = Data()
    @State private var visible = false
    @State private var available: Bool?
    @State private var status: LocalizedStringResource?
    @State private var unsupportedQuality = false
    @State private var error: String?
    @State private var review: Review?
    @State private var pendingReceipt: Client.Policy?
    @State private var work: Task<Void, Never>?

    private var current: Bool { visible && scenePhase == .active && isOwnerCurrent() }
    private var client: Client { .init(server: MediaServer(session: session)) }
    private var local: DownloadTransportPreferences {
        DownloadTransportPreferencesByAccount.current(for: session.accountID)
    }

    var body: some View {
        Form {
            Section {
                if available == true, current {
                    if let pendingReceipt {
                        Button("Verify Publish", systemImage: "checkmark.circle") { run(.verify(pendingReceipt)) }
                            .accessibilityIdentifier("download-policy-sync.verify")
                    } else {
                        Button("Import from Moonbase", systemImage: "arrow.down") { run(.read) }
                            .accessibilityIdentifier("download-policy-sync.import")
                        Button("Publish to Moonbase", systemImage: "arrow.up") { run(.review) }
                            .accessibilityIdentifier("download-policy-sync.publish")
                    }
                }
                if work != nil || (available == nil && current) {
                    ProgressView("Checking Moonbase…")
                } else if available != true || !current {
                    Text("Download Settings Sync Unavailable").foregroundStyle(.secondary)
                } else if let status {
                    Text(status).foregroundStyle(.secondary)
                }
                if unsupportedQuality {
                    Text("The saved Moonbase download quality requires a newer version of Moonfin.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Share quality, Wi-Fi and storage settings with devices using your Moonbase Mobile profile.")
            }
            .disabled(work != nil)
        }
        .navigationTitle("Download Settings Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            review = nil
            work?.cancel()
        }
        .task(id: current) {
            guard current else { return }
            available = nil
            let supported = (try? await client.supportsSync { current }) == true
            guard !Task.isCancelled, current else { return }
            available = supported
        }
        .onChange(of: current) { _, active in
            if !active {
                review = nil
                work?.cancel()
            }
        }
        .alert("Publish Download Settings?", isPresented: Binding(get: { review != nil }, set: {
            if !$0 { review = nil }
        }), presenting: review) { review in
            Button("Cancel", role: .cancel) {}
            Button("Publish") { run(.publish(review)) }
        } message: { _ in
            Text("Use this iPhone’s download settings on your Moonbase Mobile profile.")
        }
        .alert("Couldn’t Sync Downloads", isPresented: Binding(get: { error != nil }, set: {
            if !$0 { error = nil }
        })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func run(_ action: Action) {
        guard current, available == true, work == nil else { return }
        let initial = local
        func canSync() -> Bool { current && local == initial }
        status = nil
        work = Task {
            defer { work = nil }
            do {
                switch action {
                case .read:
                    let saved = try await client.snapshot(whileCurrent: canSync)
                    guard canSync(), !Task.isCancelled else { return }
                    let policy = saved.effective
                    unsupportedQuality = policy.qualityIsUnsupported
                    let imported = policy.applying(to: initial)
                    if imported != initial {
                        var accounts = DownloadTransportPreferencesByAccount(data: accountData)
                        accounts.set(imported, for: session.accountID)
                        accountData = accounts.data
                    }
                    status = "Download settings imported from Moonbase."
                case .review:
                    let snapshot = try await client.snapshot(whileCurrent: canSync)
                    guard canSync(), !Task.isCancelled else { return }
                    unsupportedQuality = snapshot.effective.qualityIsUnsupported
                    let patch = snapshot.effective.changes(to: initial)
                    if patch == .init() {
                        status = "Moonbase download settings are already up to date."
                    } else {
                        review = Review(local: initial, patch: patch, snapshot: snapshot)
                    }
                case .publish(let review):
                    guard review.local == initial else { return }
                    try await client.submit(review.patch, reviewing: review.snapshot,
                                            willSubmit: { pendingReceipt = review.patch }, whileCurrent: canSync)
                    try await client.verify(review.patch, whileCurrent: canSync)
                    guard canSync(), !Task.isCancelled else { return }
                    pendingReceipt = nil
                    status = "Download settings published to Moonbase."
                case .verify(let patch):
                    guard pendingReceipt == patch else { return }
                    try await client.verify(patch, whileCurrent: canSync)
                    guard canSync(), !Task.isCancelled else { return }
                    pendingReceipt = nil
                    status = "Download settings verified on Moonbase."
                }
            } catch where !Task.isCancelled && canSync() && !(error is CancellationError) {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
#endif
