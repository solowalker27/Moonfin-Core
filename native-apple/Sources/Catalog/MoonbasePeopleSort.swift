#if os(iOS) || os(tvOS)
import Foundation

struct MoonbasePeopleSortClient {
    typealias Order = PersonFilmographySortPreferences.Order

    enum ReadProfile: String {
        case global
        case tv
    }

    struct Snapshot: Equatable {
        let revision: Int64?
        let rawOrder: String?
        let source: ReadProfile?

        var order: Order? { rawOrder.flatMap(Order.init(rawValue:)) }
    }

    let server: MediaServer

    private static let settings = ["Moonfin", "Settings"]
    private static let field = "personPageSortOption"

    @MainActor
    func supportsSync(whileCurrent: () -> Bool) async throws -> Bool {
        let status = try await read(["Moonfin", "Ping"], whileCurrent: whileCurrent)
        return MoonbaseHomeJSON.boolean("installed", in: status) == true
            && MoonbaseHomeJSON.boolean("settingsSyncEnabled", in: status) == true
    }

    @MainActor
    func snapshot(whileCurrent: () -> Bool) async throws -> Snapshot {
        try await snapshot(for: .global, whileCurrent: whileCurrent)
    }

    @MainActor
    private func snapshot(for profile: ReadProfile, whileCurrent: () -> Bool) async throws -> Snapshot {
        let raw: [String: Any]
        do {
            raw = try await read(Self.settings, whileCurrent: whileCurrent)
        } catch MediaServerError.http(404) {
            return Snapshot(revision: nil, rawOrder: nil, source: nil)
        }
        guard let revision = MoonbaseHomeJSON.positiveRevision(in: raw) else { throw MediaServerError.invalidResponse }
        func ownedOrder(_ key: ReadProfile) throws -> String? {
            let value = MoonbaseHomeJSON.value(key.rawValue, in: raw)
            if value == nil || value is NSNull { return nil }
            guard let owned = value as? [String: Any] else { throw MediaServerError.invalidResponse }
            return try Self.readOrder(owned)
        }
        if profile == .tv, let order = try ownedOrder(.tv) {
            return Snapshot(revision: revision, rawOrder: order, source: .tv)
        }
        let global = try ownedOrder(.global)
        return Snapshot(revision: revision, rawOrder: global, source: global == nil ? nil : .global)
    }

    @MainActor
    func verifiedOrder(for profile: ReadProfile = .global, whileCurrent: () -> Bool) async throws -> Order? {
        let initial = try await snapshot(for: profile, whileCurrent: whileCurrent)
        guard initial.rawOrder != nil else { return nil }
        guard let order = initial.order else { throw SyncError.unsupported }
        let resolved = try await read(Self.settings + ["Resolved", profile.rawValue], whileCurrent: whileCurrent)
        guard try Self.readOrder(resolved) == order.rawValue,
              initial == (try await snapshot(for: profile, whileCurrent: whileCurrent)) else { throw SyncError.changed }
        return order
    }

    @MainActor
    func submit(_ order: Order, reviewing verified: Snapshot, willSubmit: () -> Void, whileCurrent: () -> Bool) async throws {
        let latest = try await snapshot(whileCurrent: whileCurrent)
        guard latest == verified else { throw SyncError.changed }
        guard latest.rawOrder == nil || latest.order != nil else { throw SyncError.unsupported }
        guard latest.order != order else { return }
        let body = try JSONSerialization.data(withJSONObject: [
            "clientId": "moonfin-native-apple", "profile": [Self.field: order.rawValue],
        ])
        let request = try server.request(path: Self.settings + ["Profile", "global"], method: "POST", body: body)
        try checkScope(whileCurrent)
        willSubmit()
        let response = try await receive(request, whileCurrent: whileCurrent)
        guard MoonbaseHomeJSON.boolean("success", in: response) == true else { throw MediaServerError.invalidResponse }
    }

    @MainActor
    private func read(_ path: [String], whileCurrent: () -> Bool) async throws -> [String: Any] {
        let request = try server.request(path: path)
        return try await receive(request, whileCurrent: whileCurrent)
    }

    @MainActor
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

    private static func readOrder(_ profile: [String: Any]) throws -> String? {
        let value = MoonbaseHomeJSON.value(field, in: profile)
        if value == nil || value is NSNull { return nil }
        guard let order = value as? String else { throw MediaServerError.invalidResponse }
        return order
    }

    enum SyncError: LocalizedError {
        case changed, unsupported, unconfirmed

        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "The shared Moonbase People sort changed. Review it again.")
            case .unsupported: String(localized: "This version of Moonfin can’t use the saved Moonbase People sort.")
            case .unconfirmed: String(localized: "Moonbase couldn’t confirm the shared People sort.")
            }
        }
    }
}
#endif

