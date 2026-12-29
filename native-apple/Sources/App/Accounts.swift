import SwiftUI
#if os(tvOS)
import CoreImage.CIFilterBuiltins
#endif

enum AccountStartupBehavior: String, CaseIterable, Identifiable {
    case chooseEveryTime, lastUsed, useThisProfile

    var id: Self { self }

    var title: String {
        switch self {
        case .chooseEveryTime: "Choose Every Time"
        case .lastUsed: "Last Used Profile"
        case .useThisProfile: "Use This Profile"
        }
    }
}

@MainActor @Observable
final class Accounts {
    typealias Reauthenticator = (ServerSession, String) async throws -> ServerSession
    typealias ListeningDetailLoader = (ServerSession, String) async throws -> MediaItem

    struct Renewal {
        fileprivate let prior: ServerSession
        fileprivate let renewed: ServerSession
    }

    private let keychain: AccountKeychain
    private let defaults: UserDefaults
    private let demo: Bool
    private let pinTransport: MoonbasePINClient.Transport
    private let reauthenticate: Reauthenticator
    let pins: AccountPINKeychain
    let kidsMode: KidsMode
    let siloStore: SiloCredentialStore
    private(set) var saved: [ServerSession] = []
    #if os(tvOS)
    private static let recentJellyfinAddressesKey = "jellyfinRecentServerAddresses"
    private(set) var recentJellyfinAddresses: [String] = []
    #endif
    private(set) var active: ServerSession? {
        didSet {
            if oldValue != active {
                activeProfileRevision = UUID()
                #if os(tvOS)
                JellyfinTVTopShelfPublisher.shared.invalidate()
                #endif
            }
        }
    }
    private(set) var activeProfileRevision = UUID()
    private var playbackAutomationPreferences: PlaybackAutomationPreferences
    private enum FederatedLocation {
        case item(FederatedSearch.Hit, playsOnOpen: Bool, opensHomeActivityDetails: Bool = false)
        case genre(FederatedHomeGenres.Card)

        var session: ServerSession {
            switch self {
            case .item(let hit, _, _): hit.session
            case .genre(let card): card.session
            }
        }
    }

    private var federatedDestination: (location: FederatedLocation, tab: FederatedSearch.DestinationTab,
                                       playback: NativeMediaBarActivation.Intent?)?
    private var authorizedSearchProfiles: [ServerSession] = []
    private(set) var startupBehavior: AccountStartupBehavior
    private var plexMoonbaseAddresses: [String: String]
    private var discoveredMoonbase: (ServerSession, PlexMoonbaseEndpoint)?
    private(set) var alwaysAuthenticate: Bool
    #if os(iOS)
    private(set) var profilePINPolicyRevision = 0

    func profilePINPolicyChanged(for account: ServerSession) {
        if active?.accountID == account.accountID { profilePINPolicyRevision += 1 }
    }
    #endif
    private(set) var isRestoring = false
    private(set) var siloStartup: SiloStartupDestination?
    private var preferredStartupAccountID: String?
    private var startupAccount: ServerSession?
    #if os(iOS)
    private(set) var jellyfinTitleStartupAccount: ServerSession?
    private(set) var jellyfinTitleRestoredRevision: UUID?
    #endif
    var error: String?
    let deviceID: String

