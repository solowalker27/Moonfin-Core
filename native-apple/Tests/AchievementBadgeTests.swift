import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import MoonfinNative

final class AchievementBadgeTests: XCTestCase {
    func testChatEmojiReplacesTheSelectionAndKeepsTheCaretBeforeTheSuffix() throws {
        let original = "Before replace after"
        let selection = try XCTUnwrap(original.range(of: "replace"))
        let changed = try XCTUnwrap(AchievementEmojiEditing.apply(.insert("👍🏽"), to: original, selection: selection))
        XCTAssertEqual(changed.text, "Before 👍🏽 after")
        XCTAssertEqual(String(changed.text[changed.caret...]), " after")
        XCTAssertEqual(AchievementPlainText.caption(changed.text), changed.text)

        let inserted = try XCTUnwrap(AchievementEmojiEditing.apply(.insert("👩‍🚀"), to: changed.text,
                                                                  selection: changed.caret..<changed.caret))
        XCTAssertEqual(inserted.text, "Before 👍🏽👩‍🚀 after")
        XCTAssertEqual(String(inserted.text[inserted.caret...]), " after")
    }

    func testChatEmojiBackspaceDeletesOneExtendedGraphemeAndAllowsShorteningAnOversizedDraft() throws {
        let text = "A👨‍👩‍👧‍👦B"
        let caret = text.index(before: text.endIndex)
        let removed = try XCTUnwrap(AchievementEmojiEditing.apply(.delete, to: text, selection: caret..<caret))
        XCTAssertEqual(removed.text, "AB")
        XCTAssertEqual(String(removed.text[removed.caret...]), "B")
        XCTAssertNil(AchievementEmojiEditing.apply(.delete, to: "", selection: nil))

        let long = String(repeating: "a", count: AchievementPlainText.maximumLength)
        XCTAssertNil(AchievementEmojiEditing.apply(.insert("👍🏽"), to: long, selection: nil))
        let clipped = try XCTUnwrap(AchievementEmojiEditing.apply(.delete, to: long + "👍🏽", selection: nil))
        XCTAssertEqual(clipped.text, long)
    }

    func testChatEmojiCatalogIsBundledAndUsesQualifiedVariantsAndPrivateRecents() throws {
        let catalog = AchievementEmojiCatalog.bundled
        XCTAssertEqual(catalog.entries.count, 3_781)
        let results = catalog.matching("THUMBS UP", category: nil)
        let base = try XCTUnwrap(results.first(where: { $0.symbol == "👍" }))
        let variants = catalog.variants(for: base)
        XCTAssertTrue(variants.contains(where: { $0.symbol == "👍🏽" && $0.name == "thumbs up: medium skin tone" }))
        XCTAssertFalse(catalog.matching("thumbs up", category: .flags).contains(base))
        XCTAssertTrue(catalog.matching("flag: Canada", category: .flags).contains(where: { $0.symbol == "🇨🇦" }))
        XCTAssertFalse(catalog.entries.contains(where: { $0.symbol == "🏽" }))

        let tone = try XCTUnwrap(variants.first(where: { $0.symbol == "👍🏽" }))
        var recents = AchievementEmojiRecents(data: Data())
        recents.record(base, for: "viewer-one")
        recents.record(tone, for: "viewer-two")
        recents.record(tone, for: "viewer-one")
        recents.record(base, for: "viewer-one")
        recents = AchievementEmojiRecents(data: recents.data)
        XCTAssertEqual(recents.symbols(for: "viewer-one"), [base.symbol, tone.symbol])
        XCTAssertEqual(recents.symbols(for: "viewer-two"), [tone.symbol])
        XCTAssertTrue(recents.symbols(for: "viewer-three").isEmpty)
    }

