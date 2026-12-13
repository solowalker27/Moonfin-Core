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
