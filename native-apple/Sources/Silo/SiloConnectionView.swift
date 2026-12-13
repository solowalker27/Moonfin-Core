import SwiftUI

struct SiloConnectionView: View {
    private struct PendingDevice {
        let client: SiloClient
        let challenge: SiloDeviceChallenge
        let opened: Bool
    }

    let accounts: Accounts
    let saved: SiloSavedAccount?
    let store: SiloCredentialStore?
    let startup: SiloStartupDestination?
    let onExit: (() -> Void)?
    @State private var didAttemptRestore = false
    @State private var didTryStartupProfile = false
    @State private var savedCredentials: SiloSavedAccount?
    @State private var address: String
    @State private var username = ""
    @State private var password = ""
    @State private var replacement = ""
    @State private var confirmation = ""
    @State private var pin = ""
    @State private var client: SiloClient?
    @State private var pendingDevice: PendingDevice?
    @State private var showsApproval = false
    @State private var showsWatchTogether = false
    @State private var watchTogether: SiloWatchTogetherLobby?
    @State private var watchTogetherPlayer: SiloWatchTogetherPlayback?
    @State private var returningToWatchTogetherRoom: UUID?
    @State private var account: SiloAccount?
    @State private var changingPassword = false
    @State private var profiles: [SiloProfile]?
    @State private var lockedProfile: SiloProfile?
    @State private var activeProfile: SiloProfile?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(address: String, accounts: Accounts, saved: SiloSavedAccount? = nil, store: SiloCredentialStore? = nil,
         startup: SiloStartupDestination? = nil, onExit: (() -> Void)? = nil) {
        self.accounts = accounts
        self.saved = saved
        self.store = store
        self.startup = startup
        self.onExit = onExit
        _address = State(initialValue: saved?.baseURL.absoluteString ?? address)
        _username = State(initialValue: saved?.username ?? "")
    }

    @State private var showsPlaybackSettings = false
    @State private var playbackSettingsRevision = UUID()

    private var requiresFreshCredentials: Bool {
        if startup?.requiresFreshAuthentication == true { return true }
        return saved.map { accounts.requiresFreshAuthentication(for: $0) } ?? false
    }

    private var activeAutomationScope: String? {
        guard let client, let account, let activeProfile else { return nil }
        return SiloHomeRows.scope(baseURL: client.baseURL, accountID: account.id, profileID: activeProfile.id)
    }

    private var watchTogetherScope: String? {
        accounts.kidsMode.isEnabled ? nil : activeAutomationScope
    }

