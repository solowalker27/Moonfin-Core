import SwiftUI

@MainActor @Observable
final class AchievementShopState {
    enum Availability { case available, insufficientScore, inventoryFull, unavailable }
    enum Issue: Equatable { case refused(String?), unavailable, failed }

    private(set) var inventory: AchievementPowerUpInventory?
    private(set) var catalog: AchievementShopCatalog?
    private(set) var loadedInventory = false
    private(set) var loadedCatalog = false
    private(set) var pendingItemID: String?
    private(set) var issue: Issue?
    private var loadID: UUID?
    private var needsInventoryRefresh = false
    private var purchaseRouteUnavailable = false

    func load(
        includesCatalog: Bool, isCurrent: () -> Bool, read: () async -> AchievementShopSnapshot
    ) async {
        guard pendingItemID == nil, !Task.isCancelled, isCurrent() else { return }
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
        pendingItemID == nil && loadID == nil && catalog?.items.contains(item) == true && availability(for: item) == .available
    }

    func buy(
        _ item: AchievementShopItem, isCurrent: () -> Bool,
        write: (String) async -> AchievementShopPurchaseResult
    ) async {
        guard canBuy(item), !Task.isCancelled, isCurrent() else { return }
        pendingItemID = item.id
        issue = nil
        defer { pendingItemID = nil }
        let result = await write(item.id)
        guard !Task.isCancelled, isCurrent() else { return }
        switch result {
        case .purchased(let receipt): inventory?.accept(receipt, for: item.type)
        case .refused(let message): issue = .refused(message)
        case .unavailable:
            purchaseRouteUnavailable = true
            issue = .unavailable
        case .failed:
            needsInventoryRefresh = true
            issue = .failed
        }
    }

    func dismissIssue() { issue = nil }
}

struct AchievementLoadoutView: View {
    let client: AchievementsClient
    let profileScope: AchievementProfileScope
    let state: AchievementShopState
    @Environment(Accounts.self) private var accounts

    private var isCurrent: Bool { profileScope.allows(in: accounts) }

    var body: some View {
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
    }

    private func inventoryRow(_ slot: AchievementPowerUpInventory.Slot) -> some View {
        LabeledContent {
            Text("\(slot.count.formatted()) held")
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    slot.type.displayName
                    slot.type.description.font(.subheadline).foregroundStyle(.secondary)
                    if slot.active {
                        if let until = slot.activeUntil, until > .now {
                            Text("Running until \(until, format: .dateTime.hour().minute())")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if slot.type != .xpBoost {
                            Text("Active").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } icon: {
                Image(systemName: slot.type.symbol)
            }
        }
        .accessibilityIdentifier("achievements.loadout.stock.\(slot.type.rawValue)")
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
