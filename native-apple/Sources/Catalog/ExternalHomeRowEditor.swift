import SwiftUI

struct ExternalHomeRowsFeature {
    let client: ExternalChartsClient
    let kinds: [ExternalHomeRow.Kind]
    let supportsSettingsSync: Bool
    let supportsBuiltinHomeOrder: Bool
    let profileRevision: UUID

    var orderEndpoint: URL { client.companion?.baseURL ?? client.server.session.baseURL }

    @MainActor func isCurrent(in accounts: Accounts, accountID: String) -> Bool {
        guard !accounts.kidsMode.isEnabled, accounts.activeProfileRevision == profileRevision,
              let context = accounts.featureMoonbaseContext(for: accounts.active) else { return false }
        return context.session.accountID == accountID && context.session == client.server.session && context.companion == client.companion
    }
}

struct ExternalHomeRowsEditor: View {
    private struct MixedOrderPreview {
        let rows: [MoonbaseHomeOrderEntry]
        let startingLayout: Data
    }

    private struct ShelfVisibilityConfirmation {
        let preview: MoonbaseShelfVisibilityPreview
        let startingLayout: Data
    }

    private struct HomeOrderAdoption {
        let review: MoonbaseHomeOrderReview
        let startingLayout: Data
    }

    let accountID: String
    let feature: ExternalHomeRowsFeature?
    let homeOrderDefaults: [String]
    let managesExternalRows: Bool
    @Environment(Accounts.self) private var accounts
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var syncTask: Task<Void, Never>?
    @State private var syncResult: String?
    @State private var syncError: String?
    @State private var shelfVisibilityError: String?
    @State private var shelfVisibilityConfirmation: ShelfVisibilityConfirmation?
    @State private var shelfVisibilityPublishError: String?
    @State private var confirmsCancelRemovals = false
    @State private var orderConfirmation: [MoonbaseLinkedRowOrderEntry]?
    @State private var orderError: String?
    @State private var mixedOrderConfirmation: MixedOrderPreview?
    @State private var mixedOrderError: String?
    @State private var homeOrderAdoption: HomeOrderAdoption?
    @State private var homeOrderAdoptionError: String?

    private var layout: HomeLayout { HomeLayout(data: layoutData) }
    private var rows: [ExternalHomeRow] { layout.externalRows(accountID: accountID) }

