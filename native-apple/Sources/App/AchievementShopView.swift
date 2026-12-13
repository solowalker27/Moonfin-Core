import SwiftUI

@MainActor @Observable
final class AchievementShopState {
    enum Availability { case available, insufficientScore, inventoryFull, unavailable }
    enum Issue: Equatable { case refused(String?), unavailable, failed }

    private enum PendingOperation {
        case purchase(String), activation(AchievementPowerUp)
    }

    private(set) var inventory: AchievementPowerUpInventory?
    private(set) var catalog: AchievementShopCatalog?
    private(set) var loadedInventory = false
    private(set) var loadedCatalog = false
    private(set) var issue: Issue?
    private(set) var activationIssue: Issue?
    private var pendingOperation: PendingOperation?
    private var loadID: UUID?
    private var needsInventoryRefresh = false
    private var purchaseRouteUnavailable = false
    private var activationRouteUnavailable = false

    var pendingItemID: String? {
        if case .purchase(let id)? = pendingOperation { return id }
        return nil
    }

    var pendingPowerUp: AchievementPowerUp? {
        if case .activation(let type)? = pendingOperation { return type }
        return nil
    }

    private var canMutate: Bool { pendingOperation == nil && loadID == nil && !needsInventoryRefresh }

    func load(
        includesCatalog: Bool, isCurrent: () -> Bool, read: () async -> AchievementShopSnapshot
    ) async {
        guard pendingOperation == nil, !Task.isCancelled, isCurrent() else { return }
        let request = UUID()
        loadID = request
        defer { if loadID == request { loadID = nil } }
        let snapshot = await read()
        guard loadID == request, !Task.isCancelled, isCurrent() else { return }
        inventory = snapshot.inventory
        loadedInventory = true
        if inventory != nil { needsInventoryRefresh = false }
        if includesCatalog {
            catalog = snapshot.catalog
            loadedCatalog = true
        }
    }

    func availability(for item: AchievementShopItem) -> Availability {
        guard !needsInventoryRefresh, !purchaseRouteUnavailable, let inventory,
              let held = inventory.held(item.type) else { return .unavailable }
        if item.bundleSize > item.type.capacity - held { return .inventoryFull }
        return inventory.balance >= item.price ? .available : .insufficientScore
    }

    func canBuy(_ item: AchievementShopItem) -> Bool {
        canMutate && catalog?.items.contains(item) == true && availability(for: item) == .available
    }

    func canActivate(_ type: AchievementPowerUp) -> Bool {
        guard canMutate, !activationRouteUnavailable, type.supportsManualActivation,
              let slot = inventory?.slots.first(where: { $0.type == type }), slot.count > 0 else { return false }
        return type != .doubleCredit || !slot.active
    }

    func buy(
        _ item: AchievementShopItem, isCurrent: () -> Bool,
        write: (String) async -> AchievementShopPurchaseResult
    ) async {
        guard canBuy(item), !Task.isCancelled, isCurrent() else { return }
        pendingOperation = .purchase(item.id)
        issue = nil
        defer { pendingOperation = nil }
        let result = await write(item.id)
        guard canAcceptMutation(isCurrent: isCurrent) else { return }
        switch result {
        case .accepted(let receipt): inventory?.accept(receipt, for: item.type)
        case .refused(let message): issue = .refused(message)
        case .unavailable:
            purchaseRouteUnavailable = true
            issue = .unavailable
        case .failed:
            needsInventoryRefresh = true
            issue = .failed
        }
    }

    func activate(
        _ type: AchievementPowerUp, isCurrent: () -> Bool,
        write: (AchievementPowerUp) async -> AchievementPowerUpActivationResult
    ) async {
        guard canActivate(type), !Task.isCancelled, isCurrent() else { return }
        pendingOperation = .activation(type)
        activationIssue = nil
        defer { pendingOperation = nil }
        let result = await write(type)
        guard canAcceptMutation(isCurrent: isCurrent) else { return }
        switch result {
        case .accepted(let receipt) where receipt.slots.contains(where: { $0.type == type && $0.active }):
            inventory?.accept(receipt)
        case .refused(let message):
            activationIssue = .refused(message)
        case .unavailable:
            activationRouteUnavailable = true
            activationIssue = .unavailable
        case .accepted, .failed:
            needsInventoryRefresh = true
            activationIssue = .failed
        }
    }

    private func canAcceptMutation(isCurrent: () -> Bool) -> Bool {
        guard isCurrent() else { return false }
        if Task.isCancelled {
            needsInventoryRefresh = true
            return false
        }
        return true
    }

    func dismissIssue() { issue = nil }
    func dismissActivationIssue() { activationIssue = nil }
}