    var body: some View {
        Group {
            if accounts.kidsMode.isEnabled {
                ContentUnavailableView("Kids Mode Is On", systemImage: "lock")
            } else if let client, let scope = activeAutomationScope {
                SiloBrowserView(client: client, accountScope: scope, onSessionError: handleSessionError,
                                permitsActivityAccess: { [accounts] in !accounts.kidsMode.isEnabled })
                    .environment(\.siloWatchTogetherLobby, watchTogether)
                    .id(scope)
            } else {
                Form {
                    if let pendingDevice {
                        SiloDeviceCodeSection(challenge: pendingDevice.challenge, opened: pendingDevice.opened,
                                              cancel: cancelDeviceSignIn)
                    } else if changingPassword {
                        changePasswordForm
                    } else if let lockedProfile {
                        pinForm(lockedProfile)
                    } else if account != nil {
                        profilesForm
                    } else if saved != nil && !didAttemptRestore {
                        ProgressView("Opening Saved Silo Account…")
                    } else {
                        signInForm
                    }
                    if operation != nil { ProgressView() }
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
            }
        }
        .environment(\.siloWatchTogetherLobby, watchTogether)
        .navigationTitle(activeProfile.map { "\($0.name) · Silo" } ?? "Silo")
        .task { restoreSavedAccount() }
        .task(id: pendingDevice?.challenge.id) { await waitForDeviceSignIn() }
        .task(id: watchTogetherScope) { await prepareWatchTogether() }
        .sheet(isPresented: $showsWatchTogether, onDismiss: {
            if let playback = watchTogether?.playback { watchTogetherPlayer = playback }
        }) {
            if let watchTogether { SiloWatchTogetherLobbyView(lobby: watchTogether) }
        }
        .onChange(of: watchTogether?.playback?.id) { previous, _ in
            if let playback = watchTogether?.playback {
                if showsWatchTogether { showsWatchTogether = false }
                else { watchTogetherPlayer = playback }
            } else {
                if let previous, watchTogetherPlayer?.id == previous, let room = watchTogether?.room, room.phase == .lobby {
                    returningToWatchTogetherRoom = room.id
                }
                watchTogetherPlayer = nil
            }
        }
        .fullScreenCover(item: $watchTogetherPlayer, onDismiss: {
            if let returning = returningToWatchTogetherRoom, watchTogether?.room?.id == returning,
               watchTogether?.room?.phase == .lobby {
                showsWatchTogether = true
            }
            returningToWatchTogetherRoom = nil
        }) { playback in
            SiloWatchTogetherPlaybackView(playback: playback, lobby: watchTogether) {
                watchTogether?.dismissPlayback(playback.id)
                watchTogetherPlayer = nil
            }
            .onDisappear { watchTogether?.dismissPlayback(playback.id) }
        }
        .sheet(isPresented: $showsApproval) {
            if let client { SiloApproveDeviceView(client: client) }
        }
        .sheet(isPresented: $showsPlaybackSettings) {
            if let scope = activeAutomationScope {
                let revision = playbackSettingsRevision
                SiloMarkerSettingsView(autoplay: Binding(get: {
                    accounts.playbackAutomation(for: scope).autoplay
                }, set: { enabled in
                    guard activeAutomationScope == scope else { return }
                    accounts.setSiloAutoplay(enabled, for: scope)
                }), waitForPlayNext: Binding(get: {
                    accounts.playbackAutomation(for: scope).waitsForSiloNextEpisode
                }, set: { enabled in
                    guard activeAutomationScope == scope else { return }
                    accounts.setSiloWaitForPlayNext(enabled, for: scope)
                }), nextUpCountdown: Binding(get: {
                    accounts.playbackAutomation(for: scope).siloNextUpCountdown
                }, set: { timeout in
                    guard activeAutomationScope == scope else { return }
                    accounts.setSiloNextUpCountdown(timeout, for: scope)
                }), nextUpDisplay: Binding(get: {
                    accounts.playbackAutomation(for: scope).display
                }, set: { display in
                    guard activeAutomationScope == scope else { return }
                    accounts.setSiloNextUpDisplay(display, for: scope)
                }), stillWatching: Binding(get: {
                    accounts.playbackAutomation(for: scope).stillWatching
                }, set: { behavior in
                    guard activeAutomationScope == scope else { return }
                    accounts.setSiloStillWatching(behavior, for: scope)
                }), videoTimelineScope: scope, canEditVideoTimeline: {
                    activeAutomationScope == scope && playbackSettingsRevision == revision && !accounts.kidsMode.isEnabled
                })
            }
        }
        .toolbar {
            if let onExit {
                ToolbarItem(placement: .cancellationAction) {
                    Button("All Accounts") {
                        operation?.cancel()
                        retireWatchTogether()
                        onExit()
                    }
                    .accessibilityIdentifier("silo.allAccounts")
                }
            }
            if watchTogether != nil && watchTogetherScope != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Watch Together", systemImage: "person.2.wave.2") { showsWatchTogether = true }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("silo.watchTogether.open")
                }
            }
            if client != nil && !accounts.kidsMode.isEnabled {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Silo Account", systemImage: "person.crop.circle") {
                        if activeProfile != nil {
                            Button("Switch Profile", systemImage: "person.2", action: switchProfile)
                            Button("Playback Settings", systemImage: "play.square") { showsPlaybackSettings = true }
                                .accessibilityIdentifier("silo.playback.settings")
                        }
                        if let activeProfile, let savedCredentials {
                            startupChoices(for: activeProfile, on: savedCredentials)
                        }
                        Button("Approve Another Device", systemImage: "checkmark.circle") { showsApproval = true }
                        Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive, action: signOut)
                    }
                    .disabled(operation != nil)
                    .accessibilityIdentifier("silo.accountMenu")
                }
            }
        }
    }

    private func startupChoices(for profile: SiloProfile, on account: SiloSavedAccount) -> some View {
        Menu("On Launch", systemImage: "door.left.hand.open") {
            ForEach(AccountStartupBehavior.allCases) { behavior in
                let selected = behavior == .useThisProfile
                    ? accounts.isSiloStartupProfile(profile, on: account)
                    : accounts.startupBehavior == behavior
                Button {
                    do { try accounts.setSiloStartupBehavior(behavior, profile: profile, on: account) }
                    catch { accounts.error = error.localizedDescription }
                } label: {
                    if selected { Label(behavior.title, systemImage: "checkmark") }
                    else { Text(behavior.title) }
                }
            }
            Toggle("Require Fresh Sign-In", isOn: Binding(
                get: { accounts.alwaysAuthenticate },
                set: accounts.setAlwaysAuthenticate
            ))
        }
    }

    private var signInForm: some View {
        Section("Server") {
            TextField("Silo Server Address", text: $address)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityIdentifier("silo.address")
                .disabled(saved != nil)
            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.username)
                .accessibilityIdentifier("silo.username")
                .disabled(saved != nil)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .accessibilityIdentifier("silo.password")
            Button("Sign In", systemImage: "person.crop.circle.badge.checkmark", action: signIn)
                .disabled(operation != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                .accessibilityIdentifier("silo.signIn")
            Button("Sign In with a Code", systemImage: "qrcode", action: beginDeviceSignIn)
                .disabled(operation != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("silo.deviceSignIn")
        }
    }

    private var changePasswordForm: some View {
        Section("Choose a New Password") {
            Text("This account uses a temporary password. Change it to open your Silo profiles.")
            SecureField("Current Password", text: $password).textContentType(.password)
            SecureField("New Password", text: $replacement).textContentType(.newPassword)
            SecureField("Confirm New Password", text: $confirmation).textContentType(.newPassword)
            Button("Change Password", action: changePassword)
                .disabled(operation != nil || password.isEmpty || replacement.isEmpty || replacement != confirmation)
        }
    }

    private var profilesForm: some View {
        Section("Profiles") {
            if let profiles {
                if profiles.isEmpty {
                    Text("This account has no profiles.").foregroundStyle(.secondary)
                    Button("Reload Profiles", action: loadProfiles).disabled(operation != nil)
                }
                ForEach(profiles) { profile in
                    Button {
                        if profile.hasPIN {
                            error = nil
                            lockedProfile = profile
                        } else {
                            selectProfile(profile)
                        }
                    } label: {
                        Label(profile.name, systemImage: profile.hasPIN ? "lock.circle" : "person.crop.circle")
                    }
                    .disabled(operation != nil)
                    .accessibilityIdentifier("silo.profile.\(profile.id)")
                }
            } else if operation == nil {
                Button("Reload Profiles", action: loadProfiles)
            }
        }
    }

    private func pinForm(_ profile: SiloProfile) -> some View {
        Section(profile.name) {
            SecureField("Profile PIN", text: $pin)
                .keyboardType(.numberPad)
                .accessibilityIdentifier("silo.pin")
            Button("Unlock Profile", systemImage: "lock.open") { selectProfile(profile, pin: pin) }
                .disabled(pin.isEmpty || operation != nil)
                .accessibilityIdentifier("silo.unlock")
            Button("Choose Another Profile", role: .cancel) {
                lockedProfile = nil
                pin = ""
                error = nil
            }
            .disabled(operation != nil)
        }
    }

    private func restoreSavedAccount() {
        guard !didAttemptRestore, let saved, let store else { return }
        if requiresFreshCredentials {
            didAttemptRestore = true
            return
        }
        run {
            defer { didAttemptRestore = true }
            let connection = SiloClient(baseURL: saved.baseURL, deviceID: accounts.deviceID)
            let account = try await connection.restoreAccount(saved, from: store)
            try confirmSiloAccess()
            self.account = account
            client = connection
            savedCredentials = saved
            try await loadProfiles(using: connection)
        }
    }

    private func save(_ account: SiloAccount, with client: SiloClient) async throws {
        try confirmSiloAccess()
        guard let store else { return }
        do {
            savedCredentials = try await client.saveAccount(account, to: store)
        } catch {
            accounts.error = error.localizedDescription
        }
        try confirmSiloAccess()
    }

    private func confirmSiloAccess() throws {
        guard !accounts.kidsMode.isEnabled else { throw ConnectionError.kidsModeLocked }
    }

    private func signIn() {
        run {
            let url = try ServerAddress.parse(address)
            let connection = SiloClient(baseURL: url, deviceID: accounts.deviceID)
            try await connection.checkServer()
            let result = try await connection.signIn(username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                                      password: password)
            try await completeSignIn(result, connection: connection)
        }
    }

    private func beginDeviceSignIn() {
        run {
            let url = try ServerAddress.parse(address)
            let connection = SiloClient(baseURL: url, deviceID: accounts.deviceID)
            try await connection.checkServer()
            let challenge = try await connection.beginDeviceSignIn()
            password = ""
            pendingDevice = PendingDevice(client: connection, challenge: challenge, opened: false)
        }
    }

    private func waitForDeviceSignIn() async {
        guard let initial = pendingDevice else { return }
        let id = initial.challenge.id
        do {
            while let current = pendingDevice, current.challenge.id == id {
                let remaining = current.challenge.expiresAt.timeIntervalSinceNow
                if remaining > 0 {
                    try await Task.sleep(for: .seconds(min(current.challenge.interval, remaining)))
                }
                let poll = try await current.client.pollDeviceSignIn(current.challenge)
                try Task.checkCancellation()
                guard pendingDevice?.challenge.id == id else { return }
                switch poll {
                case .pending(let updated, let opened):
                    pendingDevice = PendingDevice(client: current.client, challenge: updated, opened: opened)
                case .approved(let account):
                    try await completeSignIn(account, connection: current.client)
                    pendingDevice = nil
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard pendingDevice?.challenge.id == id else { return }
            pendingDevice = nil
            if !handleSessionError(error) { self.error = error.localizedDescription }
        }
    }

    private func cancelDeviceSignIn() {
        guard let pending = pendingDevice else { return }
        pendingDevice = nil
        run { try await pending.client.cancelDeviceSignIn(pending.challenge) }
    }

    private func completeSignIn(_ result: SiloAccount, connection: SiloClient) async throws {
        try confirmSiloAccess()
        if let saved, result.id != saved.accountID || connection.baseURL != saved.baseURL {
            try? await connection.signOut()
            throw ConnectionError.differentProfile
        }
        client = connection
        account = result
        changingPassword = result.passwordChangeRequired
        if !changingPassword {
            password = ""
            try await save(result, with: connection)
            try await loadProfiles(using: connection)
        }
    }

    private func changePassword() {
        guard let client else { return }
        run {
            try await client.changePassword(current: password, new: replacement)
            try confirmSiloAccess()
            password = ""
            replacement = ""
            confirmation = ""
            changingPassword = false
            if let account {
                let updated = SiloAccount(id: account.id, username: account.username, passwordChangeRequired: false)
                self.account = updated
                try await save(updated, with: client)
            }
            try await loadProfiles(using: client)
        }
    }

    private func loadProfiles() {
        guard let client else { return }
        run { try await loadProfiles(using: client) }
    }

    private func loadProfiles(using client: SiloClient) async throws {
        let listed = try await client.profiles()
        try confirmSiloAccess()
        profiles = listed
        guard let startup, !didTryStartupProfile else { return }
        didTryStartupProfile = true
        switch startup.selection(from: listed) {
        case .chooseProfile:
            return
        case .unlock(let profile):
            lockedProfile = profile
        case .open(let profile):
            try await openProfile(profile, using: client, pin: nil)
        }
    }

    private func selectProfile(_ profile: SiloProfile, pin: String? = nil) {
        guard let client else { return }
        run {
            defer { self.pin = "" }
            try await openProfile(profile, using: client, pin: pin)
        }
    }

    private func openProfile(_ profile: SiloProfile, using client: SiloClient, pin: String?) async throws {
        try confirmSiloAccess()
        try await client.selectProfile(profile, pin: pin)
        do {
            try confirmSiloAccess()
        } catch {
            await client.clearProfile()
            throw error
        }
        if let savedCredentials {
            do { try accounts.recordSiloProfile(profile, on: savedCredentials) }
            catch { accounts.error = error.localizedDescription }
        }
        if let account {
            let scope = SiloHomeRows.scope(baseURL: client.baseURL, accountID: account.id, profileID: profile.id)
            try await client.bindPlaybackAutomationScope(scope, toProfileID: profile.id)
            try confirmSiloAccess()
            accounts.adoptPlaybackAutomation(for: scope)
        }
        lockedProfile = nil
        playbackSettingsRevision = UUID()
        activeProfile = profile
    }

    private func prepareWatchTogether() async {
        guard let scope = watchTogetherScope, let client else {
            retireWatchTogether()
            return
        }
        guard let profile = await client.activeProfile, watchTogetherScope == scope, !Task.isCancelled else { return }
        if let current = watchTogether?.client, current.silo === client, current.profile == profile { return }
        retireWatchTogether()
        let service = SiloWatchTogetherClient(silo: client, profile: profile)
        guard let features = try? await service.features(), await service.isCurrent(),
              watchTogetherScope == scope, !Task.isCancelled else { return }
        watchTogether = SiloWatchTogetherLobby(client: service, features: features)
    }

    private func retireWatchTogether() {
        watchTogether?.retire()
        watchTogether = nil
        showsWatchTogether = false
        watchTogetherPlayer = nil
    }

    private func switchProfile() {
        guard let client else { return }
        retireWatchTogether()
        run {
            showsPlaybackSettings = false
            activeProfile = nil
            lockedProfile = nil
            await client.clearProfile()
            try await loadProfiles(using: client)
        }
    }

    private func signOut() {
        guard let client else { return }
        retireWatchTogether()
        run {
            defer {
                if let savedCredentials { accounts.forgetSiloStartupReferences(for: savedCredentials) }
                reset()
                onExit?()
            }
            try await client.signOut()
        }
    }

    private func reset() {
        retireWatchTogether()
        client = nil
        savedCredentials = nil
        pendingDevice = nil
        showsApproval = false
        showsPlaybackSettings = false
        account = nil
        profiles = nil
        activeProfile = nil
        lockedProfile = nil
        changingPassword = false
        password = ""
        replacement = ""
        confirmation = ""
        pin = ""
    }

    private func handleSessionError(_ error: any Error) -> Bool {
        switch error {
        case SiloClientError.signedOut: reset()
        case SiloClientError.pinRequired:
            retireWatchTogether()
            showsPlaybackSettings = false
            lockedProfile = activeProfile
            activeProfile = nil
        default: return false
        }
        self.error = error.localizedDescription
        return true
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        error = nil
        operation = Task {
            defer { operation = nil }
            do {
                try confirmSiloAccess()
                try await work()
            } catch is CancellationError {
                return
            } catch {
                if !handleSessionError(error) { self.error = error.localizedDescription }
            }
        }
    }
}

private struct SiloBrowserView: View {
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    private enum SearchScope {
        case titles, people
    }

    private struct CuratedLoad: Equatable {
        let sectionIDs: Set<String>
        let revision: Int
    }

    private struct HomeCollectionSources: Equatable {
        let profile: SiloClient.ProfileIdentity
        let libraryIDs: [String]
        let libraryRevision: Int
    }

    let client: SiloClient
    let accountScope: String
    let onSessionError: (any Error) -> Bool
    let permitsActivityAccess: @MainActor () -> Bool
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var libraries: [SiloLibrary]?
    @State private var libraryNavigationProfile: SiloClient.ProfileIdentity?
    @State private var libraryLoadRevision = 0
    @State private var home: SiloHomeRows?
    @State private var homeProfile: SiloClient.ProfileIdentity?
    @State private var homeRequestRevision = 0
    @State private var dismissalWork: Task<Void, Never>?
    @State private var dismissalError: String?
    @State private var curatedItems: [String: [SiloTitle]] = [:]
    @State private var collectionSources: HomeCollectionSources?
    @State private var loadedCollections: (sources: HomeCollectionSources, cards: [SiloCollection])?
    @State private var revision = 0
    @State private var editingHome = false
    @State private var activityOpening: SiloHomeActivityOpening?
    @State private var search = ""
    @State private var searchScope = SearchScope.titles
    @State private var error: String?
    #if os(iOS)
    @State private var requestsProfile: SiloClient.ProfileIdentity?
    #endif

    private var homeRows: [HomeLayoutEditor.Row] {
        [HomeLayoutEditor.Row(id: HomeLayout.resume, title: "Continue Watching"),
         HomeLayoutEditor.Row(id: HomeLayout.nextUp, title: "Next Up"),
         HomeLayoutEditor.Row(id: SiloHomeRows.collectionsRowID, title: String(localized: "Collections"))] + (home?.curated ?? []).map {
            HomeLayoutEditor.Row(id: $0.rowID, title: $0.title)
        }
    }

    private var visibleRows: [String] {
        HomeLayout(data: layoutData).enabledRows(defaults: homeRows.map(\.id), accountID: accountScope)
    }

    private var playsActivityOnSelect: Bool {
        HomeLayout(data: layoutData).activityDefaultAction(accountID: accountScope) == .play
    }

    private var curatedLoad: CuratedLoad {
        let visible = Set(visibleRows)
        let ids = (home?.curated ?? []).filter { visible.contains($0.rowID) }.map(\.id)
        return CuratedLoad(sectionIDs: Set(ids), revision: revision)
    }

    private var homeCollectionRequest: HomeCollectionSources? {
        guard let collectionSources, collectionSources.libraryRevision == libraryLoadRevision,
              visibleRows.contains(SiloHomeRows.collectionsRowID) else { return nil }
        return collectionSources
    }

    var body: some View {
        Group {
            let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
            if !term.isEmpty {
                VStack(spacing: 8) {
                    Picker("Search Scope", selection: $searchScope) {
                        Text("Titles").tag(SearchScope.titles)
                        Text("People").tag(SearchScope.people)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("silo.search.scope")
                    .padding(.horizontal)

                    ZStack {
                        SiloCatalogView(client: client, scope: .search(term), onSessionError: onSessionError)
                            .id(term)
                            .opacity(searchScope == .titles ? 1 : 0)
                            .allowsHitTesting(searchScope == .titles)
                            .accessibilityHidden(searchScope != .titles)
                        if searchScope == .people {
                            SiloPeopleSearchView(client: client, term: term, onSessionError: onSessionError)
                                .id(term)
                        }
                    }
                }
            } else {
                List {
                    if let home {
                        ForEach(visibleRows, id: \.self) { row in
                            switch row {
                            case HomeLayout.resume: homeSection("Continue Watching", titles: home.resume, dismissal: .continueWatching)
                            case HomeLayout.nextUp: homeSection("Next Up", titles: home.nextUp, dismissal: .nextUp)
                            case SiloHomeRows.collectionsRowID: homeCollectionSection
                            default:
                                if let section = home.curated.first(where: { $0.rowID == row }) {
                                    homeSection(section.title, titles: curatedItems[section.id] ?? [])
                                }
                            }
                        }
                        Section {
                            Button("Edit Home", systemImage: "rectangle.grid.1x2") { editingHome = true }
                                .accessibilityIdentifier("silo.editHome")
                        }
                    }
                    Section {
                        #if os(iOS)
                        if let requestsProfile, permitsActivityAccess() {
                            SiloRequestsLink(client: client, profile: requestsProfile, onSessionError: onSessionError)
                        }
                        #endif
                        NavigationLink {
                            SiloFavoritesView(client: client, onSessionError: onSessionError)
                                .environment(\.siloWatchTogetherLobby, watchTogether)
                        } label: {
                            Label("Favorites", systemImage: "heart")
                        }
                        .accessibilityIdentifier("silo.favorites")
                        NavigationLink {
                            SiloCollectionsView(client: client, scope: .personal, onSessionError: onSessionError)
                                .environment(\.siloWatchTogetherLobby, watchTogether)
                        } label: {
                            Label("Collections", systemImage: "rectangle.stack")
                        }
                        .accessibilityIdentifier("silo.collections.personal")
                    }
                    Section("Libraries") {
                        if let libraryNavigationProfile {
                            NavigationLink {
                                libraryNavigationSettings(for: libraryNavigationProfile)
                            } label: {
                                Label("Library Navigation", systemImage: "slider.horizontal.3")
                            }
                            .accessibilityIdentifier("silo.library.navigation-settings")
                        }
                        if let libraries {
                            if libraries.isEmpty {
                                ContentUnavailableView("No Libraries", systemImage: "rectangle.stack",
                                                       description: Text("This profile has no movie or TV libraries."))
                            }
                            ForEach(libraries) { library in
                                NavigationLink {
                                    SiloCatalogView(client: client, scope: .library(library),
                                                    onSessionError: onSessionError, accountScope: accountScope)
                                        .navigationTitle(library.name)
                                        .environment(\.siloWatchTogetherLobby, watchTogether)
                                } label: {
                                    Label(library.name, systemImage: library.symbol)
                                }
                                .accessibilityIdentifier("silo.library.\(library.id)")
                            }
                        } else if let error {
                            SiloLoadError(message: error) { Task { await loadLibraries() } }
                        } else {
                            ProgressView("Loading Libraries…")
                        }
                    }
                }
                .refreshable { await loadHome() }
            }
        }
        .searchable(text: $search, prompt: "Search Silo")
        .alert("Couldn’t Hide Title", isPresented: Binding(
            get: { dismissalError != nil },
            set: { if !$0 { dismissalError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(dismissalError ?? "")
        }
        .onDisappear { dismissalWork?.cancel() }
        .sheet(isPresented: $editingHome) {
            HomeLayoutEditor(accountID: accountScope, rows: homeRows, includesRecommendations: false,
                             includesActivityAction: permitsActivityAccess())
        }
        .navigationDestination(item: $activityOpening) { opening in
            SiloTitleView(client: client, summary: opening.title, onSessionError: onSessionError, homeOpening: opening)
                .environment(\.siloWatchTogetherLobby, watchTogether)
        }
        .task { await loadHome() }
        #if os(iOS)
        .task(id: homeRequestRevision) { await refreshRequestsAccess() }
        #endif
        .task(id: curatedLoad) { await loadCurated(curatedLoad) }
        .task(id: homeCollectionRequest) {
            if let requested = homeCollectionRequest { await loadHomeCollections(requested) }
            else { loadedCollections = nil }
        }
    }

    #if os(iOS)
    private func refreshRequestsAccess() async {
        guard permitsActivityAccess(), let profile = await client.activeProfile else {
            requestsProfile = nil
            return
        }
        do {
            let available = try await client.requestsAvailable(forProfile: profile)
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            requestsProfile = available ? profile : nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            requestsProfile = nil
            _ = onSessionError(error)
        }
    }
    #endif

    @ViewBuilder private var homeCollectionSection: some View {
        if let loadedCollections, loadedCollections.sources == homeCollectionRequest, !loadedCollections.cards.isEmpty {
            Section("Collections") {
                ForEach(loadedCollections.cards) { collection in
                    SiloCollectionLink(client: client, collection: collection, profile: loadedCollections.sources.profile,
                                       onSessionError: onSessionError)
                        .accessibilityIdentifier("silo.home.collection.\(collection.id.accessibilitySuffix)")
                }
            }
        }
    }

    private func loadHomeCollections(_ requested: HomeCollectionSources) async {
        do {
            let cards = try await client.homeCollectionCards(visibleLibraryIDs: requested.libraryIDs, forProfile: requested.profile)
            guard !Task.isCancelled, requested == homeCollectionRequest,
                  await client.activeProfile == requested.profile, !Task.isCancelled,
                  requested == homeCollectionRequest else { return }
            loadedCollections = (requested, cards)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, requested == homeCollectionRequest { _ = onSessionError(error) }
        }
    }

    @ViewBuilder
    private func homeSection(_ heading: String, titles: [SiloTitle], dismissal: SiloHomeDismissal? = nil) -> some View {
        if !titles.isEmpty {
            Section(heading) {
                ForEach(titles) { title in
                    if let dismissal, let homeProfile {
                        Button {
                            openActivity(title, from: dismissal, profile: homeProfile, play: playsActivityOnSelect)
                        } label: {
                            Label(title.title, systemImage: title.kind.symbol)
                        }
                        .contextMenu {
                            if playsActivityOnSelect {
                                Button("Open Details", systemImage: "info.circle") {
                                    openActivity(title, from: dismissal, profile: homeProfile, play: false)
                                }
                                .accessibilityIdentifier("home.activity.open-details")
                            }
                            Button(dismissal.actionTitle, systemImage: "eye.slash") {
                                hideHomeTitle(title, from: dismissal, forProfile: homeProfile)
                            }
                            .disabled(dismissalWork != nil)
                        }
                    } else if dismissal == nil {
                        NavigationLink {
                            SiloTitleView(client: client, summary: title, onSessionError: onSessionError)
                                .environment(\.siloWatchTogetherLobby, watchTogether)
                        } label: {
                            Label(title.title, systemImage: title.kind.symbol)
                        }
                    }
                }
            }
        }
    }

    private func openActivity(_ title: SiloTitle, from row: SiloHomeDismissal, profile: SiloClient.ProfileIdentity,
                              play: Bool) {
        let cards = row == .continueWatching ? home?.resume : home?.nextUp
        guard permitsActivityAccess(), homeProfile == profile,
              let current = cards?.first(where: { $0.id == title.id && $0.kind == title.kind && $0.seriesID == title.seriesID }) else { return }
        activityOpening = SiloHomeActivityOpening(title: current, profile: profile, playsOnArrival: play,
                                                  permitsAccess: permitsActivityAccess)
    }

    private func hideHomeTitle(_ title: SiloTitle, from row: SiloHomeDismissal, forProfile profile: SiloClient.ProfileIdentity) {
        let visible = row == .continueWatching ? home?.resume : home?.nextUp
        guard dismissalWork == nil, homeProfile == profile,
              let current = visible?.first(where: { $0.id == title.id }), current.kind == title.kind,
              current.progressUpdatedAt == title.progressUpdatedAt, current.seriesID == title.seriesID else { return }

        dismissalWork = Task {
            defer { dismissalWork = nil }
            do {
                try await client.dismissHomeTitle(title, from: row, forProfile: profile)
                guard await client.activeProfile == profile, !Task.isCancelled, homeProfile == profile else { return }
                switch row {
                case .continueWatching: home?.resume.removeAll { $0.id == title.id }
                case .nextUp: home?.nextUp.removeAll { $0.id == title.id }
                }
                await loadHomeRows(forProfile: profile, progressOnly: true)
            } catch is CancellationError {
                return
            } catch {
                if case SiloClientError.http(let status) = error, [409, 412, 422].contains(status) {
                    await loadHomeRows(forProfile: profile, progressOnly: true)
                }
                if !Task.isCancelled, homeProfile == profile, !onSessionError(error) {
                    dismissalError = error.localizedDescription
                }
            }
        }
    }

    private func loadHome() async {
        async let shelves: Void = loadHomeRows()
        await loadLibraries()
        await shelves
    }

    private func loadHomeRows(forProfile expected: SiloClient.ProfileIdentity? = nil, progressOnly: Bool = false) async {
        guard let profile = await client.activeProfile, expected == nil || expected == profile else { return }
        homeRequestRevision += 1
        let requested = homeRequestRevision
        do {
            let updated = try await client.homeRows(forProfile: profile)
            guard await client.activeProfile == profile, !Task.isCancelled, requested == homeRequestRevision else { return }
            homeProfile = profile
            if progressOnly, home != nil {
                home?.resume = updated.resume
                home?.nextUp = updated.nextUp
            } else {
                home = updated
                revision += 1
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, requested == homeRequestRevision { _ = onSessionError(error) }
        }
    }

    private func loadCurated(_ load: CuratedLoad) async {
        let client = self.client
        curatedItems = curatedItems.filter { load.sectionIDs.contains($0.key) }
        await withTaskGroup(of: (String, Result<[SiloTitle], any Error>).self) { group in
            for id in load.sectionIDs {
                group.addTask {
                    do { return (id, .success(try await client.curatedHomeItems(sectionID: id))) }
                    catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                guard !Task.isCancelled, load == curatedLoad else { return }
                switch result {
                case .success(let items): curatedItems[id] = items
                case .failure(let error):
                    if !(error is CancellationError) && onSessionError(error) { return }
                }
            }
        }
    }

    private func libraryNavigationSettings(for profile: SiloClient.ProfileIdentity) -> some View {
        LibraryNavigationSettingsView(isActive: { libraryNavigationProfile == profile },
            loadSettings: { try await client.libraryNavigationSettings(forProfile: profile) },
            saveVisibility: { try await client.setLibraryNavigationVisible($0, libraryID: $1.id, forProfile: profile) },
            saveOrder: { try await client.setLibraryNavigationOrder($0.map(\.id), forProfile: profile) },
            onSaved: { _ in await loadLibraries(forProfile: profile) },
            onSessionError: onSessionError)
    }

    private func loadLibraries(forProfile expected: SiloClient.ProfileIdentity? = nil) async {
        guard let profile = await client.activeProfile, expected == nil || expected == profile else { return }
        libraryLoadRevision += 1
        let revision = libraryLoadRevision
        error = nil
        do {
            let updated = try await client.visibleNavigationLibraries(forProfile: profile)
            guard await client.activeProfile == profile, !Task.isCancelled, libraryLoadRevision == revision else { return }
            libraries = updated
            libraryNavigationProfile = profile
            collectionSources = .init(profile: profile, libraryIDs: updated.map(\.id), libraryRevision: revision)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, libraryLoadRevision == revision, !onSessionError(error) else { return }
            self.error = error.localizedDescription
            if await client.activeProfile == profile, !Task.isCancelled, libraryLoadRevision == revision {
                collectionSources = .init(profile: profile, libraryIDs: [], libraryRevision: revision)
            }
        }
    }
}

private struct SiloLoadError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn’t Load Content", systemImage: "exclamationmark.circle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again", action: retry)
        }
    }
}

private struct SiloFavoritesView: View {
    let client: SiloClient
    let onSessionError: (any Error) -> Bool
    @State private var kind = SiloTitle.Kind.movie

    var body: some View {
        VStack(spacing: 0) {
            Picker("Favorites", selection: $kind) {
                Text("Movies").tag(SiloTitle.Kind.movie)
                Text("Shows").tag(SiloTitle.Kind.series)
                Text("Episodes").tag(SiloTitle.Kind.episode)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            SiloCatalogView(client: client, scope: .favorites(kind), onSessionError: onSessionError)
                .id(kind)
        }
        .navigationTitle("Favorites")
    }
}

struct SiloCatalogView: View {
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    enum Scope: Equatable {
        case library(SiloLibrary)
        case search(String)
        case favorites(SiloTitle.Kind)
        case collection(SiloCollection)
    }

    let client: SiloClient
    let scope: Scope
    let onSessionError: (any Error) -> Bool
    var accountScope: String? = nil
    var expectedProfile: SiloClient.ProfileIdentity? = nil

    @AppStorage(LibraryBrowsingPreferences.storageKey) private var browsingData = Data()
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #else
    @FocusState private var focusedTitle: String?
    @State private var deferredTVLetter: (letter: String, query: Query, profile: SiloClient.ProfileIdentity)?
    #endif
    @State private var profile: SiloClient.ProfileIdentity?
    @State private var loadedQuery: Query?
    @State private var loadedFacets: (request: FacetRequest, values: SiloLibraryFacets)?
    @State private var listing: Listing?
    @State private var loadedLetterIndex = false
    @State private var letterIndex: SiloLibraryLetterIndex?
    @State private var loading = false
    @State private var jumping = false
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var cursorRestartedForRequest: UUID?
    @State private var scrollTarget: ScrollTarget?
    @State private var showsAlphabetPicker = false
    @State private var pendingRemoval: CollectionRemoval?
    @State private var removalWork: Task<Void, Never>?
    @State private var removalError: String?
    @State private var removedMemberCount = 0

    private struct CollectionRemoval {
        let title: SiloTitle
        let collection: SiloCollection
        let profile: SiloClient.ProfileIdentity
    }

    private struct Query: Equatable {
        let scope: Scope
        let browseOptions: SiloLibraryBrowseOptions
    }

    private struct FacetRequest: Equatable {
        let library: SiloLibrary
        let profile: SiloClient.ProfileIdentity
    }

    private struct Listing {
        var titles: [SiloTitle] = []
        var nextCursor: String?
        var windowCursor: String?
        var fetchedCount = 0
        private var collectionCursors = Set<String>()

        mutating func append(_ page: SiloCatalogPage, consumedCursor: String?, collection: Bool = false) {
            var seen = Set(titles.map(\.id))
            let cards = collection ? page.items.filter { $0.kind != .unknown } : page.items
            titles += cards.filter { seen.insert($0.id).inserted }
            fetchedCount += page.items.count
            if collection, let consumedCursor { collectionCursors.insert(consumedCursor) }
            let repeatingCursor = page.nextCursor.map { collectionCursors.contains($0) } ?? false
            nextCursor = consumedCursor == page.nextCursor || page.items.isEmpty || repeatingCursor ? nil : page.nextCursor
            windowCursor = page.windowCursor ?? windowCursor
        }
    }

    private struct ScrollTarget: Equatable {
        let id: UUID
        let titleID: String
        let profile: SiloClient.ProfileIdentity
    }

    private var preferenceScope: LibraryBrowsingPreferences.Scope? {
        guard let accountScope, case .library(let library) = scope else { return nil }
        return .init(accountID: accountScope, libraryID: library.id, genreID: nil)
    }

    private var options: LibraryBrowsingPreferences.Options {
        guard let preferenceScope else { return .init(sort: .title, filters: .init(), layout: .grid) }
        return LibraryBrowsingPreferences(data: browsingData).options(scope: preferenceScope, initialFilter: .all)
    }

    private func option<Value>(_ keyPath: WritableKeyPath<LibraryBrowsingPreferences.Options, Value>) -> Binding<Value> {
        Binding {
            options[keyPath: keyPath]
        } set: { value in
            guard let preferenceScope else { return }
            var updated = options
            updated[keyPath: keyPath] = value
            var preferences = LibraryBrowsingPreferences(data: browsingData)
            preferences.save(updated, scope: preferenceScope)
            browsingData = preferences.data
        }
    }

    private var query: Query {
        let current = options
        return Query(scope: scope, browseOptions: .init(sort: current.sort, filters: current.filters,
                                                        facetSelection: current.siloFacets))
    }

    private var facetRequest: FacetRequest? {
        guard preferenceScope != nil, let profile, case .library(let library) = scope else { return nil }
        return FacetRequest(library: library, profile: profile)
    }

    private func facetOption(_ facet: SiloLibraryFacet) -> Binding<Set<String>> {
        let selection = option(\.siloFacets)
        return Binding {
            selection.wrappedValue[facet]
        } set: { values in
            var updated = selection.wrappedValue
            updated[facet] = values
            selection.wrappedValue = updated
        }
    }

    private func facetChoices(_ facet: SiloLibraryFacet) -> [SiloLibraryFacets.Choice] {
        let available = loadedFacets?.request == facetRequest ? loadedFacets?.values.choices(for: facet) ?? [] : []
        let saved = options.siloFacets[facet].subtracting(available.map(\.value))
        return available + saved.sorted().map { value in
            SiloLibraryFacets.Choice(value: value, label: facet.label(for: value, locale: .current) ?? value)
        }
    }

    private var alphabetApplies: Bool { preferenceScope != nil && options.sort == .title }
    private var showsAlphabet: Bool { alphabetApplies && options.showsAlphabet }
    private var currentListing: Listing? { loadedQuery == query ? listing : nil }
    private var canJump: Bool { showsAlphabet && profile != nil && currentListing?.titles.isEmpty == false }

    var body: some View {
        ScrollViewReader { proxy in
            catalogScroll
                .task(id: scrollTarget) {
                    guard let target = scrollTarget else { return }
                    await Task.yield()
                    guard showsAlphabet, target == scrollTarget,
                          (try? await requireCurrent(target.id, profile: target.profile)) != nil else { return }
                    proxy.scrollTo(target.titleID, anchor: .top)
                    #if os(tvOS)
                    await Task.yield()
                    if !Task.isCancelled, target == scrollTarget { focusedTitle = target.titleID }
                    #endif
                }
        }
        #if os(iOS)
        .toolbar { alphabetControls }
        #else
        .sheet(isPresented: $showsAlphabetPicker, onDismiss: {
            guard let selection = deferredTVLetter else { return }
            deferredTVLetter = nil
            if selection.query == query, selection.profile == profile { jump(selection.letter) }
        }) { alphabetPicker }
        #endif
        .task(id: query) {
            let requested = query
            if case .search = requested.scope {
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
            }
            guard let selected = await client.activeProfile, !Task.isCancelled, requested == query,
                  expectedProfile == nil || selected == expectedProfile else { return }
            if selected != profile || loadedQuery != requested { listing = nil }
            profile = selected
            loadedQuery = requested
            if listing == nil { await load(cursor: nil, profile: selected, id: beginWork()) }
        }
        .task(id: facetRequest) { await loadFacets(facetRequest) }
        .refreshable {
            if let profile { await load(cursor: nil, profile: profile, id: beginWork()) }
        }
        .onChange(of: showsAlphabet) { _, enabled in
            if !enabled {
                showsAlphabetPicker = false
                if jumping { cancelWork() }
            }
        }
        .alert("Remove from Collection?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { removal in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { removeMember(removal) }
        } message: { removal in
            Text("Remove \(removal.title.title) from \(removal.collection.name)?")
        }
        .alert("Couldn’t Remove Title", isPresented: Binding(
            get: { removalError != nil },
            set: { if !$0 { removalError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removalError ?? "")
        }
        .onDisappear {
            cancelWork()
            if let removalWork {
                removalWork.cancel()
                listing = nil
            }
            pendingRemoval = nil
        }
    }

    private var catalogScroll: some View {
        ScrollView {
            if case .collection(let collection) = scope {
                collectionHeader(collection)
            }
            if let listing = currentListing, !listing.titles.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 16)], spacing: 18) {
                    ForEach(listing.titles) { title in
                        titleLink(title)
                    }
                }
                .padding()
            } else if let listing = currentListing, listing.titles.isEmpty, listing.nextCursor == nil, error == nil {
                ContentUnavailableView("No Titles", systemImage: "rectangle.stack")
            }
            if let cursor = currentListing?.nextCursor {
                Button("Load More") { startLoading(cursor: cursor) }
                    .disabled(loading)
                    .padding(.bottom)
            }
            if let error, loadedQuery == query {
                SiloLoadError(message: error) { startLoading(cursor: currentListing?.nextCursor) }
            } else if loading || currentListing == nil {
                ProgressView("Loading Titles…").padding()
            }
        }
        #if os(tvOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if preferenceScope != nil {
                HStack(spacing: CatalogLayout.spacing) { alphabetControls }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CatalogLayout.inset)
                    .padding(.vertical, 8)
                    .focusSection()
            }
        }
        #else
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if canJump, horizontalSizeClass == .compact, !dynamicTypeSize.isAccessibilitySize, !voiceOverEnabled {
                LibraryAlphabetRail(jump: jump)
                    .padding(.trailing, 4)
            }
        }
        #endif
    }

    private func collectionHeader(_ collection: SiloCollection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let artwork = client.artworkURL(collection.backdrop ?? collection.poster) {
                SiloArtwork(url: artwork, symbol: "rectangle.stack", aspect: 16 / 9)
            }
            if let description = collection.description { Text(description) }
            if let count = collection.itemCount {
                Text(SiloCollection.itemCountLabel(max(0, count - removedMemberCount))).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 840, alignment: .leading)
        .padding(.horizontal)
    }

    private func titleLink(_ title: SiloTitle) -> some View {
        NavigationLink {
            SiloTitleView(client: client, summary: title, onSessionError: onSessionError)
                .environment(\.siloWatchTogetherLobby, watchTogether)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                SiloArtwork(url: client.artworkURL(title.poster), symbol: title.kind.symbol, aspect: 2 / 3)
                Text(title.title).font(.subheadline.weight(.medium)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("silo.title.\(title.id)")
        .contextMenu {
            if case .collection(let collection) = scope, let profile, collection.isEditable(by: profile) {
                Button("Remove from Collection", systemImage: "minus.circle", role: .destructive) {
                    pendingRemoval = CollectionRemoval(title: title, collection: collection, profile: profile)
                }
                .disabled(removalWork != nil)
            }
        }
        #if os(tvOS)
        .focused($focusedTitle, equals: title.id)
        #endif
        .id(title.id)
    }

    private func removeMember(_ removal: CollectionRemoval) {
        guard removalWork == nil, profile == removal.profile, scope == .collection(removal.collection),
              currentListing?.titles.contains(where: { $0.id == removal.title.id }) == true else { return }
        removalWork = Task {
            defer { removalWork = nil }
            do {
                try await client.removeTitle(removal.title.id, from: removal.collection, forProfile: removal.profile)
                guard await client.activeProfile == removal.profile, !Task.isCancelled else { return }
                listing?.titles.removeAll { $0.id == removal.title.id }
                listing?.nextCursor = nil
                removedMemberCount += 1
                await load(cursor: nil, profile: removal.profile, id: beginWork())
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), !onSessionError(error) else { return }
                removalError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var alphabetControls: some View {
        if preferenceScope != nil {
            Menu("View Options", systemImage: "line.3.horizontal.decrease") {
                Picker("Sort By", selection: option(\.sort)) {
                    ForEach(SiloLibraryBrowseOptions.availableSorts) { Text($0.title).tag($0) }
                }
                if alphabetApplies { Toggle("Show Alphabet", isOn: option(\.showsAlphabet)) }
                LibraryPlayedFilterMenu(filters: option(\.filters))
                ForEach(SiloLibraryFacet.allCases) { facet in
                    let choices = facetChoices(facet)
                    if !choices.isEmpty { facetMenu(facet, choices: choices) }
                }
            }
            .accessibilityIdentifier("silo.library.view-options")
            if case .library(let library) = scope, let profile {
                NavigationLink {
                    SiloCollectionsView(client: client, scope: .library(library.id), onSessionError: onSessionError,
                                        expectedProfile: profile)
                        .environment(\.siloWatchTogetherLobby, watchTogether)
                } label: {
                    Label("Collections", systemImage: "rectangle.stack")
                }
                .accessibilityIdentifier("silo.collections.library.\(library.id)")
            }
        }
        if canJump {
            Button("Jump to Letter", systemImage: "textformat.abc") { showsAlphabetPicker = true }
                .accessibilityIdentifier("catalog.alphabet.jump")
                #if os(iOS)
                .popover(isPresented: $showsAlphabetPicker, arrowEdge: .top) {
                    alphabetPicker.presentationDetents([.medium])
                }
                #endif
        }
    }

    private func facetMenu(_ facet: SiloLibraryFacet, choices: [SiloLibraryFacets.Choice]) -> some View {
        let selected = facetOption(facet)
        return Menu(facet.title) {
            if !selected.wrappedValue.isEmpty {
                Button("Clear \(facet.title)", role: .destructive) { selected.wrappedValue = [] }
            }
            ForEach(choices) { choice in
                Toggle(choice.label, isOn: Binding {
                    selected.wrappedValue.contains(choice.value)
                } set: { enabled in
                    var values = selected.wrappedValue
                    if enabled { values.insert(choice.value) } else { values.remove(choice.value) }
                    selected.wrappedValue = values
                })
            }
        }
    }

    private var alphabetPicker: some View {
        LibraryAlphabetPicker { letter in
            #if os(tvOS)
            if let profile { deferredTVLetter = (letter, query, profile) }
            #else
            jump(letter)
            #endif
            showsAlphabetPicker = false
        }
    }

    private func cancelWork() {
        work?.cancel()
        requestID = UUID()
        scrollTarget = nil
        jumping = false
        loading = false
    }

    private func beginWork(jump: Bool = false) -> UUID {
        cancelWork()
        error = nil
        jumping = jump
        loading = true
        return requestID
    }

    private func endWork(_ id: UUID) {
        if id == requestID {
            loading = false
            jumping = false
        }
    }

    private func requireCurrent(_ id: UUID, profile expected: SiloClient.ProfileIdentity) async throws {
        try Task.checkCancellation()
        guard id == requestID, loadedQuery == query, profile == expected,
              await client.activeProfile == expected, id == requestID, loadedQuery == query else {
            throw CancellationError()
        }
        try Task.checkCancellation()
    }

    private func report(_ error: any Error, id: UUID) {
        if id == requestID, loadedQuery == query, !Task.isCancelled, !(error is CancellationError), !onSessionError(error) {
            self.error = error.localizedDescription
        }
    }

    private func loadFacets(_ request: FacetRequest?) async {
        guard let request, loadedFacets?.request != request else { return }
        do {
            let values = try await client.libraryFacets(library: request.library, forProfile: request.profile)
            guard await client.activeProfile == request.profile, !Task.isCancelled, facetRequest == request else { return }
            loadedFacets = (request, values)
        } catch {
            if !Task.isCancelled, facetRequest == request, !(error is CancellationError) { _ = onSessionError(error) }
        }
    }

    private func startLoading(cursor: String?) {
        guard let profile, loadedQuery == query, !loading else { return }
        let id = beginWork()
        work = Task { await load(cursor: cursor, profile: profile, id: id) }
    }

    private func load(cursor: String?, profile: SiloClient.ProfileIdentity, id: UUID) async {
        defer { endWork(id) }
        do {
            try await loadPage(cursor: cursor, profile: profile, id: id)
        } catch {
            report(error, id: id)
        }
    }

    private func loadPage(cursor: String?, profile: SiloClient.ProfileIdentity, id: UUID) async throws {
        try await requireCurrent(id, profile: profile)
        let result: SiloCatalogPage
        let isCollection: Bool
        switch scope {
        case .library(let library):
            isCollection = false
            do {
                result = try await client.catalog(library: library, cursor: cursor,
                                                  browseOptions: query.browseOptions, forProfile: profile)
            } catch SiloClientError.invalidCatalogCursor where cursor != nil {
                try await restartCatalog(profile: profile, id: id)
                return
            }
        case .search(let term):
            isCollection = false
            result = try await client.catalog(search: term, cursor: cursor, forProfile: profile)
        case .favorites(let kind):
            isCollection = false
            result = try await client.favorites(kind: kind, cursor: cursor)
        case .collection(let collection):
            isCollection = true
            do {
                result = try await client.collectionMembers(collection.id, cursor: cursor, forProfile: profile)
            } catch SiloClientError.invalidCatalogCursor where cursor != nil {
                try await restartCatalog(profile: profile, id: id)
                return
            }
        }
        try await requireCurrent(id, profile: profile)
        if cursor == nil {
            loadedLetterIndex = false
            letterIndex = nil
        }
        var updated = cursor == nil ? Listing() : (listing ?? Listing())
        updated.append(result, consumedCursor: cursor, collection: isCollection)
        listing = updated
    }

    private func restartCatalog(profile: SiloClient.ProfileIdentity, id: UUID) async throws {
        try await requireCurrent(id, profile: profile)
        guard cursorRestartedForRequest != id else { throw SiloClientError.invalidCatalogCursor }
        cursorRestartedForRequest = id
        listing = nil
        try await loadPage(cursor: nil, profile: profile, id: id)
    }

    private func jump(_ letter: String) {
        guard canJump, let profile, case .library(let library) = scope else { return }
        let browseOptions = query.browseOptions
        let id = beginWork(jump: true)
        work = Task {
            defer { endWork(id) }
            do {
                let matches = { (title: SiloTitle) in LibraryAlphabet.bucket(forTitle: title.catalogSortTitle) == letter }
                if letter != LibraryAlphabet.all, listing?.titles.contains(where: matches) != true {
                    try await prepareWindow(for: letter, library: library, browseOptions: browseOptions,
                                            profile: profile, id: id)
                }
                let found = await LibraryAlphabet.findTarget(letter, rows: { listing?.titles ?? [] },
                    bucket: { LibraryAlphabet.bucket(forTitle: $0.catalogSortTitle) }, loadNextPage: {
                        guard let cursor = listing?.nextCursor else { return false }
                        do {
                            try await loadPage(cursor: cursor, profile: profile, id: id)
                            return true
                        } catch {
                            report(error, id: id)
                            return false
                        }
                    }, isCurrent: { id == requestID && loadedQuery == query && showsAlphabet })
                let target = cursorRestartedForRequest == id ? listing?.titles.first(where: matches) : found
                if let target {
                    try await requireCurrent(id, profile: profile)
                    scrollTarget = ScrollTarget(id: id, titleID: target.id, profile: profile)
                }
            } catch {
                report(error, id: id)
            }
        }
    }

    private func prepareWindow(for letter: String, library: SiloLibrary, browseOptions: SiloLibraryBrowseOptions,
                               profile: SiloClient.ProfileIdentity, id: UUID) async throws {
        if !loadedLetterIndex {
            do {
                let index = try await client.libraryLetters(library: library, browseOptions: browseOptions, forProfile: profile)
                try await requireCurrent(id, profile: profile)
                letterIndex = index
            } catch {
                if id == requestID, loadedQuery == query, !Task.isCancelled, onSessionError(error) { throw CancellationError() }
                try await requireCurrent(id, profile: profile)
            }
            loadedLetterIndex = true
        }
        guard let position = letterIndex?.position(of: letter), let window = listing?.windowCursor else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while let listing, listing.nextCursor != nil, listing.fetchedCount <= position, clock.now < deadline {
            let offsets = Array(stride(from: listing.fetchedCount, through: position, by: SiloClient.catalogPageSize).prefix(4))
            guard offsets.count > 1 else { return }
            let pages: [(Int, SiloCatalogPage)]
            do {
                let client = self.client
                pages = try await withThrowingTaskGroup(of: (Int, SiloCatalogPage).self) { group in
                    for offset in offsets {
                        group.addTask {
                            let page = try await client.catalog(library: library, cursor: window, seek: offset,
                                                                browseOptions: browseOptions, forProfile: profile)
                            return (offset, page)
                        }
                    }
                    var result: [(Int, SiloCatalogPage)] = []
                    for try await page in group { result.append(page) }
                    return result.sorted { $0.0 < $1.0 }
                }
            } catch SiloClientError.invalidCatalogCursor {
                try await restartCatalog(profile: profile, id: id)
                return
            } catch {
                if id == requestID, loadedQuery == query, !Task.isCancelled, onSessionError(error) { throw CancellationError() }
                try await requireCurrent(id, profile: profile)
                return
            }
            try await requireCurrent(id, profile: profile)
            var next = listing
            for (offset, page) in pages {
                guard next.fetchedCount == offset else { break }
                next.append(page, consumedCursor: window)
            }
            self.listing = next
            if next.fetchedCount == listing.fetchedCount { return }
        }
    }
}

struct SiloTitleView: View {
    private struct VerifiedReplacement {
        let title: SiloTitle
        let profile: SiloClient.ProfileIdentity
        let revision = UUID()
    }

    let client: SiloClient
    let summary: SiloTitle
    let onSessionError: (any Error) -> Bool
    var seasonContext: SiloSeasonScope? = nil
    var homeOpening: SiloHomeActivityOpening? = nil
    var requestOpening: SiloRequestLibraryOpening? = nil
    @State private var replacement: VerifiedReplacement?

    var body: some View {
        SiloTitleDetailsView(client: client, summary: replacement?.title ?? summary, onSessionError: onSessionError,
                             seasonContext: replacement == nil ? seasonContext : nil,
                             homeOpening: replacement == nil ? homeOpening : nil,
                             requiredProfile: replacement?.profile ?? requestOpening?.profile,
                             requestOpening: replacement == nil ? requestOpening : nil) { title, profile in
            replacement = VerifiedReplacement(title: title, profile: profile)
        }
        .id(replacement?.revision)
    }
}

private struct SiloTitleDetailsView: View {
    private struct TitleSectionRequest: Equatable {
        let titleID: String
        let profile: SiloClient.ProfileIdentity
        let revision: Int
    }

    private struct SeasonPlaybackRequest: Equatable {
        let scope: SiloSeasonScope
        let profile: SiloClient.ProfileIdentity
        let mode: SiloSeasonPlaybackMode
        private let revision = UUID()
    }

    private struct MembershipRequest: Equatable {
        let title: TitleSectionRequest
        let revision: Int
    }

    let client: SiloClient
    let summary: SiloTitle
    let onSessionError: (any Error) -> Bool
    var seasonContext: SiloSeasonScope? = nil
    var homeOpening: SiloHomeActivityOpening? = nil
    let requiredProfile: SiloClient.ProfileIdentity?
    let requestOpening: SiloRequestLibraryOpening?
    let onVerifiedReplacement: (SiloTitle, SiloClient.ProfileIdentity) -> Void
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    @State private var stagingContext: SiloWatchTogetherLobby.StageContext?
    @State private var detail: SiloTitle?
    @State private var detailsProfile: SiloClient.ProfileIdentity?
    @State private var detailRevision = 0
    @State private var related: (request: TitleSectionRequest, titles: [SiloTitle])?
    @State private var memberships: (request: MembershipRequest, collections: [SiloCollection])?
    @State private var membershipRevision = 0
    @State private var seriesEpisode: (request: TitleSectionRequest, episode: SiloTitle?)?
    @State private var seasonPlayback: SeasonPlaybackRequest?
    @State private var seriesPlayWork: Task<Void, Never>?
    @State private var seriesPlayError: String?
    @State private var children: [SiloTitle] = []
    @State private var loading = true
    @State private var error: String?
    @State private var presentation: SiloPlayerPresentation?
    @State private var versions: [SiloFileVersion] = []
    @State private var selectedFileID: String?
    @State private var defaultTrackFileID: String?
    @State private var trackPickerScope: TitleSectionRequest?
    @State private var trackSelection = PlaybackTrackSelection()
    @State private var updating = false
    @State private var updateError: String?
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var itemAdministrationAccess: TitleSectionRequest?
    @State private var browsedSeason: TitleSectionRequest?
    @State private var seasonIdentifyAccess: TitleSectionRequest?
    @State private var showingArtwork = false
    @State private var showingIdentify = false
    @State private var showingMetadataRefresh = false
    @State private var showingAddToCollection = false

    private var titleSectionRequest: TitleSectionRequest? {
        guard let detail, detail.id == summary.id, let detailsProfile,
              [.movie, .series, .episode].contains(detail.kind) else { return nil }
        return TitleSectionRequest(titleID: detail.id, profile: detailsProfile, revision: detailRevision)
    }

    private var editionForTrackChoices: SiloFileVersion? {
        guard let trackPickerScope, trackPickerScope == titleSectionRequest else { return nil }
        let id = selectedFileID ?? defaultTrackFileID
        return versions.first { $0.id == id }
    }

    private var itemAdministrationRequest: TitleSectionRequest? {
        kidsModePolicy.enabled ? nil : titleSectionRequest
    }

    private var seasonIdentifyRequest: TitleSectionRequest? {
        kidsModePolicy.enabled ? nil : browsedSeason
    }

    private var identifySource: (title: SiloTitle, request: TitleSectionRequest)? {
        if let request = itemAdministrationAccess, request == itemAdministrationRequest,
           let detail, SiloIdentifyMatchClient.canIdentify(detail) {
            return (detail, request)
        }
        if let request = seasonIdentifyAccess, request == seasonIdentifyRequest {
            return (summary, request)
        }
        return nil
    }

    private var seriesEpisodeRequest: TitleSectionRequest? {
        detail?.kind == .series ? titleSectionRequest : nil
    }

    private var membershipRequest: MembershipRequest? {
        titleSectionRequest.map { MembershipRequest(title: $0, revision: membershipRevision) }
    }

    var body: some View {
        let title = detail ?? summary
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SiloArtwork(url: client.artworkURL(title.backdrop ?? title.poster), symbol: title.kind.symbol, aspect: 16 / 9)
                Text(title.title).font(.largeTitle.bold())
                let metadata = metadata(for: title)
                if !metadata.isEmpty { Text(metadata).foregroundStyle(.secondary) }
                if [.movie, .episode].contains(title.kind) {
                    playButtons(for: title)
                    if versions.count > 1 { versionMenu }
                    if !versions.isEmpty, let watchTogether, watchTogether.client.profile == detailsProfile,
                       let context = watchTogether.stagingContext {
                        Button("Stage in Watch Together", systemImage: "person.2.wave.2") {
                            stagingContext = context
                        }
                        .accessibilityIdentifier("silo.watchTogether.stage")
                    }
                    playbackTrackPickers
                } else if title.kind == .series {
                    seriesPlayControls
                } else if let seasonPlayback {
                    seasonPlayControl(seasonPlayback)
                }
                if let overview = title.overview, !overview.isEmpty {
                    Text(overview)
                        #if os(iOS)
                        .textSelection(.enabled)
                        #endif
                }
                if title.kind != .unknown {
                    actions(for: title)
                }
                if let itemAdministrationAccess, itemAdministrationAccess == itemAdministrationRequest {
                    Button("Edit Artwork", systemImage: "photo.on.rectangle.angled") {
                        showingArtwork = true
                    }
                    .accessibilityIdentifier("silo.artwork.edit")
                    Button("Refresh Metadata", systemImage: "arrow.clockwise") {
                        showingMetadataRefresh = true
                    }
                    .accessibilityIdentifier("silo.metadata.refresh")
                }
                if let source = identifySource {
                    Button([.season, .episode].contains(source.title.kind) ? "Identify Series" : "Identify Match",
                           systemImage: "magnifyingglass") {
                        showingIdentify = true
                    }
                    .accessibilityIdentifier("silo.identify.open")
                }
                collectionMembershipSection
                if let detail, let detailsProfile, !detail.credits.isEmpty {
                    creditSections(for: detail, profile: detailsProfile)
                }
                if let detail, let detailsProfile, !detail.localExtras.isEmpty {
                    extraSections(for: detail, profile: detailsProfile)
                }
                if !children.isEmpty {
                    Text(title.kind == .series ? "Seasons" : "Episodes").font(.title2.bold())
                    ForEach(children) { child in
                        NavigationLink {
                            SiloTitleView(client: client, summary: child, onSessionError: onSessionError,
                                          seasonContext: SiloSeasonScope(title))
                                .environment(\.siloWatchTogetherLobby, watchTogether)
                        } label: {
                            Label(child.title, systemImage: child.kind.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityIdentifier("silo.title.\(child.id)")
                    }
                }
                if let related, related.request == titleSectionRequest, !related.titles.isEmpty {
                    SiloSimilarTitlesView(client: client, titles: related.titles, onSessionError: onSessionError)
                }
                if loading { ProgressView("Loading Details…") }
                if let error { SiloLoadError(message: error) { Task { await load() } } }
            }
            .frame(maxWidth: 840, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(title.title)
        .alert("Couldn’t Update Title", isPresented: Binding(
            get: { updateError != nil },
            set: { if !$0 { updateError = nil } }
        )) {
            Button("OK", role: .cancel) { updateError = nil }
        } message: {
            Text(updateError ?? "")
        }
        .alert(episodePlaybackErrorTitle, isPresented: Binding(
            get: { seriesPlayError != nil },
            set: { if !$0 { seriesPlayError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(seriesPlayError ?? "")
        }
        .sheet(isPresented: $showingAddToCollection) {
            if let detail, let detailsProfile {
                SiloAddToCollectionView(client: client, titleID: detail.id, profile: detailsProfile, onSessionError: onSessionError) {
                    membershipRevision += 1
                }
            }
        }
        .sheet(isPresented: $showingArtwork) {
            if let request = itemAdministrationAccess, request == itemAdministrationRequest, let detail {
                NavigationStack {
                    let source = SiloTitleArtworkSource(server: client, profile: request.profile,
                                                        itemID: request.titleID, kind: detail.kind)
                    RemoteTitleArtworkBrowser(client: source, itemID: request.titleID, itemType: detail.kind.rawValue,
                                              isCurrent: { request == itemAdministrationRequest }) {
                        Task { await load() }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingArtwork = false }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingMetadataRefresh) {
            if let request = itemAdministrationAccess, request == itemAdministrationRequest, let detail {
                SiloMetadataRefreshView(client: client, title: detail, profile: request.profile,
                                        isCurrent: { request == itemAdministrationRequest })
            }
        }
        .sheet(isPresented: $showingIdentify) {
            if let source = identifySource {
                let identify = SiloIdentifyMatchClient(server: client, openedTitle: source.title, profile: source.request.profile)
                SiloIdentifyMatchView(client: identify, isCurrent: { source.request == identifySource?.request },
                                      onVerifiedReplacement: onVerifiedReplacement)
            }
        }
        .sheet(item: $stagingContext) { context in
            if let watchTogether, let request = titleSectionRequest, let detail,
               watchTogether.client.profile == request.profile {
                SiloWatchTogetherStageView(lobby: watchTogether, title: detail, editions: versions,
                                           preferred: selectedFileID ?? defaultTrackFileID, context: context,
                                           isCurrent: { request == titleSectionRequest })
            }
        }
        .task(id: seasonIdentifyRequest) {
            seasonIdentifyAccess = nil
            guard let request = seasonIdentifyRequest else { return }
            let identify = SiloIdentifyMatchClient(server: client, openedTitle: summary, profile: request.profile)
            do {
                _ = try await identify.target(isCurrent: { seasonIdentifyRequest == request })
                guard !Task.isCancelled, seasonIdentifyRequest == request else { return }
                seasonIdentifyAccess = request
            } catch {}
        }
        .task(id: itemAdministrationRequest) {
            itemAdministrationAccess = nil
            guard let request = itemAdministrationRequest else { return }
            do {
                try await client.requireItemAdministration(forProfile: request.profile)
                guard !Task.isCancelled, itemAdministrationRequest == request else { return }
                itemAdministrationAccess = request
            } catch {}
        }
        .fullScreenCover(item: $presentation, onDismiss: { Task { await load() } }) { selected in
            SiloPlaybackCover(client: client, presentation: selected, onSessionError: onSessionError)
        }
        .task { await load() }
        .onChange(of: editionForTrackChoices?.id, initial: true) { _, fileID in
            if let fileID { trackSelection.changeSource(to: fileID) }
        }
        .task(id: titleSectionRequest) {
            if let titleSectionRequest { await loadSimilar(titleSectionRequest) }
        }
        .task(id: seriesEpisodeRequest) {
            if let seriesEpisodeRequest, let detail {
                await loadSeriesEpisode(detail, for: seriesEpisodeRequest)
            }
        }
        .onDisappear { seriesPlayWork?.cancel() }
        .task(id: membershipRequest) {
            if let membershipRequest { await loadCollectionMemberships(membershipRequest) }
        }
        .refreshable { await load() }
    }

    @ViewBuilder private var collectionMembershipSection: some View {
        if let memberships, memberships.request == membershipRequest, !memberships.collections.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Collection Membership").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(memberships.collections) { collection in
                    SiloCollectionLink(client: client, collection: collection, profile: memberships.request.title.profile,
                                       onSessionError: onSessionError)
                        .accessibilityIdentifier("silo.membership.\(collection.id.accessibilitySuffix)")
                }
            }
        }
    }

    private var episodePlaybackErrorTitle: LocalizedStringKey {
        summary.kind == .season ? "Couldn’t Play Season" : "Couldn’t Play Series"
    }

    private func seasonPlayControl(_ request: SeasonPlaybackRequest) -> some View {
        let label: LocalizedStringKey = switch request.mode {
        case .play: "Play"
        case .resume: "Resume"
        case .replay: "Replay"
        }
        return Button(label, systemImage: "play.fill") { playSeason(request) }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("silo.season.play")
            .disabled(seriesPlayWork != nil)
    }

    private func playSeason(_ request: SeasonPlaybackRequest) {
        guard seriesPlayWork == nil, seasonPlayback == request else { return }
        seriesPlayWork = Task {
            defer { seriesPlayWork = nil }
            do {
                let selected = try await client.seasonPrimaryPlayback(in: request.scope, forProfile: request.profile)
                let active = await client.activeProfile
                guard !Task.isCancelled, active == request.profile, seasonPlayback == request else { return }
                guard let selected, selected.mode == request.mode else { throw SiloClientError.playbackUnavailable }
                presentation = .catalog(selected.episode.title, start: selected.startSeconds, selectedFileID: nil,
                                        forProfile: request.profile, seasonContext: selected.episode.scope)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, seasonPlayback == request, !onSessionError(error) else { return }
                seriesPlayError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var seriesPlayControls: some View {
        if let loaded = seriesEpisode, loaded.request == seriesEpisodeRequest, let detail {
            let next = loaded.episode
            let resume = (next?.positionSeconds ?? 0) > 0
            let startsWithFirst = next?.seasonNumber == 1 && next?.episodeNumber == 1 && !resume
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let next {
                        Button(resume ? "Resume" : (startsWithFirst ? "Play" : "Play Next Episode"), systemImage: "play.fill") {
                            playSeries(detail, next: next, for: loaded.request)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("silo.series.play")
                    }
                    if !startsWithFirst {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            playSeries(detail, next: nil, for: loaded.request)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("silo.series.beginning")
                    }
                }
                .disabled(seriesPlayWork != nil)
                if let next {
                    Text(next.title).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func loadSeriesEpisode(_ series: SiloTitle, for request: TitleSectionRequest) async {
        do {
            let episode = try await client.seriesNextEpisode(series, forProfile: request.profile)
            guard await client.activeProfile == request.profile, !Task.isCancelled, request == seriesEpisodeRequest else { return }
            seriesEpisode = (request, episode)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == seriesEpisodeRequest else { return }
            seriesEpisode = nil
            _ = onSessionError(error)
        }
    }

    private func playSeries(_ series: SiloTitle, next: SiloTitle?, for request: TitleSectionRequest) {
        guard seriesPlayWork == nil, request == seriesEpisodeRequest else { return }
        seriesPlayWork = Task {
            defer { seriesPlayWork = nil }
            do {
                let episode: SiloTitle
                let start: Double
                if let next {
                    let current = try await client.detail(series, forProfile: request.profile)
                    guard current.id == request.titleID, current.playContentID == next.id,
                          let authorized = try await client.seriesNextEpisode(current, forProfile: request.profile) else {
                        throw SiloClientError.playbackUnavailable
                    }
                    episode = authorized
                    start = authorized.positionSeconds ?? 0
                } else {
                    guard let first = try await client.seriesBeginningEpisode(series, forProfile: request.profile) else {
                        throw SiloClientError.playbackUnavailable
                    }
                    episode = first
                    start = 0
                }
                guard await client.activeProfile == request.profile, !Task.isCancelled,
                      request == seriesEpisodeRequest else { return }
                presentation = .catalog(episode, start: start, selectedFileID: nil, forProfile: request.profile)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, request == seriesEpisodeRequest, !onSessionError(error) {
                    seriesPlayError = error.localizedDescription
                }
            }
        }
    }

    private func playButtons(for title: SiloTitle) -> some View {
        let resume = resumePosition(for: title)
        return HStack {
            Button(resume > 0 ? "Resume" : "Play", systemImage: "play.fill") {
                playCatalogTitle(title, start: resume)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("silo.play")
            if resume > 0 {
                Button("Start Over", systemImage: "arrow.counterclockwise") {
                    playCatalogTitle(title, start: 0)
                }
                .buttonStyle(.bordered)
            }
        }
        .disabled(!canPlayCatalogTitle(title))
    }

    private func canPlayCatalogTitle(_ title: SiloTitle) -> Bool {
        if let homeOpening {
            guard detail != nil, let detailsProfile, error == nil, homeOpening.matches(title, profile: detailsProfile) else { return false }
        }
        if let requiredProfile {
            return error == nil && title.permitsScopedPlayback(verified: detail, loadedProfile: detailsProfile,
                                                               requiredProfile: requiredProfile)
        }
        return true
    }

    private func resumePosition(for title: SiloTitle) -> Double {
        title.isPlayed ? 0 : title.positionSeconds ?? summary.positionSeconds ?? 0
    }

    private func playCatalogTitle(_ title: SiloTitle, start: Double) {
        guard canPlayCatalogTitle(title) else { return }
        let episodeProfile = title.kind == .episode && detail?.id == title.id ? detailsProfile : nil
        let tracks = trackSelection.isExplicit && editionForTrackChoices?.id == trackSelection.sourceID ? trackSelection : nil
        presentation = .catalog(title, start: start, selectedFileID: tracks?.sourceID ?? selectedFileID,
                                forProfile: homeOpening?.profile ?? requiredProfile ??
                                    (tracks == nil ? episodeProfile : trackPickerScope?.profile),
                                seasonContext: seasonContext, trackSelection: tracks)
    }

    @ViewBuilder private var playbackTrackPickers: some View {
        if let edition = editionForTrackChoices, trackSelection.sourceID == edition.id {
            let audio = edition.indexedAudioTracks ?? []
            let subtitles = edition.indexedSubtitleTracks
            NativePlaybackTrackPickers(audio: audio.count > 1 ? audio.map { .init(id: $0.index, title: $0.title) } : [],
                                       subtitles: subtitles.map { .init(id: $0.index, title: $0.title) },
                                       selection: $trackSelection, accessibilityPrefix: "silo.preplay")
        }
    }

    private var versionMenu: some View {
        let names = versions.enumerated().map { index, version in
            version.displayName ?? String(localized: "Version \(index + 1)")
        }
        let selectedName = versions.firstIndex { $0.id == selectedFileID }.map { names[$0] }
        return Menu {
            versionChoice(String(localized: "Automatic"), fileID: nil)
            ForEach(versions.indices, id: \.self) { index in
                versionChoice(names[index], fileID: versions[index].id)
                    .accessibilityIdentifier("silo.version.\(versions[index].id)")
            }
        } label: {
            Label(selectedName ?? String(localized: "Version"), systemImage: "square.stack")
        }
        .accessibilityIdentifier("silo.versions")
    }

    private func versionChoice(_ name: String, fileID: String?) -> some View {
        Button {
            selectedFileID = fileID
        } label: {
            if selectedFileID == fileID { Label(name, systemImage: "checkmark") }
            else { Text(name) }
        }
    }

    private func creditSections(for title: SiloTitle, profile: SiloClient.ProfileIdentity) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            creditSection("Cast", credits: title.credits.filter { $0.kind == .cast }, profile: profile)
            creditSection("Crew", credits: title.credits.filter { $0.kind != .cast }, profile: profile)
        }
    }

    @ViewBuilder
    private func creditSection(_ heading: LocalizedStringKey, credits: [SiloPersonCredit],
                               profile: SiloClient.ProfileIdentity) -> some View {
        if !credits.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(credits) { credit in
                    if let personID = credit.personID {
                        NavigationLink {
                            SiloPersonView(client: client, name: credit.name, photo: credit.photo, personID: personID,
                                           profile: profile, onSessionError: onSessionError)
                                .environment(\.siloWatchTogetherLobby, watchTogether)
                        } label: {
                            creditLabel(credit)
                        }
                        .accessibilityLabel(Text("\(credit.name), \(credit.role ?? credit.kind.title)"))
                        .accessibilityIdentifier("silo.credit.\(credit.kind.rawValue).\(personID)")
                    } else {
                        creditLabel(credit)
                    }
                }
            }
        }
    }

    private func creditLabel(_ credit: SiloPersonCredit) -> some View {
        HStack(spacing: 12) {
            SiloArtwork(url: client.artworkURL(credit.photo), symbol: "person.fill", aspect: 2 / 3)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(credit.name)
                Text(credit.role ?? credit.kind.title).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func extraSections(for parent: SiloTitle, profile: SiloClient.ProfileIdentity) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            extraSection("Trailers", items: parent.localExtras.filter(\.kind.isTrailer), parent: parent, profile: profile)
            extraSection("Special Features", items: parent.localExtras.filter { !$0.kind.isTrailer }, parent: parent, profile: profile)
        }
    }

    @ViewBuilder
    private func extraSection(_ heading: LocalizedStringKey, items: [SiloLocalExtra], parent: SiloTitle,
                              profile: SiloClient.ProfileIdentity) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(items) { extra in
                    Button {
                        presentation = .extra(extra, parent: parent, profile: profile)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(extra.title)
                                HStack(spacing: 8) {
                                    if extra.title != extra.kind.name { Text(extra.kind.name) }
                                    if let duration = extra.duration {
                                        Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
                                    }
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "play.rectangle")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityIdentifier("silo.extra.\(extra.id)")
                }
            }
        }
    }

    private func actions(for title: SiloTitle) -> some View {
        HStack {
            Button(title.isFavorite ? "Remove Favorite" : "Favorite", systemImage: title.isFavorite ? "heart.fill" : "heart") {
                let favorite = !title.isFavorite
                update(title) { item in
                    try await client.setFavorite(item, enabled: favorite)
                    item.isFavorite = favorite
                }
            }
            .accessibilityIdentifier("silo.favorite")
            Button(title.isPlayed ? "Mark Unwatched" : "Mark Watched",
                   systemImage: title.isPlayed ? "checkmark.circle.fill" : "checkmark.circle") {
                let played = !title.isPlayed
                update(title) { item in
                    try await client.setPlayed(item, enabled: played)
                    item.isPlayed = played
                    item.positionSeconds = 0
                }
            }
            .accessibilityIdentifier("silo.watched")
            Menu(title.viewerRating.map { "Rated \($0) Stars" } ?? "Rate", systemImage: "star") {
                ForEach(1...5, id: \.self) { rating in
                    Button {
                        update(title) { item in
                            try await client.setRating(item, stars: rating)
                            item.viewerRating = rating
                        }
                    } label: {
                        Label(rating == 1 ? "1 Star" : "\(rating) Stars",
                              systemImage: rating == title.viewerRating ? "star.fill" : "star")
                    }
                }
                if title.viewerRating != nil {
                    Button("Remove Rating", systemImage: "xmark", role: .destructive) {
                        update(title) { item in
                            try await client.setRating(item, stars: nil)
                            item.viewerRating = nil
                        }
                    }
                }
            }
            .accessibilityIdentifier("silo.rating")
            if let detail, detail.id == summary.id, detailsProfile != nil,
               [.movie, .series, .episode].contains(detail.kind) {
                Button("Add to Collection", systemImage: "rectangle.stack.badge.plus") {
                    showingAddToCollection = true
                }
                .accessibilityIdentifier("silo.collection.add")
            }
        }
        .buttonStyle(.bordered)
        .labelStyle(.iconOnly)
        .disabled(loading || updating)
    }

    private func update(_ title: SiloTitle, perform: @escaping (inout SiloTitle) async throws -> Void) {
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            do {
                var current = title
                try await perform(&current)
                detail = current
            } catch is CancellationError {
                return
            } catch {
                if !onSessionError(error) { updateError = error.localizedDescription }
            }
        }
    }

    private func metadata(for title: SiloTitle) -> String {
        let episode = title.episodeNumber.map { "Episode \($0)" }
        let year = title.year.map(String.init)
        return ([episode, year, title.rating].compactMap { $0 } + (title.genres ?? [])).joined(separator: " · ")
    }

    private func load() async {
        loading = true
        error = nil
        trackPickerScope = nil
        seasonPlayback = nil
        browsedSeason = nil
        defer { loading = false }
        do {
            guard let profile = await client.activeProfile else { throw SiloClientError.profileRequired }
            guard requiredProfile == nil || requiredProfile == profile else { throw CancellationError() }
            if detailsProfile != profile {
                trackSelection = PlaybackTrackSelection()
                selectedFileID = nil
            }
            if let homeOpening, !homeOpening.permits(profile) { throw CancellationError() }
            if summary.kind != .season {
                let authorized = try await client.detail(id: summary.id, fresh: requestOpening != nil, forProfile: profile)
                guard await client.activeProfile == profile, !Task.isCancelled else { throw CancellationError() }
                if let homeOpening, !homeOpening.matches(authorized, profile: profile) {
                    throw SiloClientError.invalidItem
                }
                if let requestOpening, !requestOpening.matches(authorized, forProfile: profile) {
                    throw SiloClientError.invalidItem
                }
                detail = authorized
                detailsProfile = profile
                detailRevision += 1
                if homeOpening?.takePlayback(for: authorized, profile: profile) == true {
                    playCatalogTitle(authorized, start: resumePosition(for: authorized))
                }
            }
            let title = detail ?? summary
            if let scope = SiloSeasonScope(title) {
                let episodes = try await client.seasonEpisodes(id: scope.id, fresh: true, forProfile: profile)
                let active = await client.activeProfile
                guard !Task.isCancelled, active == profile else { return }
                children = episodes
                if summary.kind == .season {
                    detailRevision += 1
                    browsedSeason = TitleSectionRequest(titleID: summary.id, profile: profile, revision: detailRevision)
                }
                if let mode = SiloSeasonPlaybackMode.forSeason(episodes, scope: scope) {
                    seasonPlayback = SeasonPlaybackRequest(scope: scope, profile: profile, mode: mode)
                }
            } else {
                children = try await client.children(of: title, forProfile: profile)
            }
            if [.movie, .episode].contains(title.kind) { await loadVersions(title, for: profile) }
        } catch is CancellationError {
            homeOpening?.cancelPlayback()
            return
        } catch {
            homeOpening?.cancelPlayback()
            if !onSessionError(error) { self.error = error.localizedDescription }
        }
    }

    private func loadSimilar(_ expected: TitleSectionRequest) async {
        do {
            let titles = try await client.similarTitles(to: expected.titleID, forProfile: expected.profile)
            let active = await client.activeProfile
            guard !Task.isCancelled, expected == titleSectionRequest, active == expected.profile else { return }
            related = (expected, titles)
        } catch is CancellationError {
            return
        } catch {
            let active = await client.activeProfile
            guard !Task.isCancelled, expected == titleSectionRequest, active == expected.profile else { return }
            related = nil
            _ = onSessionError(error)
        }
    }

    private func loadCollectionMemberships(_ expected: MembershipRequest) async {
        do {
            let profile = expected.title.profile
            let collections = try await client.collectionsContainingTitle(expected.title.titleID, forProfile: profile)
            let active = await client.activeProfile
            guard !Task.isCancelled, expected == membershipRequest, active == profile else { return }
            memberships = (expected, collections)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, expected == membershipRequest else { return }
            memberships = nil
            _ = onSessionError(error)
        }
    }

    private func loadVersions(_ title: SiloTitle, for profile: SiloClient.ProfileIdentity) async {
        guard let request = titleSectionRequest, request.profile == profile, request.titleID == title.id else { return }
        do {
            let available = try await client.playbackVersions(title, forProfile: profile)
            guard !Task.isCancelled, await client.activeProfile == profile, request == titleSectionRequest else { return }
            let counts = Dictionary(grouping: available, by: \.id)
            versions = available.filter { counts[$0.id]?.count == 1 }
            defaultTrackFileID = available.first.flatMap { counts[$0.id]?.count == 1 ? $0.id : nil }
            if !versions.contains(where: { $0.id == selectedFileID }) { selectedFileID = nil }
            guard versions.contains(where: { ($0.indexedAudioTracks?.count ?? 0) > 1 || !$0.indexedSubtitleTracks.isEmpty }),
                  (try? await client.canPickPlaybackTracks(forProfile: profile)) == true,
                  !Task.isCancelled, await client.activeProfile == profile, request == titleSectionRequest else { return }
            trackPickerScope = request
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile, request == titleSectionRequest else { return }
            if !onSessionError(error) {
                versions = []
                selectedFileID = nil
                defaultTrackFileID = nil
            }
        }
    }
}

struct SiloArtwork: View {
    let url: URL?
    let symbol: String
    let aspect: CGFloat

    var body: some View {
        Color.secondary.opacity(0.12)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}
