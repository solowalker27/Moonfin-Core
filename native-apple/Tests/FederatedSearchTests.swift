import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FederatedSearchTests: XCTestCase {
    // Translates test/viewmodels/search_view_model_multi_server_test.dart.
    func testSearchTakesTurnsAndKeepsAHitOnTheServerThatReturnedIt() async throws {
        let active = profile("alpha", "owner")
        let other = profile("beta", "viewer")
        let service = FederatedSearch { session, term in
            XCTAssertEqual(term, "Alien")
            if session == active {
                return [Self.movie("shared"), Self.movie("alpha-only"), Self.movie("shared")]
            }
            return [Self.movie("shared"), Self.movie("beta-only")]
        }
        let response = try await service.search("Alien", sources: [active, other])

        XCTAssertEqual(response.hits.map(\.item.id), ["shared", "shared", "alpha-only", "beta-only"])
        XCTAssertEqual(response.hits.map(\.session), [active, other, active, other])
        XCTAssertEqual(Set(response.hits.map(\.id)).count, 4)
        XCTAssertEqual(response.failedServerCount, 0)
    }

    func testAnUnavailableServerDoesNotDiscardHitsFromOtherServers() async throws {
        let active = profile("alpha", "owner")
        let other = profile("beta", "viewer")
        let service = FederatedSearch { session, _ in
            if session == active { throw URLError(.cannotConnectToHost) }
            return [Self.movie("beta-only")]
        }
        let response = try await service.search("Alien", sources: [active, other])

        XCTAssertEqual(response.hits.map(\.session), [other])
        XCTAssertEqual(response.failedServerCount, 1)
    }

    func testAllUnavailableServersReportACombinedError() async {
        let active = profile("alpha", "owner")
        let secondary = profile("beta", "viewer")
        let service = FederatedSearch { _, _ in throw URLError(.cannotConnectToHost) }

        do {
            _ = try await service.search("Alien", sources: [active, secondary])
            XCTFail("Expected a combined search error")
        } catch let error as FederatedSearch.Failure {
            XCTAssertEqual(error, .allServersUnavailable)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testScopeOffQueriesOnlyTheActiveProfileAndOneProfileRepresentsEachServer() async throws {
        let active = profile("alpha", "owner")
        let secondProfileOnActive = profile("alpha", "guest")
        let secondary = profile("beta", "viewer")
        let olderSecondary = profile("beta", "old")
        let verified = [secondProfileOnActive, secondary, olderSecondary]
        let onlyActive = FederatedSearch.sources(active: active, authorized: verified, includeOthers: false)
        let all = FederatedSearch.sources(active: active, authorized: verified, includeOthers: true)

        XCTAssertEqual(onlyActive, [active])
        XCTAssertEqual(all, [active, secondary])
        XCTAssertTrue(FederatedSearch.sources(active: nil, authorized: verified, includeOthers: true).isEmpty)
        let service = FederatedSearch { session, _ in
            XCTAssertEqual(session, active)
            return []
        }
        let response = try await service.search("Alien", sources: onlyActive)
        XCTAssertTrue(response.hits.isEmpty)
    }

    func testOnlyCurrentLaunchUnlocksAreEligibleAndKidsOrFreshSignInTearDownAccess() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let primary = profile("alpha", "owner")
        let savedOnly = profile("beta", "viewer")
        try fixture.makeAccounts().add(savedOnly)
        let accounts = fixture.makeAccounts()
        try accounts.add(primary)

        XCTAssertEqual(accounts.federatedSearchSources, [primary])
        let unlocked = try await accounts.unlockSaved(savedOnly)
        XCTAssertEqual(unlocked, .accepted)
        XCTAssertEqual(accounts.federatedSearchSources, [savedOnly, primary])

        accounts.setAlwaysAuthenticate(true)
        XCTAssertEqual(accounts.federatedSearchSources, [savedOnly])
        accounts.setAlwaysAuthenticate(false)
        XCTAssertEqual(accounts.federatedSearchSources, [savedOnly])

        _ = try await accounts.unlockSaved(primary)
        try accounts.enableKidsMode(for: primary.accountID, pin: "4821")
        XCTAssertEqual(accounts.federatedSearchSources, [primary])
    }

    func testForeignHitUsesTheProfileGateAndRoutesOnlyTheDestinationAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let alpha = profile("alpha", "owner")
        let beta = profile("beta", "viewer")
        let accounts = fixture.makeAccounts()
        try accounts.add(beta)
        try accounts.add(alpha)
        let hit = FederatedSearch.Hit(session: beta, item: Self.movie("alien"))
        XCTAssertEqual(try fixture.pins.update("4821", for: beta), .accepted)

        let locked = try await accounts.openFederatedSearchHit(hit)
        XCTAssertEqual(locked, .required)
        XCTAssertEqual(accounts.active, alpha)
        XCTAssertNil(accounts.federatedSearchDestination)

        let accepted = try await accounts.openFederatedSearchHit(hit, pin: "4821")
        XCTAssertEqual(accepted, .accepted)
        XCTAssertEqual(accounts.active, beta)
        XCTAssertEqual(accounts.federatedSearchDestination, hit)
        accounts.clearFederatedSearchDestination(for: alpha.accountID)
        XCTAssertEqual(accounts.federatedSearchDestination, hit)
        accounts.clearFederatedSearchDestination(for: beta.accountID)
        XCTAssertNil(accounts.federatedSearchDestination)
    }

    // Flutter Home keeps the picked title's server ID when routing Play or Details.
    func testForeignHomePlaybackKeepsThePickedCopyAndConsumesItOnlyOnItsProfile() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let alpha = profile("alpha", "viewer")
        let beta = profile("beta", "viewer")
        let accounts = fixture.makeAccounts()
        try accounts.add(alpha)
        try accounts.add(beta)
        XCTAssertEqual(try fixture.pins.update("4821", for: alpha), .accepted)
        let item = Self.movie("shared")
        let hit = FederatedSearch.Hit(session: alpha, item: item)
        let selection = try XCTUnwrap(accounts.federatedTitleSelection(hit, playsOnOpen: true))

        let locked = try await accounts.openFederatedTitle(selection, tab: .home)
        XCTAssertEqual(locked, .required)
        XCTAssertNil(accounts.federatedHomePlaybackIntent(for: alpha))
        XCTAssertEqual(accounts.active, beta)

        let opened = try await accounts.openFederatedTitle(selection, pin: "4821", tab: .home)
        XCTAssertEqual(opened, .accepted)
        XCTAssertEqual(accounts.active, alpha)
        XCTAssertNil(accounts.federatedHomePlaybackIntent(for: beta))
        let intent = try XCTUnwrap(accounts.federatedHomePlaybackIntent(for: alpha))
        let policy = KidsModePolicy(enabled: false)
        XCTAssertFalse(intent.take(authorized: item, accountID: beta.accountID, policy: policy))
        XCTAssertFalse(intent.take(authorized: Self.movie("other"), accountID: alpha.accountID, policy: policy))
        XCTAssertTrue(intent.take(authorized: item, accountID: alpha.accountID, policy: policy))
        XCTAssertFalse(intent.take(authorized: item, accountID: alpha.accountID, policy: policy))
        accounts.clearFederatedSearchDestination(for: alpha.accountID)
        XCTAssertNil(accounts.federatedHomePlaybackIntent(for: alpha))
    }

    func testForeignHomePlaybackRejectsAStaleConfirmationAfterReturningToTheOrigin() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let alpha = profile("alpha", "viewer")
        let beta = profile("beta", "viewer")
        let gamma = profile("gamma", "viewer")
        let accounts = fixture.makeAccounts()
        try accounts.add(alpha)
        try accounts.add(beta)
        XCTAssertEqual(try fixture.pins.update("4821", for: alpha), .accepted)
        let hit = FederatedSearch.Hit(session: alpha, item: Self.movie("shared"))
        let selection = try XCTUnwrap(accounts.federatedTitleSelection(hit, playsOnOpen: true))
        let unconfirmed = try await accounts.openFederatedTitle(selection, tab: .home)
        XCTAssertEqual(unconfirmed, .required)

        try accounts.add(gamma)
        try accounts.add(beta)
        XCTAssertTrue(accounts.federatedSearchSources.contains(alpha))
        do {
            _ = try await accounts.openFederatedTitle(selection, pin: "4821", tab: .home)
            XCTFail("A confirmation from an earlier profile activation must expire.")
        } catch ConnectionError.accountUnavailable {}
        XCTAssertEqual(accounts.active, beta)
        XCTAssertNil(accounts.federatedHomePlaybackIntent(for: alpha))

        let fresh = try XCTUnwrap(accounts.federatedTitleSelection(hit, playsOnOpen: true))
        let opened = try await accounts.openFederatedTitle(fresh, pin: "4821", tab: .home)
        XCTAssertEqual(opened, .accepted)
        let intent = try XCTUnwrap(accounts.federatedHomePlaybackIntent(for: alpha))
        try accounts.add(beta)
        try accounts.add(alpha)
        XCTAssertFalse(intent.take(authorized: hit.item, accountID: alpha.accountID, policy: .init(enabled: false)))
    }

    // lib/data/repositories/multi_server_repository.dart: getAggregatedResumeAudio
    func testFederatedListeningOrdersBookmarksAndKeepsEqualIDsOnTheirOwnAccounts() async throws {
        let alpha = profile("alpha", "listener")
        let beta = profile("beta", "listener")
        let failed = profile("offline", "listener")
        let first = Self.audio("shared", title: "Alpha Track", bookmark: 120, date: "2026-10-04T15:00:00Z")
        let second = Self.audio("shared", title: "Beta Track", bookmark: 370, date: "2026-10-02T11:30:00Z")
        let service = FederatedHomeActivity { session, limit in
            XCTAssertEqual(limit, 45)
            if session == failed { throw URLError(.cannotConnectToHost) }
            return session == alpha ? [first, first] : [second]
        }
        let snapshot = try await service.snapshot(sources: [beta, alpha, failed])
        let hits = snapshot.visible(to: [alpha, beta])
        XCTAssertEqual(hits.map(\.session), [alpha, beta])
        XCTAssertEqual(Set(hits.map(\.id)).count, 2)
        XCTAssertEqual(hits.map(\.item.userData?.positionTicks), [120, 370])
        XCTAssertEqual(hits.map(\.item.metadata), ["Fixture Artist", "Fixture Artist"])
        XCTAssertEqual(snapshot.failedServerCount, 1)
        XCTAssertEqual(snapshot.visible(to: [beta]).map(\.session), [beta])
        var visibility = HomeVisibility(data: Data())
        visibility.hide(first, accountID: alpha.accountID)
        XCTAssertEqual(snapshot.visible(to: [alpha, beta], visibility: visibility).map(\.session), [beta])
    }

    func testForeignListeningRequiresPINThenCurrentBookmarkAndRejectsRetiredScope() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let alpha = profile("alpha", "listener")
        let beta = profile("beta", "listener")
        let another = profile("another", "listener")
        let accounts = fixture.makeAccounts()
        try accounts.add(alpha)
        try accounts.add(beta)
        XCTAssertEqual(try fixture.pins.update("4821", for: alpha), .accepted)
        let hit = FederatedSearch.Hit(session: alpha, item: Self.audio("shared", title: "Listed", bookmark: 170))
        let selection = try XCTUnwrap(accounts.federatedListeningSelection(hit))
        var reads = 0

        let locked = try await accounts.openFederatedTitle(selection, tab: .home, loadListeningDetail: { _, _ in
            reads += 1
            XCTFail("A listening origin was read before the PIN gate.")
            throw MediaServerError.invalidResponse
        })
        XCTAssertEqual(locked, .required)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(accounts.active, beta)

        do {
            _ = try await accounts.openFederatedTitle(selection, pin: "4821", tab: .home, loadListeningDetail: { session, id in
                XCTAssertEqual(session, alpha)
                XCTAssertEqual(id, "shared")
                reads += 1
                throw MediaServerError.http(403)
            })
            XCTFail("A denied origin was opened.")
        } catch MediaServerError.http(403) {}
        XCTAssertEqual(accounts.active, beta)
        XCTAssertNil(accounts.federatedSearchDestination)

        do {
            _ = try await accounts.openFederatedTitle(selection, pin: "4821", tab: .home, loadListeningDetail: { _, _ in
                reads += 1
                return Self.audio("different-id", title: "Other", bookmark: 220)
            })
            XCTFail("A different returned item was opened.")
        } catch MediaServerError.invalidResponse {}
        XCTAssertEqual(accounts.active, beta)
        XCTAssertNil(accounts.federatedSearchDestination)

        do {
            _ = try await accounts.openFederatedTitle(selection, pin: "4821", tab: .home, loadListeningDetail: { _, _ in
                reads += 1
                try accounts.add(another)
                try accounts.add(beta)
                return Self.audio("shared", title: "Fresh", bookmark: 210)
            })
            XCTFail("A late bookmark changed the active profile after a round trip.")
        } catch ConnectionError.accountUnavailable {}
        XCTAssertEqual(accounts.active, beta)
        XCTAssertNil(accounts.federatedSearchDestination)
        XCTAssertEqual(reads, 3)

        let current = try XCTUnwrap(accounts.federatedListeningSelection(hit))
        let opened = try await accounts.openFederatedTitle(current, pin: "4821", tab: .home, loadListeningDetail: { session, id in
            XCTAssertEqual(session, alpha)
            XCTAssertEqual(id, "shared")
            return Self.audio("shared", title: "Fresh", bookmark: 210)
        })
        XCTAssertEqual(opened, .accepted)
        XCTAssertEqual(accounts.active, alpha)
        XCTAssertEqual(accounts.federatedSearchDestination?.item.userData?.positionTicks, 210)
        XCTAssertEqual(accounts.federatedDestinationTab, .home)
        XCTAssertNil(accounts.federatedHomePlaybackIntent(for: alpha))
    }

    nonisolated private static func audio(_ id: String, title: String, bookmark: Int64, date: String? = nil) -> MediaItem {
        MediaItem(id: id, name: title, type: "Audio", runtimeTicks: 1_000, artists: ["Fixture Artist"],
                  userData: .init(positionTicks: bookmark, played: false, lastPlayedDate: date))
    }

    private func profile(_ host: String, _ user: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://\(host).example.test")!, serverName: host, kind: .jellyfin,
                      userID: user, userName: user, token: "token-\(user)", deviceID: "test")
    }

    nonisolated private static func movie(_ id: String) -> MediaItem {
        MediaItem(id: id, name: "Alien", type: "Movie")
    }

    private struct Fixture {
        let domain = "org.moonfin.native.test.federated.\(UUID().uuidString)"
        let defaults: UserDefaults
        let keychain: AccountKeychain
        let pins: AccountPINKeychain

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            keychain = AccountKeychain(service: domain)
            pins = AccountPINKeychain(service: domain + ".profiles")
        }

        @MainActor
        func makeAccounts() -> Accounts {
            let kids = KidsMode(keychain: AccountPINKeychain(service: domain + ".kids"), restore: true)
            return Accounts(demo: false, keychain: keychain, pins: pins, defaults: defaults,
                            pinTransport: { _ in throw URLError(.notConnectedToInternet) }, kidsMode: kids)
        }

        func clean() {
            for account in (try? keychain.load()) ?? [] { try? pins.clear(for: account) }
            try? AccountPINKeychain(service: domain + ".kids").clearKidsLock()
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
    }
}
