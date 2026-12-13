#if os(iOS)
import Foundation
import XCTest

@MainActor
private func openAchievements(at address: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-receiveMediaServerRemoteControl", "NO"]
    app.launch()
    for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
        for _ in 0..<30 where !field.isHittable { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText(value)
    }
    let signIn = app.buttons["login.signIn"].firstMatch
    for _ in 0..<8 where !signIn.isHittable { app.swipeUp() }
    signIn.tap()
    XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 20), app.debugDescription)

    let settings = app.tabBars.buttons["Settings"].firstMatch
    let fallback = app.buttons["gearshape"].firstMatch
    if settings.exists { settings.tap() } else { fallback.tap() }
    let achievements = app.buttons["settings.achievements"].firstMatch
    for _ in 0..<8 where !achievements.isHittable { app.swipeUp() }
    XCTAssertTrue(achievements.waitForExistence(timeout: 8), app.debugDescription)
    achievements.tap()
    return app
}

@MainActor
final class AchievementShopUITests: XCTestCase {
    // test/ui/screens/settings/achievements_panel_test.dart buys a pack from
    // the Loadout shop and shows the authoritative score bank afterwards.
    func testShopShowsStockAndConfirmsOneVirtualPointPurchase() async throws {
        let root = try fixture("READY")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openLoadout(in: app)
        assertValue("160 points", on: row("loadout.balance", in: app))
        assertValue("2 held", on: row("loadout.stock.XpBoost", in: app))
        openShop(in: app)
        let pack = app.buttons["achievements.shop.buy.pu-xp-boost-3"].firstMatch
        XCTAssertTrue(pack.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(pack.label.contains("XP Boost ×3"), pack.debugDescription)
        XCTAssertTrue(pack.label.contains("130 points"), pack.debugDescription)
        XCTAssertTrue(pack.isEnabled)
        XCTAssertFalse(app.buttons["achievements.shop.buy.pu-double-credit-1"].firstMatch.isEnabled)
        XCTAssertFalse(app.buttons["achievements.shop.buy.pu-streak-freeze-1"].firstMatch.isEnabled)
        XCTAssertFalse(app.staticTexts["Fixture Crown"].exists)

        pack.tap()
        XCTAssertTrue(app.staticTexts["Buy this?"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel"].firstMatch.tap()
        let cancelled = try await waitForPurchases(0, at: root)
        XCTAssertTrue(cancelled.writes.isEmpty)
        assertValue("160 points", on: row("shop.balance", in: app))

        pack.tap()
        let confirm = app.buttons["Confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
        _ = try await waitForPurchases(1, at: root)
        XCTAssertFalse(pack.isEnabled, "An in-flight redemption blocks duplicate taps.")
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-shop"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(app.staticTexts["30 points"].waitForExistence(timeout: 7), app.debugDescription)
        assertValue("30 points", on: row("shop.balance", in: app))
        XCTAssertFalse(app.buttons["achievements.shop.buy.pu-xp-boost-1"].firstMatch.isEnabled)
        let purchased = try await waitForPurchases(1, at: root)
        XCTAssertEqual(purchased.shopPurchases, [Purchase(itemID: "pu-xp-boost-3")])
        XCTAssertEqual(purchased.writes, ["POST /Plugins/AchievementBadges/users/viewer/shop/purchase"])
        XCTAssertEqual(purchased.shopReads.map(\.route).sorted(), ["catalog", "powerups", "powerups"])
        XCTAssertTrue(purchased.shopReads.allSatisfy { $0.profile == "viewer" && $0.method == "GET" })
        app.navigationBars["Shop"].buttons.firstMatch.tap()
        let inventory = row("loadout.stock.XpBoost", in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 7), app.debugDescription)
        assertValue("5 held", on: inventory)
    }

    func testMissingShopCatalogKeepsReadOnlyLoadoutAvailable() async throws {
        let root = try fixture("MISSING")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openLoadout(in: app)
        assertValue("2 held", on: row("loadout.stock.XpBoost", in: app))
        openShop(in: app)
        XCTAssertTrue(app.staticTexts["Nothing for sale right now."].waitForExistence(timeout: 8), app.debugDescription)
        let receipt = try await waitForPurchases(0, at: root)
        XCTAssertTrue(receipt.writes.isEmpty)
        XCTAssertEqual(receipt.shopReads.map(\.route).sorted(), ["catalog", "powerups", "powerups"])
    }

    // test/ui/screens/settings/achievements_panel_test.dart confirms that a
    // held power-up is consumed only after confirmation and that its effect appears.
    func testConfirmedPowerUpActivationUpdatesStockAndExpiresWithoutSpendingPoints() async throws {
        let root = try fixture("ACTIVATION")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openLoadout(in: app)
        let xp = app.buttons["achievements.loadout.use.XpBoost"].firstMatch
        let doubleCredit = app.buttons["achievements.loadout.use.DoubleCredit"].firstMatch
        XCTAssertTrue(xp.waitForExistence(timeout: 7), "A held XP Boost should have a manual Use action.")
        XCTAssertTrue(doubleCredit.exists)
        XCTAssertFalse(app.buttons["achievements.loadout.use.StreakFreeze"].exists)
        assertValue("2 held", on: row("loadout.stock.XpBoost", in: app))
        assertValue("160 points", on: row("loadout.balance", in: app))

        xp.tap()
        XCTAssertTrue(app.staticTexts["Use this power-up?"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel"].firstMatch.tap()
        let cancelled = try await waitForActivations(0, at: root)
        XCTAssertTrue(cancelled.writes.isEmpty)
        assertValue("2 held", on: row("loadout.stock.XpBoost", in: app))

        confirmActivation(xp, in: app)
        _ = try await waitForActivations(1, at: root)
        XCTAssertFalse(xp.isEnabled, "A held activation must disable repeated taps.")
        XCTAssertFalse(doubleCredit.isEnabled)
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-activation"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let boost = row("loadout.effect.XpBoost", in: app)
        XCTAssertTrue(boost.waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertTrue(boost.label.contains("Running until"), boost.debugDescription)
        assertValue("1 held", on: row("loadout.stock.XpBoost", in: app))
        assertValue("160 points", on: row("loadout.balance", in: app))
        XCTAssertTrue(xp.isEnabled, "A second held XP Boost may restart the active window.")
        XCTAssertTrue(boost.waitForNonExistence(timeout: 15), "The timed effect should disappear when the server expiry passes.")

        confirmActivation(doubleCredit, in: app)
        let activated = try await waitForActivations(2, at: root)
        let pending = row("loadout.effect.DoubleCredit", in: app)
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(pending.label.contains("Ready for your next item"), pending.debugDescription)
        XCTAssertFalse(doubleCredit.isEnabled)
        assertValue("1 held", on: row("loadout.stock.DoubleCredit", in: app))
        assertValue("160 points", on: row("loadout.balance", in: app))
        XCTAssertTrue(activated.shopPurchases.isEmpty)
        XCTAssertEqual(activated.powerUpUses.map(\.profile), ["viewer", "viewer"])
        XCTAssertEqual(activated.powerUpUses.map(\.type), ["XpBoost", "DoubleCredit"])
        XCTAssertEqual(activated.writes, [
            "POST /Plugins/AchievementBadges/users/viewer/powerups/use/XpBoost",
            "POST /Plugins/AchievementBadges/users/viewer/powerups/use/DoubleCredit",
        ])
        XCTAssertEqual(activated.shopReads.map(\.route), ["powerups"])
    }

    private struct Purchase: Decodable, Equatable {
        let itemID: String
        enum CodingKeys: String, CodingKey { case itemID = "ItemId" }
    }

    private struct Receipt: Decodable {
        struct Read: Decodable {
            let profile: String
            let route: String
            let method: String
        }

        struct PowerUpUse: Decodable {
            let profile: String
            let type: String
        }

        let shopReads: [Read]
        let shopPurchases: [Purchase]
        let powerUpUses: [PowerUpUse]
        let writes: [String]
    }

    private func fixture(_ mode: String) throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ACHIEVEMENT_SHOP_\(mode)_FIXTURE_URL"],
              let root = URL(string: address), root.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Achievement Shop fixture.")
        }
        return root
    }

    private func openLoadout(in app: XCUIApplication) {
        let action = app.buttons["achievements.loadout"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8), "Loadout should open from Achievements.")
        action.tap()
        XCTAssertTrue(row("loadout.balance", in: app).waitForExistence(timeout: 8), app.debugDescription)
    }

    private func openShop(in app: XCUIApplication) {
        let action = app.buttons["achievements.loadout.shop"].firstMatch
        for _ in 0..<4 where !action.isHittable { app.swipeUp() }
        XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
        action.tap()
        XCTAssertTrue(row("shop.balance", in: app).waitForExistence(timeout: 8), app.debugDescription)
    }

    private func row(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["achievements.\(identifier)"].firstMatch
    }

    private func assertValue(_ value: String, on row: XCUIElement) {
        XCTAssertTrue(row.exists, row.debugDescription)
        XCTAssertTrue(row.value as? String == value || row.label.contains(value) || row.staticTexts[value].exists,
                      row.debugDescription)
    }

    private func waitForPurchases(_ count: Int, at root: URL) async throws -> Receipt {
        try await receipt(at: root) { $0.shopPurchases.count == count }
    }

    private func waitForActivations(_ count: Int, at root: URL) async throws -> Receipt {
        try await receipt(at: root) { $0.powerUpUses.count == count }
    }

    private func receipt(at root: URL, until matches: (Receipt) -> Bool) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if matches(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw URLError(.timedOut)
    }

    private func confirmActivation(_ button: XCUIElement, in app: XCUIApplication) {
        button.tap()
        let confirm = app.buttons["Confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
    }
}

@MainActor
final class AchievementStatsUITests: XCTestCase {
    // test/ui/screens/settings/achievements_panel_test.dart groups records
    // and shows server figures on a screen separate from Recap.
    func testStatsShowsTheRecordsWatchClockAndServerTotals() async throws {
        let root = try fixture("READY")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openStats(in: app)
        let streak = stat("record.BestWatchStreak", in: app)
        XCTAssertTrue(streak.waitForExistence(timeout: 8), app.debugDescription)
        assertValue("21", on: streak)
        assertValue("201 min", on: stat("record.LongestItemMinutes", in: app))
        XCTAssertFalse(stat("record.TotalMinutesWatched", in: app).exists)
        XCTAssertFalse(stat("record.ReservedCounter", in: app).exists)
        reveal(app.staticTexts["When you watch"], in: app)
        XCTAssertTrue(app.staticTexts["When you watch"].exists)
        XCTAssertTrue(stat("watch-clock", in: app).exists)
        let aggregate = stat("server.TotalUsers", in: app)
        reveal(aggregate, in: app)
        assertValue("6", on: aggregate)
        let badge = stat("server.MostCommonBadge", in: app)
        reveal(badge, in: app)
        assertValue("First Contact", on: badge)
        let receipt = try await waitForReads(3, at: root)
        assertAuthenticatedReads(receipt, routes: ["records", "server/stats", "watch-clock"])
    }

    func testPrivateStatsLeaveTheAggregateUnrequestedAndKeepAvailableRecords() async throws {
        let root = try fixture("PRIVACY")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openStats(in: app)
        let streak = stat("record.BestWatchStreak", in: app)
        XCTAssertTrue(streak.waitForExistence(timeout: 8), app.debugDescription)
        assertValue("21", on: streak)
        let variety = stat("record.UniqueLanguagesWatched", in: app)
        reveal(variety, in: app)
        assertValue("5", on: variety)
        XCTAssertFalse(app.staticTexts["This server"].exists)
        XCTAssertFalse(stat("watch-clock", in: app).exists)
        let receipt = try await waitForReads(2, at: root)
        assertAuthenticatedReads(receipt, routes: ["records", "watch-clock"])
    }

    func testEmptyStatsShowTheNativeEmptyStateWhenOlderRoutesAreMissing() async throws {
        let root = try fixture("EMPTY")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openStats(in: app)
        XCTAssertTrue(app.staticTexts["Nothing here yet."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(stat("watch-clock", in: app).exists)
        let receipt = try await waitForReads(3, at: root)
        assertAuthenticatedReads(receipt, routes: ["records", "server/stats", "watch-clock"])
    }

    func testReopeningStatsKeepsFreshRecordsWhenAnOldRequestFinishes() async throws {
        let root = try fixture("HELD")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openStats(in: app)
        _ = try await waitForReads(3, at: root)
        let back = app.navigationBars["Stats"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
        openStats(in: app)
        let streak = stat("record.BestWatchStreak", in: app)
        XCTAssertTrue(streak.waitForExistence(timeout: 8), app.debugDescription)
        assertValue("21", on: streak)
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-stats"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try await waitForReads(6, at: root, released: true)
        assertAuthenticatedReads(receipt, routes: ["records", "records", "server/stats", "server/stats", "watch-clock", "watch-clock"])
        assertValue("21", on: streak)
        XCTAssertFalse(app.staticTexts["777"].exists)
    }

    private struct Receipt: Decodable {
        struct Read: Decodable {
            let profile: String
            let route: String
            let method: String
        }

        let statsReads: [Read]
        let writes: [String]
        let statsFinished: Bool
    }

    private func fixture(_ mode: String) throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ACHIEVEMENT_STATS_\(mode)_FIXTURE_URL"],
              let root = URL(string: address), root.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Achievement Stats fixture.")
        }
        return root
    }

    private func openStats(in app: XCUIApplication) {
        let action = app.buttons["achievements.stats"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8), "Stats should open separately from Recap.")
        action.tap()
        XCTAssertTrue(app.navigationBars["Stats"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func stat(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["achievements.stats.\(identifier)"].firstMatch
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
    }

    private func assertValue(_ value: String, on row: XCUIElement) {
        XCTAssertTrue(row.exists, row.debugDescription)
        XCTAssertTrue(row.value as? String == value || row.label.contains(value) || row.staticTexts[value].exists,
                      row.debugDescription)
    }

    private func assertAuthenticatedReads(_ receipt: Receipt, routes: [String]) {
        XCTAssertEqual(receipt.statsReads.map(\.route).sorted(), routes.sorted())
        XCTAssertTrue(receipt.statsReads.allSatisfy { $0.profile == "viewer" && $0.method == "GET" })
        XCTAssertTrue(receipt.writes.isEmpty)
    }

    private func waitForReads(_ count: Int, at root: URL, released: Bool = false) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt.statsReads.count == count && (!released || receipt.statsFinished) { return receipt }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw URLError(.timedOut)
    }
}

@MainActor
final class AchievementQuestUITests: XCTestCase {
    // Open the row and validate the daily/weekly list described by the Flutter
    // achievements panel test and the Achievement Badges contract fake.
    func testQuestsShowDailyAndWeeklyProgressWithoutWriting() async throws {
        let root = try fixture("READY")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        let row = app.buttons["achievements.quests"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "Quests should be offered for this enabled, nonempty profile.")
        XCTAssertTrue(row.label.contains("1 completed"), row.debugDescription)
        row.tap()
        let daily = app.staticTexts["Watch two stories"]
        XCTAssertTrue(daily.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Daily"].exists)
        XCTAssertTrue(app.staticTexts["Finish four items today."].exists)
        assertQuestValue("progress", quest: "daily-watch", contains: "2 of 4", in: app)
        assertQuestValue("reward", quest: "daily-watch", contains: "25", in: app)
        for _ in 0..<5 where !app.staticTexts["Try a weekly series"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Weekly"].exists)
        XCTAssertTrue(app.staticTexts["Try a weekly series"].exists)
        XCTAssertTrue(app.staticTexts["Completed"].exists)
        assertQuestValue("reward", quest: "weekly-series", contains: "100", in: app)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Reroll' OR label BEGINSWITH[c] 'Claim'")).firstMatch.exists)
        let receipt = try await waitForReads(1, at: root)
        XCTAssertEqual(receipt.questReads.map(\.profile), ["viewer"])
        XCTAssertEqual(receipt.questReads.map(\.method), ["GET"])
        XCTAssertTrue(receipt.writes.isEmpty)
    }

    func testReopeningAchievementsCannotDisplayAHeldQuestResponse() async throws {
        let root = try fixture("HELD")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        _ = try await waitForReads(1, at: root)
        let back = app.navigationBars["Achievements"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
        let achievements = app.buttons["settings.achievements"].firstMatch
        XCTAssertTrue(achievements.waitForExistence(timeout: 8), app.debugDescription)
        achievements.tap()
        let row = app.buttons["achievements.quests"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.tap()
        let fresh = app.staticTexts["Watch two stories"]
        XCTAssertTrue(fresh.waitForExistence(timeout: 8), app.debugDescription)
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-quest"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try await waitForReads(2, at: root, released: true)
        XCTAssertEqual(receipt.questReads.map(\.profile), ["viewer", "viewer"])
        XCTAssertTrue(receipt.writes.isEmpty)
        XCTAssertTrue(fresh.exists)
        XCTAssertFalse(app.staticTexts["Stale daily quest"].exists)
    }

    func testDisabledQuestsAreHiddenAndTheirRouteIsNeverRequested() async throws {
        let root = try fixture("DISABLED")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        XCTAssertTrue(app.buttons["achievements.recap"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["achievements.quests"].exists)
        let receipt = try await waitForReads(0, at: root)
        XCTAssertTrue(receipt.questReads.isEmpty)
        XCTAssertTrue(receipt.writes.isEmpty)
    }

    // Translated from Flutter's confirm, cancel, and already-spent quest cases.
    func testConfirmedQuestRerollReplacesOnlyThatPeriodAndPreservesItsSpentState() async throws {
        let root = try fixture("REROLL")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openQuestList(in: app)
        let daily = app.buttons["achievements.quests.reroll.daily"].firstMatch
        reveal(daily, in: app)
        XCTAssertTrue(daily.exists, "The server grants this profile a daily reroll.")
        daily.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        cancel.tap()
        _ = try await waitForWrites([], at: root)
        XCTAssertTrue(app.staticTexts["Watch two stories"].exists)

        confirmReroll(daily, in: app)
        let dailyWrite = "POST /Plugins/AchievementBadges/users/viewer/quests/daily/reroll"
        _ = try await waitForWrites([dailyWrite], at: root)
        XCTAssertFalse(daily.isEnabled, "A pending server write must block a duplicate action.")
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-reroll"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let fresh = app.staticTexts["A fresh day"]
        XCTAssertTrue(fresh.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Watch two stories"].exists)
        XCTAssertTrue(app.staticTexts["Used today, comes back at midnight UTC"].exists)
        XCTAssertFalse(daily.exists)
        let dailyReceipt = try await waitForWrites([dailyWrite], at: root)
        XCTAssertEqual(dailyReceipt.questReads.map(\.method), ["GET"], "The reroll response provides the new quest set directly.")

        let back = app.navigationBars["Quests"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
        openQuestList(in: app, expecting: "A fresh day")
        XCTAssertTrue(fresh.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(daily.exists)
        let weekly = app.buttons["achievements.quests.reroll.weekly"].firstMatch
        reveal(weekly, in: app)
        XCTAssertTrue(weekly.exists)
        confirmReroll(weekly, in: app)
        let weeklyWrite = "POST /Plugins/AchievementBadges/users/viewer/quests/weekly/reroll"
        _ = try await waitForWrites([dailyWrite, weeklyWrite], at: root)
        let spent = app.staticTexts["Used this week, comes back Monday UTC"]
        reveal(spent, in: app)
        XCTAssertTrue(spent.exists)
        XCTAssertTrue(app.staticTexts["Try a weekly series"].exists)
        XCTAssertFalse(weekly.exists)
    }

    func testMissingQuestRerollRoutePreservesTheOriginalQuests() async throws {
        let root = try fixture("REROLL404")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        openQuestList(in: app)
        let daily = app.buttons["achievements.quests.reroll.daily"].firstMatch
        reveal(daily, in: app)
        XCTAssertTrue(daily.exists)
        confirmReroll(daily, in: app)
        _ = try await waitForWrites(["POST /Plugins/AchievementBadges/users/viewer/quests/daily/reroll"], at: root)
        XCTAssertTrue(app.staticTexts["Quest rerolling is unavailable on this server."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Watch two stories"].exists)
        XCTAssertFalse(daily.exists)
    }

    private struct Receipt: Decodable {
        struct Read: Decodable {
            let profile: String
            let method: String
        }

        let questReads: [Read]
        let writes: [String]
        let questFinished: Bool
    }

    private func fixture(_ mode: String) throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ACHIEVEMENT_QUESTS_\(mode)_FIXTURE_URL"],
              let root = URL(string: address), root.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Achievement Quests fixture.")
        }
        return root
    }

    private func waitForReads(_ count: Int, at root: URL, released: Bool = false) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt.questReads.count == count && (!released || receipt.questFinished) { return receipt }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw URLError(.timedOut)
    }

    private func waitForWrites(_ writes: [String], at root: URL) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt.writes == writes { return receipt }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw URLError(.timedOut)
    }

    private func openQuestList(in app: XCUIApplication, expecting title: String = "Watch two stories") {
        let row = app.buttons["achievements.quests"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 8), app.debugDescription)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
    }

    private func confirmReroll(_ button: XCUIElement, in app: XCUIApplication) {
        button.tap()
        let confirm = app.buttons["Confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
    }

    private func assertQuestValue(_ field: String, quest: String, contains value: String, in app: XCUIApplication) {
        let row = app.descendants(matching: .any)["achievements.quest.\(field).\(quest)"].firstMatch
        XCTAssertTrue(row.exists, app.debugDescription)
        XCTAssertTrue([row.label, row.value as? String ?? ""].contains { $0.contains(value) }, row.debugDescription)
    }
}

@MainActor
final class AchievementRecapUITests: XCTestCase {
    // test/data/services/achievements_service_test.dart checks that a new
    // recap is fetched for the chosen period. Exercise the native entry point
    // and let an old Week response arrive after the Year response.
    func testRecapLoadsMonthAndKeepsYearWhenWeekRespondsLate() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ACHIEVEMENT_RECAP_FIXTURE_URL"],
              let root = URL(string: address), root.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Achievement Recap fixture.")
        }
        continueAfterFailure = false

        let app = openAchievements(at: address)
        let recap = app.buttons["achievements.recap"].firstMatch
        for _ in 0..<5 where !recap.isHittable { app.swipeUp() }
        XCTAssertTrue(recap.waitForExistence(timeout: 8), app.debugDescription)
        recap.tap()

        let month = app.staticTexts["Monthly Drama"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 10), app.debugDescription)
        assertTotal("movies", is: "4", in: app)
        assertTotal("episodes", is: "9", in: app)
        assertTotal("days", is: "6", in: app)
        assertTotal("badges", is: "2", in: app)
        for _ in 0..<5 where !app.staticTexts["Monthly Lead"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Monthly Director"].exists)
        XCTAssertTrue(app.staticTexts["Monthly Lead"].exists)

        let week = app.buttons["Week"].firstMatch
        let year = app.buttons["Year"].firstMatch
        for _ in 0..<6 where !week.isHittable { app.swipeDown() }
        week.tap()
        try await waitForRequests(root, ["month", "week"])
        XCTAssertFalse(month.exists)
        year.tap()
        let yearlyResult = app.staticTexts["Yearly Comedy"].firstMatch
        XCTAssertTrue(yearlyResult.waitForExistence(timeout: 12), app.debugDescription)
        try await releaseWeek(root)
        let receipt = try await waitForRequests(root, ["month", "week", "year"], released: true)
        XCTAssertEqual(receipt.reads.map(\.profile), ["viewer", "viewer", "viewer"])
        XCTAssertTrue(receipt.writes.isEmpty)
        XCTAssertTrue(yearlyResult.exists)
        XCTAssertFalse(app.staticTexts["Stale Week"].exists)
    }

    private func assertTotal(_ name: String, is value: String, in app: XCUIApplication) {
        let row = app.descendants(matching: .any)["achievements.recap.\(name)"].firstMatch
        XCTAssertTrue(row.exists, app.debugDescription)
        XCTAssertTrue(row.value as? String == value || row.label.contains(value) || row.staticTexts[value].exists,
                      app.debugDescription)
    }

    private struct Receipt: Decodable {
        struct Read: Decodable {
            let profile: String
            let period: String
        }

        let reads: [Read]
        let writes: [String]
        let weekFinished: Bool
    }

    @discardableResult
    private func waitForRequests(_ root: URL, _ periods: [String], released: Bool = false) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(9)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt.reads.map(\.period) == periods && (!released || receipt.weekFinished) { return receipt }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw URLError(.timedOut)
    }

    private func releaseWeek(_ root: URL) async throws {
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-week"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
}
#endif