    func testFriendsConfigurationAndShortcutAreScopedToTheAuthenticatedProfile() throws {
        let defaults = try decode(AchievementConfiguration.self, "{}")
        XCTAssertTrue(defaults.showsFriends)
        XCTAssertFalse(defaults.friendsAreSimple)
        XCTAssertFalse(try decode(AchievementConfiguration.self, #"{"FriendsEnabled":false}"#).showsFriends)
        XCTAssertFalse(try decode(AchievementConfiguration.self, #"{"FriendsDisabledForMe":true}"#).showsFriends)
        XCTAssertTrue(try decode(AchievementConfiguration.self, #"{"FriendsSimpleMode":true}"#).friendsAreSimple)

        let home = client(.jellyfin).server.session.accountID
        let sibling = client(.jellyfin, userID: "other").server.session.accountID
        var shortcuts = AchievementFriendsShortcuts(data: Data())
        XCTAssertFalse(shortcuts.showsShortcut(for: home))
        shortcuts.set(true, for: home)
        shortcuts = AchievementFriendsShortcuts(data: shortcuts.data)
        XCTAssertTrue(shortcuts.showsShortcut(for: home))
        XCTAssertFalse(shortcuts.showsShortcut(for: sibling))
        shortcuts.set(true, for: sibling)
        shortcuts.set(false, for: home)
        XCTAssertFalse(shortcuts.showsShortcut(for: home))
        XCTAssertTrue(shortcuts.showsShortcut(for: sibling))
    }

    func testFriendsRoutePreservesServerVisibilityAndOnlyAcceptsAnExactAuthorizedIdentity() async throws {
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/friends")
                return Data(Self.friendsJSON.utf8)
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/friends/user4/accept")
            return Data(#"{"Success":true,"Message":"Accepted."}"#.utf8)
        }
        let fetched = await jellyfin.friends()
        let friends = try XCTUnwrap(fetched)
        XCTAssertEqual(friends.friends.map(\.person.name), ["Grace", "Ada"])
        XCTAssertTrue(friends.friends[0].online)
        XCTAssertEqual(friends.friends[0].nowPlaying?.title, "Severance · Pilot")
        XCTAssertNil(friends.friends[0].lastWatched)
        XCTAssertFalse(friends.friends[1].online)
        XCTAssertNil(friends.friends[1].nowPlaying)
        XCTAssertNil(friends.friends[1].lastWatched)
        XCTAssertNil(friends.friends[1].lastSeen)
        XCTAssertEqual(friends.incoming.map(\.name), ["Margaret"])
        XCTAssertEqual(friends.outgoing.map(\.name), ["Katherine"])
        let accepted = await jellyfin.acceptFriend(try XCTUnwrap(friends.incoming.first).userID)
        XCTAssertTrue(accepted)
        for invalid in ["", "USER1", "../other", "with\\slash", "%2F", ".", ".."] {
            XCTAssertThrowsError(try jellyfin.request(.acceptFriend(invalid)))
        }
        for invalid in [client(.emby), client(.plex), client(.jellyfin, token: "")] {
            XCTAssertThrowsError(try invalid.request(.friends))
            XCTAssertThrowsError(try invalid.request(.acceptFriend("other")))
        }
    }

    @MainActor
    func testFriendsAcceptanceRejectsDuplicatesAndAbandonedProfilesThenRequiresFreshList() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let acceptanceStarted = XCTestExpectation(description: "Acceptance POST reached the fixture")
        let server = FriendsTransport(acceptanceStarted: acceptanceStarted)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await server.reply(to: $0) }
        let state = AchievementFriendsState()
        await state.load(client: jellyfin, configuration: configuration, whileCurrent: { true })
        let incoming = try XCTUnwrap(state.list?.incoming.first)
        let outgoing = try XCTUnwrap(state.list?.outgoing.first)
        await state.accept(outgoing, client: jellyfin, configuration: configuration, whileCurrent: { true })

        let first = Task { await state.accept(incoming, client: jellyfin, configuration: configuration,
                                               whileCurrent: { false }) }
        await first.value
        let other = Task { await state.accept(incoming, client: jellyfin, configuration: configuration,
                                               whileCurrent: { !Task.isCancelled }) }
        let observed = await XCTWaiter.fulfillment(of: [acceptanceStarted], timeout: 5)
        XCTAssertEqual(observed, .completed)
        XCTAssertTrue(state.isAccepting)
        await state.accept(incoming, client: jellyfin, configuration: configuration, whileCurrent: { true })
        other.cancel()
        await server.finishAccepting()
        await other.value
        let retired = await server.routes
        XCTAssertEqual(retired, ["GET", "POST"])
        XCTAssertEqual(state.list?.incoming.first, incoming)
        XCTAssertTrue(state.needsRefresh)
        await state.accept(incoming, client: jellyfin, configuration: configuration, whileCurrent: { true })
        let stillRetired = await server.routes
        XCTAssertEqual(stillRetired, retired)
        await state.load(client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertFalse(state.needsRefresh)
        XCTAssertFalse(state.list?.incoming.contains(incoming) ?? true)
        XCTAssertTrue(state.list?.friends.contains { $0.person == incoming } ?? false)
    }

    @MainActor
    func testFriendsSimpleModeAndRestrictionsPreventMutationsAndReads() async throws {
        let restricted = try decode(AchievementConfiguration.self, #"{"FriendsDisabledForMe":true}"#)
        let simple = try decode(AchievementConfiguration.self, #"{"FriendsSimpleMode":true}"#)
        let server = FriendsTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await server.reply(to: $0) }
        let incoming = try XCTUnwrap(try decode(AchievementFriendsList.self, Self.friendsJSON).incoming.first)
        let state = AchievementFriendsState()
        await state.load(client: jellyfin, configuration: restricted, whileCurrent: { true })
        await state.accept(incoming, client: jellyfin, configuration: restricted, whileCurrent: { true })
        XCTAssertNil(state.list)
        await state.load(client: jellyfin, configuration: simple, whileCurrent: { true })
        XCTAssertTrue(state.list?.simpleMode ?? false)
        XCTAssertEqual(state.list?.incoming, [])
        XCTAssertEqual(state.list?.outgoing, [])
        await state.accept(incoming, client: jellyfin, configuration: simple, whileCurrent: { true })
        let routes = await server.routes
        XCTAssertEqual(routes, ["GET"])
    }

    @MainActor
    func testFriendsReadAndUnconfirmedWriteCannotReplaceTheCurrentList() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let state = AchievementFriendsState()
        let started = AsyncStream<Void>.makeStream()
        let late = AsyncStream<Data>.makeStream()
        var stale = client(.jellyfin)
        stale.transport = { _ in
            started.continuation.yield(())
            return await late.stream.first { _ in true } ?? Data()
        }
        let staleClient = stale
        let pending = Task { await state.load(client: staleClient, configuration: configuration, whileCurrent: { true }) }
        for await _ in started.stream { break }

        var current = client(.jellyfin)
        current.transport = { request in
            if request.httpMethod == "GET" { return Data(Self.friendsJSON.utf8) }
            return Data(#"{"Success":false,"Message":"No pending request from that user."}"#.utf8)
        }
        await state.load(client: current, configuration: configuration, whileCurrent: { true })
        late.continuation.yield(Data(#"{"Friends":[],"Incoming":[],"Outgoing":[]}"#.utf8))
        late.continuation.finish()
        started.continuation.finish()
        await pending.value
        let incoming = try XCTUnwrap(state.list?.incoming.first)
        await state.accept(incoming, client: current, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(state.list?.friends.map(\.person.name), ["Grace", "Ada"])
        XCTAssertEqual(state.list?.incoming, [incoming])
        XCTAssertTrue(state.needsRefresh)
        XCTAssertFalse(state.canAccept(incoming, configuration: configuration))
    }

    func testDirectoryUsesPrivacyFilteredRouteAndExcludesKnownPeopleBeforeSearch() async throws {
        let reads = StatsReads()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            await reads.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.url?.query)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            return Data(Self.directoryJSON.utf8)
        }
        let fetched = await jellyfin.friendDirectory()
        let directory = try XCTUnwrap(fetched)
        let friends = try decode(AchievementFriendsList.self, Self.directoryFriendsJSON)
        let viewer = "A0000000-0000-0000-0000-000000000000"
        XCTAssertEqual(directory.candidates(matching: "", relationships: friends, viewer: viewer).map(\.name), ["Barbara"])
        XCTAssertEqual(directory.candidates(matching: "  bAr ", relationships: friends, viewer: viewer).map(\.name), ["Barbara"])
        XCTAssertEqual(directory.candidates(matching: "zz", relationships: friends, viewer: viewer), [])
        XCTAssertEqual(directory.candidates(matching: "", relationships: nil, viewer: viewer), [])
        let paths = await reads.drain()
        XCTAssertEqual(paths, ["/media/Plugins/AchievementBadges/users/user1/directory"])

        jellyfin.transport = { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/directory") == true)
            throw MediaServerError.http(404)
        }
        let missing = await jellyfin.friendDirectory()
        XCTAssertNil(missing)
        let target = String(repeating: "b", count: 32)
        for invalid in ["", "../other", "%2f", "non-genuine-target"] {
            XCTAssertThrowsError(try jellyfin.request(.sendFriend(invalid)))
        }
        let sameProfile = client(.jellyfin, userID: target)
        XCTAssertThrowsError(try sameProfile.request(.sendFriend("BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")))
        XCTAssertThrowsError(try client(.plex).request(.friendDirectory))
        XCTAssertThrowsError(try client(.emby).request(.sendFriend(target)))
    }

    @MainActor
    func testSendFriendRequiresFreshDirectoryAndRelationshipsAndConfirmsOnlyTheServerState() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let candidate = try XCTUnwrap(try decode(AchievementFriendDirectory.self, Self.directoryJSON).people.last)
        for mode in DirectoryTransport.Mode.allCases {
            let state = AchievementFriendsState()
            let transport = DirectoryTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await transport.reply(to: $0) }
            await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
            let outcome = await state.send(candidate, client: jellyfin, configuration: config, whileCurrent: { true })
            let routes = await transport.routes
            XCTAssertEqual(routes.contains("POST"), mode.canWrite)
            switch mode {
            case .pending:
                XCTAssertEqual(outcome, .sent)
                XCTAssertTrue(state.list?.outgoing.contains { $0.id == candidate.id } ?? false)
            case .accepted:
                XCTAssertEqual(outcome, .friends)
                XCTAssertTrue(state.list?.friends.contains { $0.id == candidate.id } ?? false)
            case .refused, .unknown, .hidden, .incoming, .simple:
                XCTAssertEqual(outcome, .failed)
                XCTAssertFalse(state.list?.outgoing.contains { $0.id == candidate.id } ?? true)
                XCTAssertEqual(state.needsRefresh, mode.canWrite)
            }
        }
    }

    @MainActor
    func testSendFriendBlocksCompetingAcceptAndRetiredProfileDuringFreshReads() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let candidate = try XCTUnwrap(try decode(AchievementFriendDirectory.self, Self.directoryJSON).people.last)
        let state = AchievementFriendsState()
        let started = AsyncStream<Void>.makeStream()
        let late = AsyncStream<Data>.makeStream()
        let reads = StatsReads()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            await reads.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.lastPathComponent == "directory" {
                started.continuation.yield(())
                return await late.stream.first { _ in true } ?? Data()
            }
            return Data(Self.directoryFriendsJSON.utf8)
        }
        let current = jellyfin
        await state.load(client: current, configuration: config, whileCurrent: { true })
        let incoming = try XCTUnwrap(state.list?.incoming.first)
        var wasCurrent = true
        let pending = Task { await state.send(candidate, client: current, configuration: config, whileCurrent: { wasCurrent }) }
        for await _ in started.stream { break }
        let duplicate = await state.send(candidate, client: current, configuration: config, whileCurrent: { true })
        XCTAssertEqual(duplicate, .failed)
        await state.accept(incoming, client: current, configuration: config, whileCurrent: { true })
        wasCurrent = false
        late.continuation.yield(Data(Self.directoryJSON.utf8))
        late.continuation.finish()
        started.continuation.finish()
        let abandoned = await pending.value
        XCTAssertEqual(abandoned, .failed)
        XCTAssertFalse(state.needsRefresh)
        let observed = await reads.drain()
        XCTAssertEqual(observed.filter { $0.hasSuffix("/directory") }.count, 1)
        XCTAssertEqual(observed.filter { $0.hasSuffix("/friends") }.count, 2)
    }

    @MainActor
    func testDirectoryDiscardsRetiredAndEarlierReads() async throws {
        let state = AchievementDirectoryState()
        let hold = AsyncStream<AchievementFriendDirectory>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let reliable = try decode(AchievementFriendDirectory.self, Self.directoryJSON)
        let stale = try decode(AchievementFriendDirectory.self, "[]")
        let old = Task {
            await state.load(whileCurrent: { true }) {
                started.continuation.yield(())
                return await hold.stream.first { _ in true }
            }
        }
        for await _ in started.stream { break }
        await state.load(whileCurrent: { true }) { reliable }
        hold.continuation.yield(stale)
        hold.continuation.finish()
        started.continuation.finish()
        await old.value
        XCTAssertEqual(state.directory?.people, reliable.people)
        var current = true
        await state.load(whileCurrent: { current }) {
            current = false
            return stale
        }
        XCTAssertEqual(state.directory?.people, reliable.people)
    }

    func testFriendCardReadsAnExactAuthenticatedTargetAndRejectsPrivateOrMismatchedPayloads() async throws {
        let target = String(repeating: "d", count: 32)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/profiles/\(target)/summary")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            return Data(Self.cardProfileJSON.utf8)
        }
        let fetched = await jellyfin.friendCard(target)
        let profile = try XCTUnwrap(fetched)
        XCTAssertEqual(profile.customTitle, "Cinephile")
        XCTAssertEqual(profile.unlocked, 40)
        XCTAssertEqual(profile.total, 200)
        XCTAssertEqual(profile.completion, 0.2)
        XCTAssertEqual(profile.score, 900)
        XCTAssertEqual(profile.bestWatchStreak, 14)
        XCTAssertEqual(profile.equipped.map(\.title), ["Opening Night", "Award Season"])
        XCTAssertEqual(profile.equipped.map(\.rarity), ["Rare", "Epic"])

        jellyfin.transport = { _ in throw MediaServerError.http(404) }
        let unavailable = await jellyfin.friendCard(target)
        XCTAssertNil(unavailable)
        jellyfin.transport = { _ in Data(Self.cardProfileJSON.utf8) }
        let mismatched = await jellyfin.friendCard(String(repeating: "a", count: 32))
        XCTAssertNil(mismatched)
        for invalid in ["", "../other", "%2f", "unexpected-target"] {
            XCTAssertThrowsError(try jellyfin.request(.friendCard(invalid)))
        }
        let selfAccount = client(.jellyfin, userID: target)
        XCTAssertThrowsError(try selfAccount.request(.friendCard("DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.friendCard(target)))
        XCTAssertThrowsError(try client(.plex).request(.friendCard(target)))
        XCTAssertThrowsError(try client(.emby).request(.friendCard(target)))
        XCTAssertFalse(try decode(AchievementConfiguration.self, #"{"ForcePrivacyMode":true}"#).showsPublicProfiles)
    }

    @MainActor
    func testFriendCardDoesNotPublishEarlierSelectionOrRetiredProfileResults() async throws {
        let grace = String(repeating: "d", count: 32)
        let ada = String(repeating: "a", count: 32)
        let profile = try decode(AchievementPublicFriendProfile.self, Self.cardProfileJSON)
        let state = AchievementFriendCardState()
        let started = AsyncStream<Void>.makeStream()
        let old = AsyncStream<AchievementPublicFriendProfile>.makeStream()
        let pending = Task {
            await state.load(target: grace, whileCurrent: { true }) {
                started.continuation.yield(())
                return await old.stream.first { _ in true }
            }
        }
        for await _ in started.stream { break }
        await state.load(target: ada, whileCurrent: { true }) { nil }
        XCTAssertTrue(state.hasLoaded)
        old.continuation.yield(profile)
        old.continuation.finish()
        started.continuation.finish()
        await pending.value
        XCTAssertNil(state.profile)
        var current = true
        await state.load(target: grace, whileCurrent: { current }) {
            current = false
            return profile
        }
        XCTAssertNil(state.profile)
        XCTAssertFalse(state.hasLoaded)
        await state.load(target: grace, whileCurrent: { current }) {
            XCTFail("Retired profiles cannot request a card.")
            return nil
        }
    }

    @MainActor
    func testEveryRelationshipRemovalUsesAConfirmedExactDeleteBetweenAuthorizedListReads() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let list = try decode(AchievementFriendsList.self, Self.removalListJSON)
        let actions: [AchievementFriendRemoval] = [
            .decline(try XCTUnwrap(list.incoming.first)), .cancel(try XCTUnwrap(list.outgoing.first)),
            .remove(try XCTUnwrap(list.friends.first).person),
        ]
        for action in actions {
            let fixture = RemovalTransport(target: action.person.userID)
            let state = AchievementFriendsState()
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
            XCTAssertTrue(state.canRemove(action, configuration: config))
            let removed = await state.remove(action, client: jellyfin, configuration: config, whileCurrent: { true })
            XCTAssertTrue(removed)
            XCTAssertFalse(state.list?.relatedUserIDs.contains(action.person.id) ?? true)
            XCTAssertTrue(state.list?.relatedUserIDs.contains("unrelated") ?? false)
            XCTAssertFalse(state.needsRefresh)
            XCTAssertFalse(state.canRemove(action, configuration: config))
            let methods = await fixture.methods
            XCTAssertEqual(methods, ["GET", "GET", "DELETE", "GET"])
        }
    }

    @MainActor
    func testRemovalDoesNotWriteAfterARelationshipChangeOrClaimSuccessOnAnUnverifiedDelete() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let list = try decode(AchievementFriendsList.self, Self.removalListJSON)
        let incoming = try XCTUnwrap(list.incoming.first)
        let action = AchievementFriendRemoval.decline(incoming)
        for mode in [RemovalTransport.Mode.changed, .ambiguous, .simple, .truncatedPreflight, .refused, .unknown, .truncatedReply] {
            let fixture = RemovalTransport(target: incoming.userID, mode: mode)
            let state = AchievementFriendsState()
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
            let removed = await state.remove(action, client: jellyfin, configuration: config, whileCurrent: { true })
            XCTAssertFalse(removed)
            let methods = await fixture.methods
            let mayHaveWritten = mode == .refused || mode == .unknown || mode == .truncatedReply
            XCTAssertEqual(methods.contains("DELETE"), mayHaveWritten)
            XCTAssertEqual(state.needsRefresh, mayHaveWritten)
            if mayHaveWritten { XCTAssertEqual(state.list?.incoming.first, incoming) }
            XCTAssertFalse(state.canRemove(action, configuration: config))
        }
    }

    @MainActor
    func testRemovalBlocksDuplicateAndCompetingWritesAndAbandonsAStaleProfile() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let restricted = try decode(AchievementConfiguration.self, #"{"FriendsDisabledForMe":true}"#)
        let state = AchievementFriendsState()
        let observed = StatsReads()
        let started = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Data>.makeStream()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { _ in Data(Self.removalListJSON.utf8) }
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let incoming = try XCTUnwrap(state.list?.incoming.first)
        let action = AchievementFriendRemoval.decline(incoming)
        XCTAssertFalse(state.canRemove(action, configuration: restricted))
        let candidate = try XCTUnwrap(try decode(AchievementFriendDirectory.self, Self.directoryJSON).people.last)
        jellyfin.transport = { request in
            await observed.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            started.continuation.yield(())
            return await finish.stream.first { _ in true } ?? Data()
        }
        let current = jellyfin
        var valid = true
        let pending = Task { await state.remove(action, client: current, configuration: config, whileCurrent: { valid }) }
        for await _ in started.stream { break }
        XCTAssertTrue(state.isRemoving)
        let duplicate = await state.remove(action, client: current, configuration: config, whileCurrent: { true })
        XCTAssertFalse(duplicate)
        await state.accept(incoming, client: current, configuration: config, whileCurrent: { true })
        let competing = await state.send(candidate, client: current, configuration: config, whileCurrent: { true })
        XCTAssertEqual(competing, .failed)
        valid = false
        finish.continuation.yield(Data(Self.removalListJSON.utf8))
        finish.continuation.finish()
        started.continuation.finish()
        let outcome = await pending.value
        XCTAssertFalse(outcome)
        XCTAssertFalse(state.needsRefresh)
        let routes = await observed.drain()
        XCTAssertEqual(routes, ["/media/Plugins/AchievementBadges/users/user1/friends"])
        for invalid in ["USER1", "../target", "", "%2F"] {
            XCTAssertThrowsError(try current.request(.removeFriend(invalid)))
        }
        XCTAssertThrowsError(try client(.plex).request(.removeFriend("target")))
    }

    #if os(iOS)
    @MainActor
    func testForegroundFriendsCoalescesSummaryAndConsumesMutedOrOpenThreadArrivals() async throws {
        let client = client(.jellyfin)
        let scope = AchievementProfileScope(session: client.server.session, revision: UUID())
        let other = AchievementProfileScope(session: client.server.session, revision: UUID())
        let friend = String(repeating: "a", count: 32)
        let id = String(repeating: "1", count: 32)
        let blocked = try decode(AchievementBlockedUsers.self, #"{"Blocked":[]}"#)

        func snapshot(_ day: Int) throws -> AchievementMessagesInbox {
            let row = try decode(AchievementMessageThread.self, """
                {"conversationId":"\(id)","type":"dm","otherUserId":"\(friend)","participants":[{"userId":"\(friend)"}],
                 "lastAt":"2026-12-0\(day)T00:00:00Z","lastMessage":"Authorized \(day)","unreadCount":\(day)}
                """)
            return AchievementMessagesInbox(threads: [row], names: [friend: "Friend"], blocked: blocked, isComplete: true)
        }
        let first = try snapshot(1)
        let muted = try snapshot(2)
        let movie = try snapshot(3)
        let open = try snapshot(4)
        let state = AchievementForegroundMessages()
        state.activate(scope)
        var reads = 0
        let transfer: @MainActor () async -> AchievementMessagesInbox? = {
            reads += 1
            try? await Task.sleep(for: .milliseconds(40))
            return first
        }
        async let one = state.snapshot(for: scope, read: transfer)
        async let two = state.snapshot(for: scope, read: transfer)
        let (a,b) = await (one,two)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(a?.threads.first?.id, id)
        XCTAssertEqual(b?.threads.first?.id, id)

        state.observe(first, scope: scope, muteDuringPlayback: true)
        XCTAssertNil(state.banner)
        let playerID = UUID()
        state.setSurface(.movie(playerID), scope: scope)
        state.observe(muted, scope: scope, muteDuringPlayback: true)
        XCTAssertNil(state.banner)
        state.setSurface(.browsing, scope: scope)
        state.observe(muted, scope: scope, muteDuringPlayback: true)
        XCTAssertNil(state.banner)

        state.setSurface(.movie(playerID), scope: scope)
        state.observe(movie, scope: scope, muteDuringPlayback: false)
        XCTAssertEqual(state.banner?.message.preview, "Authorized 3")
        XCTAssertEqual(state.banner?.surface, .movie(playerID))
        let threadVisit = UUID()
        state.openThread(id, visit: threadVisit, scope: scope)
        XCTAssertNil(state.banner)
        state.observe(open, scope: scope, muteDuringPlayback: false)
        XCTAssertNil(state.banner)
        state.closeThread(visit: threadVisit)
        state.observe(open, scope: scope, muteDuringPlayback: false)
        XCTAssertNil(state.banner)

        state.activate(other)
        state.observe(try snapshot(5), scope: scope, muteDuringPlayback: false)
        XCTAssertNil(state.banner)
        state.observe(try snapshot(5), scope: other, muteDuringPlayback: false)
        XCTAssertNil(state.banner)
        state.observe(try snapshot(6), scope: other, muteDuringPlayback: false)
        XCTAssertEqual(state.banner?.message.preview, "Authorized 6")
        state.activate(nil)
        XCTAssertNil(state.banner)
    }

    #endif

    func testIncomingMessageAnnouncementsRequireFreshVisibleNewUnreadThreads() throws {
        let visible = String(repeating: "a", count: 32)
        let blocked = String(repeating: "b", count: 32)
        let missing = String(repeating: "c", count: 32)

        func thread(_ id: String, from person: String, text: String, day: Int, unread: Int, own: Bool = false)
            throws -> AchievementMessageThread {
            let data = try JSONSerialization.data(withJSONObject: [
                "conversationId": id, "type": "dm", "otherUserId": person,
                "participants": [["userId": person]], "lastMessage": text, "lastFromMe": own,
                "lastAt": "2026-12-0\(day)T00:00:00Z", "unreadCount": unread,
            ])
            return try JSONDecoder().decode(AchievementMessageThread.self, from: data)
        }
        func inbox(_ rows: [AchievementMessageThread], complete: Bool = true, disclosesBlocks: Bool = true) throws
            -> AchievementMessagesInbox {
            let data = try JSONSerialization.data(withJSONObject: ["Blocked": [blocked]])
            let list = disclosesBlocks ? try JSONDecoder().decode(AchievementBlockedUsers.self, from: data) : nil
            return AchievementMessagesInbox(threads: rows, names: [visible: "Verified Friend", blocked: "Blocked Name"],
                                            blocked: list, isComplete: complete)
        }

        let known = String(repeating: "1", count: 32)
        let initial = try thread(known, from: visible, text: "Historical", day: 1, unread: 2)
        let newest = try thread(known, from: visible, text: "Authorized incoming", day: 3, unread: 2)
        let own = try thread(String(repeating: "2", count: 32), from: visible, text: "Own unread anomaly", day: 4, unread: 3, own: true)
        let blockedMessage = try thread(String(repeating: "3", count: 32), from: blocked, text: "Blocked preview", day: 5, unread: 4)
        let hidden = try thread(String(repeating: "4", count: 32), from: missing, text: "Undisclosed preview", day: 6, unread: 3)
        let seen = try thread(String(repeating: "5", count: 32), from: visible, text: "Already read", day: 7, unread: 0)
        var tracker = AchievementIncomingMessageTracker()
        XCTAssertNil(tracker.observe(try inbox([initial])))
        let next = try inbox([newest, own, blockedMessage, hidden, seen])
        let announcement = tracker.observe(next)
        XCTAssertEqual(announcement?.title, "Verified Friend")
        XCTAssertEqual(announcement?.preview, "Authorized incoming")
        let active = try XCTUnwrap(announcement)
        XCTAssertTrue(next.permits(active))
        XCTAssertFalse(try inbox([newest], disclosesBlocks: false).permits(active))
        XCTAssertFalse(try inbox([own, blockedMessage]).permits(active))
        XCTAssertNil(tracker.observe(next))
        XCTAssertNil(tracker.observe(try inbox([initial], complete: false)))
        XCTAssertNil(tracker.observe(next))
        XCTAssertNil(tracker.observe(try inbox([initial], disclosesBlocks: false)))
        XCTAssertNil(tracker.observe(next))
        tracker.reset()
        XCTAssertNil(tracker.observe(try inbox([newest])))
        let replacement = try thread(known, from: blocked, text: "Reused conversation identity", day: 8, unread: 4)
        XCTAssertNil(tracker.observe(try inbox([replacement])))
    }

    @MainActor
    func testMessageNotificationsChangesOnlyAdvertisedBooleanAndChecksFreshReadback() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let fixture = PrivacyTransport(notifications: true)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementFriendPrivacyState()
        await state.load(client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(state.privacy?[.messageNotifications], false)
        // The test transport updates this bit on the first fresh read.
        await state.set(.messageNotifications, to: true, client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(state.privacy?[.messageNotifications], true)
        await state.set(.messageNotifications, to: false, client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(state.privacy?[.messageNotifications], false)
        let methods = await fixture.methods
        XCTAssertEqual(methods, ["GET", "GET", "GET", "POST", "GET"])
        let unsupported = try AchievementFriendPrivacy(data: Data(#"{"HideNowPlaying":true,"MessageNotifications":1}"#.utf8))
        XCTAssertNil(unsupported[.messageNotifications])
        XCTAssertThrowsError(try unsupported.changing(.messageNotifications, to: true))
    }

    @MainActor
    func testFriendsPrivacyEditsOneFreshKeyAndPublishesConfirmedReadback() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let fixture = PrivacyTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementFriendPrivacyState()
        await state.load(client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(state.privacy?[.appearOffline], false)
        XCTAssertEqual(state.privacy?[.hideNowPlaying], false)
        XCTAssertEqual(state.privacy?[.hideLastWatched], true)
        await state.set(.appearOffline, to: true, client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(state.privacy?[.appearOffline], true)
        XCTAssertEqual(state.privacy?[.hideNowPlaying], false)
        XCTAssertEqual(state.privacy?[.hideLastWatched], true)
        XCTAssertFalse(state.needsRefresh)
        let methods = await fixture.methods
        XCTAssertEqual(methods, ["GET", "GET", "POST", "GET"])
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.friendPrivacy))
        XCTAssertThrowsError(try client(.emby).request(.friendPrivacy))
        XCTAssertThrowsError(try client(.plex).request(.saveFriendPrivacy(Data())))
    }

    @MainActor
    func testFriendsPrivacyPreservesPriorStateOnRefusalOrUnverifiedReadback() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        for mode in [PrivacyTransport.Mode.refused, .unchanged] {
            let fixture = PrivacyTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementFriendPrivacyState()
            await state.load(client: jellyfin, configuration: configuration, whileCurrent: { true })
            await state.set(.appearOffline, to: true, client: jellyfin, configuration: configuration, whileCurrent: { true })
            XCTAssertEqual(state.privacy?[.appearOffline], false)
            XCTAssertTrue(state.needsRefresh)
            await state.set(.appearOffline, to: true, client: jellyfin, configuration: configuration, whileCurrent: { true })
            let methods = await fixture.methods
            XCTAssertEqual(methods.filter { $0 == "POST" }.count, 1)
            await state.load(client: jellyfin, configuration: configuration, whileCurrent: { true })
            XCTAssertFalse(state.needsRefresh)
            XCTAssertEqual(state.privacy?[.appearOffline], false)
        }
        let partial = try AchievementFriendPrivacy(data: Data(#"{"HideNowPlaying":true,"AppearOffline":1}"#.utf8))
        XCTAssertEqual(partial[.hideNowPlaying], true)
        XCTAssertNil(partial[.appearOffline])
        XCTAssertNil(partial[.hideLastWatched])
        XCTAssertThrowsError(try AchievementFriendPrivacy(data: Data(#"{"Legacy":true}"#.utf8)))
    }

    @MainActor
    func testFriendsPrivacyBlocksConcurrentEditsAndRetiredProfileBeforeWriting() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let restricted = try decode(AchievementConfiguration.self, #"{"FriendsDisabledForMe":true}"#)
        let initial = Data(#"{"AppearOffline":false,"HideNowPlaying":false,"HideLastWatched":true}"#.utf8)
        let state = AchievementFriendPrivacyState()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { _ in Data(#"{"AppearOffline":false,"HideNowPlaying":false,"HideLastWatched":true}"#.utf8) }
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let observed = StatsReads()
        let began = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Data>.makeStream()
        jellyfin.transport = { request in
            await observed.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            began.continuation.yield(())
            return await release.stream.first { _ in true } ?? Data()
        }
        let current = jellyfin
        await state.load(client: current, configuration: restricted, whileCurrent: { true })
        var active = true
        let pending = Task {
            await state.set(.appearOffline, to: true, client: current, configuration: config, whileCurrent: { active })
        }
        for await _ in began.stream { break }
        XCTAssertTrue(state.isSaving)
        await state.set(.hideNowPlaying, to: true, client: current, configuration: config, whileCurrent: { true })
        active = false
        release.continuation.yield(initial)
        release.continuation.finish()
        began.continuation.finish()
        await pending.value
        XCTAssertEqual(state.privacy?[.appearOffline], false)
        XCTAssertFalse(state.isSaving)
        let paths = await observed.drain()
        XCTAssertEqual(paths, ["/media/Plugins/AchievementBadges/users/user1/preferences"])
    }

    @MainActor
    func testDirectBlockVerifiesCurrentParticipantAndChecksLostReceiptWithoutWritingTwice() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let threads = try decode(AchievementMessageThreadList.self, Self.messageThreadsJSON).threads
        let thread = try XCTUnwrap(threads.first)
        let target = try XCTUnwrap(AchievementDirectBlock(thread: thread, name: "Grace"))
        let transport = DirectBlockTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await transport.reply(to: $0) }
        let state = AchievementFriendsState()
        let first = await state.beginDirectBlock(target, client: jellyfin, configuration: config, whileCurrent: { true })
        guard case .unconfirmed = first else { return XCTFail("An unverified receipt must stay pending.") }
        XCTAssertTrue(state.hasUnconfirmedDirectBlock(target))
        let duplicate = await state.beginDirectBlock(target, client: jellyfin, configuration: config, whileCurrent: { true })
        guard case .unconfirmed = duplicate else { return XCTFail("A repeated action cannot issue another write.") }
        let checked = await state.checkDirectBlock(target, client: jellyfin, configuration: config, whileCurrent: { true })
        guard case .confirmed(let blocked) = checked else { return XCTFail("Readback must confirm the exact target.") }
        XCTAssertTrue(blocked.contains(target.userID))
        XCTAssertFalse(state.hasUnconfirmedDirectBlock(target))
        XCTAssertTrue(state.blocked?.contains(target.userID) == true)
        let observed = await transport.routes
        XCTAssertEqual(observed, ["GET conversation", "GET directory", "GET blocked", "POST block", "GET blocked",
                                  "GET conversation", "GET blocked"])
    }

    @MainActor
    func testDirectBlockRejectsChangedRosterPrivateNameOrRetiredProfileBeforeWriting() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let threads = try decode(AchievementMessageThreadList.self, Self.messageThreadsJSON).threads
        let thread = try XCTUnwrap(threads.first)
        let target = try XCTUnwrap(AchievementDirectBlock(thread: thread, name: "Grace"))
        for mode in [DirectBlockTransport.Mode.changed, .hidden, .retired] {
            let transport = DirectBlockTransport(mode: mode)
            let state = AchievementFriendsState()
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await transport.reply(to: $0) }
            var active = true
            let result = await state.beginDirectBlock(target, client: jellyfin, configuration: config, whileCurrent: {
                defer { if mode == .retired { active = false } }
                return active
            })
            guard case .unavailable = result else { return XCTFail("A stale or private contact cannot be blocked here.") }
            XCTAssertFalse(state.hasUnconfirmedDirectBlock(target))
            let observed = await transport.routes
            XCTAssertEqual(observed, mode == .hidden ? ["GET conversation", "GET directory"] : ["GET conversation"])
        }
    }

    @MainActor
    func testBlockAndUnblockUseOnlyOwnedRoutesAndVerifyTheBlockedList() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = BlockTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementFriendsState()
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        await state.loadBlocked(client: jellyfin, configuration: config, whileCurrent: { true })
        let grace = try XCTUnwrap(state.list?.friends.first?.person)
        let hiddenID = String(repeating: "8", count: 32)
        XCTAssertEqual(state.blocked?.ids, [hiddenID])
        let blocked = await state.updateBlock(.block(grace), client: jellyfin, configuration: config, whileCurrent: { true })
        XCTAssertTrue(blocked)
        XCTAssertTrue(state.blocked?.contains(grace.id) ?? false)
        XCTAssertTrue(state.list?.friends.contains { $0.person == grace } ?? false)
        let unblocked = await state.updateBlock(.unblock(id: grace.userID, name: grace.name), client: jellyfin,
                                                configuration: config, whileCurrent: { true })
        XCTAssertTrue(unblocked)
        XCTAssertEqual(state.blocked?.ids, [hiddenID])
        let observed = await fixture.routes
        XCTAssertEqual(observed, ["GET friends", "GET blocked", "GET friends", "GET blocked", "POST block", "GET blocked",
                                  "GET blocked", "DELETE block", "GET blocked"])
        XCTAssertThrowsError(try client(.emby).request(.blockedUsers))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.blockUser(grace.id)))
        XCTAssertThrowsError(try client(.jellyfin, userID: grace.id).request(.unblockUser(grace.userID)))
        XCTAssertThrowsError(try client(.jellyfin).request(.blockUser("../another-user")))
    }

    @MainActor
    func testBlockAvoidsAFormerFriendAndRequiresAConfirmedServerReadback() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        for mode in [BlockTransport.Mode.changed, .unconfirmed] {
            let fixture = BlockTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementFriendsState()
            await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
            await state.loadBlocked(client: jellyfin, configuration: config, whileCurrent: { true })
            let grace = try XCTUnwrap(state.list?.friends.first?.person)
            let applied = await state.updateBlock(.block(grace), client: jellyfin, configuration: config, whileCurrent: { true })
            XCTAssertFalse(applied)
            XCTAssertFalse(state.blocked?.contains(grace.id) ?? true)
            XCTAssertEqual(state.needsBlockRefresh, mode == .unconfirmed)
            let observed = await fixture.routes
            XCTAssertEqual(observed.contains("POST block"), mode == .unconfirmed)
        }
    }

    @MainActor
    func testBlockLockPreventsCompetingPreferenceSaveAndRetiredProfileWrite() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = BlockTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementFriendsState()
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        await state.loadBlocked(client: jellyfin, configuration: config, whileCurrent: { true })
        await state.privacy.load(client: jellyfin, configuration: config, whileCurrent: { true })
        XCTAssertEqual(state.privacy.privacy?[.appearOffline], false)
        let grace = try XCTUnwrap(state.list?.friends.first?.person)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Data>.makeStream()
        let requests = StatsReads()
        jellyfin.transport = { request in
            await requests.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.lastPathComponent == "blocked" {
                started.continuation.yield(())
                return await release.stream.first { _ in true } ?? Data()
            }
            return Data(Self.blockFriendsJSON.utf8)
        }
        let current = jellyfin
        var active = true
        let pending = Task {
            await state.updateBlock(.block(grace), client: current, configuration: config, whileCurrent: { active })
        }
        for await _ in started.stream { break }
        XCTAssertTrue(state.isChangingBlock)
        await state.changePrivacy(.appearOffline, to: true, client: current, configuration: config, whileCurrent: { true })
        let duplicate = await state.updateBlock(.block(grace), client: current, configuration: config, whileCurrent: { true })
        XCTAssertFalse(duplicate)
        active = false
        release.continuation.yield(Data(#"{"Blocked":[]}"#.utf8))
        release.continuation.finish()
        started.continuation.finish()
        let applied = await pending.value
        XCTAssertFalse(applied)
        let paths = await requests.drain()
        XCTAssertEqual(paths.map { $0.split(separator: "/").last.map(String.init) ?? "" }, ["friends", "blocked"])
    }

    @MainActor
    func testFriendsInboxUsesOnlyReadRoutesAndMasksUnverifiedIdentities() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = InboxTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementMessagesState()
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(state.inbox)
        let first = try XCTUnwrap(inbox.threads.first)
        let blocked = try XCTUnwrap(inbox.threads.last)
        XCTAssertEqual(first.unreadCount, 2)
        XCTAssertNotNil(first.lastAt)
        XCTAssertEqual(inbox.directName(of: first), "Grace")
        XCTAssertTrue(inbox.showsPreview(for: first))
        XCTAssertNil(inbox.directName(of: blocked))
        XCTAssertFalse(inbox.canOpen(blocked))
        XCTAssertFalse(inbox.showsPreview(for: blocked))
        let detail = AchievementMessageDetailsState()
        await detail.load(first, viewer: "user1", whileCurrent: { true }) { await jellyfin.messageConversation(first.id) }
        XCTAssertTrue(detail.hasLoaded)
        XCTAssertEqual(detail.conversation?.id, first.id)
        let paths = await fixture.paths
        XCTAssertEqual(paths.first, "/media/Plugins/AchievementBadges/users/user1/messages/threads")
        XCTAssertEqual(paths.last, "/media/Plugins/AchievementBadges/users/user1/conversations/" + first.id)
        XCTAssertTrue(paths.contains("/media/Plugins/AchievementBadges/users/user1/directory"))
        XCTAssertTrue(paths.contains("/media/Plugins/AchievementBadges/users/user1/blocked"))
        XCTAssertEqual(paths.count, 4)
        XCTAssertThrowsError(try client(.plex).request(.messageThreads))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.messageConversation(first.id)))
        XCTAssertThrowsError(try jellyfin.request(.messageConversation("../messages")))
    }

    @MainActor
    func testFriendsInboxDistinguishesEmptyFromFailureAndIgnoresRetiredProfiles() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/messages/threads") == true)
            return Data(#"{"Threads":[]}"#.utf8)
        }
        let state = AchievementMessagesState()
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        XCTAssertTrue(state.hasLoaded)
        XCTAssertEqual(state.inbox?.threads.count, 0)
        jellyfin.transport = { _ in throw MediaServerError.http(404) }
        await state.load(client: jellyfin, configuration: config, whileCurrent: { true })
        XCTAssertNil(state.inbox)
        var active = true
        let newer = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Data>.makeStream()
        jellyfin.transport = { _ in
            newer.continuation.yield(())
            return await release.stream.first { _ in true } ?? Data()
        }
        let current = jellyfin
        let retired = Task { await state.load(client: current, configuration: config, whileCurrent: { active }) }
        for await _ in newer.stream { break }
        active = false
        release.continuation.yield(Data(#"{"Threads":[]}"#.utf8))
        release.continuation.finish()
        newer.continuation.finish()
        await retired.value
        XCTAssertNil(state.inbox)
    }

    @MainActor
    func testThreadMetadataDiscardedForNewSelectionAndMismatchedMembership() async throws {
        let envelope = try decode(AchievementMessageThreadList.self, Self.messageThreadsJSON)
        let first = try XCTUnwrap(envelope.threads.first)
        let second = try XCTUnwrap(envelope.threads.last)
        let metadata = try decode(AchievementMessageConversation.self, Self.messageConversationJSON)
        let state = AchievementMessageDetailsState()
        let started = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<AchievementMessageConversation>.makeStream()
        let pending = Task {
            await state.load(first, viewer: "user1", whileCurrent: { true }) {
                started.continuation.yield(())
                return await reply.stream.first { _ in true }
            }
        }
        for await _ in started.stream { break }
        await state.load(second, viewer: "user1", whileCurrent: { true }) { metadata }
        reply.continuation.yield(metadata)
        reply.continuation.finish()
        started.continuation.finish()
        await pending.value
        XCTAssertNil(state.conversation)
        XCTAssertTrue(state.hasLoaded)
        await state.load(first, viewer: "retired", whileCurrent: { true }) { metadata }
        XCTAssertNil(state.conversation)
    }

    @MainActor
    func testHistoryUsesTheExactExpandedWindowAndPublishesAuthoritativeUnreadCounts() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = ConversationHistoryTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let selected = try XCTUnwrap(inbox.threads.first)
        let history = AchievementConversationHistoryState()
        await history.load(selected, inboxID: inbox.id, client: jellyfin, messages: messages, limit: 200, whileCurrent: { true })
        XCTAssertTrue(history.hasLoaded)
        XCTAssertEqual(history.rows.count, 4)
        XCTAssertEqual(history.rows[0].content, .text("Visible"))
        XCTAssertEqual(history.rows[1].author, .blocked)
        XCTAssertEqual(history.rows[1].content, .hidden)
        XCTAssertEqual(history.rows[2].author, .unknown)
        XCTAssertEqual(history.rows[2].content, .hidden)
        XCTAssertEqual(history.rows[3].author, .you)
        XCTAssertEqual(messages.inbox?.threads.first?.unreadCount, 1)
        XCTAssertEqual(messages.inbox?.id, inbox.id)
        let observed = await fixture.limits
        XCTAssertEqual(observed, [200])
        XCTAssertThrowsError(try jellyfin.request(.messageHistory(selected.id, limit: 0)))
        XCTAssertThrowsError(try jellyfin.request(.messageHistory(selected.id, limit: 501)))
        XCTAssertThrowsError(try jellyfin.request(.messageHistory("../not-a-thread", limit: 200)))
        XCTAssertThrowsError(try client(.emby).request(.messageHistory(selected.id, limit: 200)))
    }

    @MainActor
    func testRetiredHistoryDoesNotMarkMessagesReadAfterHeldMembershipPreflight() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = ConversationHistoryTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let selected = try XCTUnwrap(inbox.threads.first)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Data>.makeStream()
        let paths = StatsReads()
        jellyfin.transport = { request in
            await paths.record(request)
            started.continuation.yield(())
            return await release.stream.first { _ in true } ?? Data()
        }
        let current = jellyfin
        let history = AchievementConversationHistoryState()
        var active = true
        let pending = Task {
            await history.load(selected, inboxID: inbox.id, client: current, messages: messages, limit: 200, whileCurrent: { active })
        }
        for await _ in started.stream { break }
        active = false
        release.continuation.yield(Data(ConversationHistoryTransport.metadata.utf8))
        release.continuation.finish()
        started.continuation.finish()
        await pending.value
        XCTAssertTrue(history.rows.isEmpty)
        XCTAssertEqual(messages.inbox?.threads.first?.unreadCount, 4)
        let routes = await paths.drain()
        XCTAssertEqual(routes, ["/media/Plugins/AchievementBadges/users/user1/conversations/" + selected.id])
    }

    func testPlainTextSendUsesOnlyTheOwnedConversationAndValidatesTheReturnedMessage() async throws {
        let thread = String(repeating: "1", count: 32)
        let fixture = TextDeliveryTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let result = await jellyfin.sendConversationText("Synthetic hello", to: thread)
        guard case .sent(let sent) = result else { return XCTFail("Expected a validated send receipt.") }
        XCTAssertEqual(sent.text, "Synthetic hello")
        XCTAssertEqual(sent.threadID, thread)
        XCTAssertEqual(sent.senderID, "user1")
        XCTAssertThrowsError(try jellyfin.request(.messageSend("../other", text: "Hello")))
        XCTAssertThrowsError(try jellyfin.request(.messageSend(thread, text: "   ")))
        XCTAssertThrowsError(try jellyfin.request(.messageSend(thread, text: String(repeating: "😀", count: 501))))
        XCTAssertNoThrow(try jellyfin.request(.messageSend(thread, text: String(repeating: "😀", count: 500))))
        XCTAssertThrowsError(try client(.emby).request(.messageSend(thread, text: "Hello")))
    }

    @MainActor
    func testUncertainTextKeepsTheDraftAndCannotBeResentWithoutAcknowledgement() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = TextDeliveryTransport(mode: .uncertain)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let selected = try XCTUnwrap(inbox.threads.first)
        let delivery = AchievementMessageDeliveryState()
        delivery.setDraft("Synthetic hello", for: selected.id)
        let first = await delivery.send(selected, inboxID: inbox.id, client: jellyfin, messages: messages,
                                        allowingDuplicateRisk: false, whileCurrent: { true })
        XCTAssertNil(first)
        XCTAssertEqual(delivery.draft(for: selected.id), "Synthetic hello")
        XCTAssertTrue(delivery.needsRetryConfirmation(for: selected.id))
        _ = await delivery.send(selected, inboxID: inbox.id, client: jellyfin, messages: messages,
                                allowingDuplicateRisk: false, whileCurrent: { true })
        let requests = await fixture.posts
        XCTAssertEqual(requests, ["Synthetic hello"])
    }

    @MainActor
    func testDirectSendRechecksBlockStateBeforeWriting() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = TextDeliveryTransport(mode: .nowBlocked)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let selected = try XCTUnwrap(inbox.threads.first)
        let delivery = AchievementMessageDeliveryState()
        delivery.setDraft("Synthetic hello", for: selected.id)
        let sent = await delivery.send(selected, inboxID: inbox.id, client: jellyfin, messages: messages,
                                       allowingDuplicateRisk: false, whileCurrent: { true })
        XCTAssertNil(sent)
        XCTAssertEqual(delivery.draft(for: selected.id), "Synthetic hello")
        XCTAssertFalse(delivery.needsRetryConfirmation(for: selected.id))
        XCTAssertFalse(messages.inbox?.canOpen(selected) ?? true)
        let requests = await fixture.posts
        XCTAssertEqual(requests, [])
    }

    @MainActor
    func testTextSendKeepsThePinnedSharedGroupBehaviorWithABlockedMember() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = TextDeliveryTransport(mode: .group)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let selected = try XCTUnwrap(inbox.threads.first)
        XCTAssertEqual(selected.kind, .group)
        XCTAssertTrue(inbox.blocked?.contains(String(repeating: "8", count: 32)) ?? false)
        let delivery = AchievementMessageDeliveryState()
        delivery.setDraft("Synthetic hello", for: selected.id)
        let posted = await delivery.send(selected, inboxID: inbox.id, client: jellyfin, messages: messages,
                                         allowingDuplicateRisk: false, whileCurrent: { true })
        XCTAssertEqual(posted?.text, "Synthetic hello")
        XCTAssertEqual(delivery.draft(for: selected.id), "")
        let observed = await fixture.posts
        XCTAssertEqual(observed, ["Synthetic hello"])
    }

    @MainActor
    func testTextDeliveryLockAndRetiredProfileNeverStartASecondWrite() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = TextDeliveryTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let selected = try XCTUnwrap(inbox.threads.first)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Data>.makeStream()
        let paths = StatsReads()
        jellyfin.transport = { request in
            await paths.record(request)
            started.continuation.yield(())
            return await release.stream.first { _ in true } ?? Data()
        }
        let current = jellyfin
        let delivery = AchievementMessageDeliveryState()
        delivery.setDraft("Synthetic hello", for: selected.id)
        var active = true
        let pending = Task {
            await delivery.send(selected, inboxID: inbox.id, client: current, messages: messages,
                                allowingDuplicateRisk: false, whileCurrent: { active })
        }
        for await _ in started.stream { break }
        XCTAssertTrue(delivery.isSending)
        let duplicate = await delivery.send(selected, inboxID: inbox.id, client: current, messages: messages,
                                            allowingDuplicateRisk: false, whileCurrent: { true })
        XCTAssertNil(duplicate)
        active = false
        release.continuation.yield(Data(TextDeliveryTransport.metadata.utf8))
        release.continuation.finish()
        started.continuation.finish()
        let completed = await pending.value
        XCTAssertNil(completed)
        XCTAssertEqual(delivery.draft(for: selected.id), "Synthetic hello")
        let routes = await paths.drain()
        XCTAssertEqual(routes, ["/media/Plugins/AchievementBadges/users/user1/conversations/" + selected.id])
    }

    @MainActor
    func testListedDirectChatDoesNotUseTheCreatingRouteEvenAfterAConfirmationRace() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = DirectChatTransport(mode: .appears)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementDirectChatState()
        let friend = try XCTUnwrap(try decode(AchievementFriendsList.self, Self.blockFriendsJSON).friends.first?.person)
        let first = await state.resolve(friend, explicitlyStarting: false, client: jellyfin,
                                        configuration: config, whileCurrent: { true })
        guard case .needsConfirmation = first else { return XCTFail("Expected a confirmation before creating.") }
        let second = await state.resolve(friend, explicitlyStarting: true, client: jellyfin,
                                         configuration: config, whileCurrent: { true })
        guard case .show(let destination) = second else { return XCTFail("Expected the now-listed conversation.") }
        XCTAssertEqual(destination.thread.id, String(repeating: "1", count: 32))
        XCTAssertEqual(destination.thread.unreadCount, 2)
        let legacy = await fixture.legacy
        XCTAssertTrue(legacy.isEmpty)
    }