    var body: some View {
        List {
            if kidsModePolicy.allows(.requests) {
                if let feature, let kind = feature.kinds.first {
                    Section {
                        NavigationLink {
                            ExternalHomeRowForm(accountID: accountID, feature: feature, initialKind: kind)
                        } label: {
                            Label("Add External Row", systemImage: "plus")
                        }
                        .accessibilityIdentifier("home.external-rows.add")
                    }
                }
                if let feature, feature.supportsSettingsSync, feature.isCurrent(in: accounts, accountID: accountID) {
                    Section {
                        Button("Sync With Moonbase", systemImage: "arrow.triangle.2.circlepath") {
                            syncTask = Task { await synchronize(using: feature) }
                        }
                        .accessibilityIdentifier("home.external-rows.sync")
                        if feature.supportsBuiltinHomeOrder && !layout.allowsPeerHomeOrder(accountID: accountID) {
                            Button("Use Moonbase Home Order", systemImage: "arrow.down.circle") {
                                syncTask = Task { await prepareHomeOrderAdoption(using: feature) }
                            }
                            .accessibilityIdentifier("home.layout-order.adopt")
                        }
                        if feature.supportsBuiltinHomeOrder && !availableVisibilityRows.isEmpty {
                            Button("Import Shelf Visibility", systemImage: "eye") {
                                syncTask = Task { await importShelfVisibility(using: feature) }
                            }
                            .accessibilityIdentifier("home.layout-visibility.import")
                            if layout.shelfVisibilitySubmission(accountID: accountID) != nil {
                                Button("Verify Published Shelf Visibility", systemImage: "checkmark.circle") {
                                    syncTask = Task { await verifyShelfVisibility(using: feature) }
                                }
                                .accessibilityIdentifier("home.layout-visibility.verify")
                            } else if !editedShelfVisibility.isEmpty {
                                Button("Publish Shelf Visibility", systemImage: "arrow.up.circle") {
                                    syncTask = Task { await prepareShelfVisibility(using: feature) }
                                }
                                .accessibilityIdentifier("home.layout-visibility.publish")
                            }
                        }
                        if linkedOrder(using: feature).count > 1 {
                            Button("Publish Linked Row Order", systemImage: "arrow.up.arrow.down.circle") {
                                orderConfirmation = linkedOrder(using: feature)
                            }
                            .accessibilityIdentifier("home.external-rows.order.publish")
                        }
                        if !mixedHomeOrder(using: feature).isEmpty {
                            Button("Publish Home Row Order", systemImage: "arrow.up.arrow.down.circle") {
                                syncTask = Task { await prepareMixedOrder(using: feature) }
                            }
                            .accessibilityIdentifier("home.external-rows.mixed-order.publish")
                        }
                        if syncTask != nil {
                            ProgressView(managesExternalRows ? "Syncing External Rows" : "Syncing Home Order")
                        } else if let syncResult {
                            Text(syncResult).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if !layout.pendingMoonbaseExternalRemovals(accountID: accountID).isEmpty {
                    Section("Pending Moonbase Removals") {
                        Button("Cancel Pending Removals") { confirmsCancelRemovals = true }
                            .accessibilityIdentifier("home.external-rows.cancel-moonbase-removals")
                    }
                }
                if !rows.isEmpty {
                    Section("Saved Rows") {
                        ForEach(rows) { row in
                            NavigationLink {
                                ExternalHomeRowForm(accountID: accountID, feature: feature, initialKind: row.kind, existing: row)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(row.title)
                                    Text(LocalizedStringKey(row.kind.title)).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("home.external-rows.saved.\(row.id.uuidString.lowercased())")
                        }
                    }
                }
            }
        }
        .disabled(syncTask != nil)
        .navigationTitle(managesExternalRows ? "External Rows" : "Home Order Sync")
        .onDisappear { syncTask?.cancel() }
        .alert(managesExternalRows ? "Couldn’t Sync External Rows" : "Couldn’t Sync Home Order",
               isPresented: Binding(get: { syncError != nil }, set: { if !$0 { syncError = nil } })) {
            Button("OK", role: .cancel) { syncError = nil }
        } message: {
            Text(syncError ?? "")
        }
        .alert("Use Moonbase Home Order?", isPresented: Binding(get: { homeOrderAdoption != nil }, set: {
            if !$0 { homeOrderAdoption = nil }
        }), presenting: homeOrderAdoption) { confirmation in
            Button("Cancel", role: .cancel) {}
            if let feature {
                Button("Use Order") { syncTask = Task { await adoptHomeOrder(confirmation, using: feature) } }
            }
        } message: { confirmation in
            Text(homeOrderPreview(confirmation.review.order))
        }
        .alert("Couldn’t Use Moonbase Home Order", isPresented: Binding(get: { homeOrderAdoptionError != nil }, set: {
            if !$0 { homeOrderAdoptionError = nil }
        })) {
            Button("OK", role: .cancel) { homeOrderAdoptionError = nil }
        } message: {
            Text(homeOrderAdoptionError ?? "")
        }
        .alert("Couldn’t Import Shelf Visibility", isPresented: Binding(get: { shelfVisibilityError != nil }, set: {
            if !$0 { shelfVisibilityError = nil }
        })) {
            Button("OK", role: .cancel) { shelfVisibilityError = nil }
        } message: {
            Text(shelfVisibilityError ?? "")
        }
        .alert("Publish Shelf Visibility?", isPresented: Binding(get: { shelfVisibilityConfirmation != nil }, set: {
            if !$0 { shelfVisibilityConfirmation = nil }
        }), presenting: shelfVisibilityConfirmation) { confirmation in
            Button("Cancel", role: .cancel) {}
            if let feature {
                Button("Publish") { syncTask = Task { await publishShelfVisibility(confirmation, using: feature) } }
            }
        } message: { confirmation in
            Text(MoonbaseHomeOrderBuiltin.allCases.compactMap { row in
                guard let enabled = confirmation.preview.changes[row.homeRowID] else { return nil }
                return enabled ? String(localized: "Show \(row.title)") : String(localized: "Hide \(row.title)")
            }.joined(separator: "\n"))
        }
        .alert("Couldn’t Publish Shelf Visibility", isPresented: Binding(get: { shelfVisibilityPublishError != nil }, set: {
            if !$0 { shelfVisibilityPublishError = nil }
        })) {
            Button("OK", role: .cancel) { shelfVisibilityPublishError = nil }
        } message: {
            Text(shelfVisibilityPublishError ?? "")
        }
        .alert("Publish Linked Row Order?", isPresented: Binding(get: { orderConfirmation != nil }, set: {
            if !$0 { orderConfirmation = nil }
        }), presenting: orderConfirmation) { proposed in
            Button("Cancel", role: .cancel) {}
            if let feature {
                Button("Publish") { syncTask = Task { await publishOrder(proposed, using: feature) } }
            }
        } message: { proposed in
            Text(proposed.map(\.row.title).joined(separator: "\n"))
        }
        .alert("Couldn’t Publish Linked Row Order", isPresented: Binding(get: { orderError != nil }, set: {
            if !$0 { orderError = nil }
        })) {
            Button("OK", role: .cancel) { orderError = nil }
        } message: {
            Text(orderError ?? "")
        }
        .alert("Publish Home Row Order?", isPresented: Binding(get: { mixedOrderConfirmation != nil }, set: {
            if !$0 { mixedOrderConfirmation = nil }
        }), presenting: mixedOrderConfirmation) { proposed in
            Button("Cancel", role: .cancel) {}
            if let feature {
                Button("Publish") { syncTask = Task { await publishMixedOrder(proposed, using: feature) } }
            }
        } message: { proposed in
            Text(proposed.rows.compactMap(\.previewTitle).joined(separator: "\n"))
        }
        .alert("Couldn’t Publish Home Row Order", isPresented: Binding(get: { mixedOrderError != nil }, set: {
            if !$0 { mixedOrderError = nil }
        })) {
            Button("OK", role: .cancel) { mixedOrderError = nil }
        } message: {
            Text(mixedOrderError ?? "")
        }
        .confirmationDialog("Stop retrying Moonbase removals?", isPresented: $confirmsCancelRemovals, titleVisibility: .visible) {
            Button("Stop Retrying") {
                guard accounts.active?.accountID == accountID, kidsModePolicy.allows(.requests) else { return }
                var current = layout
                current.cancelMoonbaseExternalRemovals(accountID: accountID)
                layoutData = current.data
            }
        } message: {
            Text("If confirmation was interrupted, Moonbase may have already removed a row.")
        }
    }

    private func linkedOrder(using feature: ExternalHomeRowsFeature) -> [MoonbaseLinkedRowOrderEntry] {
        guard kidsModePolicy.allows(.requests), feature.supportsSettingsSync,
              feature.isCurrent(in: accounts, accountID: accountID) else { return [] }
        return layout.linkedExternalRowOrder(accountID: accountID, companionURL: feature.client.companion?.baseURL)
    }

    private func mixedHomeOrder(using feature: ExternalHomeRowsFeature) -> [String] {
        let linked = linkedOrder(using: feature).map(\.row.chart.homeRowID)
        let activityMerged = layout.mergesContinueWatchingAndNextUp(accountID: accountID)
        let compatible = syncOrderDefaults(using: feature)
        let builtins = MoonbaseHomeOrderBuiltin.allCases.filter { row in
            !activityMerged || row != .nextUp
        }
            .map(\.homeRowID).filter { compatible.contains($0) && layout.isEnabled(row: $0, accountID: accountID) }
        guard linked.isEmpty ? feature.supportsBuiltinHomeOrder && builtins.count > 1 : !builtins.isEmpty else { return [] }
        let eligible = Set(linked + builtins)
        return layout.rows(defaults: homeOrderDefaults + linked, accountID: accountID,
                           moonbaseOrderEndpoint: feature.orderEndpoint).filter(eligible.contains)
    }

    private func syncOrderDefaults(using feature: ExternalHomeRowsFeature) -> [String] {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone, feature.client.server.session.kind == .jellyfin {
            return homeOrderDefaults
        }
        #endif
        return homeOrderDefaults.filter { $0 != HomeSupplement.favoriteMovies.id && $0 != HomeSupplement.favoriteShows.id }
    }

    private func isCurrent(_ starting: Data, using feature: ExternalHomeRowsFeature) -> Bool {
        !Task.isCancelled && kidsModePolicy.allows(.requests) && feature.isCurrent(in: accounts, accountID: accountID) &&
            layoutData == starting
    }

    private var availableVisibilityRows: Set<String> {
        Set(MoonbaseHomeOrderBuiltin.allCases.filter(\.supportsVisibilityImport).map(\.homeRowID))
            .intersection(homeOrderDefaults)
    }

    private var editedShelfVisibility: [String: Bool] {
        let available = availableVisibilityRows
        return layout.editedShelfVisibility(accountID: accountID).filter { available.contains($0.key) }
    }

    private func homeOrderPreview(_ order: MoonbasePeerHomeOrder) -> String {
        order.rows.compactMap { id in
            if let builtin = MoonbaseHomeOrderBuiltin.allCases.first(where: { $0.homeRowID == id }) {
                return builtin == .resume && order.activityMerged == true ? String(localized: CombinedHomeActivity.title) : builtin.title
            }
            return rows.first(where: { $0.chart.homeRowID == id })?.title
        }.joined(separator: "\n")
    }

    private func prepareHomeOrderAdoption(using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let starting = layoutData
        guard feature.supportsBuiltinHomeOrder, isCurrent(starting, using: feature) else { return }
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            var candidate = HomeLayout(data: starting)
            let review = try await client.reviewOwnedHomeOrder(layout: candidate, defaults: syncOrderDefaults(using: feature)) {
                isCurrent(starting, using: feature)
            }
            guard isCurrent(starting, using: feature) else { return }
            guard let review else {
                homeOrderAdoptionError = String(localized: "Moonbase has no eligible Home order saved for this mobile profile.")
                return
            }
            guard candidate.adoptMoonbasePeerOrder(review.order, endpoint: feature.orderEndpoint, defaults: homeOrderDefaults,
                                                  accountID: accountID) else {
                syncResult = String(localized: "Moonbase Home order is already in use.")
                return
            }
            homeOrderAdoption = HomeOrderAdoption(review: review, startingLayout: starting)
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            homeOrderAdoptionError = error.localizedDescription
        } catch {}
    }

    private func adoptHomeOrder(_ confirmation: HomeOrderAdoption, using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let starting = confirmation.startingLayout
        guard feature.supportsBuiltinHomeOrder, isCurrent(starting, using: feature) else { return }
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            var candidate = HomeLayout(data: starting)
            let review = try await client.reviewOwnedHomeOrder(layout: candidate, defaults: syncOrderDefaults(using: feature)) {
                isCurrent(starting, using: feature)
            }
            guard isCurrent(starting, using: feature) else { return }
            guard review == confirmation.review else {
                homeOrderAdoptionError = String(localized: "The server’s Home layout changed. Review its latest order.")
                return
            }
            guard candidate.adoptMoonbasePeerOrder(confirmation.review.order, endpoint: feature.orderEndpoint, defaults: homeOrderDefaults,
                                                  accountID: accountID) else { return }
            layoutData = candidate.data
            syncResult = String(localized: "Moonbase Home order applied.")
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            homeOrderAdoptionError = error.localizedDescription
        } catch {}
    }

    private func importShelfVisibility(using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let starting = layoutData
        let available = availableVisibilityRows
        guard feature.supportsBuiltinHomeOrder, !available.isEmpty, isCurrent(starting, using: feature) else { return }
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let imported = try await client.readBuiltinHomeVisibility(available: available) {
                isCurrent(starting, using: feature)
            }
            guard isCurrent(starting, using: feature), availableVisibilityRows == available else { return }
            guard let imported else {
                shelfVisibilityError = String(localized: "Moonbase has no shelf visibility saved for this mobile profile.")
                return
            }
            var updated = HomeLayout(data: starting)
            let changes = imported.filter { updated.isEnabled(row: $0.key, accountID: accountID) != $0.value }
            for (row, enabled) in changes { updated.setEnabled(enabled, row: row, accountID: accountID) }
            if !changes.isEmpty || updated.editedShelfVisibility(accountID: accountID).keys.contains(where: { imported[$0] != nil }) {
                updated.clearShelfVisibilityEdits(matching: imported, accountID: accountID)
                layoutData = updated.data
            }
            syncResult = changes.isEmpty ? String(localized: "Home shelf visibility is up to date.")
                : String(localized: "Home shelf visibility imported from Moonbase.")
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            shelfVisibilityError = error.localizedDescription
        } catch {}
    }

    private func prepareShelfVisibility(using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let starting = layoutData
        let edited = editedShelfVisibility
        guard feature.supportsBuiltinHomeOrder, !edited.isEmpty, layout.shelfVisibilitySubmission(accountID: accountID) == nil,
              isCurrent(starting, using: feature) else { return }
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let preview = try await client.prepareBuiltinVisibility(edited) { isCurrent(starting, using: feature) }
            guard isCurrent(starting, using: feature), editedShelfVisibility == edited else { return }
            guard let preview else {
                shelfVisibilityPublishError = String(localized: "Moonbase has no shelf visibility saved for this mobile profile.")
                return
            }
            if preview.changes.isEmpty {
                var updated = layout
                updated.clearShelfVisibilityEdits(matching: preview.requested, accountID: accountID)
                layoutData = updated.data
                syncResult = String(localized: "No shelf visibility changes to publish.")
            } else {
                shelfVisibilityConfirmation = .init(preview: preview, startingLayout: starting)
            }
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            shelfVisibilityPublishError = error.localizedDescription
        } catch {}
    }