    init(demo: Bool, keychain: AccountKeychain = AccountKeychain(), pins: AccountPINKeychain = AccountPINKeychain(),
         defaults: UserDefaults = .standard,
         pinTransport: @escaping MoonbasePINClient.Transport = MoonbasePINClient.defaultTransport,
         kidsMode: KidsMode? = nil, reauthenticate: @escaping Reauthenticator = Accounts.authenticate,
         siloStore: SiloCredentialStore = SiloCredentialStore()) {
        self.keychain = keychain
        self.pins = pins
        self.defaults = defaults
        playbackAutomationPreferences = PlaybackAutomationPreferences(data: defaults.data(forKey: PlaybackAutomationPreferences.storageKey))
        self.demo = demo
        self.pinTransport = pinTransport
        self.reauthenticate = reauthenticate
        self.siloStore = siloStore
        plexMoonbaseAddresses = defaults.dictionary(forKey: "plexMoonbaseAddresses") as? [String: String] ?? [:]
        self.kidsMode = kidsMode ?? (demo
            ? KidsMode(keychain: AccountPINKeychain(service: "org.moonfin.native.kids-mode.demo.\(UUID().uuidString)"), restore: false)
            : KidsMode())
        startupBehavior = defaults.string(forKey: "startupAccountBehavior").flatMap(AccountStartupBehavior.init(rawValue:)) ?? .lastUsed
        alwaysAuthenticate = defaults.bool(forKey: "alwaysAuthenticateSavedProfiles")
        preferredStartupAccountID = defaults.string(forKey: "preferredStartupAccount")
        if demo {
            deviceID = "moonfin-demo"
            return
        }

        let deviceID = defaults.string(forKey: "deviceID") ?? UUID().uuidString
        defaults.set(deviceID, forKey: "deviceID")
        self.deviceID = deviceID
        #if os(tvOS)
        let storedJellyfinAddresses = defaults.stringArray(forKey: Self.recentJellyfinAddressesKey)
        if let storedJellyfinAddresses {
            recentJellyfinAddresses = Self.normalizedRecentJellyfinAddresses(storedJellyfinAddresses)
        }
        #endif
        do {
            saved = try keychain.load()
            #if os(tvOS)
            if storedJellyfinAddresses == nil {
                // Older builds kept addresses only inside their saved account records.
                let known = saved.reversed().filter { $0.kind == .jellyfin }.map { $0.baseURL.absoluteString }
                saveRecentJellyfinAddresses(known)
            }
            #endif
            let preferredAccountID: String? = switch startupBehavior {
            case .chooseEveryTime: nil
            case .lastUsed: defaults.string(forKey: "activeAccount")
            case .useThisProfile: preferredStartupAccountID
            }
            let accountID = self.kidsMode.isEnabled ? self.kidsMode.lockedAccountID : preferredAccountID
            startupAccount = saved.first { $0.accountID == accountID && !requiresFreshAuthentication(for: $0) }
            isRestoring = startupAccount != nil
            #if os(iOS)
            if let startupAccount, startupAccount.kind == .jellyfin, !self.kidsMode.isEnabled,
               startupAccount.accountID == defaults.string(forKey: "activeAccount") {
                jellyfinTitleStartupAccount = startupAccount
            }
            #endif
            if !self.kidsMode.isEnabled, startupAccount == nil, let preferredAccountID,
               let reference = startupSiloReference(), reference.id == preferredAccountID,
               let saved = try siloStore.accounts().first(where: { $0.id == reference.savedAccountID }) {
                siloStartup = SiloStartupDestination(account: saved, reference: reference,
                                                     requiresFreshAuthentication: alwaysAuthenticate)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    var federatedSearchSources: [ServerSession] {
        FederatedSearch.sources(active: active, authorized: authorizedSearchProfiles.filter { saved.contains($0) },
                                includeOthers: !demo && !kidsMode.isEnabled && !alwaysAuthenticate)
    }

    var federatedSearchDestination: FederatedSearch.Hit? {
        guard case .item(let hit, _, _) = federatedDestination?.location else { return nil }
        return hit
    }

    func federatedHomePlaybackIntent(for session: ServerSession) -> NativeMediaBarActivation.Intent? {
        guard active == session, federatedDestination?.location.session == session else { return nil }
        return federatedDestination?.playback
    }

    func opensFederatedHomeActivityDetails(for session: ServerSession) -> Bool {
        guard active == session, session.kind == .jellyfin, let destination = federatedDestination, destination.tab == .home,
              case .item(let hit, false, true) = destination.location else { return false }
        return hit.session == session
    }

    var federatedGenreDestination: FederatedHomeGenres.Card? {
        guard case .genre(let card) = federatedDestination?.location else { return nil }
        return card
    }
    var federatedDestinationTab: FederatedSearch.DestinationTab? { federatedDestination?.tab }

    func openFederatedSearchHit(_ hit: FederatedSearch.Hit, pin: String? = nil,
                                tab: FederatedSearch.DestinationTab = .search) async throws -> AccountPINOutcome {
        guard let selection = federatedTitleSelection(hit) else { throw ConnectionError.accountUnavailable }
        return try await openFederatedTitle(selection, pin: pin, tab: tab)
    }

    func federatedTitleSelection(_ hit: FederatedSearch.Hit, playsOnOpen: Bool = false,
                                 opensHomeActivityDetails: Bool = false) -> FederatedSearch.TitleSelection? {
        guard active != nil, hit.session != active, federatedSearchSources.contains(hit.session) else { return nil }
        return .init(hit: hit, originRevision: activeProfileRevision, playsOnOpen: playsOnOpen,
                     opensHomeActivityDetails: opensHomeActivityDetails)
    }

    func federatedListeningSelection(_ hit: FederatedSearch.Hit) -> FederatedSearch.TitleSelection? {
        guard HomeListeningPage.supports(hit.session.kind), HomeListeningPage.isResumableAudio(hit.item),
              var selection = federatedTitleSelection(hit) else { return nil }
        selection.verifiesListeningResume = true
        return selection
    }

    func openFederatedTitle(_ selection: FederatedSearch.TitleSelection, pin: String? = nil,
                            tab: FederatedSearch.DestinationTab,
                            loadListeningDetail: @escaping ListeningDetailLoader = {
                                try await MediaServer(session: $0).item($1)
                            }) async throws -> AccountPINOutcome {
        let hit = selection.hit
        guard selection.originRevision == activeProfileRevision, hit.session != active,
              federatedSearchSources.contains(hit.session) else {
            throw ConnectionError.accountUnavailable
        }
        guard !selection.verifiesListeningResume || (tab == .home && !selection.playsOnOpen) else {
            throw ConnectionError.accountUnavailable
        }
        let plays = selection.playsOnOpen && tab == .home
        let opensHomeActivityDetails = selection.opensHomeActivityDetails && tab == .home && !plays
        return try await authorizeSaved(hit.session, pin: pin,
                                        opening: (.item(hit, playsOnOpen: plays, opensHomeActivityDetails: opensHomeActivityDetails), tab),
                                        verifyListeningWith: selection.verifiesListeningResume ? loadListeningDetail : nil)
    }

    func openFederatedGenre(_ card: FederatedHomeGenres.Card, pin: String? = nil) async throws -> AccountPINOutcome {
        guard card.session != active, federatedSearchSources.contains(card.session) else {
            throw ConnectionError.accountUnavailable
        }
        return try await authorizeSaved(card.session, pin: pin, opening: (.genre(card), .home))
    }

    func clearFederatedSearchDestination(for accountID: String) {
        if federatedDestination?.location.session.accountID == accountID { federatedDestination = nil }
    }

    func playbackAutomation(for scope: String) -> PlaybackAutomationOptions {
        playbackAutomationPreferences.options(for: scope, arguments: defaults.volatileDomain(forName: UserDefaults.argumentDomain))
    }

    func playbackAutomationSelection(for session: ServerSession?) -> PlaybackAutomationSelection? {
        if demo, session == nil {
            return PlaybackAutomationSelection(scope: PlaybackAutomationPreferences.demoScope, revision: activeProfileRevision)
        }
        guard let session, session == active else { return nil }
        return PlaybackAutomationSelection(scope: session.accountID, revision: activeProfileRevision)
    }

    func isCurrentPlaybackAutomation(_ selection: PlaybackAutomationSelection) -> Bool {
        playbackAutomationSelection(for: active) == selection
    }

    func setPlaybackAutomation(_ edit: PlaybackAutomationEdit, selection: PlaybackAutomationSelection) {
        guard isCurrentPlaybackAutomation(selection) else { return }
        setPlaybackAutomation(edit, in: selection.scope)
    }

    func setSiloAutoplay(_ enabled: Bool, for scope: String) {
        guard !demo, !kidsMode.isEnabled, scope.hasPrefix("silo:") else { return }
        setPlaybackAutomation(.autoplay(enabled), in: scope)
    }

    func setSiloWaitForPlayNext(_ enabled: Bool, for scope: String) {
        guard !demo, !kidsMode.isEnabled, scope.hasPrefix("silo:") else { return }
        setPlaybackAutomation(.siloWaitForPlayNext(enabled), in: scope)
    }

    func setSiloStillWatching(_ behavior: StillWatchingBehavior, for scope: String) {
        guard !demo, !kidsMode.isEnabled, scope.hasPrefix("silo:") else { return }
        setPlaybackAutomation(.stillWatching(behavior), in: scope)
    }

    func setSiloNextUpDisplay(_ display: PlaybackNextUpDisplay, for scope: String) {
        guard !demo, !kidsMode.isEnabled, scope.hasPrefix("silo:") else { return }
        setPlaybackAutomation(.display(display), in: scope)
    }

    func setSiloNextUpCountdown(_ timeout: PlaybackNextUpTimeout?, for scope: String) {
        guard !demo, !kidsMode.isEnabled, scope.hasPrefix("silo:") else { return }
        setPlaybackAutomation(.siloNextUpCountdown(timeout), in: scope)
    }

    func adoptPlaybackAutomation(for scope: String) {
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let applicationValues = defaults === UserDefaults.standard
            ? Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } : nil
        let stored = PlaybackAutomationPreferences.legacyKeys.reduce(into: [String: Any]()) { result, key in
            // A launch override stays in the argument domain and does not become a saved choice.
            if let applicationValues { result[key] = applicationValues[key] }
            else if arguments[key] == nil { result[key] = defaults.object(forKey: key) }
        }
        var preferences = playbackAutomationPreferences
        guard preferences.adoptLegacy(stored, for: scope), storePlaybackAutomation(preferences) else { return }
        PlaybackAutomationPreferences.legacyKeys.forEach { defaults.removeObject(forKey: $0) }
    }

    private func setPlaybackAutomation(_ edit: PlaybackAutomationEdit, in scope: String) {
        var preferences = playbackAutomationPreferences
        preferences.set(edit, for: scope)
        _ = storePlaybackAutomation(preferences)
    }

    private func storePlaybackAutomation(_ preferences: PlaybackAutomationPreferences) -> Bool {
        guard let data = preferences.data else { return false }
        defaults.set(data, forKey: PlaybackAutomationPreferences.storageKey)
        playbackAutomationPreferences = preferences
        return true
    }

    var allowsPersistentSiloAccounts: Bool { !demo && !kidsMode.isEnabled }

    var startupProfileName: String? {
        guard startupBehavior == .useThisProfile else { return nil }
        if let name = saved.first(where: { $0.accountID == preferredStartupAccountID })?.userName { return name }
        guard let reference = startupSiloReference(), reference.id == preferredStartupAccountID else { return nil }
        return reference.profileName
    }

    var usesActiveProfileAtStartup: Bool {
        guard let active, startupBehavior == .useThisProfile else { return false }
        return active.accountID == preferredStartupAccountID
    }

    func setStartupBehavior(_ behavior: AccountStartupBehavior) {
        guard !kidsMode.isEnabled else { return }
        defaults.removeObject(forKey: SiloStartupReference.preferredKey)
        setStartupBehavior(behavior, preferredID: active?.accountID)
    }

    func setSiloStartupBehavior(_ behavior: AccountStartupBehavior, profile: SiloProfile, on account: SiloSavedAccount) throws {
        try confirmSavedSiloAccount(account)
        let reference = SiloStartupReference(account: account, profile: profile)
        if behavior == .useThisProfile {
            reference.save(key: SiloStartupReference.preferredKey, to: defaults)
        } else {
            defaults.removeObject(forKey: SiloStartupReference.preferredKey)
        }
        setStartupBehavior(behavior, preferredID: reference.id)
    }

    func isSiloStartupProfile(_ profile: SiloProfile, on account: SiloSavedAccount) -> Bool {
        startupBehavior == .useThisProfile && preferredStartupAccountID == SiloStartupReference(account: account, profile: profile).id
    }

    func recordSiloProfile(_ profile: SiloProfile, on account: SiloSavedAccount) throws {
        try confirmSavedSiloAccount(account)
        let reference = SiloStartupReference(account: account, profile: profile)
        reference.save(key: SiloStartupReference.lastUsedKey, to: defaults)
        if preferredStartupAccountID == reference.id {
            reference.save(key: SiloStartupReference.preferredKey, to: defaults)
        }
        defaults.set(reference.id, forKey: "activeAccount")
    }

    func dismissSiloStartup() { siloStartup = nil }

    func forgetSiloStartupReferences(for account: SiloSavedAccount) {
        for (referenceKey, accountKey) in [
            (SiloStartupReference.lastUsedKey, "activeAccount"),
            (SiloStartupReference.preferredKey, "preferredStartupAccount")
        ] {
            guard let reference = SiloStartupReference.load(key: referenceKey, from: defaults),
                  reference.savedAccountID == account.id else { continue }
            defaults.removeObject(forKey: referenceKey)
            if defaults.string(forKey: accountKey) == reference.id { defaults.removeObject(forKey: accountKey) }
            if preferredStartupAccountID == reference.id { preferredStartupAccountID = nil }
        }
    }

    private func confirmSavedSiloAccount(_ account: SiloSavedAccount) throws {
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        guard !demo, try siloStore.load(account) != nil else { throw ConnectionError.accountUnavailable }
    }

    private func setStartupBehavior(_ behavior: AccountStartupBehavior, preferredID: String?) {
        preferredStartupAccountID = behavior == .useThisProfile ? preferredID : nil
        defaults.set(preferredStartupAccountID, forKey: "preferredStartupAccount")
        defaults.set(behavior.rawValue, forKey: "startupAccountBehavior")
        startupBehavior = behavior
    }

    private func startupSiloReference() -> SiloStartupReference? {
        switch startupBehavior {
        case .chooseEveryTime: nil
        case .lastUsed: SiloStartupReference.load(key: SiloStartupReference.lastUsedKey, from: defaults)
        case .useThisProfile: SiloStartupReference.load(key: SiloStartupReference.preferredKey, from: defaults)
        }
    }

    func setAlwaysAuthenticate(_ enabled: Bool) {
        guard !kidsMode.isEnabled else { return }
        defaults.set(enabled, forKey: "alwaysAuthenticateSavedProfiles")
        alwaysAuthenticate = enabled
        if enabled {
            authorizedSearchProfiles = []
            federatedDestination = nil
        }
    }

    func requiresFreshAuthentication(for account: ServerSession) -> Bool {
        alwaysAuthenticate && !kidsMode.isEnabled && account.kind != .plex
    }

    func requiresFreshAuthentication(for account: SiloSavedAccount) -> Bool {
        alwaysAuthenticate && allowsPersistentSiloAccounts
    }

    nonisolated static func authenticate(_ account: ServerSession, _ password: String) async throws -> ServerSession {
        try await MediaServer.signIn(baseURL: account.baseURL, kind: account.kind, username: account.userName,
                                     password: password, deviceID: account.deviceID)
    }

    func renewSaved(_ session: ServerSession, password: String) async throws -> Renewal {
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        let stored = try savedSession(matching: session)
        let renewed = try await reauthenticate(stored, password)
        try Task.checkCancellation()
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        guard renewed.accountID == stored.accountID else { throw ConnectionError.differentProfile }
        guard try savedSession(matching: stored) == stored else { throw ConnectionError.accountUnavailable }
        return Renewal(prior: stored, renewed: renewed)
    }

    func unlockRenewed(_ renewal: Renewal, replacing session: ServerSession, pin: String? = nil) async throws -> AccountPINOutcome {
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        guard session.accountID == renewal.prior.accountID,
              try savedSession(matching: session) == renewal.prior else { throw ConnectionError.accountUnavailable }
        let outcome = try await unlockOutcome(for: renewal.renewed, pin: pin)
        try Task.checkCancellation()
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        guard try savedSession(matching: session) == renewal.prior else { throw ConnectionError.accountUnavailable }
        if outcome == .accepted {
            try save(renewal.renewed)
            activate(renewal.renewed)
            #if os(tvOS)
            rememberJellyfinServer(for: renewal.renewed)
            #endif
        }
        return outcome
    }

    func enableKidsMode(for accountID: String, pin: String) throws {
        guard active?.accountID == accountID || (demo && accountID == deviceID) else {
            throw ConnectionError.accountUnavailable
        }
        try kidsMode.enable(for: accountID, pin: pin)
        authorizedSearchProfiles = []
        federatedDestination = nil
    }

    func restoreStartupAccount() async {
        guard let account = startupAccount else { return }
        startupAccount = nil
        defer {
            #if os(iOS)
            jellyfinTitleStartupAccount = nil
            #endif
            isRestoring = false
        }
        do {
            guard try await unlockSaved(account) == .accepted else { return }
            #if os(iOS)
            if let expected = jellyfinTitleStartupAccount, active == expected {
                jellyfinTitleRestoredRevision = activeProfileRevision
            }
            #endif
        } catch where Task.isCancelled || error is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    func add(_ session: ServerSession) throws {
        try save(session)
        activate(session)
        #if os(tvOS)
        rememberJellyfinServer(for: session)
        #endif
    }

    func addPasswordlessSession(_ session: ServerSession) async throws -> AccountPINOutcome {
        try save(session)
        return try await unlockSaved(session, credentialsAreFresh: true)
    }

    func plexMoonbaseEndpoint(for account: ServerSession) -> PlexMoonbaseEndpoint? {
        guard let serverID = plexServerID(for: account),
              let savedAddress = plexMoonbaseAddresses[serverID] else { return nil }
        return try? PlexMoonbaseEndpoint(savedAddress)
    }

    func plexFeatureMoonbaseEndpoint(for account: ServerSession) -> PlexMoonbaseEndpoint? {
        if let explicit = plexMoonbaseEndpoint(for: account) { return explicit }
        guard discoveredMoonbase?.0 == account else { return nil }
        return discoveredMoonbase?.1
    }

    func discoverPlexMoonbase(for account: ServerSession, discovery: PlexMoonbaseDiscovery = .init()) async {
        guard active == account, !kidsMode.isEnabled, plexFeatureMoonbaseEndpoint(for: account) == nil,
              let endpoint = try? await discovery.find(for: account), !Task.isCancelled,
              active == account, !kidsMode.isEnabled, plexMoonbaseEndpoint(for: account) == nil else { return }
        discoveredMoonbase = (account, endpoint)
    }

    func setPlexMoonbaseEndpoint(_ endpoint: PlexMoonbaseEndpoint?, for account: ServerSession) throws {
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        guard active?.accountID == account.accountID, let serverID = plexServerID(for: account) else {
            throw PlexMoonbaseError.unavailableAccount
        }
        guard plexMoonbaseEndpoint(for: account) != endpoint else { return }
        for profile in saved where plexServerID(for: profile) == serverID {
            guard try !pins.isServerBacked(for: profile) else { throw PlexMoonbaseError.protectedProfiles }
        }
        plexMoonbaseAddresses[serverID] = endpoint?.baseURL.absoluteString
        defaults.set(plexMoonbaseAddresses, forKey: "plexMoonbaseAddresses")
    }

    private func plexServerID(for account: ServerSession) -> String? {
        guard account.kind == .plex, let id = account.plexHome?.serverIdentifier, !id.isEmpty else { return nil }
        return id
    }

    func moonbasePIN(for account: ServerSession) -> MoonbaseAccountPIN {
        let companion = plexMoonbaseEndpoint(for: account).map { PlexMoonbaseCompanion(endpoint: $0) }
        return MoonbaseAccountPIN(client: MoonbasePINClient(account: account, plexCompanion: companion, transport: pinTransport), pins: pins)
    }

    private func save(_ session: ServerSession) throws {
        guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
        let isNewProfile = !saved.contains { $0.accountID == session.accountID }
        var updated = saved.filter { $0.accountID != session.accountID }
        updated.append(session)
        try keychain.save(updated)
        #if os(iOS)
        if isNewProfile, UIDevice.current.userInterfaceIdiom == .phone, session.kind == .jellyfin {
            let choices = JellyfinSecondarySubtitleChoices(
                data: defaults.data(forKey: JellyfinSecondarySubtitleChoices.storageKey) ?? Data()
            )
            if !choices.hasChoice(for: session.accountID) {
                let key = IPhoneJellyfinSecondarySubtitlePreferences.storageKey
                var preferences = IPhoneJellyfinSecondarySubtitlePreferences(data: defaults.data(forKey: key) ?? Data())
                preferences.seedFreshProfile(session.accountID)
                defaults.set(preferences.data, forKey: key)
            }
        }
        #endif
        if isNewProfile, HomeNextUpWindow.supports(session.kind) {
            var layout = HomeLayout(data: defaults.data(forKey: HomeLayout.storageKey) ?? Data())
            if layout.seedNewJellyfinNextUpWindow(accountID: session.accountID) {
                defaults.set(layout.data, forKey: HomeLayout.storageKey)
            }
        }
        saved = updated
    }

    func unlockSaved(_ session: ServerSession, pin: String? = nil, credentialsAreFresh: Bool = false) async throws -> AccountPINOutcome {
        try await authorizeSaved(session, pin: pin, credentialsAreFresh: credentialsAreFresh)
    }

    private func authorizeSaved(_ session: ServerSession, pin: String?, credentialsAreFresh: Bool = false,
                                opening destination: (location: FederatedLocation, tab: FederatedSearch.DestinationTab)? = nil,
                                verifyListeningWith loadListeningDetail: ListeningDetailLoader? = nil) async throws -> AccountPINOutcome {
        guard kidsMode.permitsAccount(session.accountID) else { throw ConnectionError.kidsModeLocked }
        let sourceRevision = activeProfileRevision
        let stored = try savedSession(matching: session)
        guard !requiresFreshAuthentication(for: stored) || (credentialsAreFresh && session == stored) else {
            throw ConnectionError.freshSignInRequired
        }

        func requireCurrentDestination() throws {
            try Task.checkCancellation()
            guard kidsMode.permitsAccount(stored.accountID) else { throw ConnectionError.kidsModeLocked }
            guard try savedSession(matching: session) == stored else { throw ConnectionError.accountUnavailable }
            if let destination, sourceRevision != activeProfileRevision || !federatedSearchSources.contains(destination.location.session) {
                throw ConnectionError.accountUnavailable
            }
        }

        let outcome = try await unlockOutcome(for: stored, pin: pin)
        try requireCurrentDestination()
        guard outcome == .accepted else { return outcome }
        if let loadListeningDetail, let destination, case .item(let hit, false, _) = destination.location {
            var verified = try await loadListeningDetail(stored, hit.item.id)
            try requireCurrentDestination()
            guard verified.id == hit.item.id, HomeListeningPage.isResumableAudio(verified) else {
                throw MediaServerError.invalidResponse
            }
            verified.artists = verified.artists ?? hit.item.artists
            activate(stored, opening: (.item(.init(session: stored, item: verified), playsOnOpen: false), destination.tab))
        } else {
            activate(stored, opening: destination)
        }
        #if os(tvOS)
        if credentialsAreFresh { rememberJellyfinServer(for: stored) }
        #endif
        return outcome
    }

    private func unlockOutcome(for stored: ServerSession, pin: String?) async throws -> AccountPINOutcome {
        let gate = moonbasePIN(for: stored)
        if let pin { return try await gate.verify(pin) }
        return try await gate.isRequired() ? .required : .accepted
    }

    private func savedSession(matching session: ServerSession) throws -> ServerSession {
        guard let stored = saved.first(where: { $0.accountID == session.accountID }) else {
            throw ConnectionError.accountUnavailable
        }
        return stored
    }

    private func activate(_ session: ServerSession,
                          opening destination: (location: FederatedLocation, tab: FederatedSearch.DestinationTab)? = nil) {
        authorizedSearchProfiles.removeAll { $0.accountID == session.accountID }
        if !alwaysAuthenticate, !kidsMode.isEnabled, !session.requiresPlexHomeSwitch {
            authorizedSearchProfiles.insert(session, at: 0)
        }
        adoptPlaybackAutomation(for: session.accountID)
        active = session
        if let destination {
            let playback: NativeMediaBarActivation.Intent?
            if case .item(let hit, true, _) = destination.location,
               let item = NativeMediaBarActivation.activityPlayableItem(hit.item, policy: .init(enabled: kidsMode.isEnabled)) {
                let revision = activeProfileRevision
                playback = .init(item: item, accountID: session.accountID, source: .activity, authorizes: { [weak self] in
                    self?.active == session && self?.activeProfileRevision == revision
                })
            } else {
                playback = nil
            }
            federatedDestination = (destination.location, destination.tab, playback)
        } else {
            federatedDestination = nil
        }
        defaults.set(session.accountID, forKey: "activeAccount")
    }

    #if os(tvOS)
    private static func normalizedRecentJellyfinAddresses(_ addresses: [String]) -> [String] {
        var seen = Set<URL>()
        let unique = addresses.compactMap { address -> String? in
            guard let url = try? ServerAddress.parse(address), seen.insert(url).inserted else { return nil }
            return url.absoluteString
        }
        return Array(unique.prefix(5))
    }

    private func saveRecentJellyfinAddresses(_ addresses: [String]) {
        recentJellyfinAddresses = Self.normalizedRecentJellyfinAddresses(addresses)
        defaults.set(recentJellyfinAddresses, forKey: Self.recentJellyfinAddressesKey)
    }

    private func rememberJellyfinServer(for account: ServerSession) {
        guard account.kind == .jellyfin, let address = try? ServerAddress.parse(account.baseURL.absoluteString) else { return }
        saveRecentJellyfinAddresses([address.absoluteString] + recentJellyfinAddresses)
    }

    var removableRecentJellyfinAddresses: [String] {
        guard !kidsMode.isEnabled else { return [] }
        let signedInAddresses = Set(saved.compactMap { account -> String? in
            guard account.kind == .jellyfin else { return nil }
            return try? ServerAddress.parse(account.baseURL.absoluteString).absoluteString
        })
        return recentJellyfinAddresses.filter { !signedInAddresses.contains($0) }
    }

    func removeRecentJellyfinServer(_ address: String) {
        guard let normalized = try? ServerAddress.parse(address).absoluteString,
              removableRecentJellyfinAddresses.contains(normalized) else { return }
        saveRecentJellyfinAddresses(recentJellyfinAddresses.filter { $0 != normalized })
    }
    #endif

    func remove(_ session: ServerSession) {
        do {
            guard !kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
            let updated = saved.filter { $0.accountID != session.accountID }
            try keychain.save(updated)
            saved = updated
            authorizedSearchProfiles.removeAll { $0.accountID == session.accountID }
            clearFederatedSearchDestination(for: session.accountID)
            if active?.accountID == session.accountID {
                active = nil
                defaults.removeObject(forKey: "activeAccount")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct WelcomeView: View {
    private enum Step { case welcome, appearance, mediaBar, homeRows, detailStyle }

    var detailAccountID: String? = nil
    let skip: (() -> Void)?
    let proceed: () -> Void
    @State private var step = Step.welcome
    @State private var mediaBarDraft: NativeMediaBarMode?
    @State private var homeRowsDraft: NativeHomeRowsStyle?
    @State private var detailStyleDraft: NativeDetailStyle?
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @AppStorage(NativeHomeRowsStyle.storageKey) private var homeRowsStyle = NativeHomeRowsStyle.classic
    @AppStorage(NativeDetailStylePreferences.storageKey) private var detailStyleData = Data()

    var body: some View {
        switch step {
        case .welcome:
            welcome
        case .appearance:
            NativeSetupAppearanceView(back: { step = .welcome }, skip: skip ?? proceed, proceed: { step = .mediaBar })
        case .mediaBar:
            NativeSetupMediaBarView(selection: Binding(get: { mediaBarDraft ?? savedMediaBar }, set: { mediaBarDraft = $0 }),
                homeRowsStyle: homeRowsDraft ?? homeRowsStyle,
                back: { step = .appearance }, skip: skip ?? proceed, proceed: { step = .homeRows })
        case .homeRows:
            NativeSetupHomeRowsView(selection: Binding(get: { homeRowsDraft ?? homeRowsStyle }, set: { homeRowsDraft = $0 }),
                back: { step = .mediaBar }, skip: skip ?? proceed, proceed: { step = .detailStyle })
        case .detailStyle:
            NativeSetupDetailStyleView(selection: Binding(get: { detailStyleDraft ?? savedDetailStyle }, set: { detailStyleDraft = $0 }),
                back: { step = .homeRows }, skip: skip ?? proceed, proceed: finishChoices)
        }
    }

    private var savedMediaBar: NativeMediaBarMode {
        guard let detailAccountID else { return .moonfin }
        return NativeMediaBarPreferences(data: mediaBarData).mode(for: detailAccountID)
    }

    private var savedDetailStyle: NativeDetailStyle {
        guard let detailAccountID else { return .nouveau }
        return NativeDetailStylePreferences(data: detailStyleData).style(for: detailAccountID)
    }

    private func finishChoices() {
        if let mediaBarDraft {
            var preferences = NativeMediaBarPreferences(data: mediaBarData)
            preferences.set(mediaBarDraft, for: detailAccountID)
            mediaBarData = preferences.data
        }
        if let homeRowsDraft { homeRowsStyle = homeRowsDraft }
        if let detailStyleDraft {
            var preferences = NativeDetailStylePreferences(data: detailStyleData)
            preferences.set(detailStyleDraft, for: detailAccountID)
            detailStyleData = preferences.data
        }
        proceed()
    }

    private var welcome: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 76))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Welcome to Moonfin")
                .font(.largeTitle.bold())
            Text("Connect your media server to find your movies, shows, and music.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button("Continue") { step = .appearance }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("setup.continue")
            if let skip {
                Button("Skip Setup", action: skip)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("setup.skip")
            }
        }
        .frame(maxWidth: 500, maxHeight: .infinity)
        .padding(32)
    }
}

#if os(tvOS)
private struct TVRecentJellyfinServersView: View {
    let accounts: Accounts
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemoval: String?
    @State private var confirmsRemoval = false

    var body: some View {
        NavigationStack {
            List {
                Section("Unused Jellyfin Servers") {
                    ForEach(accounts.removableRecentJellyfinAddresses, id: \.self) { address in
                        Button(role: .destructive) {
                            pendingRemoval = address
                            confirmsRemoval = true
                        } label: {
                            Label(address, systemImage: "trash")
                        }
                        .accessibilityLabel(Text("Remove \(address)"))
                        .accessibilityIdentifier("login.removeRecentJellyfinServer.\(address)")
                    }
                }
            }
            .navigationTitle("Manage Recent Servers")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Remove Server?", isPresented: $confirmsRemoval, titleVisibility: .visible, presenting: pendingRemoval) { address in
                Button("Cancel", role: .cancel) {}
                Button("Remove Server", role: .destructive) {
                    accounts.removeRecentJellyfinServer(address)
                    if accounts.removableRecentJellyfinAddresses.isEmpty { dismiss() }
                }
            } message: { address in
                Text("Remove \(address) from Recent Jellyfin Servers?")
            }
        }
    }
}
#endif

struct SignInView: View {
    private struct PINRequest: Identifiable {
        let account: ServerSession
        var credentialsAreFresh = false
        var id: String { account.accountID }
    }

    let accounts: Accounts
    var cancel: (() -> Void)? = nil
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var kind: ServerKind = .jellyfin
    #if os(tvOS)
    private enum ServerFocus: Hashable { case address, recents }

    @State private var tvQuickConnectRequest: TVQuickConnectRequest?
    @State private var managesRecentJellyfinServers = false
    @FocusState private var quickConnectFocused: Bool
    @FocusState private var serverFocus: ServerFocus?
    #else
    @State private var challenge: QuickConnectClient.Challenge?
    #endif
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @State private var nearbyServers: [DiscoveredMediaServer] = []
    @State private var discoveryStatus: String?
    @State private var discoveryTask: Task<Void, Never>?
    @State private var publicProfiles: [PublicServerProfile] = []
    @State private var profileStatus: String?
    @State private var profileTask: Task<Void, Never>?
    @FocusState private var passwordFocused: Bool
    @State private var pinRequest: PINRequest?
    @State private var passwordRequest: PINRequest?
    @State private var savedSiloAccounts: [SiloSavedAccount] = []
    private var siloStore: SiloCredentialStore { accounts.siloStore }
    #if os(tvOS)
    @State private var appliedJellyfinUsername: (server: URL, name: String)?

    private var jellyfinSignInAddress: URL? {
        guard kind == .jellyfin else { return nil }
        return try? ServerAddress.parse(address)
    }

    private func rememberedJellyfinUsernames(at server: URL) -> [String] {
        var seen = Set<String>()
        let names = accounts.saved.reversed().compactMap { account -> String? in
            guard account.kind == .jellyfin,
                  (try? ServerAddress.parse(account.baseURL.absoluteString)) == server else { return nil }
            let name = account.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
            return name
        }
        return Array(names.prefix(5))
    }

    private func applyJellyfinUsername(_ name: String, at server: URL) {
        guard jellyfinSignInAddress == server, rememberedJellyfinUsernames(at: server).contains(name) else { return }
        username = name
        appliedJellyfinUsername = (server, name)
        error = nil
    }

    private func clearJellyfinUsernameAfterAddressChange(to server: URL?) {
        guard let appliedJellyfinUsername, appliedJellyfinUsername.server != server else { return }
        self.appliedJellyfinUsername = nil
        if username == appliedJellyfinUsername.name {
            username = ""
        }
    }
    #endif

    var body: some View {
        Form {
            if !accounts.saved.isEmpty || !savedSiloAccounts.isEmpty {
                Section("Saved Accounts") {
                    ForEach(accounts.saved, id: \.accountID) { account in
                        if account.requiresPlexHomeSwitch {
                            NavigationLink {
                                PlexHomeProfilesView(accounts: accounts, server: account) { cancel?() }
                            } label: {
                                savedAccountLabel(account)
                            }
                                .disabled(operation != nil)
                        } else {
                            Button {
                                unlockSaved(account)
                            } label: {
                                savedAccountLabel(account)
                            }
                            .disabled(operation != nil)
                        }
                    }
                    ForEach(savedSiloAccounts) { saved in
                        NavigationLink {
                            SiloConnectionView(address: "", accounts: accounts, saved: saved, store: siloStore)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(saved.username)
                                Text("Silo · \(saved.baseURL.host ?? saved.baseURL.absoluteString)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(operation != nil)
                    }
                }
            }
            Section("Server") {
                TextField("Server Address", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("login.address")
                    #if os(tvOS)
                    .focused($serverFocus, equals: .address)
                    #endif
                #if os(tvOS)
                if kind == .jellyfin, !accounts.recentJellyfinAddresses.isEmpty {
                    Menu("Recent Jellyfin Servers", systemImage: "clock") {
                        ForEach(accounts.recentJellyfinAddresses, id: \.self) { recent in
                            Button(recent) {
                                address = recent
                                error = nil
                            }
                        }
                        if !accounts.removableRecentJellyfinAddresses.isEmpty {
                            Button("Manage Recent Servers", systemImage: "gearshape") {
                                managesRecentJellyfinServers = true
                            }
                        }
                    }
                    .disabled(operation != nil)
                    .accessibilityLabel("Recent Jellyfin Servers")
                    .accessibilityIdentifier("login.recentJellyfinServers")
                    .focused($serverFocus, equals: .recents)
                }
                #endif
                Picker("Type", selection: $kind) {
                    Text("Jellyfin").tag(ServerKind.jellyfin)
                    Text("Emby").tag(ServerKind.emby)
                }
                .accessibilityIdentifier("login.type")
                #if os(iOS)
                if let url = try? ServerAddress.parse(address), let origin = ServerClientCertificateOrigin(url) {
                    NavigationLink {
                        ServerClientCertificateView(origin: origin)
                    } label: {
                        Label("Client Certificate", systemImage: "checkmark.shield")
                    }
                    .disabled(operation != nil)
                    .accessibilityIdentifier("login.clientCertificate")
                }
                #endif
                NavigationLink {
                    SiloConnectionView(address: address, accounts: accounts,
                                       store: accounts.allowsPersistentSiloAccounts ? siloStore : nil)
                } label: {
                    Label("Connect to Silo", systemImage: "server.rack")
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("login.silo")
            }
            Section("Nearby Servers") {
                Button("Find Nearby Servers", systemImage: "network", action: discover)
                    .disabled(discoveryTask != nil || operation != nil)
                    .accessibilityIdentifier("login.discover")
                if discoveryTask != nil {
                    ProgressView("Looking for local servers…")
                }
                ForEach(nearbyServers) { server in
                    Button {
                        kind = server.kind
                        address = server.address.absoluteString
                        error = nil
                    } label: {
                        VStack(alignment: .leading) {
                            Text(server.name)
                            Text("\(server.kind.name) · \(server.address.absoluteString)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(operation != nil)
                }
                if let discoveryStatus {
                    Text(discoveryStatus).foregroundStyle(.secondary)
                }
            }
            Section("Account") {
                Button("Browse Public Profiles", systemImage: "person.2", action: loadPublicProfiles)
                    .disabled(operation != nil || profileTask != nil || address.isEmpty)
                    .accessibilityIdentifier("login.publicProfiles")
                if profileTask != nil {
                    ProgressView("Loading profiles…")
                }
                ForEach(publicProfiles) { profile in
                    Button {
                        username = profile.name
                        password = ""
                        resetPublicProfiles()
                        if profile.hasPassword {
                            passwordFocused = true
                        } else {
                            signIn()
                        }
                    } label: {
                        publicProfileLabel(profile)
                    }
                    .disabled(operation != nil)
                }
                if let profileStatus {
                    Text(profileStatus).foregroundStyle(.secondary)
                }
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .accessibilityIdentifier("login.username")
                #if os(tvOS)
                if let server = jellyfinSignInAddress {
                    let names = rememberedJellyfinUsernames(at: server)
                    if !names.isEmpty {
                        Menu("Remembered Usernames", systemImage: "person.crop.circle") {
                            ForEach(names, id: \.self) { name in
                                Button(name) { applyJellyfinUsername(name, at: server) }
                            }
                        }
                        .disabled(operation != nil)
                        .accessibilityLabel("Remembered Usernames")
                        .accessibilityIdentifier("login.rememberedJellyfinUsers")
                    }
                }
                #endif
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .focused($passwordFocused)
                    .accessibilityIdentifier("login.password")
                Button("Sign In", systemImage: "person.crop.circle.badge.checkmark", action: signIn)
                    .disabled(operation != nil || address.isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("login.signIn")
                if kind == .jellyfin {
                    Button("Sign In with Quick Connect", systemImage: "number", action: quickConnect)
                        .disabled(operation != nil || address.isEmpty)
                        .accessibilityIdentifier("login.quickConnect")
                        #if os(tvOS)
                        .focused($quickConnectFocused)
                        #endif
                }
            }
            Section("Online Accounts") {
                NavigationLink {
                    EmbyConnectSignInView(accounts: accounts) { cancel?() }
                } label: {
                    Label("Sign In with Emby Connect", systemImage: "person.crop.circle")
                }
                .disabled(operation != nil)
                NavigationLink {
                    PlexSignInView(accounts: accounts) { cancel?() }
                } label: {
                    Label("Link a Plex Account", systemImage: "link")
                }
                .disabled(operation != nil)
            }
            #if !os(tvOS)
            if let challenge {
                Section("Quick Connect") {
                    Text(challenge.code)
                        .font(.largeTitle.monospacedDigit().bold())
                        .accessibilityIdentifier("login.quickConnectCode")
                    Text("Authorize this code from another Jellyfin client.")
                        .foregroundStyle(.secondary)
                    Button("Cancel", role: .cancel) { operation?.cancel() }
                }
            }
            #endif
            if operation != nil {
                #if os(tvOS)
                ProgressView("Connecting…")
                #else
                ProgressView(challenge == nil ? "Connecting…" : "Waiting for approval…")
                #endif
            }
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Connect to a Server")
        #if os(tvOS)
        .sheet(isPresented: $managesRecentJellyfinServers, onDismiss: {
            serverFocus = accounts.recentJellyfinAddresses.isEmpty ? .address : .recents
        }) {
            TVRecentJellyfinServersView(accounts: accounts)
        }
        #endif
        .toolbar {
            if let cancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
            }
        }
        .onAppear {
            if accounts.allowsPersistentSiloAccounts {
                savedSiloAccounts = (try? siloStore.accounts()) ?? []
            }
        }
        .onDisappear {
            operation?.cancel()
            discoveryTask?.cancel()
            resetPublicProfiles()
        }
        .onChange(of: address) { resetPublicProfiles() }
        .onChange(of: kind) { resetPublicProfiles() }
        #if os(tvOS)
        .onChange(of: jellyfinSignInAddress) { _, server in
            clearJellyfinUsernameAfterAddressChange(to: server)
        }
        .sheet(item: $tvQuickConnectRequest, onDismiss: { quickConnectFocused = true }) { request in
            TVQuickConnectSignInView(request: request)
        }
        #endif
        .sheet(item: $pinRequest) { request in
            AccountPINUnlockView(account: request.account, accounts: accounts, credentialsAreFresh: request.credentialsAreFresh) {
                pinRequest = nil
                cancel?()
            }
        }
        .sheet(item: $passwordRequest) { request in
            AccountPasswordUnlockView(account: request.account, accounts: accounts) {
                passwordRequest = nil
                cancel?()
            }
        }
    }

    private func unlockSaved(_ account: ServerSession) {
        guard operation == nil else { return }
        error = nil
        if accounts.requiresFreshAuthentication(for: account) {
            passwordRequest = PINRequest(account: account)
            return
        }
        operation = Task {
            defer { operation = nil }
            do {
                if try await accounts.unlockSaved(account) == .accepted {
                    cancel?()
                } else {
                    pinRequest = PINRequest(account: account)
                }
            } catch where Task.isCancelled || error is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func loadPublicProfiles() {
        guard profileTask == nil else { return }
        resetPublicProfiles()
        let input = address
        let kind = kind
        profileTask = Task {
            defer { if !Task.isCancelled { profileTask = nil } }
            do {
                let url = try ServerAddress.parse(input)
                let client = PublicServerProfilesClient(baseURL: url, kind: kind, deviceID: accounts.deviceID)
                let profiles = try await client.load()
                try Task.checkCancellation()
                guard address == input, self.kind == kind else { return }
                publicProfiles = profiles
                if profiles.isEmpty { profileStatus = "This server has no public profiles." }
            } catch where Task.isCancelled {
                return
            } catch {
                profileStatus = "Couldn’t load public profiles. You can enter your username and password below."
            }
        }
    }

    private func resetPublicProfiles() {
        profileTask?.cancel()
        profileTask = nil
        publicProfiles = []
        profileStatus = nil
    }

    private func publicProfileLabel(_ profile: PublicServerProfile) -> some View {
        HStack {
            AsyncImage(url: profile.avatarURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(.circle)
            .accessibilityHidden(true)
            Text(profile.name)
        }
    }

    private func discover() {
        guard discoveryTask == nil else { return }
        discoveryStatus = nil
        nearbyServers = []
        discoveryTask = Task {
            defer { discoveryTask = nil }
            do {
                nearbyServers = try await MediaServerDiscovery().scan()
                if nearbyServers.isEmpty {
                    discoveryStatus = "No Jellyfin or Emby servers replied. Check Local Network access or enter a server address."
                }
            } catch where Task.isCancelled {
                return
            } catch {
                discoveryStatus = error.localizedDescription
            }
        }
    }

    private func savedAccountLabel(_ account: ServerSession) -> some View {
        VStack(alignment: .leading) {
            Text(account.userName)
            Text(account.serverName).foregroundStyle(.secondary)
        }
    }

    private func signIn() {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = password
        let kind = kind
        run(requiresSavedPIN: password.isEmpty) { url in
            try await MediaServer.signIn(
                baseURL: url, kind: kind, username: username, password: password, deviceID: accounts.deviceID
            )
        }
    }

    private func quickConnect() {
        #if os(tvOS)
        guard tvQuickConnectRequest == nil else { return }
        do {
            let client = QuickConnectClient(baseURL: try ServerAddress.parse(address), deviceID: accounts.deviceID)
            let request = TVQuickConnectRequest(client: client)
            tvQuickConnectRequest = request
            error = nil
            request.operation = Task {
                defer { request.operation = nil }
                do {
                    let challenge = try await client.initiate()
                    try Task.checkCancellation()
                    request.challenge = challenge
                    let session = try await client.wait(for: challenge)
                    try Task.checkCancellation()
                    guard tvQuickConnectRequest?.id == request.id else { return }
                    try accounts.add(session)
                    password = ""
                    tvQuickConnectRequest = nil
                    cancel?()
                } catch where Task.isCancelled {
                    return
                } catch {
                    request.error = error.localizedDescription
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
        #else
        run { url in
            let client = QuickConnectClient(baseURL: url, deviceID: accounts.deviceID)
            let challenge = try await client.initiate()
            self.challenge = challenge
            return try await client.wait(for: challenge)
        }
        #endif
    }

    private func run(requiresSavedPIN: Bool = false, _ authenticate: @escaping (URL) async throws -> ServerSession) {
        error = nil
        let input = address
        operation = Task {
            defer {
                #if !os(tvOS)
                challenge = nil
                #endif
                operation = nil
            }
            do {
                let url = try ServerAddress.parse(input)
                let session = try await authenticate(url)
                try Task.checkCancellation()
                password = ""
                if requiresSavedPIN {
                    if try await accounts.addPasswordlessSession(session) == .accepted {
                        cancel?()
                    } else {
                        pinRequest = PINRequest(account: session, credentialsAreFresh: true)
                    }
                } else {
                    try accounts.add(session)
                    cancel?()
                }
            } catch where Task.isCancelled {
                return
            } catch let failure as URLError
                where failure.code == .clientCertificateRequired || failure.code == .clientCertificateRejected {
                #if os(iOS)
                self.error = String(localized: "This server needs a client certificate. Import one in the server section and try again.")
                #else
                self.error = failure.localizedDescription
                #endif
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

#if os(tvOS)
@Observable
private final class TVQuickConnectRequest: Identifiable {
    let id = UUID()
    let client: QuickConnectClient
    var challenge: QuickConnectClient.Challenge?
    var error: String?
    @ObservationIgnored var operation: Task<Void, Never>?

    init(client: QuickConnectClient) { self.client = client }
}

private struct TVQuickConnectSignInView: View {
    @Environment(\.dismiss) private var dismiss
    let request: TVQuickConnectRequest
    @State private var approvalQR: (code: String, image: CGImage)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let challenge = request.challenge {
                        HStack(alignment: .center, spacing: 40) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(challenge.code)
                                    .font(.largeTitle.monospacedDigit().bold())
                                    .accessibilityIdentifier("login.quickConnectCode")
                                Text("Authorize this code from another Jellyfin client.")
                                    .foregroundStyle(.secondary)
                            }
                            if let approvalQR, approvalQR.code == challenge.code, request.error == nil {
                                Spacer(minLength: 16)
                                VStack(spacing: 12) {
                                    Image(approvalQR.image, scale: 1, label: Text("Quick Connect approval QR code"))
                                        .resizable()
                                        .interpolation(.none)
                                        .frame(width: 192, height: 192)
                                        .padding(28)
                                        .background(.white)
                                        .accessibilityIdentifier("login.quickConnectApprovalQR")
                                    Text("Or scan this with a phone that's signed in to your server")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: 280)
                                }
                            }
                        }
                    }
                    if let error = request.error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    } else {
                        ProgressView(request.challenge == nil ? "Connecting…" : "Waiting for approval…")
                    }
                }
                Button("Cancel", role: .cancel) { dismiss() }
            }
            .navigationTitle("Quick Connect")
        }
        .task(id: request.challenge?.code) {
            guard let code = request.challenge?.code, let url = await request.client.webApprovalURL(for: code),
                  !Task.isCancelled else { return }
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(url.absoluteString.utf8)
            if let output = filter.outputImage,
               let image = CIContext().createCGImage(output, from: output.extent) {
                approvalQR = (code, image)
            }
        }
        .onDisappear { request.operation?.cancel() }
    }
}
#endif
