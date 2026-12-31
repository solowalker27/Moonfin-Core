#if os(iOS)
import Foundation
import ImageIO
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
final class AchievementFriendsUITests: XCTestCase {
    private struct Receipt: Decodable {
        struct GroupPost: Decodable, Equatable {
            var Title: String?
            var ParticipantIds: [String]
        }

        var friendReads: [String]
        var friendAccepts: [String]
        var directoryReads: [String]
        var friendSends: [String]
        var genericUserReads: [String]
        var cardReads: [String]
        var cardMediaReads: [String]
        var cardFinished: Bool
        var friendRemovals: [String]
        var privacyReads: [String]
        var privacyPosts: [String]
        var blockReads: [String]
        var blockWrites: [String]
        var inboxReads: [String]
        var threadReads: [String]
        var messageReads: [String]
        var threadFinished: Bool
        var historyLimits: [Int]
        var messagePosts: [String]
        var directRequests: [String]
        var groupPosts: [GroupPost]
        var groupRenames: [[String: String]]
        var groupAdds: [String]
        var groupRemovals: [String]
        var groupLeaves: [String]
        var photoReads: [String]
        var photoRedirectFollows: [Bool]
        var photoUploads: [PhotoUpload]
        var photoSends: [[String: String]]
        var photoWriteOrder: [String]
        var messageEdits: [[String: String]]
        var messageDeletes: [String]
        var deletedMessagePhotos: [String]
        var conversationClears: [String]
        var clearedMessages: [String]
        var clearedPhotos: [String]

        struct PhotoUpload: Decodable, Equatable {
            let field: String
            let mime: String
            let bytes: Int
        }
        var groupHistoryCount: Int
        var writes: [String]
    }