    private func publishShelfVisibility(_ confirmation: ShelfVisibilityConfirmation, using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        var current = confirmation.startingLayout
        let preview = confirmation.preview
        guard feature.supportsBuiltinHomeOrder, isCurrent(current, using: feature), editedShelfVisibility == preview.requested,
              layout.shelfVisibilitySubmission(accountID: accountID) == nil else { return }
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            try await client.publishBuiltinVisibility(preview) {
                var updated = layout
                updated.setShelfVisibilitySubmission(preview.changes, accountID: accountID)
                current = updated.data
                layoutData = current
            } canSync: {
                isCurrent(current, using: feature) && editedShelfVisibility == preview.requested
            }
            guard isCurrent(current, using: feature) else { return }
            var updated = layout
            updated.clearShelfVisibilityEdits(matching: preview.requested, accountID: accountID)
            updated.setShelfVisibilitySubmission(nil, accountID: accountID)
            layoutData = updated.data
            syncResult = String(localized: "Home shelf visibility published to Moonbase.")
        } catch where !(error is CancellationError) && isCurrent(current, using: feature) {
            shelfVisibilityPublishError = error.localizedDescription
        } catch {}
    }

    private func verifyShelfVisibility(using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let starting = layoutData
        guard feature.supportsBuiltinHomeOrder, let submitted = layout.shelfVisibilitySubmission(accountID: accountID),
              isCurrent(starting, using: feature) else { return }
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let saved = try await client.readBuiltinHomeVisibility(available: Set(submitted.keys)) {
                isCurrent(starting, using: feature)
            }
            guard isCurrent(starting, using: feature) else { return }
            guard let saved else {
                shelfVisibilityPublishError = String(localized: "Moonbase has no shelf visibility saved for this mobile profile.")
                return
            }
            var updated = layout
            updated.clearShelfVisibilityEdits(matching: saved, accountID: accountID)
            updated.setShelfVisibilitySubmission(nil, accountID: accountID)
            layoutData = updated.data
            if saved == submitted {
                syncResult = String(localized: "Home shelf visibility verified on Moonbase.")
            } else {
                shelfVisibilityPublishError = String(localized: "Moonbase saved different shelf visibility. Review the remaining changes before publishing again.")
            }
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            shelfVisibilityPublishError = error.localizedDescription
        } catch {}
    }

    private func prepareMixedOrder(using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let ordered = mixedHomeOrder(using: feature)
        guard !ordered.isEmpty else { return }
        let starting = layoutData
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let proposed = try await client.prepareMixedHomeOrder(
                homeOrder: ordered, linked: linkedOrder(using: feature),
                localActivityMerged: layout.mergesContinueWatchingAndNextUp(accountID: accountID),
                allowsBuiltinOnly: feature.supportsBuiltinHomeOrder
            ) {
                isCurrent(starting, using: feature)
            }
            guard isCurrent(starting, using: feature) else { return }
            if let proposed {
                mixedOrderConfirmation = MixedOrderPreview(rows: proposed, startingLayout: starting)
            } else {
                mixedOrderError = feature.supportsBuiltinHomeOrder
                    ? String(localized: "Moonbase has no eligible row order saved for this device profile.")
                    : String(localized: "The current Moonbase device profile has no eligible mixed row order.")
            }
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            mixedOrderError = error.localizedDescription
        } catch {}
    }

    private func publishMixedOrder(_ preview: MixedOrderPreview, using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        let starting = preview.startingLayout
        guard isCurrent(starting, using: feature) else { return }
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let confirmed = try await client.saveMixedHomeOrder(preview.rows, allowsBuiltinOnly: feature.supportsBuiltinHomeOrder) {
                isCurrent(starting, using: feature)
            }
            guard isCurrent(starting, using: feature) else { return }
            let linked = preview.rows.compactMap { entry -> ExternalHomeRow? in
                if case .linked(let row) = entry.target { return row }
                return nil
            }
            try storeOrderReceipts(confirmed, for: linked, starting: starting, using: feature)
            syncResult = String(localized: "Home row order published to Moonbase.")
        } catch where !(error is CancellationError) && isCurrent(starting, using: feature) {
            mixedOrderError = error.localizedDescription
        } catch {}
    }

    private func storeOrderReceipts(_ confirmed: [String: Data], for rows: [ExternalHomeRow], starting: Data,
                                    using feature: ExternalHomeRowsFeature) throws {
        var layout = HomeLayout(data: starting)
        for row in rows {
            guard let receipt = confirmed[row.moonbaseSectionID.lowercased()],
                  layout.confirmLinkedExternalRow(row, replacing: row, receipt: receipt, accountID: accountID,
                                                  companionURL: feature.client.companion?.baseURL) else {
                throw ExternalHomeRow.ValidationError.modified
            }
        }
        layoutData = layout.data
    }

    private func publishOrder(_ proposed: [MoonbaseLinkedRowOrderEntry], using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        guard proposed.count > 1, linkedOrder(using: feature) == proposed else { return }
        let starting = layoutData
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let confirmed = try await client.saveLinkedRowOrder(proposed) {
                kidsModePolicy.allows(.requests) && feature.isCurrent(in: accounts, accountID: accountID) && layoutData == starting
            }
            guard !Task.isCancelled, kidsModePolicy.allows(.requests), feature.isCurrent(in: accounts, accountID: accountID),
                  layoutData == starting else { return }
            try storeOrderReceipts(confirmed, for: proposed.map(\.row), starting: starting, using: feature)
            syncResult = String(localized: "Linked row order published to Moonbase.")
        } catch where !Task.isCancelled && !(error is CancellationError) && feature.isCurrent(in: accounts, accountID: accountID) {
            orderError = error.localizedDescription
        } catch {}
    }

    private func synchronize(using feature: ExternalHomeRowsFeature) async {
        defer { syncTask = nil }
        guard kidsModePolicy.allows(.requests), feature.isCurrent(in: accounts, accountID: accountID) else { return }
        syncResult = nil
        let starting = layoutData
        let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
        do {
            let result = try await client.synchronize(layout: HomeLayout(data: starting), peerOrderDefaults: syncOrderDefaults(using: feature),
                                                      allowsBuiltinOnly: feature.supportsBuiltinHomeOrder) {
                kidsModePolicy.allows(.requests) && feature.isCurrent(in: accounts, accountID: accountID) && layoutData == starting
            }
            guard !Task.isCancelled, kidsModePolicy.allows(.requests), feature.isCurrent(in: accounts, accountID: accountID),
                  layoutData == starting else { return }
            var layout = HomeLayout(data: layoutData)
            layout.confirmMoonbaseExternalRemovals(result.confirmedRemovals, accountID: accountID)
            let previousOrder = layout.externalRows(accountID: accountID).map(\.id)
            let previousIDs = Set(previousOrder)
            let imported = layout.importMoonbaseRows(result.incoming, accountID: accountID,
                                                     companionURL: feature.client.companion?.baseURL)
            let currentOrder = layout.externalRows(accountID: accountID).map(\.id).filter(previousIDs.contains)
            let receivedMixedOrder = result.peerMixedOrder.map { order in
                layout.applyMoonbasePeerOrder(order, endpoint: feature.orderEndpoint, defaults: homeOrderDefaults, accountID: accountID)
            } ?? false
            layoutData = layout.data
            var messages: [String] = []
            if receivedMixedOrder {
                messages.append(String(localized: "Home row order imported from Moonbase."))
            }
            if currentOrder != previousOrder {
                messages.append(String(localized: "Linked row order imported from Moonbase."))
            }
            if imported > 0 {
                messages.append(imported == 1 ? String(localized: "Imported 1 row.") : String(localized: "Imported \(imported) rows."))
            }
            if result.published > 0 {
                messages.append(result.published == 1 ? String(localized: "Published 1 new row.") :
                                String(localized: "Published \(result.published) new rows."))
            }
            let removed = result.confirmedRemovals.count
            if removed > 0 {
                messages.append(removed == 1 ? String(localized: "Removed 1 row from Moonbase.") :
                                String(localized: "Removed \(removed) rows from Moonbase."))
            }
            if result.deferred {
                messages.append(String(localized: "Publishing needs an existing Moonbase layout for this device profile."))
            }
            syncResult = messages.isEmpty ? String(localized: "External rows are up to date.") : messages.joined(separator: " ")
        } catch where !Task.isCancelled && feature.isCurrent(in: accounts, accountID: accountID) && !(error is CancellationError) {
            syncError = error.localizedDescription
        } catch {}
    }
}