struct AchievementLoadoutView: View {
    let client: AchievementsClient
    let profileScope: AchievementProfileScope
    let state: AchievementShopState
    @Environment(Accounts.self) private var accounts
    @State private var selectedPowerUp: AchievementPowerUp?
    @State private var effectClock = Date.now

    private var isCurrent: Bool { profileScope.allows(in: accounts) }
    private var boostExpiry: Date? {
        guard isCurrent else { return nil }
        return state.inventory?.slots.first(where: { $0.type == .xpBoost && $0.active })?.activeUntil
    }

    var body: some View {
        let expiry = boostExpiry
        Group {
            if !isCurrent {
                ContentUnavailableView("Achievements Unavailable", systemImage: "trophy")
            } else if !state.loadedInventory {
                ProgressView("Loading Loadout")
            } else {
                List {
                    if let inventory = state.inventory {
                        Section { AchievementScoreBank(balance: inventory.balance, identifier: "achievements.loadout.balance") }
                        if !inventory.slots.isEmpty {
                            Section("Power-ups") {
                                ForEach(inventory.slots, content: inventoryRow)
                            }
                        }
                    } else {
                        Text("Power-up inventory unavailable.").foregroundStyle(.secondary)
                    }
                    NavigationLink {
                        AchievementShopView(client: client, profileScope: profileScope, state: state)
                    } label: {
                        Label("Shop", systemImage: "storefront")
                    }
                    .accessibilityIdentifier("achievements.loadout.shop")
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle("Loadout")
        .task(id: isCurrent) { await load() }
        .task(id: expiry) { await waitForBoostExpiry(expiry) }
        .alert("Use this power-up?", isPresented: Binding(
            get: { isCurrent && selectedPowerUp != nil }, set: { if !$0 { selectedPowerUp = nil } }
        ), presenting: selectedPowerUp) { type in
            Button("Confirm", role: .destructive) {
                Task { await state.activate(type, isCurrent: { isCurrent }, write: client.activatePowerUp) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { type in
            Text("Use one \(type.displayName)? It's spent as soon as you confirm.")
        }
        .alert("Could not use that.", isPresented: Binding(
            get: { isCurrent && state.activationIssue != nil }, set: { if !$0 { state.dismissActivationIssue() } }
        ), presenting: state.activationIssue) { issue in
            if issue == .failed {
                Button("Refresh") { Task { await load() } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { issue in
            switch issue {
            case .refused(let reason):
                if let reason, !reason.isEmpty { Text(reason) }
            case .unavailable: Text("Power-up use is unavailable on this server.")
            case .failed: Text("Refresh your power-up inventory before trying again.")
            }
        }
    }

    private func inventoryRow(_ slot: AchievementPowerUpInventory.Slot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text("\(slot.count.formatted()) held")
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        slot.type.displayName
                        slot.type.description.font(.subheadline).foregroundStyle(.secondary)
                        effectStatus(for: slot)
                    }
                } icon: {
                    Image(systemName: slot.type.symbol)
                }
            }
            .accessibilityIdentifier("achievements.loadout.stock.\(slot.type.rawValue)")
            if slot.type.supportsManualActivation {
                Button {
                    if isCurrent, state.canActivate(slot.type) { selectedPowerUp = slot.type }
                } label: {
                    if state.pendingPowerUp == slot.type {
                        ProgressView().accessibilityLabel("Using power-up")
                    } else {
                        Text("Use")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!state.canActivate(slot.type))
                .accessibilityLabel(Text("Use \(slot.type.displayName)"))
                .accessibilityIdentifier("achievements.loadout.use.\(slot.type.rawValue)")
            }
        }
    }

    @ViewBuilder private func effectStatus(for slot: AchievementPowerUpInventory.Slot) -> some View {
        if slot.isInEffect(at: max(effectClock, .now)) {
            switch slot.type {
            case .xpBoost:
                if let until = slot.activeUntil {
                    effect(Text("Running until \(until, format: .dateTime.hour().minute())"), for: slot.type)
                } else {
                    effect(Text("Running now"), for: slot.type)
                }
            case .doubleCredit:
                effect(Text("Ready for your next item"), for: slot.type)
            case .streakFreeze:
                effect(Text("Banked"), for: slot.type)
            }
        }
    }

    private func effect(_ title: Text, for type: AchievementPowerUp) -> some View {
        title.font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("achievements.loadout.effect.\(type.rawValue)")
    }

    private func waitForBoostExpiry(_ expiry: Date?) async {
        guard isCurrent, boostExpiry == expiry else { return }
        let now = Date.now
        effectClock = now
        guard let expiry, expiry > now else { return }
        do {
            try await Task.sleep(for: .seconds(expiry.timeIntervalSince(now)))
            guard isCurrent, boostExpiry == expiry, !Task.isCancelled else { return }
            effectClock = max(.now, expiry)
        } catch {}
    }

    private func load() async {
        await state.load(includesCatalog: false, isCurrent: { isCurrent }) { await client.shop(includesCatalog: false) }
    }
}

private struct AchievementShopView: View {
    let client: AchievementsClient
    let profileScope: AchievementProfileScope
    let state: AchievementShopState
    @Environment(Accounts.self) private var accounts
    @State private var selectedItem: AchievementShopItem?

    private var isCurrent: Bool { profileScope.allows(in: accounts) }

    var body: some View {
        Group {
            if !isCurrent {
                ContentUnavailableView("Achievements Unavailable", systemImage: "trophy")
            } else if !state.loadedCatalog {
                ProgressView("Loading Shop")
            } else {
                List {
                    if let inventory = state.inventory {
                        Section { AchievementScoreBank(balance: inventory.balance, identifier: "achievements.shop.balance") }
                    }
                    if let items = state.catalog?.items, !items.isEmpty {
                        Section("Power-ups") { ForEach(items, content: shopRow) }
                    } else {
                        ContentUnavailableView("Nothing for sale right now.", systemImage: "storefront")
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle("Shop")
        .task(id: isCurrent) { await load() }
        .alert("Buy this?", isPresented: Binding(
            get: { isCurrent && selectedItem != nil }, set: { if !$0 { selectedItem = nil } }
        ), presenting: selectedItem) { item in
            Button("Confirm", role: .destructive) {
                Task { await state.buy(item, isCurrent: { isCurrent }, write: client.purchasePowerUp) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Spend \(item.price.formatted()) points from your score bank on \(title(for: item))?")
        }
        .alert("Could not buy that.", isPresented: Binding(
            get: { isCurrent && state.issue != nil }, set: { if !$0 { state.dismissIssue() } }
        ), presenting: state.issue) { issue in
            if issue == .failed {
                Button("Refresh") { Task { await load() } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { issue in
            switch issue {
            case .refused(let reason):
                if let reason, !reason.isEmpty { Text(reason) }
            case .unavailable: Text("Purchases are unavailable on this server.")
            case .failed: Text("Refresh your score bank before trying again.")
            }
        }
    }

    private func shopRow(_ item: AchievementShopItem) -> some View {
        Button {
            if isCurrent, state.canBuy(item) { selectedItem = item }
        } label: {
            HStack(alignment: .top) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        title(for: item)
                        item.type.description.font(.subheadline).foregroundStyle(.secondary)
                        switch state.availability(for: item) {
                        case .inventoryFull: Text("Inventory full").font(.caption).foregroundStyle(.secondary)
                        case .insufficientScore: Text("Not enough score.").font(.caption).foregroundStyle(.secondary)
                        case .available, .unavailable: EmptyView()
                        }
                    }
                } icon: {
                    Image(systemName: item.type.symbol)
                }
                Spacer(minLength: 8)
                if state.pendingItemID == item.id {
                    ProgressView().accessibilityLabel("Buying power-up")
                } else {
                    Text("\(item.price.formatted()) points").fixedSize()
                }
            }
        }
        .disabled(!state.canBuy(item))
        .accessibilityIdentifier("achievements.shop.buy.\(item.id)")
    }

    private func title(for item: AchievementShopItem) -> Text {
        if item.bundleSize == 1 { return item.type.displayName }
        return Text("\(item.type.displayName) ×\(item.bundleSize)")
    }

    private func load() async {
        await state.load(includesCatalog: true, isCurrent: { isCurrent }) { await client.shop(includesCatalog: true) }
    }
}

private struct AchievementScoreBank: View {
    let balance: Int
    let identifier: String

    var body: some View {
        LabeledContent {
            Text("\(balance.formatted()) points").monospacedDigit()
        } label: {
            Label("Score bank", systemImage: "banknote")
        }
        .accessibilityIdentifier(identifier)
    }
}

private extension AchievementPowerUp {
    var displayName: Text {
        switch self {
        case .xpBoost: Text("XP Boost")
        case .doubleCredit: Text("Double Credit")
        case .streakFreeze: Text("Streak Freeze")
        }
    }

    var description: Text {
        switch self {
        case .xpBoost: Text("Doubles score for an hour. Using it again restarts the hour.")
        case .doubleCredit: Text("The next thing you finish counts twice towards badges.")
        case .streakFreeze: Text("Covers one missed day. Only one can be banked.")
        }
    }

    var symbol: String {
        switch self {
        case .xpBoost: "bolt.fill"
        case .doubleCredit: "2.circle.fill"
        case .streakFreeze: "snowflake"
        }
    }
}