    // test/ui/screens/settings/friends_panel_test.dart splits present/absent
    // friends, lists requests, and refreshes after accepting an incoming request.
    func testShowsPresenceAndRequestsAndAcceptsOnlyAfterConfirmation() async throws {
        let root = try fixture("READY")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        XCTAssertTrue(row("achievements.friends.friend.grace", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Online"].exists)
        XCTAssertTrue(app.staticTexts["Watching Severance · Pilot"].exists)
        reveal(app.staticTexts["Last watched Heat"], in: app)
        XCTAssertTrue(app.staticTexts["Offline"].exists)
        XCTAssertTrue(app.staticTexts["Last watched Heat"].exists)
        XCTAssertTrue(row("achievements.friends.friend.private", in: app).exists)

        let accept = app.buttons["achievements.friends.accept.margaret"].firstMatch
        reveal(accept, in: app)
        XCTAssertTrue(app.staticTexts["Waiting for you"].exists)
        XCTAssertTrue(accept.isHittable)
        accept.tap()
        let dialog = app.alerts["Accept friend request?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        dialog.buttons["Cancel"].tap()
        let initial = try await receipt(at: root)
        XCTAssertEqual(initial.friendReads, ["GET /Plugins/AchievementBadges/users/viewer/friends"])
        XCTAssertTrue(initial.friendAccepts.isEmpty)
        accept.tap()
        dialog.buttons["Accept"].tap()
        let friend = row("achievements.friends.friend.margaret", in: app)
        reveal(friend, in: app, upwards: false)
        XCTAssertTrue(friend.waitForExistence(timeout: 8))
        XCTAssertFalse(accept.exists)
        let outgoing = app.staticTexts["Katherine"].firstMatch
        reveal(outgoing, in: app)
        XCTAssertTrue(outgoing.exists)
        XCTAssertTrue(app.staticTexts["Sent by you"].exists)

        let updated = try await receipt(at: root)
        XCTAssertEqual(updated.friendAccepts, ["POST /Plugins/AchievementBadges/users/viewer/friends/margaret/accept"])
        XCTAssertEqual(updated.friendReads, Array(repeating: "GET /Plugins/AchievementBadges/users/viewer/friends", count: 2))
        XCTAssertTrue(updated.writes.isEmpty)
    }

    func testRefreshesExplicitHistoryAndPausesWhileHiddenOrClosed() async throws {
        let root = try fixture("MESSAGEPOLL")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing refresh fixture conversation").tap()
        XCTAssertTrue(app.buttons["achievements.messages.openHistory"].waitForExistence(timeout: 8))
        try await Task.sleep(for: .seconds(7))
        let preview = try await receipt(at: root)
        XCTAssertTrue(preview.historyLimits.isEmpty)

        try openHistory(in: app)
        XCTAssertTrue(app.staticTexts["Initial fixture history"].waitForExistence(timeout: 8))
        try await publishRefreshFixture("foreground", at: root)
        let incoming = app.staticTexts["Foreground fixture arrived"].firstMatch
        try XCTUnwrap(incoming.waitForExistence(timeout: 13) ? incoming : nil, "Missing new message in the open foreground history")

        XCUIDevice.shared.press(.home)
        let enteredBackground = app.wait(for: .runningBackground, timeout: 6)
        XCTAssertTrue(enteredBackground || app.state == .runningBackgroundSuspended)
        let beforeBackground = try await receipt(at: root)
        try await publishRefreshFixture("background", at: root)
        try await Task.sleep(for: .seconds(7))
        let whileBackground = try await receipt(at: root)
        XCTAssertEqual(whileBackground.historyLimits, beforeBackground.historyLimits)

        app.activate()
        XCTAssertTrue(app.staticTexts["Background fixture waits"].waitForExistence(timeout: 5))
        let historyNavigation = app.navigationBars["History"]
        historyNavigation.buttons.firstMatch.tap()
        XCTAssertTrue(historyNavigation.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["achievements.messages.openHistory"].waitForExistence(timeout: 8))
        let beforeClose = try await receipt(at: root)
        try await publishRefreshFixture("dismissed", at: root)
        try await Task.sleep(for: .seconds(7))
        let afterClose = try await receipt(at: root)
        XCTAssertEqual(afterClose.historyLimits, beforeClose.historyLimits)
        XCTAssertFalse(app.staticTexts["Dismissed fixture waits"].exists)
        XCTAssertTrue(afterClose.messageReads.isEmpty)
        XCTAssertTrue(afterClose.messagePosts.isEmpty)
        XCTAssertTrue(afterClose.writes.isEmpty)
    }

    private func publishRefreshFixture(_ phase: String, at root: URL) async throws {
        let url = root.appending(path: "fixture/publish-message").appending(queryItems: [URLQueryItem(name: "phase", value: phase)])
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    func testClearsEveryoneMessagesAndPhotosOnlyFromOpenHistoryAfterConfirmation() async throws {
        let root = try fixture("MESSAGECLEAR")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing clear fixture conversation").tap()

        let actions = app.buttons["achievements.messages.historyActions"].firstMatch
        XCTAssertFalse(actions.exists)
        let unopened = try await receipt(at: root)
        XCTAssertTrue(unopened.historyLimits.isEmpty)
        try openHistory(in: app)
        let anotherMessage = app.staticTexts["Grace fixture message"].firstMatch
        try XCTUnwrap(anotherMessage.waitForExistence(timeout: 8) ? anotherMessage : nil, "Missing other sender fixture row")
        XCTAssertTrue(messagePhoto("6", in: app).exists)
        XCTAssertTrue(messagePhoto("7", in: app).exists)
        try XCTUnwrap(actions.waitForExistence(timeout: 8) ? actions : nil, "Missing Clear Conversation from open history").tap()
        app.buttons["Clear Conversation"].firstMatch.tap()

        let confirmation = app.alerts["Clear Conversation?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let consequence = confirmation.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "every message and attached photo for everyone")
        ).firstMatch
        XCTAssertTrue(consequence.exists)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.conversationClears.isEmpty)
        XCTAssertTrue(messagePhoto("7", in: app).exists)

        actions.tap()
        app.buttons["Clear Conversation"].firstMatch.tap()
        confirmation.buttons["Clear for Everyone"].tap()
        XCTAssertTrue(app.staticTexts["No messages yet."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["History"].exists)
        XCTAssertFalse(anotherMessage.exists)
        XCTAssertFalse(messagePhoto("6", in: app).exists)
        XCTAssertFalse(messagePhoto("7", in: app).exists)

        let cleared = try await receipt(at: root)
        XCTAssertEqual(cleared.conversationClears, ["DELETE /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "2", count: 32) + "/clear"])
        XCTAssertEqual(cleared.clearedMessages, ["6", "7", "8"].map { String(repeating: $0, count: 32) })
        XCTAssertEqual(cleared.clearedPhotos, ["e", "f"].map { String(repeating: $0, count: 32) })
        assertHistoryReads(cleared.historyLimits, includes: [200, 200, 200])
        XCTAssertTrue(cleared.writes.isEmpty)
        XCTAssertTrue(cleared.messageDeletes.isEmpty)
    }

    func testShowsSentAndSeenOnlyForMyMessagesInOpenedHistory() async throws {
        let root = try fixture("MESSAGERECEIPTS")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing receipt fixture conversation").tap()

        let previews = try await receipt(at: root)
        XCTAssertTrue(previews.historyLimits.isEmpty)
        try openHistory(in: app)
        XCTAssertTrue(app.staticTexts["Incoming fixture"].waitForExistence(timeout: 8))
        for (digit, expected) in [("6", "Seen"), ("7", "Seen"), ("8", "Sent")] {
            let identifier = "achievements.messages.receipt." + String(repeating: digit, count: 32)
            let indicator = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            try XCTUnwrap(indicator.waitForExistence(timeout: 8) ? indicator : nil, "Missing sender delivery indicator")
            XCTAssertEqual(indicator.label, expected)
        }
        let incoming = "achievements.messages.receipt." + String(repeating: "9", count: 32)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: incoming).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["undisclosed-receipt-reader"].exists)

        let opened = try await receipt(at: root)
        assertHistoryReads(opened.historyLimits, includes: [200])
        XCTAssertTrue(opened.messageReads.isEmpty)
        XCTAssertTrue(opened.genericUserReads.isEmpty)
        XCTAssertTrue(opened.messagePosts.isEmpty)
        XCTAssertTrue(opened.messageEdits.isEmpty)
        XCTAssertTrue(opened.messageDeletes.isEmpty)
        XCTAssertTrue(opened.writes.isEmpty)
    }

    func testDeletesOnlyTheChosenOwnMessageAndItsPhotoAfterAConfirmedLostReceipt() async throws {
        let root = try fixture("MESSAGEDELETE")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing deletion fixture conversation").tap()
        try openHistory(in: app)

        let original = app.staticTexts["Original fixture caption"].firstMatch
        let other = app.staticTexts["Someone else's message"].firstMatch
        let delete = app.buttons["Delete Message"].firstMatch
        try XCTUnwrap(original.waitForExistence(timeout: 8) ? original : nil, "Missing the own attachment fixture row")
        XCTAssertTrue(messagePhoto("7", in: app).exists)
        XCTAssertFalse(app.buttons["achievements.messages.edit." + String(repeating: "7", count: 32)].exists)
        other.press(forDuration: 0.8)
        XCTAssertFalse(delete.exists)
        original.press(forDuration: 0.8)
        try XCTUnwrap(delete.waitForExistence(timeout: 8) ? delete : nil, "Missing own-message Delete action").tap()

        let confirmation = app.alerts["Delete Message?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let consequence = confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "attached photo")).firstMatch
        XCTAssertTrue(consequence.exists)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.messageDeletes.isEmpty)
        XCTAssertTrue(messagePhoto("7", in: app).exists)

        original.press(forDuration: 0.8)
        delete.tap()
        confirmation.buttons["Delete for Everyone"].tap()
        XCTAssertTrue(original.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["History"].exists)
        XCTAssertFalse(messagePhoto("7", in: app).exists)
        XCTAssertTrue(other.exists)
        XCTAssertTrue(app.staticTexts["Expired own message"].exists)
        let committed = try await receipt(at: root)
        XCTAssertEqual(committed.messageDeletes, ["DELETE /Plugins/AchievementBadges/users/viewer/messages/by-id/" + String(repeating: "7", count: 32)])
        XCTAssertEqual(committed.deletedMessagePhotos, [String(repeating: "e", count: 32)])
        assertHistoryReads(committed.historyLimits, includes: [200, 200, 200])
        XCTAssertTrue(committed.writes.isEmpty)
        XCTAssertTrue(committed.photoWriteOrder.isEmpty)
    }

    func testEditsOnlyTheCurrentSendersRecentMessageAndKeepsItsAttachment() async throws {
        let root = try fixture("MESSAGEEDIT")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing edit fixture conversation").tap()
        try openHistory(in: app)

        let edit = app.buttons["achievements.messages.edit." + String(repeating: "7", count: 32)].firstMatch
        try XCTUnwrap(edit.waitForExistence(timeout: 8) ? edit : nil, "Missing own recent message Edit action")
        XCTAssertTrue(app.staticTexts["Expired own message"].exists)
        XCTAssertTrue(app.staticTexts["Someone else's message"].exists)
        for digit in ["8", "9"] {
            XCTAssertFalse(app.buttons["achievements.messages.edit." + String(repeating: digit, count: 32)].exists)
        }
        XCTAssertTrue(messagePhoto("7", in: app).exists)
        edit.tap()
        let field = app.descendants(matching: .any).matching(identifier: "achievements.messages.editField").firstMatch
        try XCTUnwrap(field.waitForExistence(timeout: 8) ? field : nil, "Missing native edit sheet").tap()
        let save = app.buttons["achievements.messages.saveEdit"].firstMatch
        XCTAssertFalse(save.isEnabled)
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Updated fixture caption")
        try XCTUnwrap(field.value as? String == "Updated fixture caption" ? true : nil,
                      "The edit fixture must replace the existing caption before submitting.")
        try XCTUnwrap(save.isEnabled ? save : nil, "Changed draft did not enable Save. \(app.debugDescription)").tap()
        let confirmation = app.alerts["Save Changes?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.messageEdits.isEmpty)

        save.tap()
        confirmation.buttons["Save Changes"].tap()
        XCTAssertTrue(app.staticTexts["Updated fixture caption"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Edited"].exists)
        XCTAssertTrue(messagePhoto("7", in: app).exists)
        XCTAssertFalse(app.staticTexts["Original fixture caption"].exists)
        let committed = try await receipt(at: root)
        XCTAssertEqual(committed.messageEdits, [["path": "/Plugins/AchievementBadges/users/viewer/messages/" + String(repeating: "7", count: 32),
                                                 "Text": "Updated fixture caption"]])
        assertHistoryReads(committed.historyLimits, includes: [200, 200, 200])
        XCTAssertTrue(committed.writes.isEmpty)
        XCTAssertTrue(committed.photoWriteOrder.isEmpty)
        XCTAssertTrue(committed.genericUserReads.isEmpty)
    }

    func testSelectsOnlyTheNamedFilesImageAndKeepsItLocalUntilConfirmed() async throws {
        let root = try fixture("PHOTOFILES")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing fixture conversation").tap()
        try openHistory(in: app)

        let importFile = app.buttons["achievements.messages.choosePhotoFile"].firstMatch
        try XCTUnwrap(importFile.waitForExistence(timeout: 8) ? importFile : nil, "Missing native Photos from Files action").tap()
        let namedFile = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@", "MoonfinChatFixture")
        ).firstMatch
        if !namedFile.exists {
            let browse = app.buttons["Browse"].firstMatch
            if browse.waitForExistence(timeout: 8) { browse.tap() }
            let local = app.descendants(matching: .any).matching(
                NSPredicate(format: "label == %@", "On My iPhone")
            ).firstMatch
            if local.waitForExistence(timeout: 8) { local.tap() }
            let folder = app.descendants(matching: .any).matching(
                NSPredicate(format: "label BEGINSWITH %@", "Moonfin Test Attachments")
            ).firstMatch
            if folder.waitForExistence(timeout: 8) { folder.tap() }
        }
        try XCTUnwrap(namedFile.waitForExistence(timeout: 8) ? namedFile : nil,
                      "Missing the generated fixture in local Files. \(app.debugDescription)").tap()

        let preview = app.images["achievements.messages.photoDraftPreview"].firstMatch
        try XCTUnwrap(preview.waitForExistence(timeout: 8) ? preview : nil, "Files did not publish the selected image preview")
        XCTAssertEqual(preview.value as? String, "64 by 47 pixels")
        let staged = try await receipt(at: root)
        XCTAssertTrue(staged.photoWriteOrder.isEmpty)

        let picker = app.otherElements["Browse View (Picker)"].firstMatch
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        importFile.tap()
        try XCTUnwrap(picker.waitForExistence(timeout: 8) ? picker : nil,
                      "Files did not reopen for cancellation. \(app.debugDescription)")
        let cancel = app.buttons["Cancel"].firstMatch
        let more = picker.buttons["TopOverflowBarButtonItem"].firstMatch
        if !cancel.exists, more.waitForExistence(timeout: 4) { more.tap() }
        try XCTUnwrap(cancel.waitForExistence(timeout: 8) ? cancel : nil,
                      "Files did not offer cancellation. \(app.debugDescription)").tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertEqual(preview.value as? String, "64 by 47 pixels")
        let remove = app.buttons["achievements.messages.removeDraftPhoto"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
                                              object: remove)
        try XCTUnwrap(XCTWaiter.wait(for: [ready], timeout: 8) == .completed ? remove : nil,
                      "The photo draft's Remove action is unavailable after dismissal. \(app.debugDescription)").tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        let finished = try await receipt(at: root)
        XCTAssertTrue(finished.photoWriteOrder.isEmpty)
        XCTAssertTrue(finished.writes.isEmpty)
    }

    func testComposesOnlyTheConfirmedFixturePhotoAndPublishesTheExactCaptionReceipt() async throws {
        let root = try fixture("PHOTOSEND")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing photo-compose fixture conversation").tap()
        try openHistory(in: app)

        try chooseSyntheticPhoto(in: app)
        let preview = app.images["achievements.messages.photoDraftPreview"].firstMatch
        XCTAssertTrue(preview.exists)
        app.buttons["achievements.messages.removeDraftPhoto"].tap()
        XCTAssertFalse(preview.exists)
        let removed = try await receipt(at: root)
        XCTAssertTrue(removed.photoUploads.isEmpty)
        XCTAssertTrue(removed.photoSends.isEmpty)

        try chooseSyntheticPhoto(in: app)
        let composer = app.descendants(matching: .any).matching(identifier: "achievements.messages.composer").firstMatch
        composer.tap()
        composer.typeText("Fixture caption")
        let send = app.buttons["achievements.messages.send"].firstMatch
        send.tap()
        let confirmation = app.alerts["Send Photo?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(preview.exists)
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.photoWriteOrder.isEmpty)
        send.tap()
        confirmation.buttons["Send Photo"].tap()
        XCTAssertTrue(messagePhoto("7", in: app).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Fixture caption"].firstMatch.exists)
        XCTAssertFalse(preview.exists)

        let sent = try await receipt(at: root)
        XCTAssertEqual(sent.photoUploads, [.init(field: "file", mime: "image/png", bytes: 129)])
        XCTAssertEqual(sent.photoSends, [["Text": "Fixture caption", "AttachmentId": String(repeating: "e", count: 32)]])
        XCTAssertEqual(sent.photoWriteOrder, ["upload", "send"])
        XCTAssertTrue(sent.writes.isEmpty)
    }

    func testChoosesAToneVariantAndDeletesItInThePhotoCaptionWithoutSending() async throws {
        let root = try fixture("EMOJI")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing emoji fixture conversation").tap()
        try openHistory(in: app)
        try chooseSyntheticPhoto(in: app)

        let preview = app.images["achievements.messages.photoDraftPreview"].firstMatch
        let composer = app.descendants(matching: .any).matching(identifier: "achievements.messages.composer").firstMatch
        composer.tap()
        composer.typeText("Replace")
        composer.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).doubleTap()
        let openEmoji = app.buttons["achievements.messages.openEmoji"].firstMatch
        try XCTUnwrap(openEmoji.waitForExistence(timeout: 5) ? openEmoji : nil, "Missing native Emoji action").tap()
        let search = app.searchFields.firstMatch
        try XCTUnwrap(search.waitForExistence(timeout: 8) ? search : nil, "Missing Emoji search field").tap()
        search.typeText("thumbs up")
        let base = app.buttons["thumbs up"].firstMatch
        try XCTUnwrap(base.waitForExistence(timeout: 8) ? base : nil, "Missing qualified Emoji search result")
            .press(forDuration: 0.8)
        let variant = app.buttons["thumbs up: medium skin tone"].firstMatch
        try XCTUnwrap(variant.waitForExistence(timeout: 8) ? variant : nil, "Missing supported skin tone variant").tap()
        let done = app.buttons["achievements.messages.closeEmoji"].firstMatch
        done.tap()
        XCTAssertEqual(composer.value as? String, "👍🏽")
        XCTAssertTrue(preview.exists)

        openEmoji.tap()
        let recent = app.buttons["thumbs up: medium skin tone"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 8), "Selected tone was absent from Recent Emoji")
        app.buttons["achievements.messages.emojiBackspace"].tap()
        done.tap()
        XCTAssertEqual(composer.value as? String, "")
        XCTAssertTrue(preview.exists)
        let finished = try await receipt(at: root)
        XCTAssertTrue(finished.photoReads.isEmpty)
        XCTAssertTrue(finished.genericUserReads.isEmpty)
        XCTAssertTrue(finished.messagePosts.isEmpty)
        XCTAssertTrue(finished.photoUploads.isEmpty)
        XCTAssertTrue(finished.photoWriteOrder.isEmpty)
        XCTAssertTrue(finished.writes.isEmpty)
    }

    private func chooseSyntheticPhoto(in app: XCUIApplication) throws {
        let choose = app.buttons["achievements.messages.choosePhoto"].firstMatch
        try XCTUnwrap(choose.waitForExistence(timeout: 8) ? choose : nil, "Missing native Choose Photo action").tap()
        let candidate = app.images.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Photo, ")).firstMatch
        try XCTUnwrap(candidate.waitForExistence(timeout: 8) ? candidate : nil, "Missing synthetic Photos picker asset. \(app.debugDescription)").tap()
        let preview = app.images["achievements.messages.photoDraftPreview"].firstMatch
        try XCTUnwrap(preview.waitForExistence(timeout: 8) ? preview : nil, "Missing selected photo preview")
        try XCTUnwrap(preview.value as? String == "64 by 47 pixels" ? true : nil,
                      "Send requires the generated simulator fixture photo.")
    }

    func testPinchesAndPansTheAuthorizedPhotoWithoutRefetchingUntilForegroundReturn() async throws {
        let root = try fixture("PHOTOZOOM")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing zoom fixture conversation").tap()
        try openHistory(in: app)
        let openPhoto = messagePhoto("1", in: app)
        reveal(openPhoto, in: app, upwards: false)
        try XCTUnwrap(openPhoto.isHittable ? openPhoto : nil, "Missing approved zoom fixture").tap()
        let image = app.images["achievements.messages.photoImage"].firstMatch
        try XCTUnwrap(image.waitForExistence(timeout: 8) ? image : nil, "Missing authorized photo image")
        XCTAssertEqual(image.value as? String, "100%")

        image.pinch(withScale: 2, velocity: 1.4)
        let enlarged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != nil AND value != %@ AND value != %@", "", "100%"),
                                                 object: image)
        try XCTUnwrap(XCTWaiter.wait(for: [enlarged], timeout: 5) == .completed ? true : nil,
                      "Photo pinch did not zoom in")
        let zoom = try XCTUnwrap(image.value as? String)
        let percent = try XCTUnwrap(Double(zoom.trimmingCharacters(in: CharacterSet(charactersIn: "%"))))
        XCTAssertGreaterThan(percent, 100)
        XCTAssertLessThanOrEqual(percent, 250)
        let beforePan = try screenshotCenterPixel(XCUIScreen.main.screenshot(), atVerticalFraction: 0.55)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.55))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.55))
        start.press(forDuration: 0.1, thenDragTo: end)
        let afterPan = try screenshotCenterPixel(XCUIScreen.main.screenshot(), atVerticalFraction: 0.55)
        XCTAssertNotEqual(afterPan, beforePan, "Dragging should move the visible image")
        XCTAssertEqual(image.value as? String, zoom)
        let whileZoomed = try await receipt(at: root)
        let approvedRead = "GET /Plugins/AchievementBadges/attachments/photo-good"
        XCTAssertEqual(whileZoomed.photoReads, [approvedRead])

        XCUIDevice.shared.press(.home)
        let enteredBackground = app.wait(for: .runningBackground, timeout: 6)
        XCTAssertTrue(enteredBackground || app.state == .runningBackgroundSuspended)
        app.activate()
        let fitted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND value == %@", "100%"), object: image)
        XCTAssertEqual(XCTWaiter.wait(for: [fitted], timeout: 8), .completed)
        let resumed = try await receipt(at: root)
        XCTAssertEqual(resumed.photoReads, [approvedRead, approvedRead])
        app.buttons["achievements.messages.closePhoto"].tap()
        XCTAssertTrue(image.waitForNonExistence(timeout: 8))
        let finished = try await receipt(at: root)
        XCTAssertEqual(finished.photoReads, [approvedRead, approvedRead])
        XCTAssertTrue(finished.genericUserReads.isEmpty)
        XCTAssertTrue(finished.photoWriteOrder.isEmpty)
        XCTAssertTrue(finished.writes.isEmpty)
    }