private struct ExternalHomeRowForm: View {
    let accountID: String
    let feature: ExternalHomeRowsFeature?
    let existing: ExternalHomeRow?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(Accounts.self) private var accounts
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var draft: ExternalHomeRow.Draft
    @State private var validation: Task<Void, Never>?
    @State private var showsRemove = false
    @State private var confirmsLinkedSave = false
    @State private var error: String?
    @State private var linkedSaveError: String?
    @State private var visibilityConfirmation: Bool?
    @State private var visibilityTask: Task<Void, Never>?
    @State private var visibilityError: String?
    @State private var publishedVisibility: Bool?

    init(accountID: String, feature: ExternalHomeRowsFeature?, initialKind: ExternalHomeRow.Kind,
         existing: ExternalHomeRow? = nil) {
        self.accountID = accountID
        self.feature = feature
        self.existing = existing
        _draft = State(initialValue: existing.map(ExternalHomeRow.Draft.init) ?? .init(kind: initialKind))
    }

    private var kinds: [ExternalHomeRow.Kind] {
        let available = feature?.kinds ?? []
        guard let existing, !available.contains(existing.kind) else { return available }
        return [existing.kind] + available
    }

    private var visibilityOnDevice: Bool? {
        existing.map { HomeLayout(data: layoutData).isEnabled(row: $0.chart.homeRowID, accountID: accountID) }
    }