    @MainActor
    func testExplicitNewDirectChatUsesTheOwnedRouteAndKeepsTheConfirmedEmptyThreadLocal() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = DirectChatTransport(mode: .empty)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementDirectChatState()
        let friend = try XCTUnwrap(try decode(AchievementFriendsList.self, Self.blockFriendsJSON).friends.first?.person)
        let result = await state.resolve(friend, explicitlyStarting: true, client: jellyfin,
                                         configuration: config, whileCurrent: { true })
        guard case .show(let destination) = result else { return XCTFail("Expected the verified new conversation.") }
        XCTAssertEqual(destination.thread.id, String(repeating: "5", count: 32))
        XCTAssertTrue(destination.thread.lastMessage.isEmpty)
        let empty = try decode(AchievementMessageThreadList.self, #"{"Threads":[]}"#)
        state.messages.updateSummaries(from: empty, for: destination.inbox.id, visibility: destination.inbox)
        XCTAssertTrue(state.messages.inbox?.stillContains(destination.thread) ?? false)
        let legacy = await fixture.legacy
        XCTAssertEqual(legacy, ["/media/Plugins/AchievementBadges/users/user1/messages/" + friend.id + "?limit=1"])
        XCTAssertThrowsError(try jellyfin.request(.startDirectConversation("../other")))
        XCTAssertThrowsError(try client(.plex).request(.startDirectConversation(friend.id)))
        XCTAssertThrowsError(try client(.jellyfin, userID: friend.id).request(.startDirectConversation(friend.id)))
    }