    func testAnimatesAuthorizedGIFAndWebPOnlyWhileTheViewerIsActive() async throws {
        let root = try fixture("PHOTOANIMATION")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing animation fixture conversation").tap()
        try openHistory(in: app)

        let image = app.images["achievements.messages.photoImage"].firstMatch
        for digit in ["1", "2"] {
            let photo = messagePhoto(digit, in: app)
            reveal(photo, in: app, upwards: false)
            try XCTUnwrap(photo.isHittable ? photo : nil, "Missing approved animated fixture").tap()
            try XCTUnwrap(image.waitForExistence(timeout: 8) ? image : nil, "Missing animated image viewer")
            try await requireBothPhotoColors(image)
            if digit == "1" {
                XCUIDevice.shared.press(.home)
                let enteredBackground = app.wait(for: .runningBackground, timeout: 6)
                XCTAssertTrue(enteredBackground || app.state == .runningBackgroundSuspended)
                app.activate()
                try XCTUnwrap(image.waitForExistence(timeout: 8) ? image : nil, "The authorized viewer did not resume")
                try await requireBothPhotoColors(image)
            }
            app.buttons["achievements.messages.closePhoto"].tap()
            XCTAssertTrue(image.waitForNonExistence(timeout: 8))
            XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 8))
        }

        for digit in ["3", "4"] {
            let unsafe = messagePhoto(digit, in: app)
            reveal(unsafe, in: app)
            reveal(unsafe, in: app, upwards: false)
            try XCTUnwrap(unsafe.isHittable ? unsafe : nil, "Missing rejected animation fixture").tap()
            XCTAssertTrue(app.staticTexts["Photo Unavailable"].waitForExistence(timeout: 8))
            XCTAssertFalse(image.exists)
            app.buttons["achievements.messages.closePhoto"].tap()
        }

        let observed = try await receipt(at: root)
        XCTAssertEqual(observed.photoReads, ["gif", "gif", "webp", "mismatch", "redirect"].map {
            "GET /Plugins/AchievementBadges/attachments/animation-" + $0
        })
        XCTAssertTrue(observed.photoRedirectFollows.isEmpty)
        XCTAssertTrue(observed.genericUserReads.isEmpty)
        assertHistoryReads(observed.historyLimits, includes: [200])
        XCTAssertTrue(observed.writes.isEmpty)
    }

    private func requireBothPhotoColors(_ image: XCUIElement) async throws {
        var red = false
        var blue = false
        let deadline = Date().addingTimeInterval(8)
        repeat {
            let rgba = try screenshotCenterPixel(image.screenshot())
            red = red || (rgba[0] > 160 && rgba[2] < 80)
            blue = blue || (rgba[2] > 160 && rgba[0] < 80)
            if red && blue { return }
            try await Task.sleep(for: .milliseconds(170))
        } while Date() < deadline
        try XCTUnwrap(red && blue ? true : nil, "Missing a visibly different animation frame in the authorized viewer")
    }

    private func screenshotCenterPixel(_ screenshot: XCUIScreenshot, atVerticalFraction fraction: Double = 0.5) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(screenshot.pngRepresentation as CFData, nil))
        let bitmap = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let originY = Int(Double(bitmap.height) * fraction)
        let sample = try XCTUnwrap(bitmap.cropping(to: CGRect(x: bitmap.width / 2, y: originY, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { channelBytes in
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let raster = try XCTUnwrap(CGContext(data: channelBytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                bytesPerRow: 4, space: colorSpace, bitmapInfo: info))
            raster.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba
    }

    func testOpensOnlyApprovedGroupPhotosWithAnAccessibleViewerAndRejectsUnsafeResponses() async throws {
        let root = try fixture("PHOTOS")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let thread = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(thread.waitForExistence(timeout: 8) ? thread : nil, "Missing photo fixture conversation").tap()
        try openHistory(in: app)
        let photo = messagePhoto("1", in: app)
        reveal(photo, in: app, upwards: false)
        XCTAssertTrue(app.staticTexts["Photo from Grace"].exists)
        XCTAssertFalse(messagePhoto("5", in: app).exists)
        XCTAssertFalse(messagePhoto("6", in: app).exists)
        let initial = try await receipt(at: root)
        XCTAssertTrue(initial.photoReads.isEmpty)
        try XCTUnwrap(photo.isHittable ? photo : nil, "Missing authorized View Photo action").tap()
        let image = app.images["achievements.messages.photoImage"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(image.label, "Chat Photo")
        app.buttons["achievements.messages.closePhoto"].tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 8))

        for id in ["2", "3", "4"] {
            let unsafe = messagePhoto(id, in: app)
            reveal(unsafe, in: app)
            reveal(unsafe, in: app, upwards: false)
            try XCTUnwrap(unsafe.isHittable ? unsafe : nil, "Missing fixture photo").tap()
            XCTAssertTrue(app.staticTexts["Photo Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(image.exists)
            app.buttons["achievements.messages.closePhoto"].tap()
        }
        let observed = try await receipt(at: root)
        XCTAssertEqual(observed.photoReads, ["good", "redirect", "oversized", "mismatch"].map {
            "GET /Plugins/AchievementBadges/attachments/photo-" + $0
        })
        XCTAssertTrue(observed.photoRedirectFollows.isEmpty)
        XCTAssertTrue(observed.genericUserReads.isEmpty)
        assertHistoryReads(observed.historyLimits, includes: [200])
        XCTAssertTrue(observed.messagePosts.isEmpty)
        XCTAssertTrue(observed.writes.isEmpty)
    }

    private func messagePhoto(_ digit: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["achievements.messages.photo." + String(repeating: digit, count: 32)].firstMatch
    }

    func testGroupOwnerConfirmsLeavingAndTheRemainingFixtureMemberKeepsTheRoom() async throws {
        let root = try fixture("GROUPLEAVE")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        let leave = try groupLeaveButton(in: app)
        leave.tap()
        let confirmation = app.alerts["Leave Group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "recorded as the owner")).firstMatch.exists)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.groupLeaves.isEmpty)
        leave.tap()
        confirmation.buttons["Leave Group"].tap()
        XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["achievements.messages.thread." + fixtureGroupID].exists)

        let receipt = try await receipt(at: root)
        XCTAssertEqual(receipt.groupLeaves, [expectedGroupLeave])
        XCTAssertTrue(receipt.historyLimits.isEmpty)
        XCTAssertEqual(receipt.groupHistoryCount, 1)
        XCTAssertTrue(receipt.writes.isEmpty)
        let survivorInbox = try await readAsRemainingFixtureMember(root, path: "messages/threads")
        let summaries = survivorInbox["Threads"] as? [[String: String]]
        XCTAssertEqual(summaries?.map { $0["conversationId"] }, [fixtureGroupID])
        let survivor = try await readAsRemainingFixtureMember(root, path: "conversations/" + fixtureGroupID)
        let group = try XCTUnwrap(survivor["Conversation"] as? [String: Any])
        XCTAssertEqual(group["createdByUserId"] as? String, "viewer")
        XCTAssertEqual(Set(group["participantIds"] as? [String] ?? []), Set([remainingFixtureID, String(repeating: "d", count: 32)]))
        let survivorHistory = try await readAsRemainingFixtureMember(root, path: "conversations/" + fixtureGroupID + "/messages",
                                                                     query: [URLQueryItem(name: "limit", value: "200")])
        XCTAssertEqual((survivorHistory["Messages"] as? [[String: String]])?.first?["text"], "Kept group fixture history")
    }

    func testLeavingATwoPersonGroupWarnsAboutDissolutionAndRechecksAfterLostReceipt() async throws {
        let root = try fixture("GROUPLEAVELOST")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        let leave = try groupLeaveButton(in: app)
        leave.tap()
        let confirmation = app.alerts["Leave Group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "message history")).firstMatch.exists)
        let before = try await receipt(at: root)
        XCTAssertEqual(before.groupHistoryCount, 1)
        confirmation.buttons["Leave Group"].tap()
        XCTAssertTrue(app.staticTexts["Group Leave Unconfirmed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(leave.isEnabled)
        let uncertain = try await receipt(at: root)
        XCTAssertEqual(uncertain.groupLeaves, [expectedGroupLeave])
        XCTAssertEqual(uncertain.groupHistoryCount, 0)
        app.buttons["achievements.messages.checkGroupLeave"].tap()
        XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["achievements.messages.thread." + fixtureGroupID].exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupLeaves, uncertain.groupLeaves)
        XCTAssertGreaterThan(verified.threadReads.count, uncertain.threadReads.count)
        XCTAssertTrue(verified.historyLimits.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
        let survivor = try await readAsRemainingFixtureMember(root, path: "conversations/" + fixtureGroupID)
        XCTAssertEqual(survivor["Success"] as? Bool, false)
    }

    private var fixtureGroupID: String { String(repeating: "2", count: 32) }
    private var remainingFixtureID: String { String(repeating: "a", count: 32) }
    private var expectedGroupLeave: String {
        "DELETE /Plugins/AchievementBadges/users/viewer/conversations/" + fixtureGroupID + "/members/viewer"
    }

    private func groupLeaveButton(in app: XCUIApplication) throws -> XCUIElement {
        let leave = app.buttons["achievements.messages.leaveGroup"].firstMatch
        reveal(leave, in: app)
        return try XCTUnwrap(leave.isHittable ? leave : nil, "Missing native Leave Group action")
    }

    private func readAsRemainingFixtureMember(_ root: URL, path: String, query: [URLQueryItem] = []) async throws -> [String: Any] {
        guard root.host == "127.0.0.1" else { throw XCTSkip("The remaining-member probe is available only on the loopback fixture.") }
        let route = root.appending(path: "Plugins/AchievementBadges/users/" + remainingFixtureID + "/" + path)
        var components = try XCTUnwrap(URLComponents(url: route, resolvingAgainstBaseURL: false))
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: try XCTUnwrap(components.url))
        request.setValue(#"MediaBrowser Token="fixture-remaining""#, forHTTPHeaderField: "Authorization")
        let (body, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    func testGroupOwnerConfirmsRemovingAnotherAdminAndKeepsTheSameHistory() async throws {
        let root = try fixture("GROUPREMOVE")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        let targetID = String(repeating: "d", count: 32)
        let remove = app.buttons["achievements.messages.groupRemove." + targetID].firstMatch
        XCTAssertFalse(app.buttons["achievements.messages.groupRemove.viewer"].exists)
        try XCTUnwrap(remove.waitForExistence(timeout: 8) ? remove : nil, "Missing native Remove from Group action").tap()
        let confirmation = app.alerts["Remove from Group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Grace")).firstMatch.exists)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.groupRemovals.isEmpty)
        remove.tap()
        confirmation.buttons["Remove"].tap()
        XCTAssertTrue(app.staticTexts["Group Member Removed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Grace"].exists)
        back("Film Club", in: app)
        XCTAssertTrue(app.navigationBars["Film Club"].waitForExistence(timeout: 8))
        try openHistory(in: app)
        XCTAssertTrue(app.staticTexts["Kept group fixture history"].waitForExistence(timeout: 8))
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupRemovals, [expectedGroupRemoval(targetID)])
        assertHistoryReads(verified.historyLimits, includes: [200])
        XCTAssertEqual(verified.groupHistoryCount, cancelled.groupHistoryCount)
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testGroupDissolutionIsExplicitAndLostResponseExitsOnlyAfterReadback() async throws {
        let root = try fixture("GROUPDISSOLVE")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        let targetID = String(repeating: "a", count: 32)
        let remove = app.buttons["achievements.messages.groupRemove." + targetID].firstMatch
        try XCTUnwrap(remove.waitForExistence(timeout: 8) ? remove : nil, "Missing native Remove from Group action").tap()
        let confirmation = app.alerts["Remove from Group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "message history")).firstMatch.exists)
        let before = try await receipt(at: root)
        XCTAssertEqual(before.groupHistoryCount, 1)
        XCTAssertTrue(before.groupRemovals.isEmpty)
        confirmation.buttons["Remove"].tap()
        XCTAssertTrue(app.staticTexts["Group Removal Unconfirmed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(remove.isEnabled)
        let uncertain = try await receipt(at: root)
        XCTAssertEqual(uncertain.groupRemovals, [expectedGroupRemoval(targetID)])
        XCTAssertEqual(uncertain.groupHistoryCount, 0)
        app.buttons["achievements.messages.checkParticipantsAfterRemoval"].tap()
        XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 8), app.debugDescription)
        let groupRow = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)]
        XCTAssertFalse(groupRow.exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupRemovals, uncertain.groupRemovals)
        XCTAssertGreaterThan(verified.threadReads.count, uncertain.threadReads.count)
        XCTAssertTrue(verified.historyLimits.isEmpty)
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    private func expectedGroupRemoval(_ person: String) -> String {
        "DELETE /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "2", count: 32)
            + "/members/" + person
    }

    func testGroupMemberConfirmsAddingAnAcceptedFriendAndKeepsTheSameHistory() async throws {
        let root = try fixture("GROUPADD")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        try chooseGroupCandidate(in: app)
        let alert = app.alerts["Add to Group?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.groupAdds.isEmpty)
        try chooseGroupCandidate(in: app)
        alert.buttons["Add Person"].tap()
        XCTAssertTrue(app.staticTexts["Group Member Added"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Barbara"].exists)
        back("Film Club", in: app)
        XCTAssertTrue(app.navigationBars["Film Club"].waitForExistence(timeout: 8))
        try openHistory(in: app)
        XCTAssertTrue(app.staticTexts["No messages yet."].waitForExistence(timeout: 8))
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupAdds, [expectedGroupAddition])
        assertHistoryReads(verified.historyLimits, includes: [200])
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.messagePosts.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testUncertainGroupMemberAdditionChecksParticipantsWithoutASecondPost() async throws {
        let root = try fixture("GROUPADDLOST")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        try chooseGroupCandidate(in: app)
        let alert = app.alerts["Add to Group?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        alert.buttons["Add Person"].tap()
        XCTAssertTrue(app.staticTexts["Group Addition Unconfirmed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["achievements.messages.addPeople"].isEnabled)
        let before = try await receipt(at: root)
        XCTAssertEqual(before.groupAdds, [expectedGroupAddition])
        app.buttons["achievements.messages.checkParticipants"].tap()
        XCTAssertTrue(app.staticTexts["Group Member Added"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Barbara"].exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupAdds, before.groupAdds)
        XCTAssertTrue(verified.historyLimits.isEmpty)
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.messagePosts.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    private var expectedGroupAddition: String {
        "POST /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "2", count: 32)
            + "/members/" + String(repeating: "b", count: 32)
    }

    private func chooseGroupCandidate(in app: XCUIApplication) throws {
        let picker = app.navigationBars["Add People"]
        if !picker.exists {
            let add = app.buttons["achievements.messages.addPeople"].firstMatch
            try XCTUnwrap(add.waitForExistence(timeout: 8) ? add : nil, "Missing native Add People action").tap()
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        let barbara = app.buttons["achievements.messages.groupCandidate." + String(repeating: "b", count: 32)].firstMatch
        XCTAssertFalse(app.buttons["achievements.messages.groupCandidate." + String(repeating: "d", count: 32)].exists)
        XCTAssertFalse(app.buttons["achievements.messages.groupCandidate." + String(repeating: "8", count: 32)].exists)
        XCTAssertFalse(app.buttons["achievements.messages.groupCandidate." + String(repeating: "c", count: 32)].exists)
        try XCTUnwrap(barbara.waitForExistence(timeout: 8) ? barbara : nil, "Missing accepted candidate").tap()
    }

    func testGroupInfoMasksUnknownParticipantsAndRenamesForAnOrdinaryMember() async throws {
        let root = try fixture("GROUPINFO")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        XCTAssertTrue(app.staticTexts["Grace"].exists)
        XCTAssertTrue(app.staticTexts["Ada"].exists)
        XCTAssertTrue(app.staticTexts["Owner"].exists)
        XCTAssertTrue(app.staticTexts["Admin"].exists)
        XCTAssertTrue(app.staticTexts["Unknown participant"].exists)
        XCTAssertTrue(app.staticTexts["Blocked account"].exists)
        XCTAssertFalse(app.staticTexts["Hidden Identity"].exists)
        XCTAssertFalse(app.staticTexts["Blocked Identity"].exists)
        let rename = try prepareGroupRename(in: app)
        rename.tap()
        let confirmation = app.alerts["Rename Group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.groupRenames.isEmpty)
        rename.tap()
        confirmation.buttons["Rename Group"].tap()
        XCTAssertTrue(app.staticTexts["Group Name Updated"].waitForExistence(timeout: 8), app.debugDescription)
        back("Weekend Club", in: app)
        XCTAssertTrue(app.navigationBars["Weekend Club"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["achievements.messages.openHistory"].exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupRenames, [["Title": "Weekend Club"]])
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.historyLimits.isEmpty)
        XCTAssertTrue(verified.messagePosts.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testUncertainGroupRenameChecksTheTitleWithoutRepeatingTheWrite() async throws {
        let root = try fixture("GROUPRENAMELOST")
        let app = openAchievements(at: root.absoluteString)
        try openGroupInfo(in: app)
        let rename = try prepareGroupRename(in: app)
        rename.tap()
        let confirmation = app.alerts["Rename Group?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        confirmation.buttons["Rename Group"].tap()
        XCTAssertTrue(app.staticTexts["Group Rename Unconfirmed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(rename.isEnabled)
        let before = try await receipt(at: root)
        XCTAssertEqual(before.groupRenames, [["Title": "Weekend Club"]])
        app.buttons["achievements.messages.groupCheckTitle"].tap()
        XCTAssertTrue(app.staticTexts["Group Name Updated"].waitForExistence(timeout: 8), app.debugDescription)
        let after = try await receipt(at: root)
        XCTAssertEqual(after.groupRenames, before.groupRenames)
        XCTAssertTrue(after.genericUserReads.isEmpty)
        XCTAssertTrue(after.historyLimits.isEmpty)
        XCTAssertTrue(after.messagePosts.isEmpty)
        XCTAssertTrue(after.writes.isEmpty)
    }

    private func openGroupInfo(in app: XCUIApplication) throws {
        try openFriends(in: app)
        try openInbox(in: app)
        let row = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        try XCTUnwrap(row.waitForExistence(timeout: 8) ? row : nil, "Missing verified group").tap()
        let info = app.buttons["achievements.messages.groupInfo"].firstMatch
        try XCTUnwrap(info.waitForExistence(timeout: 8) ? info : nil, "Missing native Group Info action").tap()
        XCTAssertTrue(app.navigationBars["Group Info"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["You"].waitForExistence(timeout: 8), app.debugDescription)
    }

    private func prepareGroupRename(in app: XCUIApplication) throws -> XCUIElement {
        let rename = app.buttons["achievements.messages.groupRename"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 8))
        XCTAssertFalse(rename.isEnabled)
        let title = app.textFields["achievements.messages.groupInfoTitle"].firstMatch
        try XCTUnwrap(title.waitForExistence(timeout: 8) ? title : nil, "Missing group title").tap()
        XCTAssertEqual(title.value as? String, "Film Club")
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Film Club".count) + "Weekend Club")
        XCTAssertTrue(rename.isEnabled)
        return rename
    }

    func testCreatesNewGroupOnlyAfterSelectingTwoAcceptedFriendsAndConfirming() async throws {
        let root = try fixture("GROUPNEW")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let create = try prepareNewGroup(in: app)
        create.tap()
        let alert = app.alerts["Create Group?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        alert.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.groupPosts.isEmpty)
        create.tap()
        alert.buttons["Create Group"].tap()
        let history = app.buttons["achievements.messages.openHistory"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Movie Crew"].exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.groupPosts, [expectedGroupPost])
        XCTAssertTrue(verified.threadReads.contains("GET /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "6", count: 32)))
        XCTAssertTrue(verified.historyLimits.isEmpty)
        XCTAssertTrue(verified.messagePosts.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testUncertainGroupCreationChecksInboxAndDoesNotCreateADuplicate() async throws {
        let root = try fixture("GROUPLOST")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let create = try prepareNewGroup(in: app)
        create.tap()
        let alert = app.alerts["Create Group?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        alert.buttons["Create Group"].tap()
        XCTAssertTrue(app.staticTexts["Group Creation Unconfirmed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(create.isEnabled)
        let before = try await receipt(at: root)
        XCTAssertEqual(before.groupPosts, [expectedGroupPost])
        app.buttons["achievements.messages.groupCheck"].tap()
        XCTAssertTrue(app.buttons["achievements.messages.openHistory"].waitForExistence(timeout: 8), app.debugDescription)
        let after = try await receipt(at: root)
        XCTAssertEqual(after.groupPosts, before.groupPosts)
        XCTAssertTrue(after.historyLimits.isEmpty)
        XCTAssertTrue(after.messagePosts.isEmpty)
        XCTAssertTrue(after.writes.isEmpty)
    }

    private var expectedGroupPost: Receipt.GroupPost {
        .init(Title: "Movie Crew", ParticipantIds: ["a", "d"].map { String(repeating: $0, count: 32) })
    }

    private func prepareNewGroup(in app: XCUIApplication) throws -> XCUIElement {
        let new = app.buttons["achievements.messages.newGroup"].firstMatch
        try XCTUnwrap(new.waitForExistence(timeout: 8) ? new : nil, "Missing native New Group action").tap()
        let title = app.textFields["achievements.messages.groupTitle"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        title.typeText("Movie Crew")
        let create = app.buttons["achievements.messages.groupCreate"].firstMatch
        XCTAssertFalse(create.isEnabled)
        let grace = app.buttons["achievements.messages.groupFriend." + String(repeating: "d", count: 32)]
        let ada = app.buttons["achievements.messages.groupFriend." + String(repeating: "a", count: 32)]
        XCTAssertTrue(grace.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(ada.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Blocked Identity"].exists)
        grace.tap()
        XCTAssertFalse(create.isEnabled)
        ada.tap()
        XCTAssertTrue(create.isEnabled)
        return create
    }

    func testFriendCardExistingDirectConversationOpensReadOnly() async throws {
        let root = try fixture("DMEXISTING")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openCard("Grace", id: String(repeating: "d", count: 32), in: app)
        let messages = app.buttons["achievements.friendCard.messages"].firstMatch
        reveal(messages, in: app)
        try XCTUnwrap(messages.isHittable ? messages : nil, "Missing Friend Card Messages action").tap()
        XCTAssertTrue(app.staticTexts["Bring popcorn"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.alerts["Start a conversation with Grace?"].exists)
        let observed = try await receipt(at: root)
        XCTAssertTrue(observed.directRequests.isEmpty)
        XCTAssertEqual(observed.threadReads,
                       ["GET /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "1", count: 32)])
        XCTAssertTrue(observed.historyLimits.isEmpty)
        XCTAssertTrue(observed.messagePosts.isEmpty)
        XCTAssertTrue(observed.messageReads.isEmpty)
        XCTAssertTrue(observed.writes.isEmpty)
    }

    func testFriendCardCreatesDirectConversationOnlyAfterConfirmationAndPreservesEmptyComposer() async throws {
        let root = try fixture("DMNEW")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        let friend = String(repeating: "d", count: 32)
        let conversation = String(repeating: "5", count: 32)
        try openCard("Grace", id: friend, in: app)
        let messages = app.buttons["achievements.friendCard.messages"].firstMatch
        reveal(messages, in: app)
        try XCTUnwrap(messages.isHittable ? messages : nil, "Missing Friend Card Messages action").tap()
        let start = app.alerts["Start a conversation with Grace?"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), app.debugDescription)
        start.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.directRequests.isEmpty)
        messages.tap()
        start.buttons["Start Conversation"].tap()
        let opening = app.buttons["achievements.messages.openHistory"].firstMatch
        XCTAssertTrue(opening.waitForExistence(timeout: 8), app.debugDescription)
        let created = try await receipt(at: root)
        XCTAssertEqual(created.directRequests, ["GET /Plugins/AchievementBadges/users/viewer/messages/" + friend + "?limit=1"])
        XCTAssertTrue(created.threadReads.allSatisfy { $0 == "GET /Plugins/AchievementBadges/users/viewer/conversations/" + conversation })
        XCTAssertTrue(created.historyLimits.isEmpty)
        try openHistory(in: app)
        XCTAssertTrue(app.staticTexts["No messages yet."].waitForExistence(timeout: 8), app.debugDescription)
        let composer = app.descendants(matching: .any).matching(identifier: "achievements.messages.composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8), app.debugDescription)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.directRequests, created.directRequests)
        assertHistoryReads(verified.historyLimits, includes: [200])
        XCTAssertTrue(verified.messagePosts.isEmpty)
        XCTAssertTrue(verified.messageReads.isEmpty)
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testBlocksOnlyTheSelectedDirectParticipantAfterCheckingTheLostReceipt() async throws {
        let root = try fixture("DIRECTBLOCK")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let group = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        let direct = app.buttons["achievements.messages.thread." + String(repeating: "1", count: 32)].firstMatch
        try XCTUnwrap(group.waitForExistence(timeout: 8) ? group : nil, "Missing group fixture").tap()
        try openHistory(in: app)
        let options = app.buttons["achievements.messages.historyActions"].firstMatch
        try XCTUnwrap(options.waitForExistence(timeout: 8) ? options : nil, "Missing group History actions").tap()
        let block = app.buttons["achievements.messages.blockDirectParticipant"].firstMatch
        XCTAssertFalse(block.exists)
        app.buttons["Clear Conversation"].firstMatch.tap()
        app.alerts["Clear Conversation?"].buttons["Cancel"].tap()
        back("Film Club", in: app)
        back("Messages", in: app)
        try XCTUnwrap(direct.waitForExistence(timeout: 8) ? direct : nil, "Missing direct chat fixture").tap()
        try openHistory(in: app)
        XCTAssertTrue(app.staticTexts["Bring popcorn"].waitForExistence(timeout: 8))

        options.tap()
        try XCTUnwrap(block.waitForExistence(timeout: 8) ? block : nil, "Missing direct chat Block action").tap()
        let confirmation = app.alerts["Block Grace?"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(confirmation.staticTexts["Neither of you can send the other a direct message. Shared group chats stay open."].exists)
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.blockWrites.isEmpty)
        XCTAssertTrue(app.navigationBars["History"].exists)

        options.tap()
        block.tap()
        confirmation.buttons["Block"].tap()
        let check = app.buttons["achievements.messages.checkDirectBlock"].firstMatch
        try XCTUnwrap(check.waitForExistence(timeout: 8) ? check : nil, "Unverified block must keep the selected History open").tap()
        XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(direct.exists)
        XCTAssertFalse(app.staticTexts["Bring popcorn"].exists)
        XCTAssertTrue(app.staticTexts["Blocked account"].firstMatch.exists)
        XCTAssertTrue(group.exists)
        let verified = try await receipt(at: root)
        let target = String(repeating: "d", count: 32)
        XCTAssertEqual(verified.blockWrites, ["POST /Plugins/AchievementBadges/users/viewer/block/\(target)"])
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.messagePosts.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testSendsOneTextAndRetainsTheDraftWhenDeliveryIsUnconfirmed() async throws {
        let root = try fixture("SENDING")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let direct = app.buttons["achievements.messages.thread." + String(repeating: "1", count: 32)].firstMatch
        XCTAssertTrue(direct.waitForExistence(timeout: 8), app.debugDescription)
        direct.tap()
        try openHistory(in: app)
        let field = app.descendants(matching: .any).matching(identifier: "achievements.messages.composer").firstMatch
        let send = app.buttons["achievements.messages.send"].firstMatch
        try XCTUnwrap(field.waitForExistence(timeout: 8) ? field : nil, "Missing message composer").tap()
        field.typeText("Synthetic hello")
        XCTAssertTrue(send.isHittable)
        send.tap()
        let sentRow = app.staticTexts["Synthetic hello"].firstMatch
        XCTAssertTrue(sentRow.waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = try await receipt(at: root)
        XCTAssertEqual(confirmed.messagePosts, ["Synthetic hello"])
        assertHistoryReads(confirmed.historyLimits, includes: [200])
        back("Grace", in: app)
        XCTAssertTrue(app.staticTexts["You: Synthetic hello"].waitForExistence(timeout: 8), app.debugDescription)
        try openHistory(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Uncertain message")
        send.tap()
        XCTAssertTrue(app.staticTexts["Delivery Unconfirmed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(field.value as? String, "Uncertain message")
        send.tap()
        let confirmation = app.alerts["Send this message again?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        confirmation.buttons["Cancel"].tap()
        let finished = try await receipt(at: root)
        XCTAssertEqual(finished.messagePosts, ["Synthetic hello", "Uncertain message"])
        assertHistoryReads(finished.historyLimits, includes: [200, 200])
        XCTAssertTrue(finished.messageReads.isEmpty)
        XCTAssertTrue(finished.genericUserReads.isEmpty)
        XCTAssertTrue(finished.writes.isEmpty)
    }

    func testConversationHistoryRequiresConfirmationMasksSendersAndLoadsEarlierMessages() async throws {
        let root = try fixture("HISTORY")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let group = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8), app.debugDescription)
        group.tap()
        XCTAssertTrue(app.navigationBars["Film Club"].waitForExistence(timeout: 8))
        let unread = row("achievements.messages.unread", in: app)
        XCTAssertTrue(unread.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(unread.label.contains("4"))
        let open = app.buttons["achievements.messages.openHistory"].firstMatch
        reveal(open, in: app)
        try XCTUnwrap(open.isHittable ? open : nil, "Missing Open History and Mark as Read control").tap()
        let confirmation = app.alerts["Open history and mark as read?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 6))
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertTrue(cancelled.historyLimits.isEmpty)
        XCTAssertTrue(cancelled.messageReads.isEmpty)
        open.tap()
        confirmation.buttons["Open History"].tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 8))
        let latest = app.staticTexts["Visible recent fixture message"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Blocked account"].exists)
        XCTAssertTrue(app.staticTexts["Unknown participant"].exists)
        XCTAssertFalse(app.staticTexts["Blocked fixture body"].exists)
        XCTAssertFalse(app.staticTexts["Hidden fixture body"].exists)
        XCTAssertFalse(app.staticTexts["Untrusted sender name"].exists)
        let earlier = app.buttons["achievements.messages.loadEarlier"].firstMatch
        XCTAssertTrue(earlier.isHittable, app.debugDescription)
        earlier.tap()
        XCTAssertTrue(earlier.waitForNonExistence(timeout: 8))
        let oldest = app.staticTexts["Earlier fixture message"].firstMatch
        reveal(oldest, in: app, upwards: false)
        XCTAssertTrue(oldest.exists, app.debugDescription)
        back("Film Club", in: app)
        XCTAssertTrue(unread.waitForExistence(timeout: 8))
        XCTAssertTrue(unread.label.contains("1"), app.debugDescription)
        let completed = try await receipt(at: root)
        assertHistoryReads(completed.historyLimits, includes: [200, 300])
        XCTAssertGreaterThanOrEqual(completed.inboxReads.count, 3)
        XCTAssertTrue(completed.messageReads.isEmpty)
        XCTAssertTrue(completed.genericUserReads.isEmpty)
        XCTAssertTrue(completed.writes.isEmpty)
    }

    // Translates the inbox preview and unread behavior from Flutter's chats
    // screen while the native thread destination reads metadata only.
    func testFriendsInboxShowsScopedPreviewsAndReadOnlyThreadDetails() async throws {
        let root = try fixture("INBOX")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let grace = app.buttons["achievements.messages.thread." + String(repeating: "1", count: 32)].firstMatch
        XCTAssertTrue(grace.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Grace"].exists)
        XCTAssertTrue(app.staticTexts["Bring popcorn"].exists)
        XCTAssertTrue(app.staticTexts["Film Club"].exists)
        XCTAssertTrue(app.staticTexts["You: Photo"].exists)
        XCTAssertTrue(app.staticTexts["Blocked account"].exists)
        XCTAssertTrue(app.staticTexts["Unknown participant"].exists)
        for forbidden in ["Untrusted Grace Name", "Hidden Identity", "Blocked Identity", "Hidden preview", "Blocked preview"] {
            XCTAssertFalse(app.staticTexts[forbidden].exists)
        }
        XCTAssertFalse(app.debugDescription.contains(String(repeating: "8", count: 32)))
        grace.tap()
        XCTAssertTrue(app.navigationBars["Grace"].waitForExistence(timeout: 8), app.debugDescription)
        let unread = row("achievements.messages.unread", in: app)
        XCTAssertTrue(unread.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(unread.label.contains("2"))
        XCTAssertTrue(app.staticTexts["Bring popcorn"].exists)
        let reads = try await receipt(at: root)
        XCTAssertEqual(reads.inboxReads, ["GET /Plugins/AchievementBadges/users/viewer/messages/threads"])
        XCTAssertEqual(reads.threadReads, ["GET /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "1", count: 32)])
        XCTAssertTrue(reads.messageReads.isEmpty)
        XCTAssertTrue(reads.writes.isEmpty)
        XCTAssertTrue(reads.genericUserReads.isEmpty)
    }

    func testReopeningThreadCannotShowHeldMetadataFromEarlierSelection() async throws {
        let root = try fixture("INBOXHELD")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openInbox(in: app)
        let group = app.buttons["achievements.messages.thread." + String(repeating: "2", count: 32)].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8), app.debugDescription)
        group.tap()
        XCTAssertTrue(app.navigationBars["Film Club"].waitForExistence(timeout: 8), app.debugDescription)
        let groupPath = "GET /Plugins/AchievementBadges/users/viewer/conversations/" + String(repeating: "2", count: 32)
        _ = try await waitForThread(at: root) { $0.threadReads.contains(groupPath) }
        back("Messages", in: app)
        let direct = app.buttons["achievements.messages.thread." + String(repeating: "1", count: 32)].firstMatch
        XCTAssertTrue(direct.waitForExistence(timeout: 8), app.debugDescription)
        direct.tap()
        XCTAssertTrue(app.navigationBars["Grace"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(row("achievements.messages.unread", in: app).waitForExistence(timeout: 8), app.debugDescription)
        _ = try await URLSession.shared.data(from: root.appending(path: "fixture/release-thread"))
        let reads = try await waitForThread(at: root) { $0.threadFinished }
        XCTAssertFalse(app.staticTexts["Late thread"].exists)
        XCTAssertTrue(app.navigationBars["Grace"].exists)
        XCTAssertEqual(reads.threadReads.count, 2)
        XCTAssertTrue(reads.messageReads.isEmpty)
        XCTAssertTrue(reads.writes.isEmpty)
    }

    // Flutter's friend card confirms blocking. Its privacy page can then
    // reverse it without exposing blocked users omitted by the plugin directory.
    func testFriendCardBlocksAndPrivacyUnblocksWithoutRevealingHiddenAccounts() async throws {
        let root = try fixture("BLOCKING")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        let graceID = String(repeating: "d", count: 32)
        let hiddenID = String(repeating: "8", count: 32)
        let prefix = "/Plugins/AchievementBadges/users/viewer/block/"
        try openCard("Grace", id: graceID, in: app)
        let block = app.buttons["achievements.friendCard.block"].firstMatch
        reveal(block, in: app)
        try XCTUnwrap(block.isHittable ? block : nil, "Missing Block control").tap()
        let blockPrompt = app.alerts["Block Grace?"]
        XCTAssertTrue(blockPrompt.waitForExistence(timeout: 6))
        blockPrompt.buttons["Cancel"].tap()
        let cancelledBlock = try await receipt(at: root)
        XCTAssertTrue(cancelledBlock.blockWrites.isEmpty)
        block.tap()
        blockPrompt.buttons["Block"].tap()
        XCTAssertTrue(app.buttons["achievements.friendCard.unblock"].waitForExistence(timeout: 8))
        back("Friends", in: app)
        XCTAssertTrue(app.buttons["achievements.friends.card." + graceID].exists)
        try openPrivacy(in: app)
        let blocked = app.buttons["achievements.friends.blocked"].firstMatch
        reveal(blocked, in: app)
        try XCTUnwrap(blocked.isHittable ? blocked : nil, "Missing Blocked Users destination").tap()
        XCTAssertTrue(app.navigationBars["Blocked users"].waitForExistence(timeout: 8), app.debugDescription)
        let grace = unblockRow("Grace", in: app)
        let hidden = unblockRow("Blocked account", in: app)
        XCTAssertTrue(grace.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hidden.exists)
        XCTAssertFalse(app.staticTexts["Hidden Profile"].exists)
        XCTAssertFalse(app.debugDescription.contains(hiddenID))
        grace.tap()
        let gracePrompt = app.alerts["Unblock Grace?"]
        XCTAssertTrue(gracePrompt.waitForExistence(timeout: 6))
        gracePrompt.buttons["Cancel"].tap()
        let cancelledUnblock = try await receipt(at: root)
        XCTAssertEqual(cancelledUnblock.blockWrites, ["POST " + prefix + graceID])
        grace.tap()
        gracePrompt.buttons["Unblock"].tap()
        XCTAssertTrue(grace.waitForNonExistence(timeout: 8))
        XCTAssertTrue(hidden.exists)
        hidden.tap()
        let hiddenPrompt = app.alerts["Unblock this account?"]
        XCTAssertTrue(hiddenPrompt.waitForExistence(timeout: 6))
        XCTAssertFalse(hiddenPrompt.debugDescription.contains(hiddenID))
        hiddenPrompt.buttons["Unblock"].tap()
        XCTAssertTrue(app.staticTexts["No Blocked Users"].waitForExistence(timeout: 8))

        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.blockWrites, ["POST " + prefix + graceID, "DELETE " + prefix + graceID, "DELETE " + prefix + hiddenID])
        XCTAssertTrue(verified.blockReads.allSatisfy { $0 == "GET /Plugins/AchievementBadges/users/viewer/blocked" })
        XCTAssertGreaterThanOrEqual(verified.blockReads.count, 8)
        XCTAssertTrue(verified.directoryReads.allSatisfy { $0 == "GET /Plugins/AchievementBadges/users/viewer/directory" })
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.privacyPosts.isEmpty)
        XCTAssertTrue(verified.friendRemovals.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    // The Flutter Friends privacy screen reads and edits the profile's
    // presence and viewing visibility rules independently.
    func testGlobalFriendsMessagesHonorsDeviceMuteOnTheExactStockMovieCover() async throws {
        struct StockTrace: Decodable {
            let event: [String]
            let starts: [String]
            let stops: [String]
            let serverWrites: [String]
            let socialWrites: [String]
            let inboxReads: Int
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_GLOBAL_FRIENDS_URL"], let root = URL(string: address),
              let user = environment["MOONFIN_GLOBAL_FRIENDS_USER"], let password = environment["MOONFIN_GLOBAL_FRIENDS_PASSWORD"],
              let library = environment["MOONFIN_GLOBAL_FRIENDS_LIBRARY"], let movie = environment["MOONFIN_GLOBAL_FRIENDS_MOVIE"],
              let key = environment["MOONFIN_GLOBAL_FRIENDS_CONTROL"] else {
            throw XCTSkip("Run the signed Jellyfin and Achievement Badges foreground fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome","YES","-startupAccountBehavior","chooseEveryTime",
                               "-showServerMessagesButton","NO","-receiveMediaServerRemoteControl","NO"]
        app.launch()
        defer { app.terminate() }

        func control(_ path: String, phase: String? = nil) async throws -> Data {
            var route = URLComponents(url: root.appending(path: "foreground-fixture/" + path), resolvingAgainstBaseURL: false)!
            if let phase { route.queryItems = [.init(name: "phase", value: phase)] }
            var request = URLRequest(url: try XCTUnwrap(route.url))
            request.httpMethod = phase == nil ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data,response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func waitFor(_ matches: (StockTrace) -> Bool) async throws -> StockTrace {
            var value = try JSONDecoder().decode(StockTrace.self, from: await control("state"))
            for _ in 0..<170 {
                if matches(value) { return value }
                try await Task.sleep(for: .milliseconds(250))
                value = try JSONDecoder().decode(StockTrace.self, from: await control("state"))
            }
            XCTFail("The fixture did not see the requested scoped transition.")
            return value
        }
        let banner = app.descendants(matching: .any)["achievements.messages.incoming"].firstMatch
        func expectBanner(_ text: String) {
            XCTAssertTrue(banner.waitForExistence(timeout: 38), app.debugDescription)
            XCTAssertTrue(banner.staticTexts[text].exists, banner.debugDescription)
            app.buttons["achievements.messages.incoming.dismiss"].firstMatch.tap()
            XCTAssertTrue(banner.waitForNonExistence(timeout: 6))
        }
        func tab(_ label: String) {
            let tabs = app.tabBars.buttons
            let collapsed = tabs.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            if collapsed.exists { collapsed.tap() }
            let target = tabs[label].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            target.tap()
        }
        func openMovie() {
            tab("Libraries")
            let view = app.buttons["catalog.library." + library].firstMatch
            reveal(view, in: app)
            view.tap()
            let catalogMovie = app.buttons["catalog.item." + movie].firstMatch
            XCTAssertTrue(catalogMovie.waitForExistence(timeout: 12), app.debugDescription)
            catalogMovie.tap()
            let play = app.buttons["detail.play"].firstMatch
            XCTAssertTrue(play.waitForExistence(timeout: 12), app.debugDescription)
            play.tap()
            let surface = app.descendants(matching: .any)["playback-screen"].firstMatch
            XCTAssertTrue(surface.waitForExistence(timeout: 14), app.debugDescription)
        }
        func closeMovie() {
            let controls = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["Close Button", "playback-close"]))
            for _ in 0..<3 {
                if let visible = controls.allElementsBoundByIndex.first(where: \.isHittable) {
                    visible.tap()
                    break
                }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.40)).tap()
            }
            XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 10), app.debugDescription)
        }
        for (field,value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                              (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"].firstMatch
        reveal(signIn, in: app)
        signIn.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 16), app.debugDescription)
        let skip = app.sheets["Save Password?"].buttons["Not Now"].firstMatch
        if skip.waitForExistence(timeout: 3) {
            skip.tap()
            if !skip.waitForNonExistence(timeout: 2) { skip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            XCTAssertTrue(skip.waitForNonExistence(timeout: 5))
        }

        _ = try await waitFor { $0.event.contains("threads:baseline") }
        XCTAssertFalse(banner.exists)
        _ = try await control("phase", phase: "home")
        expectBanner("New message while browsing")
        openMovie()
        _ = try await waitFor { $0.starts == [movie] }
        _ = try await control("phase", phase: "muted")
        _ = try await waitFor { $0.event.contains("threads:muted") }
        XCTAssertFalse(banner.exists)
        closeMovie()
        _ = try await waitFor { $0.stops == [movie] }
        XCTAssertFalse(banner.exists)
        app.navigationBars["Details"].buttons["BackButton"].firstMatch.tap()
        app.navigationBars["Foreground Movies"].buttons["BackButton"].firstMatch.tap()

        tab("Settings")
        let achievements = app.buttons["settings.achievements"].firstMatch
        reveal(achievements, in: app)
        achievements.tap()
        try openFriends(in: app)
        try openPrivacy(in: app)
        let mute = app.switches["achievements.friends.privacy.muteDuringPlayback"].firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(mute.value as? String, "1")
        await changePrivacySwitch(mute, to: "0", in: app)
        openMovie()
        _ = try await waitFor { $0.starts == [movie, movie] }
        _ = try await control("phase", phase: "unmuted")
        expectBanner("New message on the Movie player")
        closeMovie()
        let final = try await waitFor { $0.stops == [movie, movie] }
        XCTAssertEqual(final.starts, [movie, movie])
        XCTAssertTrue(final.socialWrites.isEmpty)
        XCTAssertTrue(final.serverWrites.isEmpty)

        let previousReads = final.inboxReads
        XCUIDevice.shared.press(.home)
        _ = try await control("phase", phase: "background")
        try await Task.sleep(for: .seconds(32))
        let background = try JSONDecoder().decode(StockTrace.self, from: await control("state"))
        XCTAssertEqual(background.inboxReads, previousReads)
        app.activate()
        _ = try await waitFor { $0.event.contains("threads:background") }
        XCTAssertFalse(banner.exists)
    }

    func testForegroundBannerOpensExactConversationWithoutReadingHistoryAndRefusesLostVisibility() async throws {
        struct Trace: Decodable {
            let notificationTrace: [String]
            let threadReads: [String]
            let messageReads: [String]
            let historyLimits: [Int]
            let messagePosts: [String]
            let privacyPosts: [String]
            let blockWrites: [String]
            let writes: [String]
        }

        let root = try fixture("BANNEROPEN")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        defer { app.terminate() }
        let banner = app.descendants(matching: .any)["achievements.messages.incoming"].firstMatch
        let open = app.buttons["achievements.messages.incoming.open"].firstMatch
        let dismiss = app.buttons["achievements.messages.incoming.dismiss"].firstMatch
        let close = app.buttons["achievements.messages.bannerClose"].firstMatch
        let history = app.buttons["achievements.messages.openHistory"].firstMatch

        func trace() async throws -> Trace {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            return try JSONDecoder().decode(Trace.self, from: data)
        }

        func awaitTrace(_ expected: String) async throws {
            let deadline = ContinuousClock.now + .seconds(42)
            while ContinuousClock.now < deadline {
                if try await trace().notificationTrace.contains(expected) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("The companion fixture did not record \(expected).")
        }

        func control(_ route: String, _ name: String, _ value: String) async throws {
            var parts = URLComponents(url: root.appending(path: "fixture/" + route), resolvingAgainstBaseURL: false)!
            parts.queryItems = [URLQueryItem(name: name, value: value)]
            var request = URLRequest(url: try XCTUnwrap(parts.url))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func show(_ phase: String, preview: String) async throws {
            try await control("notification-phase", "phase", phase)
            XCTAssertTrue(banner.waitForExistence(timeout: 40), app.debugDescription)
            XCTAssertTrue(banner.staticTexts[preview].exists, banner.debugDescription)
            XCTAssertTrue(open.exists)
        }

        func expectExactDetails(_ name: String, preview: String) {
            XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts[preview].exists, app.debugDescription)
            XCTAssertTrue(history.exists, "Opening the banner must keep marking history read deliberate.")
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
            XCTAssertTrue(app.navigationBars["Friends"].exists, app.debugDescription)
        }

        try openFriends(in: app)
        try await awaitTrace("threads:baseline")
        XCTAssertFalse(banner.exists)

        try await show("fresh", preview: "Verified incoming fixture message")
        open.tap()
        expectExactDetails("Grace", preview: "Verified incoming fixture message")

        try await show("banner-group", preview: "Group fixture message")
        open.tap()
        expectExactDetails("Film Club", preview: "Group fixture message")

        try await show("banner-dismiss", preview: "Dismiss fixture message")
        dismiss.tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 6))
        XCTAssertFalse(close.exists)

        try await show("banner-refuse", preview: "Held permission fixture message")
        try await control("notification-open-block", "action", "arm")
        open.tap()
        try await awaitTrace("open-block:held")
        XCTAssertFalse(close.exists, "No conversation can open while its fresh visibility is unresolved.")
        try await control("notification-open-block", "action", "release")
        try await awaitTrace("open-block:released")
        XCTAssertTrue(app.navigationBars["Friends"].exists)
        XCTAssertFalse(close.waitForExistence(timeout: 5), app.debugDescription)

        let observed = try await trace()
        XCTAssertEqual(observed.threadReads.map { String($0.suffix(32)) },
                       [String(repeating: "1", count: 32), String(repeating: "2", count: 32)])
        XCTAssertTrue(observed.messageReads.isEmpty)
        XCTAssertTrue(observed.historyLimits.isEmpty)
        XCTAssertTrue(observed.messagePosts.isEmpty)
        XCTAssertTrue(observed.privacyPosts.isEmpty)
        XCTAssertTrue(observed.blockWrites.isEmpty)
        XCTAssertTrue(observed.writes.isEmpty)
    }

    func testForegroundMessagesUsesOwnedNotificationSettingAndFreshVisibleAnnouncements() async throws {
        struct NotificationTrace: Decodable {
            let notificationTrace: [String]
            let notificationPreferences: Preferences
            let privacyPosts: [String]
            let messagePosts: [String]
            let writes: [String]

            struct Preferences: Decodable {
                let MessageNotifications: Bool
                let HideFromLeaderboard: Bool
                let Language: String
            }
        }
        let root = try fixture("NOTIFICATIONS")
        continueAfterFailure = false
        let app = openAchievements(at: root.absoluteString)
        defer { app.terminate() }
        let banner = app.descendants(matching: .any)["achievements.messages.incoming"].firstMatch
        let closeBanner = app.buttons["achievements.messages.incoming.dismiss"].firstMatch
        let direct = app.buttons["achievements.messages.thread." + String(repeating: "1", count: 32)].firstMatch

        func trace() async throws -> NotificationTrace {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            return try JSONDecoder().decode(NotificationTrace.self, from: data)
        }
        func awaitTrace(_ expected: String, count: Int = 1) async throws {
            for _ in 0..<168 {
                if try await trace().notificationTrace.filter({ $0 == expected }).count >= count { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("The fixture did not see \(expected).")
        }
        func usePhase(_ phase: String) async throws {
            var parts = URLComponents(url: root.appending(path: "fixture/notification-phase"), resolvingAgainstBaseURL: false)!
            parts.queryItems = [URLQueryItem(name: "phase", value: phase)]
            var request = URLRequest(url: try XCTUnwrap(parts.url))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        func expectAnnouncement(_ preview: String) {
            XCTAssertTrue(banner.waitForExistence(timeout: 40), app.debugDescription)
            XCTAssertTrue(banner.staticTexts[preview].exists, banner.debugDescription)
            XCTAssertTrue(banner.staticTexts["Grace"].exists, banner.debugDescription)
            closeBanner.tap()
            XCTAssertTrue(banner.waitForNonExistence(timeout: 5))
        }

        try openFriends(in: app)
        try openPrivacy(in: app)
        let notifications = privacySwitch("MessageNotifications", in: app)
        XCTAssertTrue(notifications.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(notifications.value as? String, "1")
        back("Friends", in: app)
        try openInbox(in: app)
        XCTAssertTrue(direct.waitForExistence(timeout: 8), app.debugDescription)
        try await awaitTrace("threads:baseline", count: 2)
        XCTAssertFalse(banner.exists)
        try await usePhase("fresh")
        expectAnnouncement("Verified incoming fixture message")
        try await usePhase("ignored")
        try await awaitTrace("threads:ignored")
        XCTAssertFalse(banner.exists)
        reveal(direct, in: app)
        direct.tap()
        XCTAssertTrue(app.navigationBars["Grace"].waitForExistence(timeout: 8), app.debugDescription)
        try await usePhase("open")
        try await awaitTrace("threads:open")
        XCTAssertFalse(banner.exists)
        back("Messages", in: app)
        try await awaitTrace("threads:open", count: 2)
        XCTAssertFalse(banner.exists)

        back("Friends", in: app)
        try openPrivacy(in: app)
        await changePrivacySwitch(notifications, to: "0", in: app)
        try await usePhase("muted")
        back("Friends", in: app)
        try openInbox(in: app)
        XCTAssertTrue(direct.waitForExistence(timeout: 8), app.debugDescription)
        try await awaitTrace("threads:muted")
        XCTAssertFalse(banner.exists)
        back("Friends", in: app)
        try openPrivacy(in: app)
        await changePrivacySwitch(notifications, to: "1", in: app)
        back("Friends", in: app)
        try openInbox(in: app)
        XCTAssertTrue(direct.waitForExistence(timeout: 8), app.debugDescription)
        try await awaitTrace("threads:muted", count: 3)
        XCTAssertFalse(banner.exists)
        try await usePhase("resumed")
        expectAnnouncement("Re-enabled incoming fixture message")
        back("Friends", in: app)
        back("Achievements", in: app)
        back("Settings", in: app)
        let switcher = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<8 where !switcher.isHittable { app.swipeDown() }
        XCTAssertTrue(switcher.isHittable, app.debugDescription)
        switcher.tap()
        for (field, value) in [(app.textFields["login.address"], root.absoluteString), (app.textFields["login.username"], "peer")] {
            reveal(field, in: app)
            if field.value as? String != value {
                field.tap()
                field.typeText(value)
            }
        }
        let signIn = app.buttons["login.signIn"].firstMatch
        reveal(signIn, in: app)
        signIn.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        try await awaitTrace("login:peer")
        XCTAssertFalse(banner.exists)

        let observed = try await trace()
        XCTAssertEqual(observed.privacyPosts, ["MessageNotifications", "MessageNotifications"])
        XCTAssertTrue(observed.notificationPreferences.MessageNotifications)
        XCTAssertTrue(observed.notificationPreferences.HideFromLeaderboard)
        XCTAssertEqual(observed.notificationPreferences.Language, "en")
        XCTAssertFalse(observed.notificationTrace.contains { $0.hasPrefix("unexpected-peer-social-read:") })
        XCTAssertTrue(observed.messagePosts.isEmpty)
        XCTAssertTrue(observed.writes.isEmpty)
    }

    // Existing visibility flags use the same fresh one-field write contract.
    func testFriendsPrivacySavesOnlySelectedFlagsAndReadsBackAfterEachEdit() async throws {
        let root = try fixture("PRIVACY")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openPrivacy(in: app)
        let offline = privacySwitch("AppearOffline", in: app)
        let nowPlaying = privacySwitch("HideNowPlaying", in: app)
        let lastWatched = privacySwitch("HideLastWatched", in: app)
        XCTAssertTrue(offline.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(offline.value as? String, "0")
        XCTAssertEqual(nowPlaying.value as? String, "0")
        XCTAssertEqual(lastWatched.value as? String, "1")
        let opened = try await receipt(at: root)
        XCTAssertTrue((1...2).contains(opened.privacyReads.count))
        XCTAssertTrue(opened.privacyReads.allSatisfy { $0 == "GET /Plugins/AchievementBadges/users/viewer/preferences" })
        XCTAssertTrue(opened.privacyPosts.isEmpty)

        await changePrivacySwitch(offline, to: "1", in: app)
        XCTAssertEqual(nowPlaying.value as? String, "0")
        XCTAssertEqual(lastWatched.value as? String, "1")
        await changePrivacySwitch(nowPlaying, to: "1", in: app)
        XCTAssertEqual(lastWatched.value as? String, "1")
        await changePrivacySwitch(lastWatched, to: "0", in: app)
        back("Friends", in: app)
        try openPrivacy(in: app)
        XCTAssertTrue(offline.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(offline.value as? String, "1")
        XCTAssertEqual(nowPlaying.value as? String, "1")
        XCTAssertEqual(lastWatched.value as? String, "0")

        let saved = try await receipt(at: root)
        XCTAssertEqual(saved.privacyPosts, ["AppearOffline", "HideNowPlaying", "HideLastWatched"])
        XCTAssertGreaterThanOrEqual(saved.privacyReads.count, 7)
        XCTAssertTrue(saved.privacyReads.allSatisfy { $0 == "GET /Plugins/AchievementBadges/users/viewer/preferences" })
        XCTAssertTrue(saved.friendRemovals.isEmpty)
        XCTAssertTrue(saved.friendSends.isEmpty)
        XCTAssertTrue(saved.friendAccepts.isEmpty)
        XCTAssertTrue(saved.writes.isEmpty)
    }

    func testMissingFriendsPrivacyRouteNeverOffersDefaultTogglesOrWrites() async throws {
        let root = try fixture("PRIVACY404")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openPrivacy(in: app)
        XCTAssertTrue(app.staticTexts["Friends Privacy Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(privacySwitch("AppearOffline", in: app).exists)
        XCTAssertFalse(privacySwitch("HideNowPlaying", in: app).exists)
        XCTAssertFalse(privacySwitch("HideLastWatched", in: app).exists)
        let result = try await receipt(at: root)
        XCTAssertTrue((1...2).contains(result.privacyReads.count))
        XCTAssertTrue(result.privacyReads.allSatisfy { $0 == "GET /Plugins/AchievementBadges/users/viewer/preferences" })
        XCTAssertTrue(result.privacyPosts.isEmpty)
        XCTAssertTrue(result.writes.isEmpty)
    }

    // Flutter's Requests screen declines incoming and cancels outgoing;
    // the Friend Card removes an accepted friend with the same plugin route.
    func testConfirmsDeclineCancelAndRemoveAgainstExactRelationships() async throws {
        let root = try fixture("MANAGE")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        let prefix = "DELETE /Plugins/AchievementBadges/users/viewer/friends/"
        let declineID = String(repeating: "e", count: 32)
        let cancelID = String(repeating: "f", count: 32)
        let removeID = String(repeating: "d", count: 32)
        let decline = app.buttons["achievements.friends.decline." + declineID].firstMatch
        reveal(decline, in: app)
        try XCTUnwrap(decline.isHittable ? decline : nil, "Missing Decline action").tap()
        let declined = app.alerts["Decline friend request?"]
        XCTAssertTrue(declined.waitForExistence(timeout: 5))
        declined.buttons["Cancel"].tap()
        let before = try await receipt(at: root)
        XCTAssertTrue(before.friendRemovals.isEmpty)
        decline.tap()
        declined.buttons["Decline"].tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 8), app.debugDescription)

        let cancel = app.buttons["achievements.friends.cancel." + cancelID].firstMatch
        reveal(cancel, in: app)
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        let cancelled = app.alerts["Cancel friend request?"]
        XCTAssertTrue(cancelled.waitForExistence(timeout: 5))
        cancelled.buttons["Cancel"].tap()
        let declinedState = try await receipt(at: root)
        XCTAssertEqual(declinedState.friendRemovals, [prefix + declineID])
        cancel.tap()
        cancelled.buttons["Cancel request"].tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No friend requests."].exists)

        try openCard("Grace", id: removeID, in: app)
        let remove = app.buttons["achievements.friendCard.remove"].firstMatch
        reveal(remove, in: app)
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        let removed = app.alerts["Remove friend?"]
        XCTAssertTrue(removed.waitForExistence(timeout: 5))
        removed.buttons["Cancel"].tap()
        let cancelledState = try await receipt(at: root)
        XCTAssertEqual(cancelledState.friendRemovals, [prefix + declineID, prefix + cancelID])
        remove.tap()
        removed.buttons["Remove friend"].tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["achievements.friends.card." + removeID].exists)
        XCTAssertTrue(app.buttons["achievements.friends.card." + String(repeating: "a", count: 32)].exists)

        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.friendRemovals, [prefix + declineID, prefix + cancelID, prefix + removeID])
        XCTAssertGreaterThanOrEqual(verified.friendReads.count, 7)
        XCTAssertTrue(verified.friendAccepts.isEmpty)
        XCTAssertTrue(verified.friendSends.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    // Translates the public part of the Flutter Friend Card detail test.
    func testFriendCardShowsPublicAchievementsAndOpensDisclosedMedia() async throws {
        let root = try fixture("CARDS")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openCard("Grace", id: String(repeating: "d", count: 32), in: app)
        XCTAssertTrue(app.staticTexts["Cinephile"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["40 of 200 badges"].exists)
        let completion = row("achievements.friendCard.completion", in: app)
        reveal(completion, in: app)
        XCTAssertTrue(completion.label.contains("20.0%"), completion.debugDescription)
        let score = row("achievements.friendCard.score", in: app)
        reveal(score, in: app)
        XCTAssertTrue(score.label.contains("900"), app.debugDescription)
        XCTAssertTrue(row("achievements.friendCard.bestStreak", in: app).label.contains("14"))
        let badge = app.staticTexts["Opening Night"].firstMatch
        reveal(badge, in: app)
        XCTAssertTrue(badge.exists)
        XCTAssertTrue(app.staticTexts["Award Season"].exists)
        let watching = app.buttons["achievements.friendCard.openMedia"].firstMatch
        reveal(watching, in: app, upwards: false)
        XCTAssertTrue(watching.label.contains("Open Severance · Pilot"))
        watching.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Pilot"].firstMatch.exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.cardReads,
                       ["GET /Plugins/AchievementBadges/profiles/" + String(repeating: "d", count: 32) + "/summary"])
        XCTAssertFalse(verified.cardMediaReads.isEmpty)
        XCTAssertTrue(verified.cardMediaReads.allSatisfy { $0 == "/Users/viewer/Items/" + String(repeating: "7", count: 32) })
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.directoryReads.isEmpty)
        XCTAssertTrue(verified.friendSends.isEmpty)
        XCTAssertTrue(verified.friendAccepts.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    func testFriendCardTreatsPrivateAndAbsentAlikeAndIgnoresSlowSelection() async throws {
        let root = try fixture("CARDS_HELD")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openCard("Delayed Friend", id: String(repeating: "6", count: 32), in: app)
        let slow = "GET /Plugins/AchievementBadges/profiles/" + String(repeating: "6", count: 32) + "/summary"
        _ = try await waitForCardRead(slow, at: root)
        back("Friends", in: app)
        try openCard("Ada", id: String(repeating: "a", count: 32), in: app)
        let unavailable = app.staticTexts["Profile Unavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8))
        let (ignored, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-card"))
        XCTAssertFalse(ignored.isEmpty)
        _ = try await waitForCardRead(slow, at: root, finished: true)
        XCTAssertTrue(unavailable.exists)
        XCTAssertFalse(app.staticTexts["Late Profile"].exists)
        XCTAssertFalse(app.buttons["achievements.friendCard.openMedia"].exists)
        back("Friends", in: app)
        try openCard("Private Friend", id: String(repeating: "c", count: 32), in: app)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Cinephile"].exists)
        let verified = try await receipt(at: root)
        XCTAssertEqual(verified.cardReads, [slow,
                    "GET /Plugins/AchievementBadges/profiles/" + String(repeating: "a", count: 32) + "/summary",
                    "GET /Plugins/AchievementBadges/profiles/" + String(repeating: "c", count: 32) + "/summary"])
        XCTAssertTrue(verified.genericUserReads.isEmpty)
        XCTAssertTrue(verified.cardMediaReads.isEmpty)
        XCTAssertTrue(verified.writes.isEmpty)
    }

    // test/ui/screens/settings/friends_panel_test.dart searches the plugin's
    // people directory, filters existing relationships, and sends to Barbara.
    func testDirectoryFiltersPeopleAndConfirmsOneExactFriendRequest() async throws {
        let root = try fixture("DIRECTORY")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openDirectory(in: app)
        let candidate = app.buttons["achievements.friends.candidate." + String(repeating: "b", count: 32)].firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 8), app.debugDescription)
        for name in ["Fixture Viewer", "Grace", "Ada", "Margaret", "Katherine", "Hidden Profile"] {
            XCTAssertFalse(app.staticTexts[name].exists)
        }
        let query = app.searchFields.firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 8), app.debugDescription)
        query.tap()
        query.typeText("zz")
        XCTAssertTrue(app.staticTexts["No one matches that name."].waitForExistence(timeout: 8))
        query.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "bar")
        XCTAssertTrue(candidate.waitForExistence(timeout: 8), app.debugDescription)
        candidate.tap()
        let confirmation = app.alerts["Send friend request?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        let cancelled = try await receipt(at: root)
        XCTAssertEqual(cancelled.directoryReads, ["GET /Plugins/AchievementBadges/users/viewer/directory"])
        XCTAssertTrue(cancelled.friendSends.isEmpty)
        candidate.tap()
        confirmation.buttons["Send Request"].tap()
        XCTAssertTrue(app.staticTexts["Request sent to Barbara"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(candidate.exists)
        let updated = try await receipt(at: root)
        XCTAssertEqual(updated.friendSends,
                       ["POST /Plugins/AchievementBadges/users/viewer/friends/" + String(repeating: "b", count: 32)])
        XCTAssertEqual(updated.directoryReads, Array(repeating: "GET /Plugins/AchievementBadges/users/viewer/directory", count: 2))
        XCTAssertTrue(updated.genericUserReads.isEmpty)
        XCTAssertTrue(updated.friendAccepts.isEmpty)
        XCTAssertTrue(updated.writes.isEmpty)
        let bar = app.navigationBars["Add friends"]
        XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        let namedBack = bar.buttons["Friends"].firstMatch
        if namedBack.isHittable { namedBack.tap() } else { bar.buttons["BackButton"].firstMatch.tap() }
        let pending = app.staticTexts["Barbara"].firstMatch
        reveal(pending, in: app)
        XCTAssertTrue(pending.exists)
    }

    func testMissingDirectoryNeverFallsBackToJellyfinUsers() async throws {
        let root = try fixture("DIRECTORY404")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        try openDirectory(in: app)
        XCTAssertTrue(app.staticTexts["People Search Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Hidden Profile"].exists)
        let result = try await receipt(at: root)
        XCTAssertEqual(result.directoryReads, ["GET /Plugins/AchievementBadges/users/viewer/directory"])
        XCTAssertTrue(result.genericUserReads.isEmpty)
        XCTAssertTrue(result.friendSends.isEmpty)
        XCTAssertTrue(result.writes.isEmpty)
    }

    // test/ui/widgets/bottom_nav/friends_hub_test.dart keeps the shortcut off
    // by default. The native opt-in exposes the shortcut in the Settings tab.
    func testSimpleModeHidesRequestsAndSettingsShortcutIsOptIn() async throws {
        let root = try fixture("SIMPLE")
        let app = openAchievements(at: root.absoluteString)
        try openFriends(in: app)
        XCTAssertTrue(row("achievements.friends.friend.grace", in: app).waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Waiting for you"].exists)
        XCTAssertFalse(app.staticTexts["Sent by you"].exists)
        XCTAssertFalse(app.buttons["achievements.friends.accept.margaret"].exists)
        XCTAssertFalse(app.buttons["achievements.friends.decline.margaret"].exists)
        XCTAssertFalse(app.buttons["achievements.friends.cancel.katherine"].exists)
        XCTAssertFalse(app.buttons["achievements.friends.add"].exists)
        back("Achievements", in: app)
        back("Settings", in: app)
        let shortcut = app.buttons["settings.friends"].firstMatch
        XCTAssertFalse(shortcut.exists)
        let achievements = app.buttons["settings.achievements"].firstMatch
        reveal(achievements, in: app)
        achievements.tap()
        try openFriends(in: app)
        let toggle = app.switches["achievements.friends.showShortcut"].firstMatch
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
        let control = toggle.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
        await fulfillment(of: [enabled], timeout: 5)
        back("Achievements", in: app)
        back("Settings", in: app)
        reveal(shortcut, in: app)
        XCTAssertTrue(shortcut.isHittable)
        shortcut.tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 8))
        let requests = try await receipt(at: root)
        XCTAssertTrue(requests.friendAccepts.isEmpty)
        XCTAssertTrue(requests.directoryReads.isEmpty)
        XCTAssertTrue(requests.friendSends.isEmpty)
        XCTAssertTrue(requests.writes.isEmpty)
    }

    func testRestrictedProfileNeverOffersFriendsOrRequestsTheSocialRoute() async throws {
        let root = try fixture("RESTRICTED")
        let app = openAchievements(at: root.absoluteString)
        let stats = app.buttons["achievements.stats"].firstMatch
        reveal(stats, in: app)
        XCTAssertTrue(stats.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["achievements.friends"].exists)
        back("Settings", in: app)
        XCTAssertFalse(app.buttons["settings.friends"].exists)
        let requests = try await receipt(at: root)
        XCTAssertTrue(requests.friendReads.isEmpty)
        XCTAssertTrue(requests.friendAccepts.isEmpty)
        XCTAssertTrue(requests.writes.isEmpty)
    }

    private func fixture(_ mode: String) throws -> URL {
        let key = "MOONFIN_ACHIEVEMENT_FRIENDS_\(mode)_FIXTURE_URL"
        guard let address = ProcessInfo.processInfo.environment[key], let root = URL(string: address),
              root.scheme == "http", root.host == "127.0.0.1" else {
            throw XCTSkip("Start the disposable Achievement Friends fixture and set \(key).")
        }
        return root
    }

    private func receipt(at root: URL) async throws -> Receipt {
        let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
        return try JSONDecoder().decode(Receipt.self, from: data)
    }

    private func openFriends(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        let link = app.buttons["achievements.friends"].firstMatch
        reveal(link, in: app)
        try XCTUnwrap(link.isHittable ? link : nil, "Missing Friends link", file: file, line: line).tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func openHistory(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        let history = app.buttons["achievements.messages.openHistory"].firstMatch
        reveal(history, in: app)
        try XCTUnwrap(history.isHittable ? history : nil, "Missing history button", file: file, line: line).tap()
        let open = app.alerts["Open history and mark as read?"].buttons["Open History"]
        XCTAssertTrue(open.waitForExistence(timeout: 8), file: file, line: line)
        open.tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func openInbox(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        let link = app.buttons["achievements.friends.messages"].firstMatch
        reveal(link, in: app)
        try XCTUnwrap(link.isHittable ? link : nil, "Missing Friends Messages", file: file, line: line).tap()
        XCTAssertTrue(app.navigationBars["Messages"].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func waitForThread(at root: URL, matching: (Receipt) -> Bool) async throws -> Receipt {
        var reads = try await receipt(at: root)
        for _ in 0..<40 {
            if matching(reads) { return reads }
            try await Task.sleep(for: .milliseconds(100))
            reads = try await receipt(at: root)
        }
        XCTFail("The thread fixture did not reach the requested state.")
        return reads
    }

    private func unblockRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                        "achievements.friends.blocked.unblock", name)).firstMatch
    }

    private func openPrivacy(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        let link = app.buttons["achievements.friends.privacy"].firstMatch
        reveal(link, in: app)
        try XCTUnwrap(link.isHittable ? link : nil, "Missing Friends Privacy link", file: file, line: line).tap()
        XCTAssertTrue(app.navigationBars["Privacy"].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func privacySwitch(_ option: String, in app: XCUIApplication) -> XCUIElement {
        app.switches["achievements.friends.privacy." + option].firstMatch
    }

    private func changePrivacySwitch(_ row: XCUIElement, to value: String, in app: XCUIApplication) async {
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        let control = row.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ AND enabled == YES", value), object: row)
        await fulfillment(of: [saved], timeout: 8)
    }

    private func openCard(_ name: String, id: String, in app: XCUIApplication,
                          file: StaticString = #filePath, line: UInt = #line) throws {
        let link = app.buttons["achievements.friends.card." + id].firstMatch
        reveal(link, in: app)
        if !link.isHittable { reveal(link, in: app, upwards: false) }
        try XCTUnwrap(link.isHittable ? link : nil, "Missing Friend Card link", file: file, line: line).tap()
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func waitForCardRead(_ path: String, at root: URL, finished: Bool = false) async throws -> Receipt {
        var result = try await receipt(at: root)
        for _ in 0..<40 {
            if result.cardReads.contains(path) && (!finished || result.cardFinished) { return result }
            try await Task.sleep(for: .milliseconds(100))
            result = try await receipt(at: root)
        }
        XCTFail("The card fixture did not receive \(path).")
        return result
    }

    private func openDirectory(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        let link = app.buttons["achievements.friends.add"].firstMatch
        reveal(link, in: app)
        try XCTUnwrap(link.isHittable ? link : nil, "Missing Add friends link", file: file, line: line).tap()
        XCTAssertTrue(app.navigationBars["Add friends"].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func assertHistoryReads(_ observed: [Int], includes required: [Int],
                                    file: StaticString = #filePath, line: UInt = #line) {
        func changes(_ values: [Int]) -> [Int] {
            values.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
        XCTAssertEqual(changes(observed), changes(required), file: file, line: line)
        var next = 0
        for value in observed where next < required.count && value == required[next] {
            next += 1
        }
        XCTAssertEqual(next, required.count, file: file, line: line)
    }

    private func back(_ title: String, in app: XCUIApplication) {
        app.navigationBars.buttons[title].firstMatch.tap()
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, upwards: Bool = true) {
        for _ in 0..<5 where !element.isHittable {
            if upwards { app.swipeUp() } else { app.swipeDown() }
        }
    }

    private func row(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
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