    private var ownedReceipt: Data? {
        guard let existing, let feature, feature.supportsSettingsSync,
              feature.isCurrent(in: accounts, accountID: accountID) else { return nil }
        let layout = HomeLayout(data: layoutData)
        guard layout.externalRows(accountID: accountID).contains(existing) else { return nil }
        return layout.ownedExternalRowReceipt(existing.id, accountID: accountID)
    }

    var body: some View {
        Form {
            Section {
                TextField("Row Name", text: $draft.title)
                    .accessibilityIdentifier("home.external-rows.title")
                Picker("Source", selection: $draft.kind) {
                    ForEach(kinds) { kind in Text(LocalizedStringKey(kind.title)).tag(kind) }
                }
                if draft.kind == .mdbListUser {
                    TextField("Username", text: $draft.username)
                        .accessibilityIdentifier("home.external-rows.username")
                }
                TextField(LocalizedStringKey(draft.kind.referenceTitle), text: $draft.reference)
                    .accessibilityIdentifier("home.external-rows.reference")
            }
            Section("Display") {
                Picker("Sort", selection: $draft.sort) {
                    ForEach(ExternalHomeRow.Sort.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                }
                .onChange(of: draft.sort) { _, sort in
                    draft.order = sort == .title ? .ascending : .descending
                }
                if draft.sort.needsOrder {
                    Picker("Sort Order", selection: $draft.order) {
                        Text("Ascending").tag(ExternalHomeRow.Order.ascending)
                        Text("Descending").tag(ExternalHomeRow.Order.descending)
                    }
                }
                Toggle("Show User Ratings", isOn: $draft.showsUserRatings)
            }
            visibilitySection
            if validation != nil { ProgressView("Checking List") }
            if existing != nil {
                Button("Remove External Row", systemImage: "trash", role: .destructive) { showsRemove = true }
                    .accessibilityIdentifier("home.external-rows.remove")
            }
        }
        .disabled(validation != nil || visibilityTask != nil || !kidsModePolicy.allows(.requests))
        .navigationTitle(existing == nil ? "Add External Row" : "Edit External Row")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let existing, ExternalHomeRow.Draft(existing) == draft { dismiss() }
                    else if ownedReceipt != nil { confirmsLinkedSave = true }
                    else { validation = Task { await save() } }
                }
                .accessibilityIdentifier("home.external-rows.save")
                .disabled(validation != nil || visibilityTask != nil || feature?.kinds.contains(draft.kind) != true ||
                          !kidsModePolicy.allows(.requests))
            }
        }
        .onChange(of: draft.kind) { _, _ in
            draft.reference = ""
            draft.username = ""
        }
        .onDisappear {
            validation?.cancel()
            visibilityTask?.cancel()
        }
        .alert("Couldn’t Validate Row", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .alert("Save Row to Moonbase?", isPresented: $confirmsLinkedSave) {
            Button("Save to Moonbase") { validation = Task { await save(publishing: true) } }
            Button("Save on This Device") { validation = Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This updates the linked row on your Moonbase devices.")
        }
        .alert("Couldn’t Save Moonbase Row", isPresented: Binding(get: { linkedSaveError != nil }, set: { if !$0 { linkedSaveError = nil } })) {
            Button("OK", role: .cancel) { linkedSaveError = nil }
        } message: {
            Text(linkedSaveError ?? "")
        }
        .alert("Remove External Row", isPresented: $showsRemove) {
            Button("Remove", role: .destructive) { remove(includingMoonbase: false) }
            if ownedReceipt != nil {
                Button("Queue Moonbase Removal", role: .destructive) { remove(includingMoonbase: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let existing {
                if ownedReceipt != nil {
                    Text("Remove \(existing.title) from Home? Sync With Moonbase publishes queued removals.")
                } else {
                    Text("Remove \(existing.title) from Home?")
                }
            }
        }
    }

    @ViewBuilder
    private var visibilitySection: some View {
        if ownedReceipt != nil, let enabled = visibilityOnDevice {
            Section("Visibility") {
                LabeledContent("On This Device") {
                    if enabled { Text("Shown on Home") }
                    else { Text("Hidden from Home") }
                }
                Button("Publish Visibility to Moonbase", systemImage: "arrow.up.circle") { visibilityConfirmation = enabled }
                    .accessibilityIdentifier("home.external-rows.visibility.publish")
                if visibilityTask != nil {
                    ProgressView("Publishing Visibility")
                } else if publishedVisibility == enabled {
                    Text("Visibility published to Moonbase.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .alert("Publish Row Visibility?", isPresented: Binding(get: { visibilityConfirmation != nil }, set: {
                if !$0 { visibilityConfirmation = nil }
            }), presenting: visibilityConfirmation) { enabled in
                Button("Cancel", role: .cancel) {}
                Button("Publish") { visibilityTask = Task { await publishVisibility(enabled) } }
            } message: { enabled in
                if enabled { Text("Show this row in your Moonbase Home profile.") }
                else { Text("Hide this row in your Moonbase Home profile.") }
            }
            .alert("Couldn’t Publish Row Visibility", isPresented: Binding(get: { visibilityError != nil }, set: {
                if !$0 { visibilityError = nil }
            })) {
                Button("OK", role: .cancel) { visibilityError = nil }
            } message: {
                Text(visibilityError ?? "")
            }
        }
    }

    private func publishVisibility(_ enabled: Bool) async {
        defer { visibilityTask = nil }
        publishedVisibility = nil
        guard let existing, let feature, let receipt = ownedReceipt, kidsModePolicy.allows(.requests),
              visibilityOnDevice == enabled else { return }
        do {
            let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
            let confirmed = try await client.saveLinkedRowVisibility(enabled, row: existing, receipt: receipt) {
                kidsModePolicy.allows(.requests) && ownedReceipt == receipt && visibilityOnDevice == enabled
            }
            guard !Task.isCancelled, kidsModePolicy.allows(.requests), ownedReceipt == receipt,
                  visibilityOnDevice == enabled else { return }
            try storeLinkedReceipt(confirmed, for: existing, replacing: existing, feature: feature)
            publishedVisibility = enabled
        } catch where !Task.isCancelled && !(error is CancellationError) && feature.isCurrent(in: accounts, accountID: accountID) {
            visibilityError = error.localizedDescription
        } catch {}
    }

    private func storeLinkedReceipt(_ receipt: Data, for row: ExternalHomeRow, replacing existing: ExternalHomeRow,
                                    feature: ExternalHomeRowsFeature) throws {
        var layout = HomeLayout(data: layoutData)
        guard layout.confirmLinkedExternalRow(row, replacing: existing, receipt: receipt, accountID: accountID,
                                              companionURL: feature.client.companion?.baseURL) else {
            throw ExternalHomeRow.ValidationError.modified
        }
        layoutData = layout.data
    }

    private func save(publishing: Bool = false) async {
        defer { validation = nil }
        guard let feature, feature.kinds.contains(draft.kind), kidsModePolicy.allows(.requests),
              feature.isCurrent(in: accounts, accountID: accountID) else { return }
        do {
            let row = try draft.row(id: existing?.id ?? UUID())
            let location = ExternalChartLocation(locale)
            let titles = try await feature.client.load(chart: row.chart, region: location.region, language: location.language)
            guard !Task.isCancelled, kidsModePolicy.allows(.requests), feature.isCurrent(in: accounts, accountID: accountID) else { return }
            guard !titles.isEmpty else { throw ExternalHomeRow.ValidationError.empty }
            if publishing {
                guard let existing, let receipt = ownedReceipt else { throw ExternalHomeRow.ValidationError.modified }
                let client = MoonbaseHomeSettingsClient(server: feature.client.server, companion: feature.client.companion)
                let confirmed = try await client.saveLinkedRow(row, replacing: existing, receipt: receipt) {
                    kidsModePolicy.allows(.requests) && ownedReceipt == receipt
                }
                guard !Task.isCancelled, kidsModePolicy.allows(.requests), ownedReceipt == receipt else { return }
                try storeLinkedReceipt(confirmed, for: row, replacing: existing, feature: feature)
            } else {
                var layout = HomeLayout(data: layoutData)
                guard layout.saveExternalRow(row, replacing: existing, accountID: accountID) else {
                    throw ExternalHomeRow.ValidationError.modified
                }
                layoutData = layout.data
            }
            dismiss()
        } catch where !Task.isCancelled && !(error is CancellationError) && feature.isCurrent(in: accounts, accountID: accountID) {
            if publishing { linkedSaveError = error.localizedDescription }
            else { self.error = error.localizedDescription }
        } catch {}
    }

    private func remove(includingMoonbase: Bool) {
        guard kidsModePolicy.allows(.requests), accounts.active?.accountID == accountID, let existing,
              !includingMoonbase || ownedReceipt != nil else { return }
        var layout = HomeLayout(data: layoutData)
        guard layout.externalRows(accountID: accountID).contains(existing),
              layout.removeExternalRow(existing.id, accountID: accountID, includingMoonbase: includingMoonbase) else { return }
        layoutData = layout.data
        dismiss()
    }
}