#if os(iOS)
import SwiftUI

struct MoonbasePeopleSortView: View {
    private typealias Order = PersonFilmographySortPreferences.Order
    private typealias Snapshot = MoonbasePeopleSortClient.Snapshot

    private struct Review {
        let order: Order
        let snapshot: Snapshot
    }

    private enum Action {
        case read, review, publish(Review), verify(Order)
    }

    let session: ServerSession
    let isOwnerCurrent: @MainActor () -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PersonFilmographySortPreferences.storageKey) private var data = Data()
    @State private var available: Bool?
    @State private var status: LocalizedStringResource?
    @State private var error: String?
    @State private var review: Review?
    @State private var pendingReceipt: Order?
    @State private var work: Task<Void, Never>?

    private var current: Bool { scenePhase == .active && isOwnerCurrent() }
    private var client: MoonbasePeopleSortClient { .init(server: MediaServer(session: session)) }
    private var localOrder: Order { PersonFilmographySortPreferences(data: data).order(for: session) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("On This iPhone") { Text(localOrder.title) }
                    if available == true, current {
                        if let pendingReceipt {
                            Button("Verify Publish", systemImage: "checkmark.circle") { run(.verify(pendingReceipt)) }
                                .accessibilityIdentifier("person-sort-sync.verify")
                        } else {
                            Button("Import from Moonbase", systemImage: "arrow.down") { run(.read) }
                                .accessibilityIdentifier("person-sort-sync.import")
                            Button("Publish to Moonbase", systemImage: "arrow.up") { run(.review) }
                                .accessibilityIdentifier("person-sort-sync.publish")
                        }
                    }
                    if work != nil || (available == nil && current) {
                        ProgressView("Checking Moonbase…")
                    } else if available != true || !current {
                        Text("People Sort Sync Unavailable").foregroundStyle(.secondary)
                    } else if let status {
                        Text(status).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Share your People sort with devices using your Moonbase Global profile.")
                }
                .disabled(work != nil)
            }
            .navigationTitle("People Sort Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(work != nil) }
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
            .onDisappear { work?.cancel() }
            .interactiveDismissDisabled(work != nil)
            .alert("Publish People Sort?", isPresented: Binding(get: { review != nil }, set: {
                if !$0 { review = nil }
            }), presenting: review) { review in
                Button("Cancel", role: .cancel) {}
                Button("Publish") { run(.publish(review)) }
            } message: { review in
                Text("Use \(Text(review.order.title)) on your Moonbase Global profile.")
            }
            .alert("Couldn’t Sync People Sort", isPresented: Binding(get: { error != nil }, set: {
                if !$0 { error = nil }
            })) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func run(_ action: Action) {
        guard current, available == true, work == nil else { return }
        let initial = localOrder
        func canSync() -> Bool { current && localOrder == initial }
        status = nil
        work = Task {
            defer { work = nil }
            do {
                switch action {
                case .read:
                    let order = try await client.verifiedOrder(whileCurrent: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    guard let order else {
                        status = "Moonbase has no shared People sort."
                        return
                    }
                    var preferences = PersonFilmographySortPreferences(data: data)
                    if order != initial {
                        preferences.set(order, for: session)
                        data = preferences.data
                    }
                    status = "People sort imported from Moonbase."
                case .review:
                    let snapshot = try await client.snapshot(whileCurrent: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    guard snapshot.rawOrder == nil || snapshot.order != nil else { throw MoonbasePeopleSortClient.SyncError.unsupported }
                    if snapshot.order == initial {
                        status = "Moonbase People sort is already up to date."
                    } else {
                        review = Review(order: initial, snapshot: snapshot)
                    }
                case .publish(let review):
                    guard review.order == initial else { return }
                    try await client.submit(review.order, reviewing: review.snapshot, willSubmit: { pendingReceipt = review.order },
                                            whileCurrent: canSync)
                    guard try await client.verifiedOrder(whileCurrent: canSync) == review.order else {
                        throw MoonbasePeopleSortClient.SyncError.unconfirmed
                    }
                    guard !Task.isCancelled, canSync() else { return }
                    pendingReceipt = nil
                    status = "People sort published to Moonbase."
                case .verify(let order):
                    guard pendingReceipt == order else { return }
                    guard try await client.verifiedOrder(whileCurrent: canSync) == order else {
                        throw MoonbasePeopleSortClient.SyncError.unconfirmed
                    }
                    guard !Task.isCancelled, canSync() else { return }
                    pendingReceipt = nil
                    status = "People sort verified on Moonbase."
                }
            } catch where !Task.isCancelled && canSync() && !(error is CancellationError) {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
#endif