    @MainActor
    func testDirectChatRejectsAnUnreliableInboxOrMismatchedLegacyReceipt() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let friend = try XCTUnwrap(try decode(AchievementFriendsList.self, Self.blockFriendsJSON).friends.first?.person)
        for mode in [DirectChatTransport.Mode.incomplete, .wrongPair, .blocked] {
            let fixture = DirectChatTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementDirectChatState()
            let result = await state.resolve(friend, explicitlyStarting: true, client: jellyfin,
                                             configuration: config, whileCurrent: { true })
            guard case .unavailable = result else { return XCTFail("A suspect result must stay closed.") }
            XCTAssertNil(state.messages.inbox)
            let requests = await fixture.legacy
            XCTAssertEqual(requests.count, mode == .wrongPair ? 1 : 0)
        }
    }

    @MainActor
    func testNewGroupUsesExactOwnedPayloadAndVerifiesTheReturnedMembership() async throws {
        let fixture = GroupCreationTransport(mode: .created)
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let draft = try XCTUnwrap(AchievementGroupDraft(title: "  Movie Crew  ", members: Set(GroupCreationTransport.members)))
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementGroupCreationState()
        let created = await state.create(draft, client: jellyfin, configuration: configuration, whileCurrent: { true })
        XCTAssertEqual(created?.thread.id, GroupCreationTransport.id)
        XCTAssertEqual(created?.thread.title, "Movie Crew")
        let writes = await fixture.posts
        XCTAssertEqual(writes, 1)
        XCTAssertFalse(state.isUnconfirmed)
        let emptyName = try XCTUnwrap(AchievementGroupDraft(title: "  ", members: Set(GroupCreationTransport.members)))
        let request = try jellyfin.request(.createMessageGroup(emptyName))
        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertTrue(json["Title"] is NSNull)
        XCTAssertNil(AchievementGroupDraft(title: String(repeating: "a", count: 101), members: Set(GroupCreationTransport.members)))
        XCTAssertNil(AchievementGroupDraft(title: "", members: [GroupCreationTransport.members[0]]))
        XCTAssertThrowsError(try client(.plex).request(.createMessageGroup(draft)))
        XCTAssertThrowsError(try client(.jellyfin, userID: GroupCreationTransport.members[0]).request(.createMessageGroup(draft)))
    }

    @MainActor
    func testUncertainGroupNeverRepeatsThePostAndOnlyReopensAnExactNewGroup() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let draft = try XCTUnwrap(AchievementGroupDraft(title: "Movie Crew", members: Set(GroupCreationTransport.members)))
        for mode in [GroupCreationTransport.Mode.uncertain, .wrongOwner] {
            let fixture = GroupCreationTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupCreationState()
            let result = await state.create(draft, client: jellyfin, configuration: configuration, whileCurrent: { true })
            XCTAssertNil(result)
            XCTAssertTrue(state.isUnconfirmed)
            let retry = await state.create(draft, client: jellyfin, configuration: configuration, whileCurrent: { true })
            XCTAssertNil(retry)
            let recovered = await state.check(client: jellyfin, configuration: configuration, whileCurrent: { true })
            XCTAssertEqual(recovered?.thread.id, mode == .uncertain ? GroupCreationTransport.id : nil)
            XCTAssertEqual(state.isUnconfirmed, mode == .wrongOwner)
            let writes = await fixture.posts
            XCTAssertEqual(writes, 1)
        }
    }

    @MainActor
    func testNewGroupRejectsBlockedOrRetiredPreflightWithoutPosting() async throws {
        let configuration = try decode(AchievementConfiguration.self, "{}")
        let draft = try XCTUnwrap(AchievementGroupDraft(title: "Movie Crew", members: Set(GroupCreationTransport.members)))
        for mode in [GroupCreationTransport.Mode.blocked, .created] {
            let fixture = GroupCreationTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupCreationState()
            var scopeChecks = 0
            let result = await state.create(draft, client: jellyfin, configuration: configuration, whileCurrent: {
                scopeChecks += 1
                return mode == .blocked || scopeChecks < 3
            })
            XCTAssertNil(result)
            XCTAssertFalse(state.isUnconfirmed)
            let writes = await fixture.posts
            XCTAssertEqual(writes, 0)
        }
    }

    @MainActor
    func testGroupRenameRefreshesMetadataAndInboxForAnyCurrentParticipant() async throws {
        let fixture = GroupRenameTransport(mode: .saved)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementGroupInfoState()
        let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
        let unchanged = await state.rename(group, in: inbox.id, from: "Film Club", to: " Film Club ",
                                           client: jellyfin, messages: messages, whileCurrent: { true })
        XCTAssertNil(unchanged)
        let saved = await state.rename(group, in: inbox.id, from: "Film Club", to: " Weekend Club ",
                                       client: jellyfin, messages: messages, whileCurrent: { true })
        XCTAssertEqual(saved?.conversation.title, "Weekend Club")
        XCTAssertEqual(messages.inbox?.id, inbox.id)
        XCTAssertTrue(messages.inbox?.stillContains(group) == true)
        XCTAssertEqual(messages.inbox?.threads.first?.title, "Weekend Club")
        XCTAssertEqual(state.notice(for: group.id), .updated)
        let writes = await fixture.posts
        XCTAssertEqual(writes, 1)

        let blank = try jellyfin.request(.renameMessageGroup(group.id, title: " "))
        let body = try XCTUnwrap(blank.httpBody)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["Title": ""])
        XCTAssertThrowsError(try client(.plex).request(.renameMessageGroup(group.id, title: "Weekend Club")))
        XCTAssertThrowsError(try jellyfin.request(.renameMessageGroup("../other", title: "Weekend Club")))
        XCTAssertThrowsError(try jellyfin.request(.renameMessageGroup(group.id, title: String(repeating: "a", count: 101))))
    }

    @MainActor
    func testGroupRenameDoesNotPostAfterMembershipTitleOrProfileChanges() async throws {
        for mode in [GroupRenameTransport.Mode.changedTitle, .changedMembers, .saved] {
            let fixture = GroupRenameTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            var scopeChecks = 0
            let result = await state.rename(group, in: inbox.id, from: "Film Club", to: "Weekend Club",
                                            client: jellyfin, messages: messages, whileCurrent: {
                scopeChecks += 1
                return mode != .saved || scopeChecks < 3
            })
            XCTAssertEqual(result?.conversation.title, mode == .changedTitle ? "Changed elsewhere" : nil)
            XCTAssertFalse(state.hasPendingRename(for: group.id))
            let writes = await fixture.posts
            XCTAssertEqual(writes, 0)
        }
    }

    @MainActor
    func testGroupRenameOnlyRechecksAfterAnUncertainReceipt() async throws {
        for mode in [GroupRenameTransport.Mode.uncertain, .staleSummary] {
            let fixture = GroupRenameTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            let result = await state.rename(group, in: inbox.id, from: "Film Club", to: "Weekend Club",
                                            client: jellyfin, messages: messages, whileCurrent: { true })
            XCTAssertNil(result)
            XCTAssertTrue(state.hasPendingRename(for: group.id))
            let retry = await state.rename(group, in: inbox.id, from: "Film Club", to: "Weekend Club",
                                           client: jellyfin, messages: messages, whileCurrent: { true })
            XCTAssertNil(retry)
            let checked = await state.check(group, in: inbox.id, client: jellyfin, messages: messages, whileCurrent: { true })
            XCTAssertEqual(checked?.conversation.title, mode == .uncertain ? "Weekend Club" : nil)
            XCTAssertEqual(state.hasPendingRename(for: group.id), mode == .staleSummary)
            let writes = await fixture.posts
            XCTAssertEqual(writes, 1)
        }
    }

    @MainActor
    private func groupInfoFixture(_ client: AchievementsClient) async throws
        -> (AchievementMessagesState, AchievementMessagesInbox, AchievementMessageThread) {
        let state = AchievementMessagesState()
        let config = try decode(AchievementConfiguration.self, "{}")
        await state.load(client: client, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(state.inbox)
        return (state, inbox, try XCTUnwrap(inbox.threads.first))
    }

    @MainActor
    func testGroupMemberAdditionVerifiesExactRosterForAnOrdinaryParticipant() async throws {
        let fixture = GroupAdditionTransport(mode: .added)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let config = try decode(AchievementConfiguration.self, "{}")
        let state = AchievementGroupInfoState()
        let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
        let candidate = try GroupAdditionTransport.candidate()
        let updated = await state.addMember(candidate, to: group, in: inbox.id, client: jellyfin,
                                            configuration: config, messages: messages, whileCurrent: { true })
        XCTAssertEqual(updated?.thread.id, group.id)
        XCTAssertEqual(Set(updated?.thread.participantIDs ?? []), Set(group.participantIDs + [candidate.id]))
        let confirmation = try XCTUnwrap(updated)
        XCTAssertTrue(confirmation.snapshot.conversation.matches(confirmation.thread, viewer: "user1"))
        let writes = await fixture.posts
        XCTAssertEqual(writes, 1)
        let request = try jellyfin.request(.addMessageGroupMember(group.id, person: candidate.id))
        XCTAssertNil(request.httpBody)
        XCTAssertThrowsError(try jellyfin.request(.addMessageGroupMember(group.id, person: "../other")))
        XCTAssertThrowsError(try client(.plex).request(.addMessageGroupMember(group.id, person: candidate.id)))
        XCTAssertThrowsError(try client(.jellyfin, userID: candidate.id).request(.addMessageGroupMember(group.id, person: candidate.id)))
    }

    @MainActor
    func testGroupMemberAdditionRejectsBlockedLostFriendStaleRosterAndRetiredProfileBeforeWriting() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let candidate = try GroupAdditionTransport.candidate()
        for mode in [GroupAdditionTransport.Mode.blocked, .lostFriend, .staleRoster, .added] {
            let fixture = GroupAdditionTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            var scopeChecks = 0
            let updated = await state.addMember(candidate, to: group, in: inbox.id, client: jellyfin,
                                                configuration: config, messages: messages, whileCurrent: {
                scopeChecks += 1
                return mode != .added || scopeChecks < 3
            })
            XCTAssertNil(updated)
            XCTAssertFalse(state.hasPendingAddition(for: group.id))
            let writes = await fixture.posts
            XCTAssertEqual(writes, 0)
        }
    }

    @MainActor
    func testUncertainGroupAdditionNeverRepeatsThePostAndRequiresExactUpdatedMembership() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let candidate = try GroupAdditionTransport.candidate()
        for mode in [GroupAdditionTransport.Mode.lostReceipt, .differentRoster] {
            let fixture = GroupAdditionTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            let update = await state.addMember(candidate, to: group, in: inbox.id, client: jellyfin,
                                               configuration: config, messages: messages, whileCurrent: { true })
            XCTAssertNil(update)
            XCTAssertTrue(state.hasPendingAddition(for: group.id))
            let retry = await state.addMember(candidate, to: group, in: inbox.id, client: jellyfin,
                                              configuration: config, messages: messages, whileCurrent: { true })
            XCTAssertNil(retry)
            let checked = await state.checkMember(in: group, inboxID: inbox.id, client: jellyfin,
                                                  messages: messages, whileCurrent: { true })
            XCTAssertEqual(checked?.thread.id, mode == .lostReceipt ? group.id : nil)
            XCTAssertEqual(state.hasPendingAddition(for: group.id), mode == .differentRoster)
            let writes = await fixture.posts
            XCTAssertEqual(writes, 1)
        }
    }

    func testGroupRemovalRolesMatchThePinnedOwnerAndDelegatedAdminRules() throws {
        let owner = String(repeating: "a", count: 32)
        let admin = String(repeating: "b", count: 32)
        let otherAdmin = String(repeating: "c", count: 32)
        let person = String(repeating: "d", count: 32)
        let group = try decode(AchievementMessageConversation.self, """
            {"id":"22222222222222222222222222222222","type":"group","title":"Film Club",
             "participantIds":["\(owner)","\(admin)","\(otherAdmin)","\(person)"],"createdByUserId":"\(owner)",
             "adminIds":["\(admin)","\(otherAdmin)"]}
            """)
        XCTAssertTrue(group.canRemoveMember(admin, by: owner))
        XCTAssertTrue(group.canRemoveMember(person, by: admin))
        XCTAssertFalse(group.canRemoveMember(owner, by: admin))
        XCTAssertFalse(group.canRemoveMember(otherAdmin, by: admin))
        XCTAssertFalse(group.canRemoveMember(person, by: person))
        XCTAssertFalse(group.canRemoveMember(admin, by: person))
        XCTAssertFalse(group.canRemoveMember("outside", by: owner))
    }

    @MainActor
    func testGroupRemovalUsesExactDeleteAndContinuesWithTheVerifiedRoster() async throws {
        let fixture = GroupRemovalTransport(mode: .survives)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementGroupInfoState()
        let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
        let target = GroupRemovalTransport.target
        let outcome = await state.removeMember(target, from: group, in: inbox.id, expectsDissolution: false, client: jellyfin,
                                               messages: messages, whileCurrent: { true })
        guard case .roster(let update)? = outcome else { return XCTFail("Expected the same group with the smaller roster.") }
        XCTAssertEqual(update.thread.id, group.id)
        XCTAssertEqual(Set(update.thread.participantIDs), Set(group.participantIDs).subtracting([target]))
        XCTAssertEqual(state.removalNotice(for: group.id), .removed)
        let writes = await fixture.deletes
        XCTAssertEqual(writes, 1)
        let request = try jellyfin.request(.removeMessageGroupMember(group.id, person: target))
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertNil(request.httpBody)
        XCTAssertThrowsError(try jellyfin.request(.removeMessageGroupMember(group.id, person: "../other")))
        XCTAssertThrowsError(try jellyfin.request(.removeMessageGroupMember(group.id, person: "user1")))
        XCTAssertThrowsError(try client(.plex).request(.removeMessageGroupMember(group.id, person: target)))
    }

    @MainActor
    func testGroupRemovalRevalidatesPermissionRosterProfileAndExplicitDissolution() async throws {
        for mode in [GroupRemovalTransport.Mode.roleLost, .rosterChanged, .survives, .dissolves] {
            let fixture = GroupRemovalTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            var scopeChecks = 0
            let outcome = await state.removeMember(GroupRemovalTransport.target, from: group, in: inbox.id,
                                                   expectsDissolution: false, client: jellyfin, messages: messages,
                                                   whileCurrent: { scopeChecks += 1; return mode != .survives || scopeChecks < 3 })
            XCTAssertNil(outcome)
            XCTAssertFalse(state.hasPendingRemoval(for: group.id))
            let count = await fixture.deletes
            XCTAssertEqual(count, 0)
        }
    }

    @MainActor
    func testMissingGroupMustBeConfirmedByBothInboxAndScopedMetadataWithoutRepeatingDelete() async throws {
        for mode in [GroupRemovalTransport.Mode.dissolves, .ambiguousDenial, .staleInbox] {
            let fixture = GroupRemovalTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            let result = await state.removeMember(GroupRemovalTransport.target, from: group, in: inbox.id,
                                                  expectsDissolution: true, client: jellyfin, messages: messages,
                                                  whileCurrent: { true })
            XCTAssertNil(result)
            XCTAssertTrue(state.hasPendingRemoval(for: group.id))
            let retry = await state.removeMember(GroupRemovalTransport.target, from: group, in: inbox.id,
                                                 expectsDissolution: true, client: jellyfin, messages: messages,
                                                 whileCurrent: { true })
            XCTAssertNil(retry)
            let checked = await state.checkRemoval(in: group, inboxID: inbox.id, client: jellyfin, messages: messages,
                                                   whileCurrent: { true })
            if mode == .dissolves {
                guard case .closed(let latest)? = checked else { return XCTFail("Expected verified room exit.") }
                XCTAssertFalse(latest.threads.contains { $0.id == group.id })
            } else {
                XCTAssertNil(checked)
            }
            XCTAssertEqual(state.hasPendingRemoval(for: group.id), mode != .dissolves)
            let count = await fixture.deletes
            XCTAssertEqual(count, 1)
        }
    }

    func testGroupLeaveDescribesThePinnedOwnerAndDelegatedAdminConsequences() throws {
        let group = try decode(AchievementMessageConversation.self, """
            {"id":"22222222222222222222222222222222","type":"group","title":"Film Club",
             "participantIds":["user1","user2","user3"],"createdByUserId":"user1","adminIds":["user2"]}
            """)
        XCTAssertEqual(group.leaveConsequence(for: "user1"), .ownerRemainsRecorded)
        XCTAssertEqual(group.leaveConsequence(for: "user2"), .losesAdminRole)
        XCTAssertEqual(group.leaveConsequence(for: "user3"), .ordinary)
        XCTAssertNil(group.leaveConsequence(for: "outsider"))
        let pair = try decode(AchievementMessageConversation.self, """
            {"id":"22222222222222222222222222222222","type":"group","participantIds":["user1","user2"],"createdByUserId":"user2"}
            """)
        XCTAssertEqual(pair.leaveConsequence(for: "user1"), .dissolves)
        let direct = try decode(AchievementMessageConversation.self, """
            {"id":"22222222222222222222222222222222","type":"dm","participantIds":["user1","user2"]}
            """)
        XCTAssertNil(direct.leaveConsequence(for: "user1"))
    }

    @MainActor
    func testGroupLeaveDerivesTheTargetFromTheSignedViewerAndVerifiesExit() async throws {
        let fixture = GroupLeaveTransport(mode: .survives)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let state = AchievementGroupInfoState()
        let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
        let verified = await state.leaveGroup(group, in: inbox.id, confirmed: .ownerRemainsRecorded, client: jellyfin,
                                              messages: messages, whileCurrent: { true })
        XCTAssertTrue(try XCTUnwrap(verified).threads.isEmpty)
        XCTAssertFalse(state.hasPendingLeave(for: group.id))
        let count = await fixture.deletes
        XCTAssertEqual(count, 1)
        let request = try jellyfin.request(.leaveMessageGroup(group.id))
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertTrue(request.url?.path.hasSuffix("/members/user1") == true)
        XCTAssertNil(request.httpBody)
        XCTAssertThrowsError(try jellyfin.request(.leaveMessageGroup("../other")))
        XCTAssertThrowsError(try client(.plex).request(.leaveMessageGroup(group.id)))
    }

    @MainActor
    func testGroupLeaveRevalidatesTheConfirmedConsequenceRosterAndViewer() async throws {
        for mode in [GroupLeaveTransport.Mode.survives, .missingMember, .dissolves, .ownerChanged] {
            let fixture = GroupLeaveTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            var scopeChecks = 0
            let result = await state.leaveGroup(group, in: inbox.id, confirmed: .ownerRemainsRecorded, client: jellyfin,
                                                messages: messages, whileCurrent: {
                scopeChecks += 1
                return mode != .survives || scopeChecks < 3
            })
            XCTAssertNil(result)
            XCTAssertFalse(state.hasPendingLeave(for: group.id))
            let count = await fixture.deletes
            XCTAssertEqual(count, 0)
        }
    }

    @MainActor
    func testGroupLeaveNeverRepeatsAnUnconfirmedDeleteOrExitsOnAnAmbiguousRead() async throws {
        for mode in [GroupLeaveTransport.Mode.dissolves, .ambiguousDenial, .staleInbox, .stillMember] {
            let fixture = GroupLeaveTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let state = AchievementGroupInfoState()
            let (messages, inbox, group) = try await groupInfoFixture(jellyfin)
            let result = await state.leaveGroup(group, in: inbox.id, confirmed: .dissolves, client: jellyfin,
                                                messages: messages, whileCurrent: { true })
            XCTAssertNil(result)
            XCTAssertTrue(state.hasPendingLeave(for: group.id))
            let retry = await state.leaveGroup(group, in: inbox.id, confirmed: .dissolves, client: jellyfin,
                                               messages: messages, whileCurrent: { true })
            XCTAssertNil(retry)
            let verified = await state.checkLeave(in: group, inboxID: inbox.id, client: jellyfin, messages: messages,
                                                  whileCurrent: { true })
            XCTAssertEqual(verified?.threads.isEmpty, mode == .dissolves ? true : nil)
            XCTAssertEqual(state.hasPendingLeave(for: group.id), mode != .dissolves)
            let count = await fixture.deletes
            XCTAssertEqual(count, 1)
        }
    }

    private static let photoPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAQAAAADCAIAAAA7ljmRAAAAGElEQVR4nGPYIhcVsM9IKmrfrzsiDDg5ADwyEJlmVNqeAAAAAElFTkSuQmCC")!

    func testFriendsPhotoUsesOnlyTheAuthenticatedPluginRouteAndValidMediaTypes() throws {
        let jellyfin = client(.jellyfin)
        let request = try jellyfin.request(.messageAttachment("photo-fixture"))
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/attachments/photo-fixture")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        for invalid in ["../image", "https://example.invalid/photo", "photo%2Fother", "photo?api_key=x", String(repeating: "z", count: 65)] {
            XCTAssertThrowsError(try jellyfin.request(.messageAttachment(invalid)))
        }
        XCTAssertThrowsError(try client(.emby).request(.messageAttachment("photo-fixture")))
        let image = try AchievementPhotoReader.decode(Self.photoPNG, mime: "image/png")
        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.height, 3)
        XCTAssertThrowsError(try AchievementPhotoReader.decode(Self.photoPNG, mime: "image/jpeg"))
        XCTAssertThrowsError(try AchievementPhotoReader.decode(Self.photoPNG, mime: "text/html"))
        XCTAssertThrowsError(try AchievementPhotoReader.decode(Self.photoPNG.prefix(28), mime: "image/png"))
    }

    func testFriendsPhotoDecodesTheOtherPinnedAttachmentFormats() throws {
        let previews = [
            ("image/jpeg", 4, "/9j/4AAQSkZJRgABAgAAAQABAAD//gAPTGF2YzYzLjEuMTAxAP/bAEMACAQEBAQEBQUFBQUFBgYGBgYGBgYGBgYGBgcHBwgICAcHBwYGBwcICAgICQkJCAgICAkJCgoKDAwLCw4ODhERFP/EAEwAAQEAAAAAAAAAAAAAAAAAAAAHAQEBAAAAAAAAAAAAAAAAAAAFBxABAAAAAAAAAAAAAAAAAAAAABEBAAAAAAAAAAAAAAAAAAAAAP/AABEIAAQABAMBIgACEQADEQD/2gAMAwEAAhEDEQA/AI4Av4p//9k="),
            ("image/gif", 4, "R0lGODlhBAAEAPcfMQAAACQAAEgAAGwAAJAAALQAANgAAPwAAAAkACQkAEgkAGwkAJAkALQkANgkAPwkAABIACRIAEhIAGxIAJBIALRIANhIAPxIAABsACRsAEhsAGxsAJBsALRsANhsAPxsAACQACSQAEiQAGyQAJCQALSQANiQAPyQAAC0ACS0AEi0AGy0AJC0ALS0ANi0APy0AADYACTYAEjYAGzYAJDYALTYANjYAPzYAAD8ACT8AEj8AGz8AJD8ALT8ANj8APz8AAAAVSQAVUgAVWwAVZAAVbQAVdgAVfwAVQAkVSQkVUgkVWwkVZAkVbQkVdgkVfwkVQBIVSRIVUhIVWxIVZBIVbRIVdhIVfxIVQBsVSRsVUhsVWxsVZBsVbRsVdhsVfxsVQCQVSSQVUiQVWyQVZCQVbSQVdiQVfyQVQC0VSS0VUi0VWy0VZC0VbS0Vdi0Vfy0VQDYVSTYVUjYVWzYVZDYVbTYVdjYVfzYVQD8VST8VUj8VWz8VZD8VbT8Vdj8Vfz8VQAAqiQAqkgAqmwAqpAAqrQAqtgAqvwAqgAkqiQkqkgkqmwkqpAkqrQkqtgkqvwkqgBIqiRIqkhIqmxIqpBIqrRIqthIqvxIqgBsqiRsqkhsqmxsqpBsqrRsqthsqvxsqgCQqiSQqkiQqmyQqpCQqrSQqtiQqvyQqgC0qiS0qki0qmy0qpC0qrS0qti0qvy0qgDYqiTYqkjYqmzYqpDYqrTYqtjYqvzYqgD8qiT8qkj8qmz8qpD8qrT8qtj8qvz8qgAA/yQA/0gA/2wA/5AA/7QA/9gA//wA/wAk/yQk/0gk/2wk/5Ak/7Qk/9gk//wk/wBI/yRI/0hI/2xI/5BI/7RI/9hI//xI/wBs/yRs/0hs/2xs/5Bs/7Rs/9hs//xs/wCQ/ySQ/0iQ/2yQ/5CQ/7SQ/9iQ//yQ/wC0/yS0/0i0/2y0/5C0/7S0/9i0//y0/wDY/yTY/0jY/2zY/5DY/7TY/9jY//zY/wD8/yT8/0j8/2z8/5D8/7T8/9j8//z8/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQEBAAfACwAAAAABAAEAAAICwAPCBxIUKCBgQEBADs="),
            ("image/webp", 1, "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA=="),
        ]
        for (mime, size, payload) in previews {
            let image = try AchievementPhotoReader.decode(XCTUnwrap(Data(base64Encoded: payload)), mime: mime)
            XCTAssertEqual(image.width, size, mime)
            XCTAssertEqual(image.height, size, mime)
        }
    }

    func testBoundedPhotoStreamRejectsOverrunWithOrWithoutALengthHeader() async throws {
        func makeBytes() -> AsyncStream<UInt8> {
            AsyncStream { continuation in
                for byte: UInt8 in [1, 2, 3, 4] { continuation.yield(byte) }
                continuation.finish()
            }
        }
        let valid = try await MediaServer.readBoundedBody(makeBytes(), expectedLength: 4, limit: 4,
                                                           oversizedError: MediaServerError.invalidResponse)
        XCTAssertEqual(valid, Data([1, 2, 3, 4]))
        for length: Int64 in [4, -1] {
            do {
                _ = try await MediaServer.readBoundedBody(makeBytes(), expectedLength: length, limit: 3,
                                                          oversizedError: MediaServerError.invalidResponse)
                XCTFail("A bounded stream must reject an overrun.")
            } catch MediaServerError.invalidResponse {}
        }
    }

    @MainActor
    func testPhotoSelectionKeepsCaptionsAndRequiresCurrentVisibleMembership() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = ConversationHistoryTransport()
        let recorded = StatsReads()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        jellyfin.attachmentTransport = { request in
            await recorded.record(request)
            return try AchievementPhotoReader.presentation(Self.photoPNG, mime: "image/png")
        }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let thread = try XCTUnwrap(inbox.threads.first)
        let history = AchievementConversationHistoryState()
        await history.load(thread, inboxID: inbox.id, client: jellyfin, messages: messages, limit: 200, whileCurrent: { true })
        XCTAssertEqual(history.rows.first?.content, .text("Visible"))
        XCTAssertNil(history.rows[1].photo)
        XCTAssertNil(history.rows[2].photo)
        let photo = try XCTUnwrap(history.rows.first?.photo)
        let image = await history.photo(photo, in: thread, inboxID: inbox.id, client: jellyfin, messages: messages, whileCurrent: { true })
        XCTAssertNotNil(image)
        let originalCalls = await recorded.drain()
        XCTAssertEqual(originalCalls, ["/media/Plugins/AchievementBadges/attachments/photo-0"])
        await fixture.blockGrace()
        let blocked = await history.photo(photo, in: thread, inboxID: inbox.id, client: jellyfin, messages: messages,
                                          whileCurrent: { true })
        XCTAssertNil(blocked)
        let later = await recorded.drain()
        XCTAssertTrue(later.isEmpty)
        let limits = await fixture.limits
        XCTAssertEqual(limits, [200])
    }

    @MainActor
    func testRetiredPhotoSelectionDoesNotPublishEitherAHeldPreflightOrImage() async throws {
        let config = try decode(AchievementConfiguration.self, "{}")
        let fixture = ConversationHistoryTransport()
        let recorded = StatsReads()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let messages = AchievementMessagesState()
        await messages.load(client: jellyfin, configuration: config, whileCurrent: { true })
        let inbox = try XCTUnwrap(messages.inbox)
        let thread = try XCTUnwrap(inbox.threads.first)
        let history = AchievementConversationHistoryState()
        await history.load(thread, inboxID: inbox.id, client: jellyfin, messages: messages, limit: 200, whileCurrent: { true })
        let photo = try XCTUnwrap(history.rows.first?.photo)
        let began = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        jellyfin.attachmentTransport = { request in
            await recorded.record(request)
            began.continuation.yield(())
            for await _ in release.stream { break }
            return try AchievementPhotoReader.presentation(Self.photoPNG, mime: "image/png")
        }
        let activeClient = jellyfin
        var selected = true
        let pending = Task {
            await history.photo(photo, in: thread, inboxID: inbox.id, client: activeClient, messages: messages,
                                whileCurrent: { selected })
        }
        for await _ in began.stream { break }
        selected = false
        release.continuation.yield(())
        release.continuation.finish()
        began.continuation.finish()
        let late = await pending.value
        XCTAssertNil(late)
        let original = await recorded.drain()
        XCTAssertEqual(original.count, 1)

        var checks = 0
        let beforeRequest = await history.photo(photo, in: thread, inboxID: inbox.id, client: activeClient, messages: messages,
                                                whileCurrent: { checks += 1; return checks < 2 })
        XCTAssertNil(beforeRequest)
        let rejected = await recorded.drain()
        XCTAssertTrue(rejected.isEmpty)
    }

    func testPhotoComposerUsesThePinnedMultipartFieldAndNeverUsesADisplayURL() throws {
        let expected = try AchievementOutgoingPhoto.prepare(Self.photoPNG)
        let jellyfin = client(.jellyfin)
        let request = try jellyfin.request(.uploadMessageAttachment(expected))
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/attachments")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertNotNil(body.range(of: Data(#"Content-Disposition: form-data; name="file"; filename="photo.png""#.utf8)))
        XCTAssertNotNil(body.range(of: Data("Content-Type: image/png".utf8)))
        XCTAssertNotNil(body.range(of: Self.photoPNG))
        XCTAssertThrowsError(try client(.plex).request(.uploadMessageAttachment(expected)))
        XCTAssertThrowsError(try AchievementOutgoingPhoto.prepare(Data("<html>Not an image</html>".utf8)))
        XCTAssertThrowsError(try AchievementOutgoingPhoto.prepare(Data(repeating: 1, count: 8 * 1_048_576 + 1)))
    }

    @MainActor
    func testPhotoComposerSendsCaptionAndExactNewUploadReceiptOnlyOnce() async throws {
        let photo = try AchievementOutgoingPhoto.prepare(Self.photoPNG)
        let fixture = PhotoCompositionTransport(mode: .sent)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.read($0) }
        jellyfin.chatMutationTransport = { try await fixture.write($0) }
        let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
        let state = AchievementMessageDeliveryState()
        state.setDraft("  Fixture caption  ", for: thread.id)
        let confirmed = await state.sendPhoto(photo, caption: "Fixture caption", to: thread, inboxID: inbox.id, client: jellyfin,
                                              messages: messages, whileCurrent: { true })
        XCTAssertEqual(confirmed?.threadID, thread.id)
        XCTAssertEqual(confirmed?.senderID, "user1")
        XCTAssertEqual(confirmed?.text, "Fixture caption")
        XCTAssertEqual(confirmed?.attachmentID, PhotoCompositionTransport.uploadID)
        XCTAssertEqual(state.draft(for: thread.id), "")
        XCTAssertEqual(state.completedPhotoID, photo.id)
        let writes = await fixture.writes
        XCTAssertEqual(writes, ["upload", "send"])
        let repeated = await state.sendPhoto(photo, caption: "", to: thread, inboxID: inbox.id, client: jellyfin,
                                             messages: messages, whileCurrent: { true })
        XCTAssertNil(repeated)
        let after = await fixture.writes
        XCTAssertEqual(after, writes)
    }

    @MainActor
    func testPhotoComposerCanSendAPhotoWithoutACaption() async throws {
        let photo = try AchievementOutgoingPhoto.prepare(Self.photoPNG)
        let fixture = PhotoCompositionTransport(mode: .photoOnly)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.read($0) }
        jellyfin.chatMutationTransport = { try await fixture.write($0) }
        let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
        let state = AchievementMessageDeliveryState()
        let confirmed = await state.sendPhoto(photo, caption: "", to: thread, inboxID: inbox.id, client: jellyfin,
                                              messages: messages, whileCurrent: { true })
        XCTAssertEqual(confirmed?.text, "")
        XCTAssertEqual(confirmed?.attachmentID, PhotoCompositionTransport.uploadID)
        let writes = await fixture.writes
        XCTAssertEqual(writes, ["upload", "send"])
    }

    @MainActor
    func testLostPhotoUploadAndLostMessageNeverRepeatEitherWrite() async throws {
        for mode in [PhotoCompositionTransport.Mode.lostUpload, .lostSend, .wrongUploadOwner, .invalidUploadID, .wrongMessageAttachment, .membershipChanged] {
            let fixture = PhotoCompositionTransport(mode: mode)
            let photo = try AchievementOutgoingPhoto.prepare(Self.photoPNG)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let state = AchievementMessageDeliveryState()
            let result = await state.sendPhoto(photo, caption: "", to: thread, inboxID: inbox.id, client: jellyfin,
                                               messages: messages, whileCurrent: { true })
            XCTAssertNil(result)
            switch mode {
            case .lostUpload, .wrongUploadOwner, .invalidUploadID:
                XCTAssertEqual(state.photoIssue(for: photo, threadID: thread.id), .uploadUnconfirmed)
            case .lostSend, .wrongMessageAttachment:
                XCTAssertEqual(state.photoIssue(for: photo, threadID: thread.id), .deliveryUnconfirmed)
            case .membershipChanged:
                XCTAssertEqual(state.photoIssue(for: photo, threadID: thread.id), .deliveryStopped)
            case .sent, .photoOnly:
                XCTFail("Unexpected fixture mode.")
            }
            let retry = await state.sendPhoto(photo, caption: "", to: thread, inboxID: inbox.id, client: jellyfin,
                                              messages: messages, whileCurrent: { true })
            XCTAssertNil(retry)
            let reselected = try AchievementOutgoingPhoto.prepare(Self.photoPNG)
            let duplicate = await state.sendPhoto(reselected, caption: "", to: thread, inboxID: inbox.id, client: jellyfin,
                                                  messages: messages, whileCurrent: { true })
            XCTAssertNil(duplicate)
            let writes = await fixture.writes
            XCTAssertEqual(writes, [.lostSend, .wrongMessageAttachment].contains(mode) ? ["upload", "send"] : ["upload"])
            XCTAssertNil(state.completedPhotoID)
        }
    }

    func testMessageEditRenormalizesOnlyChangedTextAndUsesTheSignedViewerRoute() throws {
        let original = try MessageEditTransport.message()
        let jellyfin = client(.jellyfin)
        let request = try jellyfin.request(.messageEdit(original.id, text: "  Corrected caption  "))
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/messages/" + original.id)
        XCTAssertNil(request.url?.query)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: body), ["Text": "Corrected caption"])
        XCTAssertThrowsError(try jellyfin.request(.messageEdit(original.id, text: "   ")))
        XCTAssertThrowsError(try client(.plex).request(.messageEdit(original.id, text: "New")))
        XCTAssertFalse(original.canEdit(viewer: "other", now: MessageEditTransport.now))
        XCTAssertFalse(original.canEdit(viewer: "user1", now: MessageEditTransport.now.addingTimeInterval(86_280)))
        XCTAssertTrue(original.canEdit(viewer: "user1", now: MessageEditTransport.now))
    }

    @MainActor
    func testMessageEditReconcilesAConfirmedOrLostReceiptAgainstOnlyTheSelectedHistory() async throws {
        for mode in [MessageEditTransport.Mode.updated, .lostUpdated] {
            let fixture = MessageEditTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let original = try MessageEditTransport.message()
            let state = AchievementMessageDeliveryState()
            state.setDraft("Keep the separate composer draft", for: thread.id)
            let result = await state.editMessage(original, replacement: "Corrected caption", in: thread,
                inboxID: inbox.id, limit: 200, client: jellyfin, messages: messages,
                now: { MessageEditTransport.now }, whileCurrent: { true })
            XCTAssertEqual(result?.id, original.id)
            XCTAssertEqual(result?.threadID, original.threadID)
            XCTAssertEqual(result?.senderID, original.senderID)
            XCTAssertEqual(result?.attachmentID, original.attachmentID)
            XCTAssertEqual(result?.sentAt, original.sentAt)
            XCTAssertEqual(result?.text, "Corrected caption")
            XCTAssertEqual(result?.editedAt, MessageEditTransport.now)
            XCTAssertEqual(state.draft(for: thread.id), "Keep the separate composer draft")
            let writes = await fixture.writes
            XCTAssertEqual(writes, ["Corrected caption"])
            let scopedHistoryReads = await fixture.historyReads
            XCTAssertEqual(scopedHistoryReads, 2)
        }
    }

    @MainActor
    func testMessageEditAllowsAnAuthorizedExistingDirectThreadWithoutStartingNewDelivery() async throws {
        let fixture = MessageEditTransport(mode: .oldDirect)
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.read($0) }
        jellyfin.chatMutationTransport = { try await fixture.write($0) }
        let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
        XCTAssertEqual(thread.kind, .dm)
        let original = try MessageEditTransport.message()
        let state = AchievementMessageDeliveryState()
        let updated = await state.editMessage(original, replacement: "Corrected caption", in: thread,
            inboxID: inbox.id, limit: 200, client: jellyfin, messages: messages,
            now: { MessageEditTransport.now }, whileCurrent: { true })
        XCTAssertEqual(updated?.text, "Corrected caption")
        let writes = await fixture.writes
        XCTAssertEqual(writes, ["Corrected caption"])
    }

    @MainActor
    func testMessageEditRejectsStaleRowsAndNeverRepeatsAnUncertainWrite() async throws {
        for mode in [MessageEditTransport.Mode.stale, .lostUnchanged, .changedAttachment, .noMembership] {
            let fixture = MessageEditTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let original = try MessageEditTransport.message()
            let state = AchievementMessageDeliveryState()
            for _ in 0..<2 {
                let result = await state.editMessage(original, replacement: "Corrected caption", in: thread,
                    inboxID: inbox.id, limit: 200, client: jellyfin, messages: messages,
                    now: { MessageEditTransport.now }, whileCurrent: { true })
                XCTAssertNil(result)
            }
            let writes = await fixture.writes
            XCTAssertEqual(writes, [.stale, .noMembership].contains(mode) ? [] : ["Corrected caption"])
        }
    }

    func testMessageDeletionUsesTheExactViewerScopedDeleteRouteWithoutABody() throws {
        let message = try MessageDeletionTransport.target()
        let request = try client(.jellyfin).request(.messageDelete(message.id))
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/messages/by-id/" + message.id)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        XCTAssertThrowsError(try client(.jellyfin).request(.messageDelete("../another")))
        XCTAssertThrowsError(try client(.plex).request(.messageDelete(message.id)))
        XCTAssertFalse(message.canEdit(viewer: "user1", now: MessageEditTransport.now))
        XCTAssertTrue(message.canDelete(viewer: "user1"))
        XCTAssertFalse(message.canDelete(viewer: "other"))
    }

    @MainActor
    func testMessageDeletionReconcilesKnownAndLostReceiptsWithFullOrAnchoredHistory() async throws {
        for mode in [MessageDeletionTransport.Mode.confirmed, .lost, .lostWithAnchor, .emptyDirect] {
            let fixture = MessageDeletionTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let original = try MessageDeletionTransport.target()
            let state = AchievementMessageDeliveryState()
            state.setDraft("Keep the separate draft", for: thread.id)
            let page = await state.deleteMessage(original, in: thread, inboxID: inbox.id, limit: 3,
                                                    client: jellyfin, messages: messages, whileCurrent: { true })
            XCTAssertNotNil(page)
            XCTAssertFalse(page?.messages.contains(where: { $0.id == original.id }) ?? true)
            if mode == .lostWithAnchor { XCTAssertEqual(page?.serverCount, 3) }
            XCTAssertEqual(state.draft(for: thread.id), "Keep the separate draft")
            XCTAssertNil(state.deleteIssue(for: original))
            if mode == .emptyDirect {
                XCTAssertTrue(messages.inbox?.stillContains(thread) == true)
                XCTAssertEqual(messages.inbox?.threads.first?.lastMessage, "")
            }
            let writes = await fixture.writes
            XCTAssertEqual(writes, [original.id])
            let scopedReads = await fixture.historyReads
            XCTAssertEqual(scopedReads, 2)
        }
    }

    @MainActor
    func testMessageDeletionKeepsAnUnprovenOrForeignRowAndNeverRepeatsAnUncertainWrite() async throws {
        for mode in [MessageDeletionTransport.Mode.lostWithoutAnchor, .lostStillPresent, .removedMembership, .staleAttachment, .foreignSender] {
            let fixture = MessageDeletionTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let original = try MessageDeletionTransport.target()
            let state = AchievementMessageDeliveryState()
            for _ in 0..<2 {
                let page = await state.deleteMessage(original, in: thread, inboxID: inbox.id, limit: 3,
                                                        client: jellyfin, messages: messages, whileCurrent: { true })
                XCTAssertNil(page)
            }
            let writes = await fixture.writes
            if [.staleAttachment, .foreignSender].contains(mode) {
                XCTAssertTrue(writes.isEmpty)
                XCTAssertEqual(state.deleteIssue(for: original), .changed)
            } else {
                XCTAssertEqual(writes, [original.id])
                XCTAssertEqual(state.deleteIssue(for: original), .unconfirmed)
            }
        }
    }

    func testMessageSeenUsesLegacyReadTimeOrAnotherReaderAndIgnoresTheSender() throws {
        let seenAt = "2026-12-11T02:03:04.125Z"
        let sender = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let normalizedSender = String(repeating: "a", count: 32)
        let reader = String(repeating: "b", count: 32)
        let shapes: [(String, [String: Any], Bool)] = [
            ("no receipt", [:], false),
            ("legacy timestamp", ["readAt": seenAt], true),
            ("invalid legacy timestamp", ["readAt": "unknown"], false),
            ("another reader", ["readBy": [reader: seenAt]], true),
            ("only the same sender", ["readBy": [normalizedSender: seenAt, sender: seenAt]], false),
            ("sender and another reader", ["readBy": [normalizedSender: seenAt, reader: seenAt]], true),
            ("empty reader", ["readBy": ["": seenAt]], false),
            ("unrecognized receipt shape", ["readBy": [reader]], false),
        ]
        for (description, shape, expected) in shapes {
            var row: [String: Any] = MessageEditTransport.row()
            row["fromUserId"] = sender
            for (key, value) in shape { row[key] = value }
            let data = try JSONSerialization.data(withJSONObject: row)
            let message = try JSONDecoder().decode(AchievementConversationMessage.self, from: data)
            XCTAssertEqual(message.hasBeenSeen, expected, description)
        }
    }

    func testClearConversationUsesTheParticipantScopedRouteWithNoRequestBody() throws {
        let id = MessageEditTransport.groupID
        let request = try client(.jellyfin).request(.messageClear(id))
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/conversations/" + id + "/clear")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        XCTAssertThrowsError(try client(.jellyfin).request(.messageClear("../another")))
        XCTAssertThrowsError(try client(.plex).request(.messageClear(id)))
    }

    @MainActor
    func testClearConversationReconcilesConfirmedOrLostResponsesOnlyWithAnAuthorizedEmptyPage() async throws {
        for mode in [ConversationClearTransport.Mode.confirmed, .lostEmpty, .emptyDirect, .lostWithoutInbox] {
            let fixture = ConversationClearTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let state = AchievementMessageDeliveryState()
            state.setDraft("Keep the unsent draft", for: thread.id)
            let cleared = await state.clearConversation(thread, inboxID: inbox.id, limit: 3, client: jellyfin,
                                                        messages: messages, whileCurrent: { true })
            XCTAssertEqual(cleared?.serverCount, 0)
            XCTAssertEqual(state.draft(for: thread.id), "Keep the unsent draft")
            XCTAssertNil(state.clearIssue(for: thread.id))
            XCTAssertTrue(messages.inbox?.stillContains(thread) == true)
            XCTAssertEqual(messages.inbox?.threads.first?.lastMessage, "")
            let writes = await fixture.writes
            let reads = await fixture.historyReads
            XCTAssertEqual(writes, [thread.id])
            XCTAssertEqual(reads, 2)
        }
    }

    @MainActor
    func testClearConversationRejectsStaleMembershipAndNeverRepeatsAnUnresolvedWrite() async throws {
        for mode in [ConversationClearTransport.Mode.lateMessage, .malformedHistory, .lostScope, .changedRoster, .emptyBefore] {
            let fixture = ConversationClearTransport(mode: mode)
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.read($0) }
            jellyfin.chatMutationTransport = { try await fixture.write($0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let state = AchievementMessageDeliveryState()
            for _ in 0..<2 {
                let cleared = await state.clearConversation(thread, inboxID: inbox.id, limit: 3, client: jellyfin,
                                                            messages: messages, whileCurrent: { true })
                XCTAssertNil(cleared)
            }
            let writes = await fixture.writes
            if [.changedRoster, .emptyBefore].contains(mode) {
                XCTAssertTrue(writes.isEmpty)
            } else {
                XCTAssertEqual(writes, [thread.id])
                XCTAssertEqual(state.clearIssue(for: thread.id), .unconfirmed)
            }
        }
    }

    #if os(iOS)
    func testPhotoFilesLoadExactBytesAndRejectInvalidOrOversizedContent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let image = folder.appendingPathComponent("fixture.png")
        try Self.photoPNG.write(to: image)
        let prepared = try AchievementOutgoingPhoto.prepareFile(image)
        let fromPhotos = try AchievementOutgoingPhoto.prepare(Self.photoPNG)
        XCTAssertEqual(prepared.bytes, Self.photoPNG)
        XCTAssertEqual(prepared.digest, fromPhotos.digest)
        XCTAssertEqual(prepared.mime, "image/png")
        XCTAssertEqual(prepared.width, 4)
        XCTAssertEqual(prepared.height, 3)

        let falseImage = folder.appendingPathComponent("invalid.png")
        try Data("<html>Invalid fixture</html>".utf8).write(to: falseImage)
        XCTAssertThrowsError(try AchievementOutgoingPhoto.prepareFile(falseImage))

        let oversized = folder.appendingPathComponent("oversized.png")
        try Self.photoPNG.write(to: oversized)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(AchievementPhotoReader.maximumBytes + 1))
        try handle.close()
        XCTAssertThrowsError(try AchievementOutgoingPhoto.prepareFile(oversized))
        XCTAssertThrowsError(try AchievementOutgoingPhoto.prepareFile(folder))
        XCTAssertThrowsError(try AchievementOutgoingPhoto.prepareFile(XCTUnwrap(URL(string: "https://invalid.test/photo.png"))))
    }
    #endif

    func testAuthorizedGIFAndWebPAnimationRetainTheirFirstFrameWhenMotionIsSuppressed() throws {
        for (bytes, mime, frames, elapsed) in [
            (Self.animatedPhotoGIF, "image/gif", 4, 1.25),
            (Self.animatedPhotoWebP, "image/webp", 2, 0.75),
        ] {
            let presentation = try AchievementPhotoReader.presentation(bytes, mime: mime)
            let animation = try XCTUnwrap(presentation.animation)
            XCTAssertEqual(animation.frames.count, frames)
            XCTAssertEqual(animation.minimumInterval, 0.5, accuracy: 0.001)
            XCTAssertEqual(presentation.still.width, 32)
            XCTAssertTrue(presentation.frame(at: 0, isActive: true, reduceMotion: false) === presentation.still)
            XCTAssertFalse(presentation.frame(at: elapsed, isActive: true, reduceMotion: false) === presentation.still)
            XCTAssertTrue(presentation.frame(at: elapsed, isActive: false, reduceMotion: false) === presentation.still)
            XCTAssertTrue(presentation.frame(at: elapsed, isActive: true, reduceMotion: true) === presentation.still)
            XCTAssertThrowsError(try AchievementPhotoReader.presentation(bytes, mime: "image/png"))
        }
    }

    func testChatAnimationBudgetsRejectOverflowWithoutDiscardingAPlayableStill() throws {
        var source = AchievementPhotoReader.maximumAnimationSourcePixels
        XCTAssertTrue(AchievementPhotoReader.reserveAnimationPixels(width: 8_000, height: 5_000, remaining: &source))
        XCTAssertTrue(AchievementPhotoReader.reserveAnimationPixels(width: 8_000, height: 5_000, remaining: &source))
        XCTAssertEqual(source, 0)
        XCTAssertFalse(AchievementPhotoReader.reserveAnimationPixels(width: 1, height: 1, remaining: &source))

        var retained = AchievementPhotoReader.maximumAnimationRetainedPixels
        XCTAssertTrue(AchievementPhotoReader.reserveAnimationPixels(width: 6_000, height: 4_000, remaining: &retained))
        XCTAssertEqual(retained, 0)
        XCTAssertFalse(AchievementPhotoReader.reserveAnimationPixels(width: Int.max, height: Int.max, remaining: &retained))

        let still = try AchievementPhotoReader.decode(Self.photoPNG, mime: "image/png")
        let frameCount = AchievementPhotoReader.maximumAnimationFrames + 1
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.gif.identifier as CFString, frameCount, nil))
        for _ in 0..<frameCount { CGImageDestinationAddImage(destination, still, nil) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let sourceImage = try XCTUnwrap(CGImageSourceCreateWithData(bytes, nil))
        XCTAssertEqual(CGImageSourceGetCount(sourceImage), frameCount)
        let presentation = try AchievementPhotoReader.presentation(bytes as Data, mime: "image/gif")
        XCTAssertEqual(presentation.still.width, still.width)
        XCTAssertNil(presentation.animation)
    }

    private static let animatedPhotoGIF = Data(base64Encoded: """
    R0lGODlhIAAYAPcfMQAAACQAAEgAAGwAAJAAALQAANgAAPwAAAAkACQkAEgkAGwkAJAkALQkANgkAPwkAABIACRIAEhIAGxI
    AJBIALRIANhIAPxIAABsACRsAEhsAGxsAJBsALRsANhsAPxsAACQACSQAEiQAGyQAJCQALSQANiQAPyQAAC0ACS0AEi0AGy0
    AJC0ALS0ANi0APy0AADYACTYAEjYAGzYAJDYALTYANjYAPzYAAD8ACT8AEj8AGz8AJD8ALT8ANj8APz8AAAAVSQAVUgAVWwA
    VZAAVbQAVdgAVfwAVQAkVSQkVUgkVWwkVZAkVbQkVdgkVfwkVQBIVSRIVUhIVWxIVZBIVbRIVdhIVfxIVQBsVSRsVUhsVWxs
    VZBsVbRsVdhsVfxsVQCQVSSQVUiQVWyQVZCQVbSQVdiQVfyQVQC0VSS0VUi0VWy0VZC0VbS0Vdi0Vfy0VQDYVSTYVUjYVWzY
    VZDYVbTYVdjYVfzYVQD8VST8VUj8VWz8VZD8VbT8Vdj8Vfz8VQAAqiQAqkgAqmwAqpAAqrQAqtgAqvwAqgAkqiQkqkgkqmwk
    qpAkqrQkqtgkqvwkqgBIqiRIqkhIqmxIqpBIqrRIqthIqvxIqgBsqiRsqkhsqmxsqpBsqrRsqthsqvxsqgCQqiSQqkiQqmyQ
    qpCQqrSQqtiQqvyQqgC0qiS0qki0qmy0qpC0qrS0qti0qvy0qgDYqiTYqkjYqmzYqpDYqrTYqtjYqvzYqgD8qiT8qkj8qmz8
    qpD8qrT8qtj8qvz8qgAA/yQA/0gA/2wA/5AA/7QA/9gA//wA/wAk/yQk/0gk/2wk/5Ak/7Qk/9gk//wk/wBI/yRI/0hI/2xI
    /5BI/7RI/9hI//xI/wBs/yRs/0hs/2xs/5Bs/7Rs/9hs//xs/wCQ/ySQ/0iQ/2yQ/5CQ/7SQ/9iQ//yQ/wC0/yS0/0i0/2y0
    /5C0/7S0/9i0//y0/wDY/yTY/0jY/2zY/5DY/7TY/9jY//zY/wD8/yT8/0j8/2z8/5D8/7T8/9j8//z8/yH/C05FVFNDQVBF
    Mi4wAwEAAAAh+QQEMgAfACwAAAAAIAAYAAAITAAPCBxIsKDBgwgTKlzIsGFBAwchGpT40KHFixgzakRIkWDHgR8FhtxIsqTJ
    iCgnpjzJsqVLkCs9xnxJsybHmSJx2tzJs6LKnz4PBAQAIfkEBTIAAAAsHwAXAAEAAQAACAQAAQQEACH5BAUyAAAALAAAAAAg
    ABgAAAhKAAEBG0gQmMCCAw8iVIiwocOHECNKnEixIkSGBDEmdKjRosePIEM+7EiSo8iTKFOeLNmQpcqXMFG6LDgzps2bIWtu
    bImzp8+GAQEAIfkEBTIAAAAsHwAXAAEAAQAACAQAAQQEADs=
    """, options: .ignoreUnknownCharacters)!

    private static let animatedPhotoWebP = Data(base64Encoded: """
    UklGRtgAAABXRUJQVlA4WAoAAAACAAAAHwAAFwAAQU5JTQYAAAAAAAD/AABBTk1GUgAAAAAAAAAAAB8AABcAAPQBAAJWUDgg
    OgAAABADAJ0BKiAAGAAARwiFhYiZhIgCAgJ1qgP4A/oCCFkukHD+/W7z/+Rv4+dG/8jj//xKnuOJ4//8RoBBTk1GUgAAAAAA
    AAAAAB8AABcAAPQBAAJWUDggOgAAANACAJ0BKiAAGAAARwiFhYiZhIgCAgJ1qgP4AgghKZ5w/v9NEv/8SqfxKp/Eqn/xKp/9
    GH8MP4Yf3hA=
    """, options: .ignoreUnknownCharacters)!

    @MainActor
    func testForegroundRefreshPublishesNewRowsAndFreshMaskingWithoutReplacingHistoryOnFailure() async throws {
        let fixture = ConversationHistoryTransport()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { try await fixture.reply(to: $0) }
        let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
        let history = AchievementConversationHistoryState()
        await history.load(thread, inboxID: inbox.id, client: jellyfin, messages: messages, limit: 200, whileCurrent: { true })
        let arrived = String(repeating: "6", count: 32)
        let route = "/media/Plugins/AchievementBadges/users/user1/conversations/" + thread.id + "/messages"
        let fresh = try JSONSerialization.data(withJSONObject: ["Messages": [
            ["id": arrived, "conversationId": thread.id, "fromUserId": String(repeating: "d", count: 32), "text": "Arrived"]
        ]])
        jellyfin.transport = { request in
            if request.url?.path == route {
                XCTAssertEqual(request.url?.query, "limit=200")
                return fresh
            }
            return try await fixture.reply(to: request)
        }
        await history.refresh(thread, inboxID: inbox.id, client: jellyfin, messages: messages, whileCurrent: { true })
        XCTAssertEqual(history.rows.first?.content, .text("Arrived"))
        XCTAssertFalse(history.loadFailed)

        var failure = jellyfin
        failure.transport = { request in
            if request.url?.path == route { throw MediaServerError.http(503) }
            return try await fixture.reply(to: request)
        }
        await history.refresh(thread, inboxID: inbox.id, client: failure, messages: messages, whileCurrent: { true })
        XCTAssertEqual(history.rows.map(\.id), [arrived])
        XCTAssertFalse(history.loadFailed)

        var malformed = jellyfin
        malformed.transport = { request in
            if request.url?.path == route { return Data(#"{"Messages":[{"id":"broken"}]}"#.utf8) }
            return try await fixture.reply(to: request)
        }
        await history.refresh(thread, inboxID: inbox.id, client: malformed, messages: messages, whileCurrent: { true })
        XCTAssertEqual(history.rows.map(\.id), [arrived])

        await fixture.blockGrace()
        await history.refresh(thread, inboxID: inbox.id, client: jellyfin, messages: messages, whileCurrent: { true })
        XCTAssertEqual(history.rows.first?.author, .blocked)
        XCTAssertEqual(history.rows.first?.content, .hidden)
    }

    @MainActor
    func testHeldForegroundRefreshCannotReadAfterProfileDepartureOrReplaceANewerPage() async throws {
        enum Interruption: CaseIterable { case preflightProfile, pageProfile, localMessage }
        for interruption in Interruption.allCases {
            let fixture = ConversationHistoryTransport()
            var jellyfin = client(.jellyfin)
            jellyfin.transport = { try await fixture.reply(to: $0) }
            let (messages, inbox, thread) = try await groupInfoFixture(jellyfin)
            let history = AchievementConversationHistoryState()
            await history.load(thread, inboxID: inbox.id, client: jellyfin, messages: messages, limit: 200, whileCurrent: { true })
            let before = history.rows.map(\.id)
            let metadataRoute = "/media/Plugins/AchievementBadges/users/user1/conversations/" + thread.id
            let messageRoute = metadataRoute + "/messages"
            let began = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            let remoteReads = StatsReads()
            let latePage = try JSONSerialization.data(withJSONObject: ["Messages": [MessageEditTransport.row()]])
            jellyfin.transport = { request in
                let path = request.url?.path
                if path == messageRoute { await remoteReads.record(request) }
                let heldRoute = interruption == .preflightProfile ? metadataRoute : messageRoute
                if path == heldRoute {
                    began.continuation.yield(())
                    for await _ in release.stream { break }
                }
                if path == messageRoute { return latePage }
                return try await fixture.reply(to: request)
            }
            let client = jellyfin
            var activeProfile = true
            let pending = Task {
                await history.refresh(thread, inboxID: inbox.id, client: client, messages: messages,
                                      whileCurrent: { activeProfile })
            }
            for await _ in began.stream { break }
            let local = try MessageEditTransport.message()
            if interruption == .localMessage {
                history.appendConfirmed(local, to: thread, viewer: "user1", currentInbox: inbox)
            } else {
                activeProfile = false
            }
            release.continuation.yield(())
            release.continuation.finish()
            began.continuation.finish()
            await pending.value
            let expected = interruption == .localMessage ? before + [local.id] : before
            XCTAssertEqual(history.rows.map(\.id), expected)
            let reads = await remoteReads.drain()
            XCTAssertEqual(reads.count, interruption == .preflightProfile ? 0 : 1)
        }
    }

    func testChatPhotoZoomFollowsThePinchAnchorAndClampsAtStockLimits() {
        let viewport = CGSize(width: 400, height: 400)
        let fitted = AchievementPhotoViewportTransform.fit(CGSize(width: 2_000, height: 2_000), in: viewport)
        let zoomed = AchievementPhotoViewportTransform.identity.applying(
            magnification: 2, anchor: .init(x: 0.75, y: 0.25), translation: .zero,
            viewport: viewport, fitted: fitted
        )
        XCTAssertEqual(fitted, viewport)
        XCTAssertEqual(zoomed.scale, 2)
        XCTAssertEqual(zoomed.offset, CGSize(width: -100, height: 100))

        let maxZoom = zoomed.applying(magnification: 9, anchor: .center, translation: .zero,
                                     viewport: viewport, fitted: fitted)
        XCTAssertEqual(maxZoom.scale, 2.5)
        let restored = maxZoom.applying(magnification: 0.01, anchor: .center, translation: .zero,
                                        viewport: viewport, fitted: fitted)
        XCTAssertEqual(restored, .identity)
    }

    func testChatPhotoPanCannotExposeSpacePastTheFittedImage() {
        let viewport = CGSize(width: 400, height: 800)
        let fitted = AchievementPhotoViewportTransform.fit(CGSize(width: 4, height: 3), in: viewport)
        XCTAssertEqual(fitted, CGSize(width: 400, height: 300))
        let attemptedPan = CGSize(width: 9_000, height: -9_000)

        let stillFitted = AchievementPhotoViewportTransform.identity.applying(
            magnification: 1, anchor: .center, translation: attemptedPan, viewport: viewport, fitted: fitted
        )
        XCTAssertEqual(stillFitted, .identity)
        let zoomed = AchievementPhotoViewportTransform.identity.applying(
            magnification: 2.5, anchor: .center, translation: attemptedPan, viewport: viewport, fitted: fitted
        )
        XCTAssertEqual(zoomed.offset, CGSize(width: 300, height: 0))
        let landscape = CGSize(width: 800, height: 400)
        let landscapeFit = AchievementPhotoViewportTransform.fit(CGSize(width: 4, height: 3), in: landscape)
        let rotated = zoomed.applying(magnification: 1, anchor: .center, translation: .zero,
                                     viewport: landscape, fitted: landscapeFit)
        XCTAssertEqual(rotated.offset.width, (landscapeFit.width * zoomed.scale - landscape.width) / 2, accuracy: 0.001)
        XCTAssertEqual(rotated.offset.height, 0)
    }

    fileprivate static let messageThreadsJSON = """
        {"Threads":[{"conversationId":"11111111111111111111111111111111","type":"dm",
         "otherUserId":"dddddddddddddddddddddddddddddddd","otherUserName":"Untrusted Name",
         "participants":[{"userId":"dddddddddddddddddddddddddddddddd","userName":"Untrusted Name"}],
         "lastMessage":"Bring popcorn","lastFromMe":false,"lastAt":"2026-12-11T01:02:03.1234567Z","unreadCount":2},
         {"conversationId":"22222222222222222222222222222222","type":"dm","otherUserId":"88888888888888888888888888888888",
         "participants":[{"userId":"88888888888888888888888888888888"}],"otherUserName":"Private Name",
         "lastMessage":"Hidden preview","unreadCount":1}]}
        """

    fileprivate static let messageConversationJSON = """
        {"id":"11111111111111111111111111111111","type":"dm",
         "participantIds":["user1","dddddddddddddddddddddddddddddddd"]}
        """

    fileprivate static let blockFriendsJSON = """
        {"Friends":[{"UserId":"dddddddddddddddddddddddddddddddd","UserName":"Grace","Online":true}],
         "Incoming":[],"Outgoing":[],"SimpleMode":false}
        """

    fileprivate static let removalListJSON = """
        {"Friends":[{"UserId":"grace","UserName":"Grace","Online":true},
                    {"UserId":"unrelated","UserName":"Unrelated","Online":false}],
         "Incoming":[{"UserId":"margaret","UserName":"Margaret"}],
         "Outgoing":[{"UserId":"katherine","UserName":"Katherine"}]}
        """

    fileprivate static let cardProfileJSON = """
        {"UserId":"DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD","UserName":"Grace","CustomTitle":"Cinephile",
         "Unlocked":40,"Total":200,"Percentage":20,"Score":900,"BestWatchStreak":14,
         "Equipped":[{"Title":"Opening Night","Icon":"movie","Rarity":"Rare"},
                     {"Title":"Award Season","Icon":"stars","Rarity":"Epic"},null,{"Title":""}]}
        """

    fileprivate static let directoryFriendsJSON = """
        {"Friends":[{"UserId":"a1111111-1111-1111-1111-111111111111","UserName":"Grace","Online":true}],
         "Incoming":[{"UserId":"a2222222222222222222222222222222","UserName":"Margaret"}],
         "Outgoing":[{"UserId":"a3333333333333333333333333333333","UserName":"Katherine"}]}
        """

    fileprivate static let directoryJSON = """
        [{"Id":"a0000000000000000000000000000000","Name":"Self"},
         {"Id":"a1111111111111111111111111111111","Name":"Grace"},
         {"Id":"a2222222222222222222222222222222","Name":"Margaret"},
         {"Id":"a3333333333333333333333333333333","Name":"Katherine"},
         {"Id":"../admin","Name":"Invalid"},{"Id":"c0000000000000000000000000000000","Name":""},
         {"Id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","Name":"Barbara"},
         {"Id":"BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB","Name":"Duplicate"}]
        """

    fileprivate static let friendsJSON = """
        {"Friends":[
          {"UserId":"GRACE","UserName":"Grace","Online":true,
           "NowPlaying":{"Id":"episode","Name":"Pilot","SeriesName":"Severance"},
           "LastWatched":{"Id":"ignored","Name":"Superseded by Now Playing"}},
          {"UserId":"ada","UserName":"Ada","Online":false,
           "NowPlaying":{"Id":"private","Name":"Hidden while offline"}},
          {"UserId":"grace","UserName":"Duplicate","Online":false},
          {"UserId":"USER1","UserName":"Viewer","Online":true}, null],
         "Incoming":[{"UserId":"user4","UserName":"Margaret"},
                     {"UserId":"Grace","UserName":"Already friends"},
                     {"UserId":"../other","UserName":"Invalid"}],
         "Outgoing":[{"UserId":"user5","UserName":"Katherine"}],"SimpleMode":false}
        """

    // Covers the checked-in Flutter use route and the pinned plugin's
    // distinction between usable boosts and automatic Streak Freeze.
    func testPowerUpActivationUsesTheExactAuthenticatedBodylessRouteAndReceipt() async throws {
        var jellyfin = client(.jellyfin)
        jellyfin.powerUpMutationTransport = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/powerups/use/XpBoost")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                       httpVersion: nil, headerFields: nil))
            return (Data(Self.activationJSON.utf8), response)
        }
        let result = await jellyfin.activatePowerUp(.xpBoost)
        guard case .accepted(let receipt) = result else { return XCTFail("Expected inventory from the activation.") }
        let boost = try XCTUnwrap(receipt.slots.first(where: { $0.type == .xpBoost }))
        XCTAssertEqual(boost.count, 1)
        let expiry = try XCTUnwrap(boost.activeUntil)
        XCTAssertTrue(boost.isInEffect(at: expiry.addingTimeInterval(-1)))
        XCTAssertFalse(boost.isInEffect(at: expiry))
        XCTAssertEqual(try jellyfin.request(.activatePowerUp(.doubleCredit)).url?.lastPathComponent, "DoubleCredit")
        XCTAssertThrowsError(try jellyfin.request(.activatePowerUp(.streakFreeze)))
        XCTAssertThrowsError(try client(.emby).request(.activatePowerUp(.xpBoost)))
        XCTAssertThrowsError(try client(.plex).request(.activatePowerUp(.xpBoost)))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.activatePowerUp(.xpBoost)))
        XCTAssertThrowsError(try client(.jellyfin, userID: "").request(.activatePowerUp(.xpBoost)))

        for status in [400, 404, 200] {
            jellyfin.powerUpMutationTransport = { request in
                let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                           httpVersion: nil, headerFields: nil))
                return (Data(#"{"Message":"Already primed.","Inventory":[null]}"#.utf8), response)
            }
            switch (status, await jellyfin.activatePowerUp(.doubleCredit)) {
            case (400, .refused("Already primed.")), (404, .unavailable), (200, .failed): break
            default: XCTFail("Unexpected activation result for HTTP \(status).")
            }
        }
    }

    @MainActor
    func testPowerUpActivationPreservesTheBankAndBlocksCompetingOrRetiredWrites() async throws {
        let snapshot = try shopSnapshot()
        let state = AchievementShopState()
        await state.load(includesCatalog: true, isCurrent: { true }) { snapshot }
        let boost = try decode(AchievementPowerUpActivationReceipt.self, Self.activationJSON)
        let primed = try decode(AchievementPowerUpActivationReceipt.self,
                               #"{"Inventory":[{"Type":"DoubleCredit","Count":19,"Active":true}]}"#)
        let receipts = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<AchievementPowerUpActivationResult>.makeStream()
        var current = true
        let pending = Task {
            await state.activate(.xpBoost, isCurrent: { current }) { type in
                XCTAssertEqual(type, .xpBoost)
                receipts.continuation.yield(())
                return await reply.stream.first(where: { _ in true }) ?? .failed
            }
        }
        for await _ in receipts.stream { break }
        XCTAssertEqual(state.pendingPowerUp, .xpBoost)
        await state.activate(.xpBoost, isCurrent: { true }) { _ in
            XCTFail("A duplicate cannot post while the first use is outstanding.")
            return .failed
        }
        let pack = try XCTUnwrap(state.catalog?.items.first)
        await state.buy(pack, isCurrent: { true }) { _ in
            XCTFail("The same profile cannot purchase while a use is outstanding.")
            return .failed
        }
        current = false
        reply.continuation.yield(.accepted(boost))
        reply.continuation.finish()
        receipts.continuation.finish()
        await pending.value
        XCTAssertEqual(state.inventory?.held(.xpBoost), 2)

        current = true
        await state.activate(.xpBoost, isCurrent: { current }) { _ in .accepted(boost) }
        XCTAssertEqual(state.inventory?.held(.xpBoost), 1)
        XCTAssertTrue(state.canActivate(.xpBoost), "XP Boost may restart an active window while stock remains.")
        await state.activate(.doubleCredit, isCurrent: { current }) { _ in .accepted(primed) }
        XCTAssertEqual(state.inventory?.held(.doubleCredit), 19)
        XCTAssertFalse(state.canActivate(.doubleCredit))
        XCTAssertFalse(state.canActivate(.streakFreeze))
        XCTAssertEqual(state.inventory?.held(.streakFreeze), 1)
        XCTAssertEqual(state.inventory?.balance, 160)
    }

    @MainActor
    func testIncompletePowerUpReceiptPreservesInventoryUntilAnAuthorizedRefresh() async throws {
        let snapshot = try shopSnapshot()
        let state = AchievementShopState()
        await state.load(includesCatalog: true, isCurrent: { true }) { snapshot }
        let wrongSlot = try decode(AchievementPowerUpActivationReceipt.self,
                                  #"{"Inventory":[{"Type":"DoubleCredit","Count":1,"Active":true}]}"#)
        await state.activate(.xpBoost, isCurrent: { true }) { _ in .accepted(wrongSlot) }
        XCTAssertEqual(state.activationIssue, .failed)
        XCTAssertEqual(state.inventory?.held(.xpBoost), 2)
        XCTAssertEqual(state.inventory?.held(.doubleCredit), 20)
        XCTAssertFalse(state.canActivate(.xpBoost))
        await state.load(includesCatalog: false, isCurrent: { true }) { snapshot }
        XCTAssertTrue(state.canActivate(.xpBoost))
    }

    @MainActor
    func testCancelledPowerUpWriteRequiresFreshInventoryBeforeAnotherMutation() async throws {
        let snapshot = try shopSnapshot()
        let state = AchievementShopState()
        await state.load(includesCatalog: true, isCurrent: { true }) { snapshot }
        let receipts = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<AchievementPowerUpActivationResult>.makeStream()
        let pending = Task {
            await state.activate(.xpBoost, isCurrent: { true }) { _ in
                receipts.continuation.yield(())
                return await reply.stream.first(where: { _ in true }) ?? .failed
            }
        }
        for await _ in receipts.stream { break }
        pending.cancel()
        reply.continuation.finish()
        receipts.continuation.finish()
        await pending.value
        XCTAssertEqual(state.inventory?.held(.xpBoost), 2)
        XCTAssertFalse(state.canActivate(.xpBoost))
        XCTAssertFalse(state.canBuy(try XCTUnwrap(state.catalog?.items.first)))
        await state.load(includesCatalog: false, isCurrent: { true }) { snapshot }
        XCTAssertTrue(state.canActivate(.xpBoost))
    }

    private static let activationJSON = """
        {"Message":"XP Boost activated.","Inventory":[
          {"Type":"XpBoost","Count":1,"Active":true,"ActiveUntil":"2030-01-01T12:00:00Z"}],
          "ActiveXpBoostUntil":"2030-01-01T12:00:00Z","DoubleCreditPending":false}
        """

    func testShopUsesOnlyTheCatalogAndExactActiveProfilesPowerUps() async throws {
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.url?.query)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            switch request.url?.path {
            case "/media/Plugins/AchievementBadges/shop/catalog":
                return Data(Self.shopCatalogJSON.utf8)
            case "/media/Plugins/AchievementBadges/users/user1/powerups":
                return Data(Self.shopInventoryJSON.utf8)
            default:
                XCTFail("Unexpected achievement shop read.")
                throw MediaServerError.invalidURL
            }
        }
        let snapshot = await jellyfin.shop(includesCatalog: true)
        XCTAssertEqual(snapshot.catalog?.items.map(\.id), ["pack", "xp", "freeze"])
        XCTAssertEqual(snapshot.catalog?.items.first?.type, .xpBoost)
        XCTAssertEqual(snapshot.catalog?.items.first?.bundleSize, 3)
        XCTAssertEqual(snapshot.inventory?.balance, 160)
        XCTAssertEqual(snapshot.inventory?.slots.first?.count, 2)
        XCTAssertThrowsError(try client(.emby).request(.shopCatalog))
        XCTAssertThrowsError(try client(.plex).request(.powerUpInventory))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.shopCatalog))
        XCTAssertThrowsError(try client(.jellyfin, userID: "").request(.powerUpInventory))
    }

    func testPurchaseSendsTheExactItemAndUsesOnlyAnAuthoritativeReceipt() async throws {
        var jellyfin = client(.jellyfin)
        jellyfin.powerUpMutationTransport = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/shop/purchase")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            XCTAssertNil(request.url?.query)
            let payload = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
            XCTAssertEqual(payload, ["ItemId": "pack"])
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                       httpVersion: nil, headerFields: nil))
            return (Data(Self.shopPurchaseJSON.utf8), response)
        }
        let result = await jellyfin.purchasePowerUp("pack")
        guard case .accepted(let receipt) = result else { return XCTFail("Missing successful purchase receipt.") }
        XCTAssertEqual(receipt.balance, 30)
        XCTAssertEqual(receipt.inventoryAfter, 5)
        XCTAssertThrowsError(try jellyfin.request(.purchasePowerUp("")))
        XCTAssertThrowsError(try client(.emby).request(.purchasePowerUp("pack")))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.purchasePowerUp("pack")))

        for status in [400, 404, 200] {
            jellyfin.powerUpMutationTransport = { request in
                let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                           httpVersion: nil, headerFields: nil))
                return (Data(#"{"Message":"Not enough score."}"#.utf8), response)
            }
            switch (status, await jellyfin.purchasePowerUp("pack")) {
            case (400, .refused("Not enough score.")), (404, .unavailable), (200, .failed): break
            default: XCTFail("Unexpected result for HTTP \(status).")
            }
        }
    }

    @MainActor
    func testShopChecksAllowanceAndRejectsDuplicatesAndRetiredResults() async throws {
        let snapshot = try shopSnapshot()
        let state = AchievementShopState()
        await state.load(includesCatalog: true, isCurrent: { true }) { snapshot }
        let pack = try XCTUnwrap(state.catalog?.items.first)
        let freeze = try XCTUnwrap(state.catalog?.items.last)
        XCTAssertEqual(state.availability(for: pack), .available)
        XCTAssertEqual(state.availability(for: freeze), .inventoryFull)
        await state.buy(freeze, isCurrent: { true }) { _ in
            XCTFail("Full stock cannot start a purchase.")
            return .failed
        }
        let receipt = try decode(AchievementShopPurchaseReceipt.self, Self.shopPurchaseJSON)
        let started = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<AchievementShopPurchaseResult>.makeStream()
        var isCurrent = true
        let outstanding = Task {
            await state.buy(pack, isCurrent: { isCurrent }) { _ in
                started.continuation.yield(())
                return await reply.stream.first(where: { _ in true }) ?? .failed
            }
        }
        for await _ in started.stream { break }
        XCTAssertEqual(state.pendingItemID, pack.id)
        await state.buy(pack, isCurrent: { true }) { _ in
            XCTFail("A duplicate cannot start while the first purchase is outstanding.")
            return .failed
        }
        isCurrent = false
        reply.continuation.yield(.accepted(receipt))
        reply.continuation.finish()
        started.continuation.finish()
        await outstanding.value
        XCTAssertEqual(state.inventory?.balance, 160)
        isCurrent = true
        await state.buy(pack, isCurrent: { isCurrent }) { _ in .accepted(receipt) }
        XCTAssertEqual(state.inventory?.balance, 30)
        XCTAssertEqual(state.inventory?.slots.first?.count, 5)
        XCTAssertEqual(state.availability(for: pack), .insufficientScore)
    }

    @MainActor
    func testUnconfirmedPurchaseNeedsAFreshInventoryBeforeRetrying() async throws {
        let snapshot = try shopSnapshot()
        let state = AchievementShopState()
        await state.load(includesCatalog: true, isCurrent: { true }) { snapshot }
        let pack = try XCTUnwrap(state.catalog?.items.first)
        await state.buy(pack, isCurrent: { true }) { _ in .failed }
        XCTAssertEqual(state.inventory?.balance, 160)
        XCTAssertEqual(state.availability(for: pack), .unavailable)
        await state.buy(pack, isCurrent: { true }) { _ in
            XCTFail("An uncertain response requires an inventory reload before another purchase.")
            return .failed
        }
        await state.load(includesCatalog: true, isCurrent: { true }) { snapshot }
        await state.buy(pack, isCurrent: { true }) { _ in .refused("Not enough score.") }
        XCTAssertEqual(state.inventory?.balance, 160)
        XCTAssertEqual(state.issue, .refused("Not enough score."))
    }

    private static let shopCatalogJSON = """
        {"PowerUps":[
          {"Id":"pack","Type":"XpBoost","BundleSize":3,"PriceScore":130},
          {"Id":"xp","Type":0,"BundleSize":1,"PriceScore":50},
          {"Id":"freeze","Type":"StreakFreeze","BundleSize":1,"PriceScore":100},
          {"Id":"invalid","Type":"Unknown","BundleSize":1,"PriceScore":10},
          {"Id":"pack","Type":"XpBoost","BundleSize":3,"PriceScore":130} ],
         "Cosmetics":[{"Id":"avatar-crown","Kind":"Avatar","PriceScore":80}]}
        """
    private static let shopInventoryJSON = """
        {"ScoreBank":160,"Inventory":[
          {"Type":"XpBoost","Count":2,"Active":false},
          {"Type":"DoubleCredit","Count":20,"Active":false},
          {"Type":"StreakFreeze","Count":1,"Active":true}]}
        """
    private static let shopPurchaseJSON = #"{"Success":true,"ScoreBalanceAfter":30,"PowerUpInventoryAfter":5}"#

    private func shopSnapshot() throws -> AchievementShopSnapshot {
        AchievementShopSnapshot(inventory: try decode(AchievementPowerUpInventory.self, Self.shopInventoryJSON),
                                catalog: try decode(AchievementShopCatalog.self, Self.shopCatalogJSON))
    }

    // test/data/services/achievements_service_test.dart validates independent
    // records, watch-clock and server routes and prevents the private read.
    func testStatsReadsExactActiveProfileRoutesAndEnforcesPrivacyBeforeSending() async throws {
        let receipts = StatsReads()
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            await receipts.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            switch request.url?.lastPathComponent {
            case "records": return Data(#"{"BestWatchStreak":21,"LongestItemMinutes":201}"#.utf8)
            case "watch-clock": return Data(#"{"21":40}"#.utf8)
            case "stats": return Data(#"{"TotalUsers":6,"MostCommonBadge":"First Contact"}"#.utf8)
            default: throw MediaServerError.invalidURL
            }
        }
        let enabled = try decode(AchievementConfiguration.self, "{}")
        let full = await jellyfin.stats(configuration: enabled)
        XCTAssertEqual(full.records[.bestWatchStreak], 21)
        XCTAssertEqual(full.records[.longestItemMinutes], 201)
        XCTAssertEqual(full.watchClock[21], 40)
        XCTAssertEqual(full.server?.users, 6)
        XCTAssertEqual(full.server?.mostCommonBadge, "First Contact")
        let root = "/media/Plugins/AchievementBadges"
        let personal = ["\(root)/users/user1/records", "\(root)/users/user1/watch-clock"]
        let fullPaths = await receipts.drain()
        XCTAssertEqual(fullPaths.sorted(), (personal + ["\(root)/server/stats"]).sorted())

        let privacy = try decode(AchievementConfiguration.self, #"{"ForcePrivacyMode":true}"#)
        let privateStats = await jellyfin.stats(configuration: privacy)
        XCTAssertNil(privateStats.server)
        XCTAssertEqual(privateStats.records[.bestWatchStreak], 21)
        let privatePaths = await receipts.drain()
        XCTAssertEqual(privatePaths.sorted(), personal.sorted())
        for endpoint in [AchievementsClient.Endpoint.records, .watchClock, .serverStats] {
            XCTAssertThrowsError(try client(.emby).request(endpoint))
            XCTAssertThrowsError(try client(.plex).request(endpoint))
            XCTAssertThrowsError(try client(.jellyfin, userID: "").request(endpoint))
            XCTAssertThrowsError(try client(.jellyfin, token: "").request(endpoint))
        }
    }

    func testSparseStatsKeepKnownZeroValuesAndIgnoreUnsupportedOrInvalidCounters() async throws {
        let records = try decode(AchievementStatCounters.self, """
            {"TotalItemsWatched":0,"BestWatchStreak":21.4,"LongestItemMinutes":"201",
             "MoviesWatched":true,"TotalMinutesWatched":99,"ReservedCounter":999}
            """)
        let clock = try decode(AchievementStatCounters.self, #"{"0":0,"21":40,"24":999,"-1":1,"note":"fixture"}"#)
        let server = try decode(AchievementServerStats.self, #"{"TotalUsers":0,"TotalBadgesUnlocked":"143"}"#)
        let stats = AchievementStats(records: records, watchClock: clock, server: server)
        XCTAssertEqual(stats.records, [.totalItemsWatched: 0, .bestWatchStreak: 21])
        XCTAssertEqual(stats.watchClock, [0: 0, 21: 40])
        XCTAssertEqual(stats.hours.count, 24)
        XCTAssertEqual(stats.hours[21].activity, 40)
        XCTAssertEqual(stats.server?.users, 0)
        XCTAssertEqual(stats.server?.badgesUnlocked, 143)
        XCTAssertNil(stats.server?.itemsWatched)
        XCTAssertFalse(stats.isEmpty)

        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            if request.url?.lastPathComponent == "watch-clock" { return Data(#"{"0":0}"#.utf8) }
            if request.url?.lastPathComponent == "stats" { return Data("{}".utf8) }
            throw MediaServerError.http(404)
        }
        let empty = await jellyfin.stats(configuration: try decode(AchievementConfiguration.self, "{}"))
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(empty.server)
    }

    @MainActor
    func testStatsDoesNotPublishAnOldReadOrAClosedProfile() async throws {
        let stale = AchievementStats(records: try decode(AchievementStatCounters.self, #"{"BestWatchStreak":777}"#))
        let fresh = AchievementStats(records: try decode(AchievementStatCounters.self, #"{"BestWatchStreak":21}"#))
        let state = AchievementStatsState()
        let receipts = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<AchievementStats>.makeStream()
        let pending = Task {
            await state.load(isCurrent: { true }) {
                receipts.continuation.yield(())
                return await reply.stream.first(where: { _ in true }) ?? stale
            }
        }
        for await _ in receipts.stream { break }
        await state.load(isCurrent: { true }) { fresh }
        reply.continuation.yield(stale)
        reply.continuation.finish()
        receipts.continuation.finish()
        await pending.value
        XCTAssertEqual(state.stats?.records[.bestWatchStreak], 21)

        var isCurrent = true
        await state.load(isCurrent: { isCurrent }) {
            isCurrent = false
            return stale
        }
        await state.load(isCurrent: { isCurrent }) {
            XCTFail("A closed profile cannot fetch stats.")
            return stale
        }
        XCTAssertEqual(state.stats?.records[.bestWatchStreak], 21)
    }

    private actor StatsReads {
        private var paths: [String] = []

        func record(_ request: URLRequest) { paths.append(request.url?.path ?? "") }

        func drain() -> [String] {
            let result = paths
            paths = []
            return result
        }
    }

    // test/support/achievement_plugin_fake.dart and test/data/services/achievements_service_test.dart
    func testUsesTheSignedInJellyfinUserForPluginRoutes() throws {
        let client = client(.jellyfin)
        let config = try client.request(.publicConfig)
        XCTAssertEqual(config.url?.path, "/media/Plugins/AchievementBadges/public-config")
        XCTAssertTrue(config.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let login = try client.request(.loginPing)
        XCTAssertEqual(login.httpMethod, "POST")
        XCTAssertEqual(login.url?.path, "/media/Plugins/AchievementBadges/users/user1/login-ping")
        XCTAssertEqual(try client.request(.badges).url?.lastPathComponent, "user1")
        let chase = try client.request(.chase("binge-titan"))
        XCTAssertEqual(chase.url?.path, "/media/Plugins/AchievementBadges/users/user1/chase/binge-titan")
        XCTAssertEqual(chase.url?.query, "limit=10")
        XCTAssertThrowsError(try self.client(.emby).request(.publicConfig))
    }

    // test/ui/screens/settings/achievements_panel_test.dart
    func testReadsRankScoreAndProgressFromThePluginFixture() throws {
        let summary = try decode(AchievementSummary.self, """
            {"Unlocked":12,"Total":200,"Percentage":"6.0","Score":"430","CurrentWatchStreak":3,"BestWatchStreak":9}
            """)
        XCTAssertEqual(summary.unlocked, 12)
        XCTAssertEqual(summary.total, 200)
        XCTAssertEqual(summary.score, 430)
        XCTAssertEqual(summary.progress, 0.06, accuracy: 0.001)
        XCTAssertEqual(summary.bestWatchStreak, 9)

        let rank = try decode(AchievementRank.self, """
            {"Score":430,"Tier":{"Name":"Viewer","MinScore":300,"Icon":"visibility"},
            "NextTier":{"Name":"Regular","MinScore":700},"ProgressToNext":32}
            """)
        XCTAssertEqual(rank.tier?.name, "Viewer")
        XCTAssertEqual(rank.remainingPoints, 270)
        XCTAssertEqual(rank.nextTier?.name, "Regular")
        XCTAssertEqual(rank.progress, 0.32, accuracy: 0.001)
    }

    // test/ui/screens/settings/achievements_panel_test.dart
    func testFiltersByStatusAndDoesNotExposeMaskedBadges() throws {
        let badges = try decode([AchievementBadge].self, """
            [{"Id":"first-contact","Title":"First Contact","Category":"Getting Started","Unlocked":true},
            {"Id":"binge-titan","Title":"Binge Titan","Category":"Binge","Rarity":"Epic","CurrentValue":4,"TargetValue":10},
            {"Id":"deep-cut","Title":"???","Description":"Hidden server text","Category":"Hidden","CurrentValue":1,"TargetValue":2}]
            """)
        let groups = AchievementBadgeFilter.locked.groups(badges)
        XCTAssertEqual(groups.map(\.name), ["Binge", "Hidden"])
        XCTAssertEqual(groups.first?.badges.first?.progress ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(groups.first?.badges.first?.score, 60)
        let secret = try XCTUnwrap(groups.last?.badges.first)
        XCTAssertEqual(secret.displayTitle, "Hidden achievement")
        XCTAssertNil(secret.visibleDescription)
        XCTAssertFalse(secret.canShowChase)
        XCTAssertEqual(AchievementBadgeFilter.unlocked.groups(badges).map(\.name), ["Getting Started"])
    }

    // test/data/services/achievements_service_test.dart
    func testReadsCurrentBadgeProgressAndSuggestedTitlesFromChase() throws {
        let chase = try decode(AchievementChase.self, """
            {"Progress":{"Current":4,"Target":10},"Items":[{"Id":"item-1","Name":"Trolls Band Together",
            "Type":"Movie","Year":2023,"RunTimeMinutes":91},{"Id":"item-2","Name":"Pilot","Type":"Episode",
            "Year":2026,"RunTimeMinutes":24}]}
            """)
        XCTAssertEqual(chase.current, 4)
        XCTAssertEqual(chase.target, 10)
        XCTAssertEqual(chase.items.map(\.name), ["Trolls Band Together", "Pilot"])
        XCTAssertEqual(chase.items.first?.metadata, "Movie · 2023 · 91 min")
        XCTAssertEqual(chase.items.last?.runtimeMinutes, 24)
    }

    func testLeaderboardPermissionsAndLibraryProgressFollowPluginSettings() throws {
        let enabled = try decode(AchievementConfiguration.self, #"{"LeaderboardEnabled":true}"#)
        let disabled = try decode(AchievementConfiguration.self, #"{"LeaderboardEnabled":false}"#)
        let privateMode = try decode(AchievementConfiguration.self, #"{"ForcePrivacyMode":true}"#)
        XCTAssertTrue(enabled.showsLeaderboard)
        XCTAssertFalse(disabled.showsLeaderboard)
        XCTAssertFalse(privateMode.showsLeaderboard)
        let libraries = try decode(AchievementLibraryCompletion.self, """
            {"LibraryCompletionPercents":{"Movies":63,"Shows":12.4,"Out of Range":110}}
            """)
        XCTAssertEqual(libraries.rows.map(\.name), ["Movies", "Out of Range", "Shows"])
        XCTAssertEqual(libraries.rows.map(\.percent), [63, 100, 12])
    }

    // The Flutter service loads the profile's quests only when public config
    // allows them, then groups them by the server's Daily and Weekly arrays.
    func testQuestsUseOnlyTheAuthenticatedJellyfinUserRoute() throws {
        let request = try client(.jellyfin).request(.quests)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/quests")
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertThrowsError(try client(.emby).request(.quests))
        XCTAssertThrowsError(try client(.plex).request(.quests))
        XCTAssertThrowsError(try client(.jellyfin, userID: "").request(.quests))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.quests))
        let oldPlugin = try decode(AchievementConfiguration.self, "{}")
        let disabled = try decode(AchievementConfiguration.self, #"{"QuestsEnabled":false}"#)
        let privacy = try decode(AchievementConfiguration.self, #"{"QuestsEnabled":true,"ForcePrivacyMode":true}"#)
        XCTAssertTrue(oldPlugin.showsQuests)
        XCTAssertFalse(disabled.showsQuests)
        XCTAssertTrue(privacy.showsQuests)
    }

    func testQuestsDecodeServerProgressRewardsAndCompletionInPeriodOrder() throws {
        let quests = try decode(AchievementQuests.self, """
            {"Daily":[
              {"Id":"today-partial","Title":"First today","Description":"Watch.","Icon":"play_circle","Reward":"25",
               "Current":"2","Target":5,"Completed":false},null,
              {"Id":"today-done","Title":"Second today","Reward":30,"Current":1,"Target":5,"Completed":true},
              {"Id":"today-partial","Title":"Duplicate quest"}
             ],
             "Weekly":[
              {"Id":"week-no-target","Title":"No weekly target","Current":6},
              {"Id":"week-over-target","Title":"Above target","Current":9,"Target":4,"Completed":false}
             ]}
            """)
        XCTAssertEqual(quests.daily.map(\.title), ["First today", "Second today"])
        XCTAssertEqual(quests.daily.first?.description, "Watch.")
        XCTAssertEqual(quests.daily.first?.reward, 25)
        XCTAssertEqual(quests.daily.first?.progress ?? -1, 0.4, accuracy: 0.001)
        XCTAssertEqual(quests.daily.last?.progress, 1)
        XCTAssertEqual(quests.weekly.map(\.progress), [0, 1])
        XCTAssertEqual(quests.completedCount, 1)
        XCTAssertFalse(quests.isEmpty)
        XCTAssertTrue(try decode(AchievementQuests.self, #"{"Daily":null}"#).isEmpty)
    }

    // The Flutter service sends an empty POST, keeps the two allowances
    // independent, and uses the replacement list returned by the server.
    func testQuestRerollUsesTheAuthorizedPeriodRouteAndDecodesReplacement() async throws {
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/quests/daily/reroll")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            return Data(#"{"RerollsRemaining":0,"Quests":[{"Id":"fresh","Title":"A fresh day","Current":0,"Target":3}]}"#.utf8)
        }
        let result = await jellyfin.rerollQuests(for: .daily)
        guard case .rerolled(let response) = result else { return XCTFail("Expected replacement quests.") }
        XCTAssertEqual(response.quests.map(\.title), ["A fresh day"])
        XCTAssertEqual(response.rerollsRemaining, 0)
        let weekly = try jellyfin.request(.rerollQuests(.weekly))
        XCTAssertEqual(weekly.url?.path, "/media/Plugins/AchievementBadges/users/user1/quests/weekly/reroll")
        XCTAssertThrowsError(try client(.emby).request(.rerollQuests(.daily)))
        XCTAssertThrowsError(try client(.plex).request(.rerollQuests(.daily)))
        XCTAssertThrowsError(try client(.jellyfin, userID: "").request(.rerollQuests(.daily)))
        XCTAssertThrowsError(try client(.jellyfin, token: "").request(.rerollQuests(.daily)))
    }

    func testQuestRerollMapsSpentMissingAndMalformedResponsesIndependently() async {
        var jellyfin = client(.jellyfin)
        jellyfin.transport = { _ in throw MediaServerError.http(429) }
        if case .alreadyUsed = await jellyfin.rerollQuests(for: .weekly) {} else { XCTFail("Expected a spent allowance.") }
        jellyfin.transport = { _ in throw MediaServerError.http(404) }
        if case .unavailable = await jellyfin.rerollQuests(for: .weekly) {} else { XCTFail("Expected a missing route.") }
        jellyfin.transport = { _ in throw MediaServerError.http(503) }
        if case .failed = await jellyfin.rerollQuests(for: .weekly) {} else { XCTFail("Expected a retryable failure.") }
        for body in [#"{"RerollsRemaining":0}"#, #"{"RerollsRemaining":0,"Quests":[null]}"#] {
            jellyfin.transport = { _ in Data(body.utf8) }
            if case .failed = await jellyfin.rerollQuests(for: .weekly) {} else { XCTFail("A malformed reply cannot clear the current list.") }
        }
    }

    @MainActor
    func testQuestRerollPreservesOtherPeriodsAndBlocksDuplicateOrStaleWrites() async throws {
        let quests = try questRerollFixture()
        let state = AchievementQuestState()
        state.acceptOverview(quests, revision: state.revision)
        let oldReadRevision = state.revision
        let replacement = try decode(AchievementQuestRerollReply.self,
                                     #"{"RerollsRemaining":0,"Quests":[{"Id":"fresh","Title":"A fresh day"}]}"#)
        let receipts = AsyncStream<Void>.makeStream()
        let reply = AsyncStream<AchievementQuestRerollResult>.makeStream()
        var current = true
        let pending = Task {
            await state.reroll(.daily, isCurrent: { current }) { _ in
                receipts.continuation.yield(())
                return await reply.stream.first(where: { _ in true }) ?? .failed
            }
        }
        for await _ in receipts.stream { break }
        XCTAssertEqual(state.pending, .daily)
        await state.reroll(.weekly, isCurrent: { current }) { _ in
            XCTFail("A second period cannot post during a reroll.")
            return .failed
        }
        state.acceptOverview(nil, revision: oldReadRevision)
        XCTAssertEqual(state.quests?.daily.map(\.title), ["Old daily"])
        current = false
        reply.continuation.yield(.rerolled(replacement))
        reply.continuation.finish()
        receipts.continuation.finish()
        await pending.value
        XCTAssertEqual(state.quests?.daily.map(\.title), ["Old daily"])
        XCTAssertEqual(state.status(for: .daily), .available)

        current = true
        await state.reroll(.daily, isCurrent: { current }) { _ in .rerolled(replacement) }
        state.acceptOverview(quests, revision: oldReadRevision)
        XCTAssertEqual(state.quests?.daily.map(\.title), ["A fresh day"])
        XCTAssertEqual(state.quests?.weekly.map(\.title), ["Old weekly"])
        XCTAssertEqual(state.status(for: .daily), .used)
        XCTAssertEqual(state.status(for: .weekly), .available)
        await state.reroll(.daily, isCurrent: { true }) { _ in
            XCTFail("A spent period cannot post again.")
            return .failed
        }
    }

    @MainActor
    func testQuestRerollFailureAndMissingRouteKeepTheListAndServerBudget() async throws {
        let state = AchievementQuestState()
        state.acceptOverview(try questRerollFixture(), revision: state.revision)
        await state.reroll(.daily, isCurrent: { false }) { _ in
            XCTFail("A retired profile cannot post.")
            return .failed
        }
        await state.reroll(.daily, isCurrent: { true }) { _ in .failed }
        XCTAssertTrue(state.failed)
        XCTAssertEqual(state.quests?.daily.map(\.title), ["Old daily"])
        XCTAssertEqual(state.status(for: .daily), .available)

        await state.reroll(.daily, isCurrent: { true }) { _ in .unavailable }
        XCTAssertFalse(state.failed)
        XCTAssertEqual(state.quests?.daily.map(\.title), ["Old daily"])
        XCTAssertEqual(state.status(for: .daily), .unavailable)
        await state.reroll(.weekly, isCurrent: { true }) { _ in .alreadyUsed }
        XCTAssertEqual(state.quests?.weekly.map(\.title), ["Old weekly"])
        XCTAssertEqual(state.status(for: .weekly), .used)
        state.acceptOverview(try questRerollFixture(), revision: state.revision)
        XCTAssertEqual(state.status(for: .weekly), .available, "A fresh server allowance reopens the weekly action.")
        XCTAssertNil(try decode(AchievementQuests.self, #"{"Daily":[]}"#).rerollsRemaining(for: .daily))
    }

    private func questRerollFixture() throws -> AchievementQuests {
        try decode(AchievementQuests.self, """
            {"Daily":[{"Id":"daily","Title":"Old daily"}],"DailyRerollsRemaining":1,
             "Weekly":[{"Id":"weekly","Title":"Old weekly"}],"WeeklyRerollsRemaining":1}
            """)
    }

    @MainActor
    func testTheSameProfileMustCreateAFreshAchievementScopeWhenReopened() throws {
        let domain = "org.moonfin.native.test.achievement-scope.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let keychain = AccountKeychain(service: domain)
        let pins = AccountPINKeychain(service: domain + ".pin")
        #if targetEnvironment(simulator)
        do { _ = try keychain.load() }
        catch ConnectionError.keychain(errSecMissingEntitlement) {
            throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
        }
        #endif
        defer {
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
        let accounts = Accounts(demo: false, keychain: keychain, pins: pins, defaults: defaults,
                                pinTransport: { _ in throw URLError(.notConnectedToInternet) })
        let first = client(.jellyfin).server.session
        let second = client(.jellyfin, userID: "user2").server.session
        try accounts.add(first)
        let old = AchievementProfileScope(session: first, revision: accounts.activeProfileRevision)
        XCTAssertTrue(old.allows(in: accounts))
        try accounts.add(second)
        XCTAssertFalse(old.allows(in: accounts))
        try accounts.add(first)
        XCTAssertFalse(old.allows(in: accounts), "A delayed read from the old activation must stay stale.")
        let reopened = AchievementProfileScope(session: first, revision: accounts.activeProfileRevision)
        XCTAssertTrue(reopened.allows(in: accounts))
    }

    // The plugin fake and data/services/achievements_service_test.dart
    // describe one read for the signed-in user's selected recap period.
    func testRequestsAReadOnlyRecapForEachPeriodOfTheSignedInJellyfinProfile() throws {
        let jellyfin = client(.jellyfin)
        XCTAssertEqual(AchievementRecapPeriod.allCases, [.week, .month, .year])
        for period in AchievementRecapPeriod.allCases {
            let request = try jellyfin.request(.recap(period))
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/recap")
            XCTAssertEqual(request.url?.query, "period=\(period.rawValue)")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
            XCTAssertThrowsError(try client(.emby).request(.recap(period)))
            XCTAssertThrowsError(try client(.plex).request(.recap(period)))
        }
    }

    func testDecodesRecapTotalsAndKeepsServerTopListOrder() throws {
        let recap = try decode(AchievementRecap.self, """
            {"Period":"month","MoviesWatched":4,"EpisodesWatched":"9","DaysWatched":6,"BadgesUnlocked":2,
            "TopGenres":[{"Name":"Drama","Count":7},{"Name":"Comedy","Count":"4"}],
            "TopDirectors":[{"Name":"First","Count":3},false,{"Name":"  ","Count":50},{"Name":"Second","Count":1}],
            "TopActors":[{"Name":"Performer","Count":5}]}
            """)
        XCTAssertEqual(recap.period, .month)
        XCTAssertEqual(recap.moviesWatched, 4)
        XCTAssertEqual(recap.episodesWatched, 9)
        XCTAssertEqual(recap.daysWatched, 6)
        XCTAssertEqual(recap.badgesUnlocked, 2)
        XCTAssertEqual(recap.topGenres.map(\.name), ["Drama", "Comedy"])
        XCTAssertEqual(recap.topGenres.map(\.count), [7, 4])
        XCTAssertEqual(recap.topDirectors.map(\.name), ["First", "Second"])
        XCTAssertEqual(recap.topActors.map(\.count), [5])

        let empty = try decode(AchievementRecap.self, #"{"Period":"year","MoviesWatched":-1,"TopGenres":null}"#)
        XCTAssertEqual(empty.moviesWatched, 0)
        XCTAssertEqual(empty.topGenres, [])
        XCTAssertThrowsError(try decode(AchievementRecap.self, #"{"Period":"day"}"#))
        XCTAssertThrowsError(try decode(AchievementRecap.self, #"{"MoviesWatched":10}"#))
    }

    @MainActor
    func testSignalFromAStalePeriodCannotReplaceTheReadyRecap() async throws {
        let state = AchievementRecapState()
        XCTAssertEqual(state.period, .month)
        state.period = .week
        let week = try decode(AchievementRecap.self, #"{"Period":"week","MoviesWatched":1}"#)
        let year = try decode(AchievementRecap.self, #"{"Period":"year","MoviesWatched":26}"#)
        let started = expectation(description: "Week request started")
        var reply: CheckedContinuation<AchievementRecap?, Never>?
        let stale = Task {
            await state.load(period: .week, isCurrent: { true }) { period in
                XCTAssertEqual(period, .week)
                return await withCheckedContinuation { reply = $0; started.fulfill() }
            }
        }
        await fulfillment(of: [started], timeout: 3)
        guard let reply else {
            stale.cancel()
            return XCTFail("The held request did not start.")
        }

        state.period = .year
        XCTAssertEqual(state.status, .loading)
        await state.load(period: .year, isCurrent: { true }) { _ in year }
        XCTAssertEqual(state.status, .ready(year))
        reply.resume(returning: week)
        await stale.value
        XCTAssertEqual(state.status, .ready(year))
    }

    @MainActor
    func testIgnoresTheClosedProfileAndRejectsTheWrongResponsePeriod() async throws {
        let state = AchievementRecapState()
        let month = try decode(AchievementRecap.self, #"{"Period":"month","MoviesWatched":4}"#)
        let year = try decode(AchievementRecap.self, #"{"Period":"year","MoviesWatched":26}"#)
        var authorized = true

        await state.load(period: .month, isCurrent: { authorized }) { _ in
            authorized = false
            return month
        }
        XCTAssertEqual(state.status, .loading)
        await state.load(period: .month, isCurrent: { authorized }) { _ in
            XCTFail("A closed profile must not read recap data.")
            return month
        }

        authorized = true
        await state.load(period: .month, isCurrent: { authorized }) { _ in year }
        XCTAssertEqual(state.status, .unavailable)
        await state.load(period: .month, isCurrent: { authorized }) { _ in month }
        XCTAssertEqual(state.status, .ready(month))
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func client(_ kind: ServerKind, userID: String = "user1", token: String = "server-token") -> AchievementsClient {
        AchievementsClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/media")!,
            serverName: "Fixture", kind: kind, userID: userID, userName: "Ada",
            token: token, deviceID: "iphone"
        )))
    }
}

private actor FriendsTransport {
    private(set) var routes: [String] = []
    private var accepting = false
    private var accepted = false
    private var result: CheckedContinuation<Data, Never>?
    private let acceptanceStarted: XCTestExpectation?

    init(acceptanceStarted: XCTestExpectation? = nil) {
        self.acceptanceStarted = acceptanceStarted
    }

    func reply(to request: URLRequest) async throws -> Data {
        let method = try XCTUnwrap(request.httpMethod)
        routes.append(method)
        if method == "POST" {
            accepting = true
            if accepted { return Data(#"{"Success":true}"#.utf8) }
            return await withCheckedContinuation {
                result = $0
                acceptanceStarted?.fulfill()
            }
        }
        if accepting && accepted {
            return Data(#"{"Friends":[{"UserId":"user4","UserName":"Margaret","Online":false}],"Incoming":[],"Outgoing":[]}"#.utf8)
        }
        return Data(AchievementBadgeTests.friendsJSON.utf8)
    }

    func finishAccepting() {
        accepted = true
        result?.resume(returning: Data(#"{"Success":true}"#.utf8))
        result = nil
    }
}

private actor DirectoryTransport {
    enum Mode: CaseIterable {
        case pending, accepted, refused, unknown, hidden, incoming, simple
        var canWrite: Bool { self == .pending || self == .accepted || self == .refused || self == .unknown }
    }

    let mode: Mode
    private(set) var routes: [String] = []
    private var listReads = 0
    private let target = String(repeating: "b", count: 32)

    init(mode: Mode) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        if request.httpMethod == "POST" {
            routes.append("POST")
            XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/friends/\(target)")
            return Data((mode == .refused ? #"{"Success":false}"# : #"{"Success":true}"#).utf8)
        }
        if request.url?.lastPathComponent == "directory" {
            routes.append("directory")
            return Data((mode == .hidden ? "[]" : AchievementBadgeTests.directoryJSON).utf8)
        }
        XCTAssertEqual(request.url?.lastPathComponent, "friends")
        routes.append("friends")
        listReads += 1
        if listReads == 1 { return Data(AchievementBadgeTests.directoryFriendsJSON.utf8) }
        if mode == .simple { return Data(#"{"Friends":[],"SimpleMode":true}"#.utf8) }
        let sent = routes.contains("POST")
        let person = ["UserId": target, "UserName": "Barbara"]
        return try JSONSerialization.data(withJSONObject: [
            "Friends": mode == .accepted && sent ? [person] : [],
            "Incoming": mode == .incoming ? [person] : [],
            "Outgoing": mode == .pending && sent ? [person] : [],
        ])
    }
}

private actor RemovalTransport {
    enum Mode { case removed, changed, ambiguous, simple, truncatedPreflight, refused, unknown, truncatedReply }

    let target: String
    let mode: Mode
    private(set) var methods: [String] = []
    private var didDelete = false

    init(target: String, mode: Mode = .removed) {
        self.target = target
        self.mode = mode
    }

    func reply(to request: URLRequest) throws -> Data {
        let method = try XCTUnwrap(request.httpMethod)
        let path = "/media/Plugins/AchievementBadges/users/user1/friends"
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        methods.append(method)
        if method == "DELETE" {
            XCTAssertEqual(request.url?.path, path + "/" + target)
            didDelete = mode == .removed
            return Data((mode == .refused ? #"{"Success":false}"# : #"{"Success":true}"#).utf8)
        }
        XCTAssertEqual(request.url?.path, path)
        let original = Data(AchievementBadgeTests.removalListJSON.utf8)
        guard methods.count > 1 else { return original }
        if mode == .simple { return Data(#"{"Friends":[],"SimpleMode":true}"#.utf8) }
        if mode == .truncatedPreflight {
            return Data(#"{"Friends":[],"Incoming":[{"UserId":"margaret","UserName":"Margaret"}]}"#.utf8)
        }
        if mode == .truncatedReply && methods.contains("DELETE") {
            return Data(#"{"Friends":[],"Incoming":[]}"#.utf8)
        }
        var relationships = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: [[String: Any]]])
        if mode == .ambiguous, let incoming = relationships["Incoming"]?.first {
            relationships["Outgoing", default: []].append(incoming)
        }
        if mode == .changed, let recipient = relationships["Incoming"]?.first {
            relationships["Friends", default: []].append(recipient)
            relationships["Incoming"] = []
        }
        if didDelete {
            for group in ["Friends", "Incoming", "Outgoing"] {
                relationships[group] = relationships[group]?.filter { $0["UserId"] as? String != target }
            }
        }
        return try JSONSerialization.data(withJSONObject: relationships)
    }
}

private actor PrivacyTransport {
    enum Mode { case saved, refused, unchanged }
    let mode: Mode
    let notifications: Bool
    private(set) var methods: [String] = []
    private var preferences: [String: Any] = [
        "AppearOffline": false, "HideNowPlaying": false, "HideLastWatched": true,
        "MessageNotifications": false, "HideFromLeaderboard": true, "RankLayout": ["Initial", NSNull()],
    ]

    init(mode: Mode = .saved, notifications: Bool = false) {
        self.mode = mode
        self.notifications = notifications
    }

    func reply(to request: URLRequest) throws -> Data {
        let method = try XCTUnwrap(request.httpMethod)
        methods.append(method)
        XCTAssertEqual(request.url?.path, "/media/Plugins/AchievementBadges/users/user1/preferences")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        if method == "POST" {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let submitted = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            var expected = preferences
            if notifications { expected["MessageNotifications"] = false }
            else { expected["AppearOffline"] = true }
            XCTAssertEqual(NSDictionary(dictionary: submitted), NSDictionary(dictionary: expected))
            if mode == .saved { preferences = submitted }
            return Data((mode == .refused ? #"{"Success":false}"# : #"{"Success":true}"#).utf8)
        }
        XCTAssertEqual(method, "GET")
        XCTAssertNil(request.httpBody)
        if methods == ["GET", "GET"] {
            preferences["MessageNotifications"] = true
            preferences["RankLayout"] = ["Refreshed", NSNull()]
        }
        return try JSONSerialization.data(withJSONObject: preferences)
    }
}

private actor DirectBlockTransport {
    enum Mode { case lost, changed, hidden, retired }
    let mode: Mode
    private(set) var routes: [String] = []
    private var applied = false
    private var firstReadback = true

    init(mode: Mode = .lost) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        let method = try XCTUnwrap(request.httpMethod)
        let path = try XCTUnwrap(request.url?.path)
        let partner = String(repeating: "d", count: 32)
        let id = String(repeating: "1", count: 32)
        let prefix = "/media/Plugins/AchievementBadges/users/user1"
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        switch (method, path) {
        case ("GET", prefix + "/conversations/\(id)"):
            routes.append("GET conversation")
            let original = AchievementBadgeTests.messageConversationJSON
            let value = mode == .changed ? original.replacingOccurrences(of: partner, with: "other") : original
            return Data("{\"Success\":true,\"Conversation\":\(value)}".utf8)
        case ("GET", prefix + "/directory"):
            routes.append("GET directory")
            let people: [[String: String]] = mode == .hidden ? [] : [["Id": partner, "Name": "Grace"]]
            return try JSONSerialization.data(withJSONObject: people)
        case ("GET", prefix + "/blocked"):
            routes.append("GET blocked")
            if applied && firstReadback {
                firstReadback = false
                throw URLError(.cannotConnectToHost)
            }
            return try JSONSerialization.data(withJSONObject: ["Blocked": applied ? [partner] : []])
        case ("POST", prefix + "/block/\(partner)"):
            routes.append("POST block")
            applied = true
            throw URLError(.networkConnectionLost)
        default:
            XCTFail("Unexpected direct block request: \(method) \(path)")
            return Data()
        }
    }
}

private actor BlockTransport {
    enum Mode { case applied, changed, unconfirmed }
    let mode: Mode
    private(set) var routes: [String] = []
    private var ids = [String(repeating: "8", count: 32)]
    private var friendReads = 0

    init(mode: Mode = .applied) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        let method = try XCTUnwrap(request.httpMethod)
        let path = try XCTUnwrap(request.url?.path)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        switch (method, path) {
        case ("GET", "/media/Plugins/AchievementBadges/users/user1/friends"):
            routes.append("GET friends")
            friendReads += 1
            if mode == .changed, friendReads > 1 {
                return Data(#"{"Friends":[],"Incoming":[],"Outgoing":[]}"#.utf8)
            }
            return Data(AchievementBadgeTests.blockFriendsJSON.utf8)
        case ("GET", "/media/Plugins/AchievementBadges/users/user1/blocked"):
            routes.append("GET blocked")
            return try JSONSerialization.data(withJSONObject: ["Blocked": ids])
        case ("GET", "/media/Plugins/AchievementBadges/users/user1/preferences"):
            routes.append("GET preferences")
            return Data(#"{"AppearOffline":false,"HideNowPlaying":false,"HideLastWatched":false}"#.utf8)
        default:
            let grace = String(repeating: "d", count: 32)
            routes.append("\(method) block")
            XCTAssertEqual(path, "/media/Plugins/AchievementBadges/users/user1/block/\(grace)")
            XCTAssertTrue(method == "POST" || method == "DELETE")
            if mode == .applied, method == "POST" { ids.append(grace) }
            if mode == .applied, method == "DELETE" { ids.removeAll { $0 == grace } }
            return Data(#"{"Success":true}"#.utf8)
        }
    }
}

private actor InboxTransport {
    private(set) var paths: [String] = []

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let path = try XCTUnwrap(request.url?.path)
        paths.append(path)
        switch path {
        case "/media/Plugins/AchievementBadges/users/user1/messages/threads":
            return Data(AchievementBadgeTests.messageThreadsJSON.utf8)
        case "/media/Plugins/AchievementBadges/users/user1/blocked":
            return Data(#"{"Blocked":["88888888888888888888888888888888"]}"#.utf8)
        case "/media/Plugins/AchievementBadges/users/user1/directory":
            return Data(#"[{"Id":"dddddddddddddddddddddddddddddddd","Name":"Grace"},{"Id":"88888888888888888888888888888888","Name":"Blocked"}]"#.utf8)
        case "/media/Plugins/AchievementBadges/users/user1/conversations/11111111111111111111111111111111":
            return Data(("{\"Success\":true,\"Conversation\":" + AchievementBadgeTests.messageConversationJSON + "}").utf8)
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}

private actor ConversationHistoryTransport {
    static let metadata = """
        {"Success":true,"Conversation":{"id":"22222222222222222222222222222222","type":"group",
          "participantIds":["user1","dddddddddddddddddddddddddddddddd","88888888888888888888888888888888","cccccccccccccccccccccccccccccccc"]}}
        """
    private(set) var limits: [Int] = []
    private let threadID = String(repeating: "2", count: 32)
    private let graceID = String(repeating: "d", count: 32)
    private let blockedID = String(repeating: "8", count: 32)
    private let hiddenID = String(repeating: "c", count: 32)
    private var graceIsBlocked = false

    func blockGrace() { graceIsBlocked = true }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let prefix = "/media/Plugins/AchievementBadges/users/user1"
        let path = try XCTUnwrap(request.url?.path)
        if path != prefix + "/conversations/\(threadID)/messages" { XCTAssertNil(request.url?.query) }
        switch path {
        case prefix + "/messages/threads":
            return try JSONSerialization.data(withJSONObject: ["Threads": [["conversationId": threadID, "type": "group",
                "participants": [graceID, blockedID, hiddenID].map { ["userId": $0] }, "unreadCount": limits.isEmpty ? 4 : 1]]])
        case prefix + "/blocked":
            return try JSONSerialization.data(withJSONObject: ["Blocked": graceIsBlocked ? [blockedID, graceID] : [blockedID]])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": graceID, "Name": "Grace"], ["Id": blockedID, "Name": "Blocked Name"]])
        case prefix + "/conversations/\(threadID)":
            return Data(Self.metadata.utf8)
        case prefix + "/conversations/\(threadID)/messages":
            let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query, [URLQueryItem(name: "limit", value: "200")])
            limits.append(200)
            let people = [graceID, blockedID, hiddenID, "user1", graceID]
            let texts = ["Visible", "Blocked body", "Hidden body", "Own message", "Cross-thread body"]
            let messages = zip(people, texts).enumerated().map { index, pair in
                ["id": String(repeating: String(index + 1), count: 32), "conversationId": index == 4 ? graceID : threadID,
                 "fromUserId": pair.0, "fromUserName": "Untrusted Name", "text": pair.1, "attachmentId": "photo-\(index)"]
            }
            return try JSONSerialization.data(withJSONObject: ["Messages": messages])
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}

private actor TextDeliveryTransport {
    enum Mode { case sent, uncertain, nowBlocked, group }
    static let metadata = """
        {"Success":true,"Conversation":{"id":"11111111111111111111111111111111","type":"dm",
         "participantIds":["user1","dddddddddddddddddddddddddddddddd"]}}
        """
    let mode: Mode
    private(set) var posts: [String] = []
    private var blockReads = 0
    private let threadID = String(repeating: "1", count: 32)
    private let graceID = String(repeating: "d", count: 32)
    private let blockedID = String(repeating: "8", count: 32)

    init(mode: Mode = .sent) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        let method = try XCTUnwrap(request.httpMethod)
        let path = try XCTUnwrap(request.url?.path)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        let prefix = "/media/Plugins/AchievementBadges/users/user1"
        if method == "POST" {
            XCTAssertEqual(path, prefix + "/conversations/\(threadID)/messages")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
            XCTAssertEqual(body, ["Text": "Synthetic hello"])
            posts.append(try XCTUnwrap(body["Text"]))
            if mode == .uncertain { return Data(#"{"Success":true}"#.utf8) }
            let receipt = ["id": String(repeating: "9", count: 32), "conversationId": threadID, "fromUserId": "user1",
                           "text": "Synthetic hello", "sentAt": "2026-12-11T01:00:00Z"]
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Sent": receipt])
        }
        XCTAssertEqual(method, "GET")
        XCTAssertNil(request.httpBody)
        switch path {
        case prefix + "/messages/threads":
            if mode == .group {
                return try JSONSerialization.data(withJSONObject: ["Threads": [["conversationId": threadID, "type": "group",
                    "participants": [graceID, blockedID].map { ["userId": $0] }]]])
            }
            return Data(AchievementBadgeTests.messageThreadsJSON.utf8)
        case prefix + "/conversations/\(threadID)":
            if mode == .group {
                return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": threadID, "type": "group",
                    "participantIds": ["user1", graceID, blockedID]]])
            }
            return Data(Self.metadata.utf8)
        case prefix + "/blocked":
            blockReads += 1
            let ids = mode == .group ? [blockedID] : mode == .nowBlocked && blockReads > 1 ? [graceID] : []
            return try JSONSerialization.data(withJSONObject: ["Blocked": ids])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": graceID, "Name": "Grace"]])
        case prefix + "/friends":
            XCTAssertNotEqual(mode, .group, "An existing group does not require direct friendship.")
            return Data(AchievementBadgeTests.blockFriendsJSON.utf8)
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}

private actor DirectChatTransport {
    enum Mode { case appears, empty, incomplete, wrongPair, blocked }
    let mode: Mode
    private var inboxReads = 0
    private(set) var legacy: [String] = []
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let grace = String(repeating: "d", count: 32)
    private let created = String(repeating: "5", count: 32)

    init(mode: Mode) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let path = try XCTUnwrap(request.url?.path)
        if path != prefix + "/messages/" + grace { XCTAssertNil(request.url?.query) }
        switch path {
        case prefix + "/messages/threads":
            inboxReads += 1
            if mode == .appears, inboxReads > 1 { return Data(AchievementBadgeTests.messageThreadsJSON.utf8) }
            if mode == .incomplete {
                return Data(#"{"Threads":[{"conversationId":"11111111111111111111111111111111","type":"dm"}]}"#.utf8)
            }
            return Data(#"{"Threads":[]}"#.utf8)
        case prefix + "/friends":
            return Data(AchievementBadgeTests.blockFriendsJSON.utf8)
        case prefix + "/blocked":
            return try JSONSerialization.data(withJSONObject: ["Blocked": mode == .blocked ? [grace] : []])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": grace, "Name": "Grace"]])
        case prefix + "/messages/" + grace:
            XCTAssertEqual(request.url?.query, "limit=1")
            legacy.append(path + "?limit=1")
            return try JSONSerialization.data(withJSONObject: ["ConversationId": created, "Messages": []])
        case prefix + "/conversations/" + created:
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": created, "type": "dm",
                "participantIds": ["user1", mode == .wrongPair ? String(repeating: "a", count: 32) : grace]]])
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}


private actor GroupCreationTransport {
    enum Mode { case created, uncertain, wrongOwner, blocked }

    static let members = ["a", "d"].map { String(repeating: $0, count: 32) }
    static let id = String(repeating: "6", count: 32)
    private let existing = String(repeating: "7", count: 32)
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let mode: Mode
    private(set) var posts = 0

    init(mode: Mode) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        let path = try XCTUnwrap(request.url?.path)
        let members = Self.members
        let people = zip(members, ["Ada", "Grace"])
        if path != prefix + "/conversations" { XCTAssertEqual(request.httpMethod, "GET") }
        switch path {
        case prefix + "/friends":
            return try JSONSerialization.data(withJSONObject: ["Friends": people.map { ["UserId": $0.0, "UserName": $0.1] },
                                                                 "Incoming": [], "Outgoing": []])
        case prefix + "/blocked":
            return try JSONSerialization.data(withJSONObject: ["Blocked": mode == .blocked ? [members[0]] : []])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: people.map { ["Id": $0.0, "Name": $0.1] })
        case prefix + "/messages/threads":
            let ids = posts == 0 ? [existing] : [existing, Self.id]
            let summaries: [[String: Any]] = ids.map { ["conversationId": $0, "type": "group", "title": "Movie Crew",
                                                        "participants": members.map { ["userId": $0] }] }
            return try JSONSerialization.data(withJSONObject: ["Threads": summaries])
        case prefix + "/conversations":
            XCTAssertEqual(request.httpMethod, "POST")
            let bytes = try XCTUnwrap(request.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(Set(body.keys), Set(["Title", "ParticipantIds"]))
            XCTAssertEqual(body["Title"] as? String, "Movie Crew")
            XCTAssertEqual(body["ParticipantIds"] as? [String], members)
            posts += 1
            if mode != .created { throw MediaServerError.http(503) }
            return try metadata()
        case prefix + "/conversations/" + Self.id:
            return try metadata()
        default:
            XCTFail("Unexpected route: (path)")
            throw MediaServerError.http(404)
        }
    }

    private func metadata() throws -> Data {
        let conversation: [String: Any] = ["id": Self.id, "type": "group", "title": "Movie Crew",
                                            "participantIds": ["user1"] + Self.members,
                                            "createdByUserId": mode == .wrongOwner ? Self.members[0] : "user1"]
        return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": conversation])
    }
}


private actor GroupRenameTransport {
    enum Mode { case saved, changedTitle, changedMembers, uncertain, staleSummary }

    private let mode: Mode
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let groupID = String(repeating: "2", count: 32)
    private let people = ["a", "d"].map { String(repeating: $0, count: 32) }
    private(set) var posts = 0

    init(mode: Mode) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        let path = try XCTUnwrap(request.url?.path)
        if path != prefix + "/conversations/" + groupID + "/rename" { XCTAssertEqual(request.httpMethod, "GET") }
        switch path {
        case prefix + "/messages/threads":
            let title = posts > 0 && mode != .staleSummary ? "Weekend Club" : "Film Club"
            return try JSONSerialization.data(withJSONObject: ["Threads": [["conversationId": groupID,
                "type": "group", "title": title, "participants": people.map { ["userId": $0] }]]])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": people[0], "Name": "Ada"]])
        case prefix + "/blocked":
            return Data(#"{"Blocked":[]}"#.utf8)
        case prefix + "/conversations/" + groupID:
            let title = posts > 0 ? "Weekend Club" : mode == .changedTitle ? "Changed elsewhere" : "Film Club"
            let participants = mode == .changedMembers ? ["user1", people[0]] : ["user1"] + people
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": groupID,
                "type": "group", "title": title, "participantIds": participants, "createdByUserId": people[0]]])
        case prefix + "/conversations/" + groupID + "/rename":
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["Title": "Weekend Club"])
            posts += 1
            if mode == .uncertain { throw MediaServerError.http(503) }
            return Data(#"{"Success":true}"#.utf8)
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}


private actor GroupAdditionTransport {
    enum Mode { case added, blocked, lostFriend, staleRoster, lostReceipt, differentRoster }
    private let mode: Mode
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let groupID = String(repeating: "2", count: 32)
    private let original = ["a", "d"].map { String(repeating: $0, count: 32) }
    private(set) var posts = 0

    static let candidateID = String(repeating: "b", count: 32)

    init(mode: Mode) { self.mode = mode }

    static func candidate() throws -> AchievementFriendRequest {
        let json = try JSONSerialization.data(withJSONObject: ["UserId": candidateID, "UserName": "Barbara"])
        return try JSONDecoder().decode(AchievementFriendRequest.self, from: json)
    }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        let path = try XCTUnwrap(request.url?.path)
        let target = Self.candidateID
        let updated = posts > 0
        let members = original + (updated ? [target] : [])
        if path != prefix + "/conversations/" + groupID + "/members/" + target { XCTAssertEqual(request.httpMethod, "GET") }
        switch path {
        case prefix + "/messages/threads":
            return try JSONSerialization.data(withJSONObject: ["Threads": [["conversationId": groupID, "type": "group",
                "title": "Film Club", "participants": members.map { ["userId": $0] }]]])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": target, "Name": "Barbara"]])
        case prefix + "/blocked":
            return try JSONSerialization.data(withJSONObject: ["Blocked": mode == .blocked ? [target] : []])
        case prefix + "/friends":
            return try JSONSerialization.data(withJSONObject: ["Friends": mode == .lostFriend ? [] : [["UserId": target, "UserName": "Barbara"]],
                                                               "Incoming": [], "Outgoing": []])
        case prefix + "/conversations/" + groupID:
            let actual = mode == .staleRoster || (updated && mode == .differentRoster) ? Array(members.dropFirst()) : members
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": groupID,
                "type": "group", "title": "Film Club", "participantIds": ["user1"] + actual, "createdByUserId": original[0]]])
        case prefix + "/conversations/" + groupID + "/members/" + target:
            XCTAssertEqual(request.httpMethod, "POST")
            posts += 1
            if mode == .lostReceipt { throw MediaServerError.http(503) }
            return Data(#"{"Success":true}"#.utf8)
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}


private actor GroupRemovalTransport {
    enum Mode { case survives, roleLost, rosterChanged, dissolves, ambiguousDenial, staleInbox }

    static let target = String(repeating: "d", count: 32)
    private let other = String(repeating: "a", count: 32)
    private let groupID = String(repeating: "2", count: 32)
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let mode: Mode
    private(set) var deletes = 0
    private var closes: Bool { [.dissolves, .ambiguousDenial, .staleInbox].contains(mode) }

    init(mode: Mode) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        let path = try XCTUnwrap(request.url?.path)
        let target = Self.target
        let peers = closes ? [target] : [target, other]
        let current = deletes == 0 ? peers : peers.filter { $0 != target }
        if path != prefix + "/conversations/" + groupID + "/members/" + target { XCTAssertEqual(request.httpMethod, "GET") }
        switch path {
        case prefix + "/messages/threads":
            let summaries: [[String: Any]]
            if closes && deletes > 0 && mode != .staleInbox {
                summaries = []
            } else {
                let listed = mode == .staleInbox ? peers : current
                summaries = [["conversationId": groupID, "type": "group", "title": "Film Club",
                              "participants": listed.map { ["userId": $0] }]]
            }
            return try JSONSerialization.data(withJSONObject: ["Threads": summaries])
        case prefix + "/directory":
            return Data("[]".utf8)
        case prefix + "/blocked":
            return Data(#"{"Blocked":[]}"#.utf8)
        case prefix + "/conversations/" + groupID:
            if closes && deletes > 0 {
                return mode == .ambiguousDenial ? Data(#"{"Success":false}"#.utf8)
                    : Data(#"{"Success":false,"Message":"Not found or not a participant."}"#.utf8)
            }
            let participants = mode == .rosterChanged ? Array(current.dropFirst()) : current
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": groupID,
                "type": "group", "title": "Film Club", "participantIds": ["user1"] + participants,
                "createdByUserId": mode == .roleLost ? other : "user1", "adminIds": [target]]])
        case prefix + "/conversations/" + groupID + "/members/" + target:
            XCTAssertEqual(request.httpMethod, "DELETE")
            deletes += 1
            if closes { throw MediaServerError.http(503) }
            return Data(#"{"Success":true}"#.utf8)
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}


private actor GroupLeaveTransport {
    enum Mode { case survives, missingMember, dissolves, ownerChanged, ambiguousDenial, staleInbox, stillMember }
    private let mode: Mode
    private let id = String(repeating: "2", count: 32)
    private let ada = String(repeating: "a", count: 32)
    private let grace = String(repeating: "d", count: 32)
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private(set) var deletes = 0
    private var closes: Bool { [.dissolves, .ambiguousDenial, .staleInbox, .stillMember].contains(mode) }

    init(mode: Mode) { self.mode = mode }

    func reply(to request: URLRequest) throws -> Data {
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        let path = try XCTUnwrap(request.url?.path)
        let people = closes ? [ada] : [ada, grace]
        if path != prefix + "/conversations/" + id + "/members/user1" { XCTAssertEqual(request.httpMethod, "GET") }
        switch path {
        case prefix + "/messages/threads":
            let listed = deletes == 0 || mode == .staleInbox
            let summaries: [[String: Any]] = listed ? [["conversationId": id, "type": "group", "title": "Film Club",
                                                      "participants": people.map { ["userId": $0] }]] : []
            return try JSONSerialization.data(withJSONObject: ["Threads": summaries])
        case prefix + "/directory":
            return Data("[]".utf8)
        case prefix + "/blocked":
            return Data(#"{"Blocked":[]}"#.utf8)
        case prefix + "/conversations/" + id:
            if deletes > 0 && mode != .stillMember {
                return mode == .ambiguousDenial ? Data(#"{"Success":false}"#.utf8)
                    : Data(#"{"Success":false,"Message":"Not found or not a participant."}"#.utf8)
            }
            let participants = mode == .missingMember ? people : ["user1"] + people
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": id,
                "type": "group", "title": "Film Club", "participantIds": participants,
                "createdByUserId": mode == .ownerChanged ? ada : "user1", "adminIds": []]])
        case prefix + "/conversations/" + id + "/members/user1":
            XCTAssertEqual(request.httpMethod, "DELETE")
            deletes += 1
            if closes { throw MediaServerError.http(503) }
            return Data(#"{"Success":true}"#.utf8)
        default:
            XCTFail("Unexpected route: \(path)")
            throw MediaServerError.http(404)
        }
    }
}


private actor PhotoCompositionTransport {
    enum Mode { case sent, photoOnly, lostUpload, lostSend, wrongUploadOwner, invalidUploadID, wrongMessageAttachment, membershipChanged }
    static let uploadID = String(repeating: "e", count: 32)
    private let mode: Mode
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let groupID = String(repeating: "2", count: 32)
    private let graceID = String(repeating: "d", count: 32)
    private(set) var writes: [String] = []
    private var uploadSize: Int?

    init(mode: Mode) { self.mode = mode }

    func read(_ request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "GET")
        let path = try XCTUnwrap(request.url?.path)
        switch path {
        case prefix + "/messages/threads":
            return try JSONSerialization.data(withJSONObject: ["Threads": [["conversationId": groupID, "type": "group",
                "participants": [["userId": graceID]]]]])
        case prefix + "/conversations/" + groupID:
            let stillMember = mode != .membershipChanged || writes.isEmpty
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": groupID,
                "type": "group", "participantIds": stillMember ? ["user1", graceID] : [graceID]]])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": graceID, "Name": "Grace"]])
        case prefix + "/blocked":
            return Data(#"{"Blocked":[]}"#.utf8)
        default:
            XCTFail("Unexpected read: \(path)")
            throw MediaServerError.http(404)
        }
    }

    func write(_ request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        let path = try XCTUnwrap(request.url?.path)
        let body = try XCTUnwrap(request.httpBody)
        switch path {
        case prefix + "/attachments":
            writes.append("upload")
            if mode == .lostUpload { throw MediaServerError.http(503) }
            let payload = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAQAAAADCAIAAAA7ljmRAAAAGElEQVR4nGPYIhcVsM9IKmrfrzsiDDg5ADwyEJlmVNqeAAAAAElFTkSuQmCC"))
            XCTAssertNotNil(body.range(of: payload))
            uploadSize = payload.count
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Attachment": ["id": mode == .invalidUploadID ? "unrelated" : Self.uploadID,
                "uploadedBy": mode == .wrongUploadOwner ? graceID : "user1", "mimeType": "image/png", "sizeBytes": payload.count]])
        case prefix + "/conversations/" + groupID + "/messages":
            writes.append("send")
            XCTAssertNotNil(uploadSize)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            let text = mode == .sent ? "Fixture caption" : ""
            XCTAssertEqual(payload, ["Text": text, "AttachmentId": Self.uploadID])
            if mode == .lostSend { throw MediaServerError.http(503) }
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Sent": ["id": String(repeating: "7", count: 32),
                "conversationId": groupID, "fromUserId": "user1", "text": text,
                "attachmentId": mode == .wrongMessageAttachment ? graceID : Self.uploadID]])
        default:
            XCTFail("Unexpected write: \(path)")
            throw MediaServerError.http(404)
        }
    }
}


private actor MessageEditTransport {
    enum Mode { case updated, oldDirect, lostUpdated, stale, lostUnchanged, changedAttachment, noMembership }

    private let mode: Mode
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let graceID = String(repeating: "d", count: 32)
    private(set) var writes: [String] = []
    private(set) var historyReads = 0

    static let now = Date(timeIntervalSince1970: 1_792_000_000)
    static let groupID = String(repeating: "2", count: 32)
    static let messageID = String(repeating: "7", count: 32)
    static let photoID = String(repeating: "e", count: 32)

    init(mode: Mode) { self.mode = mode }

    static func message() throws -> AchievementConversationMessage {
        try JSONDecoder().decode(AchievementConversationMessage.self, from: JSONSerialization.data(withJSONObject: row()))
    }

    static func row(edited: Bool = false, attachment: String? = nil, text: String? = nil) -> [String: String] {
        var values = ["id": messageID, "conversationId": groupID, "fromUserId": "user1",
                      "sentAt": now.addingTimeInterval(-120).ISO8601Format(),
                      "attachmentId": attachment ?? photoID, "text": text ?? (edited ? "Corrected caption" : "Original caption")]
        if edited { values["editedAt"] = now.ISO8601Format() }
        return values
    }

    func read(_ request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "GET")
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case prefix + "/messages/threads":
            var thread: [String: Any] = ["conversationId": Self.groupID, "type": mode == .oldDirect ? "dm" : "group",
                                         "participants": [["userId": graceID]]]
            if mode == .oldDirect { thread["otherUserId"] = graceID }
            return try JSONSerialization.data(withJSONObject: ["Threads": [thread]])
        case prefix + "/conversations/" + Self.groupID:
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": ["id": Self.groupID,
                "type": mode == .oldDirect ? "dm" : "group",
                "participantIds": mode == .noMembership ? [graceID] : ["user1", graceID]]])
        case prefix + "/conversations/" + Self.groupID + "/messages":
            XCTAssertEqual(url.query, "limit=200")
            historyReads += 1
            let edited = !writes.isEmpty && mode != .lostUnchanged
            let row = Self.row(edited: edited, attachment: edited && mode == .changedAttachment ? graceID : Self.photoID,
                               text: mode == .stale ? "Changed by another client" : nil)
            return try JSONSerialization.data(withJSONObject: ["Messages": [row]])
        case prefix + "/directory":
            return try JSONSerialization.data(withJSONObject: [["Id": graceID, "Name": "Grace"]])
        case prefix + "/blocked":
            return Data(#"{"Blocked":[]}"#.utf8)
        default:
            XCTFail("Unexpected edit read: \(url.path)")
            throw MediaServerError.http(404)
        }
    }

    func write(_ request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, prefix + "/messages/" + Self.messageID)
        XCTAssertNil(request.url?.query)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        let body = try XCTUnwrap(request.httpBody)
        let payload = try JSONDecoder().decode([String: String].self, from: body)
        XCTAssertEqual(payload, ["Text": "Corrected caption"])
        writes.append(payload["Text"] ?? "")
        if mode == .lostUpdated || mode == .lostUnchanged { throw MediaServerError.http(503) }
        return try JSONSerialization.data(withJSONObject: ["Success": true,
            "Updated": Self.row(edited: true, attachment: mode == .changedAttachment ? graceID : Self.photoID)])
    }
}


private actor MessageDeletionTransport {
    enum Mode {
        case confirmed, lost, lostWithAnchor, lostWithoutAnchor, lostStillPresent
        case removedMembership, staleAttachment, foreignSender, emptyDirect
    }

    private let mode: Mode
    private let scope: MessageEditTransport
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let groupID = MessageEditTransport.groupID
    private let graceID = String(repeating: "d", count: 32)
    private(set) var writes: [String] = []
    private(set) var historyReads = 0

    init(mode: Mode) {
        self.mode = mode
        scope = MessageEditTransport(mode: mode == .emptyDirect ? .oldDirect : .updated)
    }

    static func target() throws -> AchievementConversationMessage {
        try JSONDecoder().decode(AchievementConversationMessage.self, from: JSONSerialization.data(withJSONObject: targetRow()))
    }

    private static func targetRow() -> [String: String] {
        var row = MessageEditTransport.row()
        row["sentAt"] = MessageEditTransport.now.addingTimeInterval(-93_600).ISO8601Format()
        return row
    }

    private func row(_ digit: String) -> [String: String] {
        ["id": String(repeating: digit, count: 32), "conversationId": groupID, "fromUserId": graceID,
         "sentAt": MessageEditTransport.now.ISO8601Format(), "text": "Other message " + digit]
    }

    func read(_ request: URLRequest) async throws -> Data {
        let url = try XCTUnwrap(request.url)
        if url.path == prefix + "/messages/threads", mode == .emptyDirect, !writes.isEmpty {
            return Data(#"{"Threads":[]}"#.utf8)
        }
        if url.path == prefix + "/conversations/" + groupID, mode == .removedMembership, !writes.isEmpty {
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": [
                "id": groupID, "type": "group", "participantIds": [graceID]]])
        }
        guard url.path == prefix + "/conversations/" + groupID + "/messages" else {
            return try await scope.read(request)
        }
        XCTAssertEqual(url.query, "limit=3")
        historyReads += 1
        var target = Self.targetRow()
        if mode == .staleAttachment { target["attachmentId"] = graceID }
        if mode == .foreignSender { target["fromUserId"] = graceID }

        let rows: [[String: String]]
        if mode == .emptyDirect {
            rows = writes.isEmpty ? [target] : []
        } else if writes.isEmpty {
            rows = mode == .lostWithoutAnchor ? [target, row("2"), row("3")] : [row("1"), target, row("2")]
        } else {
            switch mode {
            case .lostWithAnchor: rows = [row("1"), row("2"), row("3")]
            case .lostWithoutAnchor: rows = [row("2"), row("3"), row("4")]
            case .lostStillPresent: rows = [target, row("2")]
            default: rows = [row("1"), row("2")]
            }
        }
        return try JSONSerialization.data(withJSONObject: ["Messages": rows])
    }

    func write(_ request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, prefix + "/messages/by-id/" + MessageEditTransport.messageID)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        writes.append(MessageEditTransport.messageID)
        if ![.confirmed, .emptyDirect].contains(mode) { throw MediaServerError.http(503) }
        return Data(#"{"Success":true}"#.utf8)
    }
}

private actor ConversationClearTransport {
    enum Mode {
        case confirmed, lostEmpty, emptyDirect, lostWithoutInbox, lateMessage, malformedHistory, lostScope, changedRoster, emptyBefore
    }

    private let mode: Mode
    private let scope: MessageEditTransport
    private let prefix = "/media/Plugins/AchievementBadges/users/user1"
    private let groupID = MessageEditTransport.groupID
    private let graceID = String(repeating: "d", count: 32)
    private(set) var writes: [String] = []
    private(set) var historyReads = 0

    init(mode: Mode) {
        self.mode = mode
        scope = MessageEditTransport(mode: mode == .emptyDirect ? .oldDirect : .updated)
    }

    func read(_ request: URLRequest) async throws -> Data {
        XCTAssertEqual(request.httpMethod, "GET")
        let url = try XCTUnwrap(request.url)
        if url.path == prefix + "/messages/threads" {
            if mode == .lostWithoutInbox, !writes.isEmpty { throw MediaServerError.http(503) }
            if mode == .emptyDirect, !writes.isEmpty { return Data(#"{"Threads":[]}"#.utf8) }
            var thread: [String: Any] = ["conversationId": groupID, "type": mode == .emptyDirect ? "dm" : "group",
                                         "participants": [["userId": graceID]], "lastMessage": writes.isEmpty ? "Fixture photo" : ""]
            if mode == .emptyDirect { thread["otherUserId"] = graceID }
            return try JSONSerialization.data(withJSONObject: ["Threads": [thread]])
        }
        if url.path == prefix + "/conversations/" + groupID, mode == .changedRoster || (mode == .lostScope && !writes.isEmpty) {
            return try JSONSerialization.data(withJSONObject: ["Success": true, "Conversation": [
                "id": groupID, "type": "group", "participantIds": ["user1", String(repeating: "c", count: 32)]]])
        }
        guard url.path == prefix + "/conversations/" + groupID + "/messages" else { return try await scope.read(request) }
        XCTAssertEqual(url.query, "limit=3")
        historyReads += 1
        if mode == .malformedHistory, !writes.isEmpty { return Data(#"{"Messages":[{"id":"invalid"}]}"#.utf8) }
        var another = MessageEditTransport.row(text: "Other sender's fixture row")
        another["id"] = String(repeating: "8", count: 32)
        another["fromUserId"] = graceID
        let rows: [[String: String]]
        if mode == .emptyBefore {
            rows = []
        } else if writes.isEmpty {
            rows = [MessageEditTransport.row(), another]
        } else if mode == .lateMessage {
            another["id"] = String(repeating: "9", count: 32)
            rows = [another]
        } else {
            rows = []
        }
        return try JSONSerialization.data(withJSONObject: ["Messages": rows])
    }

    func write(_ request: URLRequest) throws -> Data {
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, prefix + "/conversations/" + groupID + "/clear")
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        writes.append(groupID)
        if mode == .confirmed || mode == .emptyDirect { return Data(#"{"Success":true,"Deleted":2}"#.utf8) }
        if mode == .lateMessage { return Data(#"{"Success":true,"Deleted":0}"#.utf8) }
        throw MediaServerError.http(503)
    }
}
