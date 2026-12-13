import SwiftUI

struct MoonfinSettingsView: View {
    let accounts: Accounts
    let demo: Bool
    var syncPlay: SyncPlayCoordinator? = nil
    var watchParties: MoonbaseWatchPartyCoordinator? = nil
    var previewScreensaver: (() -> Void)? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage(NativeHomeRowsStyle.storageKey) private var homeRowsStyle = NativeHomeRowsStyle.classic
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @AppStorage(NativeDetailStylePreferences.storageKey) private var detailStyleData = Data()
    @AppStorage(NativeBuiltInTheme.storageKey) private var builtInTheme = NativeBuiltInTheme.moonfin
    @AppStorage(ThemeStoreLibrary.storageKey) private var themeData = Data()
    @AppStorage("resumePlayback") private var resume = true
    @AppStorage(PlaybackRewindPreferences.resumeStorageKey) private var resumeRewindData = Data()
    @AppStorage(PlaybackRewindPreferences.unpauseStorageKey) private var unpauseRewindData = Data()
    @AppStorage(CinemaModePreferences.storageKey) private var cinemaModeData = Data()
    private var playbackSkips = PlaybackSkipPreferences()
    @AppStorage(TrailerPlaybackPreferences.storageKey) private var trailerPreferencesData = Data()
    @AppStorage(PersonalRatingPreferences.storageKey) private var ratingPreferencesData = Data()
    @AppStorage("applyEDL") private var applyEDL = true
    @AppStorage("maximumBitrate") private var maximumBitrate = 0
    @AppStorage(ServerMessageInbox.showHomeButtonKey) private var showServerMessages = false
    @AppStorage(RemoteReceiverClient.enabledKey) private var receivesRemoteControl = false
    @State private var showAccounts = false
    @State private var showQuickConnect = false
    @State private var showSignOut = false
    @State private var message: String?
    @State private var administrationAccount: ServerSession?
    @State private var showKidsModeSetup = false
    @State private var achievementScope: AchievementProfileScope?
    @State private var achievementConfiguration: AchievementConfiguration?
    @State private var achievementQuestState: (revision: UUID, state: AchievementQuestState)?
    @State private var calendarEntitlement: (context: MoonbaseFeatureContext, supportsReminders: Bool)?
    @State private var gamesAvailability: (identity: MoonbaseGamesClient.Identity, libraries: [MoonbaseGameLibrary])?

    private func automationPreference<Value>(_ field: KeyPath<PlaybackAutomationOptions, Value>,
                                             edit: @escaping (Value) -> PlaybackAutomationEdit) -> Binding<Value> {
        let selection = accounts.playbackAutomationSelection(for: accounts.active)
        return Binding(get: {
            guard let selection else { return PlaybackAutomationOptions()[keyPath: field] }
            return accounts.playbackAutomation(for: selection.scope)[keyPath: field]
        }, set: { value in
            if let selection { accounts.setPlaybackAutomation(edit(value), selection: selection) }
        })
    }

    private var gamesClient: MoonbaseGamesClient? {
        guard let account = accounts.active else { return nil }
        let companion = accounts.plexFeatureMoonbaseEndpoint(for: account)
        guard account.kind != .plex || companion != nil else { return nil }
        return MoonbaseGamesClient(server: MediaServer(session: account), companion: companion)
    }

    private var calendarContext: MoonbaseFeatureContext? {
        guard kidsModePolicy.allows(.calendar) else { return nil }
        return accounts.featureMoonbaseContext(for: accounts.active)
    }

    private var mediaBarMode: Binding<NativeMediaBarMode> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding(get: {
            NativeMediaBarPreferences(data: mediaBarData).mode(for: accountID)
        }, set: { mode in
            var preferences = NativeMediaBarPreferences(data: mediaBarData)
            preferences.set(mode, for: accountID)
            mediaBarData = preferences.data
        })
    }

    private func mediaBarRotation<Value>(_ field: WritableKeyPath<NativeMediaBarRotation, Value>) -> Binding<Value> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding(get: {
            NativeMediaBarPreferences(data: mediaBarData).rotation(for: accountID)[keyPath: field]
        }, set: { value in
            var preferences = NativeMediaBarPreferences(data: mediaBarData)
            var rotation = preferences.rotation(for: accountID)
            rotation[keyPath: field] = value
            preferences.setRotation(rotation, for: accountID)
            mediaBarData = preferences.data
        })
    }

    private func mediaBarRatingPresentation(_ field: WritableKeyPath<NativeMediaBarRatingPreferences, Bool>) -> Binding<Bool> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding {
            NativeMediaBarPreferences(data: mediaBarData).ratingPresentation(for: accountID)[keyPath: field]
        } set: { value in
            guard (accounts.active?.accountID ?? "demo") == accountID else { return }
            var preferences = NativeMediaBarPreferences(data: mediaBarData)
            var ratings = preferences.ratingPresentation(for: accountID)
            ratings[keyPath: field] = value
            preferences.setRatingPresentation(ratings, for: accountID)
            mediaBarData = preferences.data
        }
    }

    private var mediaBarReleaseBadges: Binding<Bool> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding {
            NativeMediaBarPreferences(data: mediaBarData).showsReleaseBadges(for: accountID)
        } set: { enabled in
            guard accounts.active?.accountID == accountID, !kidsModePolicy.enabled else { return }
            var preferences = NativeMediaBarPreferences(data: mediaBarData)
            preferences.setShowsReleaseBadges(enabled, for: accountID)
            mediaBarData = preferences.data
        }
    }

    private func mediaBarPreview<Value>(_ field: WritableKeyPath<NativeMediaBarPreviewPreferences, Value>) -> Binding<Value> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding {
            NativeMediaBarPreferences(data: mediaBarData).preview(for: accountID)[keyPath: field]
        } set: { value in
            guard accounts.active?.accountID == accountID, !kidsModePolicy.enabled else { return }
            var preferences = NativeMediaBarPreferences(data: mediaBarData)
            var preview = preferences.preview(for: accountID)
            preview[keyPath: field] = value
            preferences.setPreview(preview, for: accountID)
            mediaBarData = preferences.data
        }
    }

    @ViewBuilder private var mediaBarTrailerVolume: some View {
        let selection = mediaBarPreview(\.volumePercent)
        #if os(tvOS)
        Picker("Trailer Volume", selection: selection) {
            ForEach(Array(stride(from: 0, through: 100, by: 5)), id: \.self) { amount in
                Text(Double(amount) / 100, format: .percent).tag(amount)
            }
        }
        .accessibilityIdentifier("settings.mediaBar.preview.volume")
        #else
        let amount = Binding { Double(selection.wrappedValue) } set: { selection.wrappedValue = Int($0) }
        let percent = Text(amount.wrappedValue / 100, format: .percent)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Trailer Volume")
                Spacer()
                percent.monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: amount, in: 0...100, step: 5) { Text("Trailer Volume") }
                .accessibilityValue(percent)
                .accessibilityIdentifier("settings.mediaBar.preview.volume")
        }
        #endif
    }

    private var detailStyle: Binding<NativeDetailStyle> {
        let accountID = accounts.active?.accountID ?? NativeDetailStylePreferences.demoAccountID
        return Binding(get: {
            NativeDetailStylePreferences(data: detailStyleData).style(for: accountID)
        }, set: { style in
            var preferences = NativeDetailStylePreferences(data: detailStyleData)
            preferences.set(style, for: accountID)
            detailStyleData = preferences.data
        })
    }

    private func rewindPreference(_ storage: Binding<Data>) -> Binding<PlaybackRewindInterval> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding(get: {
            PlaybackRewindPreferences(data: storage.wrappedValue).interval(for: accountID)
        }, set: { interval in
            var preferences = PlaybackRewindPreferences(data: storage.wrappedValue)
            preferences.set(interval, for: accountID)
            storage.wrappedValue = preferences.data
        })
    }

    private var cinemaMode: CinemaModeOptions {
        CinemaModePreferences(data: cinemaModeData).options(for: accounts.active?.accountID ?? "demo")
    }

    private func cinemaPreference(_ option: WritableKeyPath<CinemaModeOptions, Bool>) -> Binding<Bool> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding(get: {
            CinemaModePreferences(data: cinemaModeData).options(for: accountID)[keyPath: option]
        }, set: { enabled in
            var preferences = CinemaModePreferences(data: cinemaModeData)
            var options = preferences.options(for: accountID)
            options[keyPath: option] = enabled
            preferences.set(options, for: accountID)
            cinemaModeData = preferences.data
        })
    }

    private var opensTrailersExternally: Binding<Bool> {
        let accountID = accounts.active?.accountID ?? "demo"
        return Binding(get: {
            TrailerPlaybackPreferences(data: trailerPreferencesData).opensExternally(accountID: accountID)
        }, set: { enabled in
            var preferences = TrailerPlaybackPreferences(data: trailerPreferencesData)
            preferences.setOpenExternally(enabled, accountID: accountID)
            trailerPreferencesData = preferences.data
        })
    }

    private func ratingStyle(accountID: String) -> Binding<PersonalRatingPreferences.Style> {
        Binding(get: {
            PersonalRatingPreferences(data: ratingPreferencesData).style(accountID: accountID)
        }, set: { style in
            var preferences = PersonalRatingPreferences(data: ratingPreferencesData)
            preferences.setStyle(style, accountID: accountID)
            ratingPreferencesData = preferences.data
        })
    }

    var body: some View {
        if kidsModePolicy.enabled {
            KidsModeSettingsView(accounts: accounts)
        } else {
            fullSettings
        }
    }

    private var fullSettings: some View {
        Form {
            Section("Account") {
                if let account = accounts.active {
                    LabeledContent("Server", value: account.serverName)
                    LabeledContent("Signed In As", value: account.userName)
                    #if os(iOS)
                    if let origin = ServerClientCertificateOrigin(account.baseURL) {
                        NavigationLink {
                            ServerClientCertificateView(origin: origin)
                        } label: {
                            Label("Client Certificate", systemImage: "checkmark.shield")
                        }
                        .accessibilityIdentifier("settings.clientCertificate")
                    }
                    #endif
                    Button("Switch or Add Account", systemImage: "person.2") { showAccounts = true }
                    Picker("On Launch", selection: Binding(get: { accounts.startupBehavior }, set: accounts.setStartupBehavior)) {
                        ForEach(AccountStartupBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                    if accounts.startupBehavior == .useThisProfile {
                        if let name = accounts.startupProfileName {
                            LabeledContent("Startup Profile", value: name)
                        }
                        if !accounts.usesActiveProfileAtStartup {
                            Button("Use \(account.userName) on Launch") { accounts.setStartupBehavior(.useThisProfile) }
                        }
                    }
                    if account.kind != .plex || accounts.plexFeatureMoonbaseEndpoint(for: account) != nil {
                        Toggle("Show Server Messages on Home", isOn: $showServerMessages)
                            .accessibilityIdentifier("settings.serverMessages")
                    }
                    if account.kind != .plex {
                        NavigationLink {
                            RemoteControlView(accounts: accounts, session: account)
                        } label: {
                            Label("Remote Control", systemImage: "appletvremote.gen4")
                        }
                        .accessibilityIdentifier("settings.remoteControl")
                        Toggle("Receive Remote Control", isOn: $receivesRemoteControl)
                            .accessibilityIdentifier("settings.receiveRemoteControl")
                        Toggle("Require Server Password", isOn: Binding(get: { accounts.alwaysAuthenticate },
                                                                        set: accounts.setAlwaysAuthenticate))
                            .accessibilityIdentifier("settings.alwaysAuthenticate")
                    }
                    NavigationLink {
                        AccountPINSettingsView(account: account, accounts: accounts)
                    } label: {
                        Label("Profile PIN", systemImage: "lock")
                    }
                    if let gamesClient, let gamesAvailability, gamesAvailability.identity == gamesClient.identity {
                        MoonbaseGamesLink(client: gamesClient, libraries: gamesAvailability.libraries)
                    }
                    if let achievementScope, achievementScope.allows(in: accounts), let achievementConfiguration,
                       let achievementQuestState, achievementQuestState.revision == achievementScope.revision {
                        NavigationLink {
                            AchievementsView(client: AchievementsClient(server: MediaServer(session: account)),
                                             configuration: achievementConfiguration, profileScope: achievementScope,
                                             questState: achievementQuestState.state)
                                .id(achievementScope.revision)
                        } label: {
                            Label("Achievements", systemImage: "trophy")
                        }
                        .accessibilityIdentifier("settings.achievements")
                    }
                    if account.kind == .plex, account.plexHome != nil {
                        NavigationLink {
                            PlexMoonbaseSettingsView(account: account, accounts: accounts)
                        } label: {
                            Label("Moonbase Address", systemImage: "network")
                        }
                    }
                }
                if demo || accounts.active?.kind == .jellyfin {
                    Button("Quick Connect", systemImage: "number") { showQuickConnect = true }
                        .accessibilityIdentifier("settings.quickConnect")
                }
                if accounts.active != nil {
                    Button("Remove Account", systemImage: "person.crop.circle.badge.minus", role: .destructive) {
                        showSignOut = true
                    }
                }
            }
            if let account = accounts.active, kidsModePolicy.allows(.administration), administrationAccount == account {
                Section("Server") {
                    NavigationLink {
                        ServerAdministrationView(session: account, isCurrent: { [accounts, revision = accounts.activeProfileRevision] in
                            accounts.active == account && accounts.activeProfileRevision == revision && !accounts.kidsMode.isEnabled
                        })
                    } label: {
                        Label("Server Administration", systemImage: "server.rack")
                    }
                }
            }
            if accounts.active != nil || demo {
                Section("Family") {
                    Button("Kids Mode", systemImage: "person.2.fill") { showKidsModeSetup = true }
                        .accessibilityIdentifier("settings.kids.enable")
                }
            }
            if let context = calendarContext, let calendarEntitlement, calendarEntitlement.context == context {
                Section("Calendar") {
                    NavigationLink {
                        ReleaseCalendarSettingsView(accountID: context.session.accountID,
                                                    seerrClient: SeerrClient(server: MediaServer(session: context.session),
                                                                             companion: context.companion),
                                                    supportsReminders: calendarEntitlement.supportsReminders)
                    } label: {
                        Label("Calendar Settings", systemImage: "calendar")
                    }
                    .accessibilityIdentifier("settings.release-calendar")
                }
            }
            Section("Appearance") {
                if let account = accounts.active, account.kind != .plex {
                    Picker("Personal Rating Style", selection: ratingStyle(accountID: account.accountID)) {
                        ForEach(PersonalRatingPreferences.Style.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .accessibilityIdentifier("settings.personalRatingStyle")
                }
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                NavigationLink {
                    List {
                        NativeBuiltInThemeChoices(accessibilityPrefix: "settings.appTheme.option")
                    }
                    .navigationTitle("App Theme")
                } label: {
                    let active = ThemeStoreLibrary(data: themeData).active
                    let name = active.map { Text($0.displayName) } ?? builtInTheme.label
                    LabeledContent {
                        name
                    } label: {
                        Text("App Theme")
                    }
                    .accessibilityValue(name)
                }
                .accessibilityIdentifier("settings.appTheme")
                NavigationLink {
                    List {
                        NativeMediaBarChoices(selection: mediaBarMode, accessibilityPrefix: "settings.mediaBar.mode")
                        if let session = accounts.active, !kidsModePolicy.enabled {
                            Section {
                                NavigationLink("Media Bar Sources") {
                                    let saved = NativeMediaBarPreferences(data: mediaBarData).sourceSettings(for: session.accountID)
                                    NativeMediaBarSourceView(accounts: accounts, session: session, settings: saved ?? .init())
                                }
                                .accessibilityIdentifier("settings.mediaBar.sources")
                            }
                        }
                        Section("Behavior") {
                            Toggle("Auto-Advance", isOn: mediaBarRotation(\.autoAdvance))
                                .accessibilityIdentifier("settings.mediaBar.autoAdvance")
                            Picker("Auto-Advance Interval", selection: mediaBarRotation(\.interval)) {
                                ForEach(NativeMediaBarRotation.Interval.allCases, id: \.self) { interval in
                                    Text("\(interval.rawValue) seconds").tag(interval)
                                }
                            }
                            #if os(iOS)
                            .pickerStyle(.menu)
                            #endif
                            .disabled(!mediaBarRotation(\.autoAdvance).wrappedValue)
                            .accessibilityIdentifier("settings.mediaBar.interval")
                            if accounts.active != nil, !kidsModePolicy.enabled {
                                Toggle("New Release Badges", isOn: mediaBarReleaseBadges)
                                    .accessibilityIdentifier("settings.mediaBar.releaseBadges")
                            }
                        }
                        let mode = mediaBarMode.wrappedValue
                        if mode.supportsRatings {
                            Section("Ratings") {
                                if !kidsModePolicy.enabled, let context = accounts.featureMoonbaseContext(for: accounts.active) {
                                    let extra = mediaBarRatingPresentation(\.enablesAdditionalRatings)
                                    Toggle("Additional Ratings", isOn: extra)
                                        .accessibilityIdentifier("settings.mediaBar.additionalRatings")
                                    if extra.wrappedValue {
                                        NavigationLink("Rating Sources") {
                                            NativeMediaBarRatingSourceEditor(accounts: accounts, context: context,
                                                options: NativeMediaBarPreferences(data: mediaBarData)
                                                    .ratingPresentation(for: context.session.accountID))
                                        }
                                        .accessibilityIdentifier("settings.mediaBar.ratingSources")
                                    }
                                }
                                if mode.supportsRatingLabels {
                                    Toggle("Rating Labels", isOn: mediaBarRatingPresentation(\.showsLabels))
                                        .accessibilityIdentifier("settings.mediaBar.ratingLabels")
                                }
                                if mode.supportsRatingBadges {
                                    Toggle("Rating Badges", isOn: mediaBarRatingPresentation(\.showsBadges))
                                        .accessibilityIdentifier("settings.mediaBar.ratingBadges")
                                }
                            }
                        }
                        if accounts.active != nil, !kidsModePolicy.enabled {
                            Section("Trailers") {
                                Toggle("Trailer Preview", isOn: mediaBarPreview(\.enabled))
                                    .accessibilityIdentifier("settings.mediaBar.preview")
                                Toggle("Trailer Audio", isOn: mediaBarPreview(\.playsAudio))
                                    .disabled(!mediaBarPreview(\.enabled).wrappedValue)
                                    .accessibilityIdentifier("settings.mediaBar.preview.audio")
                                mediaBarTrailerVolume
                                Toggle("Trailer Captions", isOn: mediaBarPreview(\.showsCaptions))
                                    .accessibilityIdentifier("settings.mediaBar.preview.captions")
                            }
                        }
                    }
                    .navigationTitle("Media Bar")
                } label: {
                    LabeledContent {
                        mediaBarMode.wrappedValue.title
                    } label: {
                        Text("Media Bar")
                    }
                    .accessibilityValue(mediaBarMode.wrappedValue.title)
                }
                .accessibilityIdentifier("settings.mediaBar")
                NavigationLink {
                    List {
                        NativeHomeRowsChoices(selection: $homeRowsStyle, accessibilityPrefix: "settings.homeRows.style")
                    }
                    .navigationTitle("Home Rows")
                } label: {
                    LabeledContent {
                        homeRowsStyle.title
                    } label: {
                        Text("Home Rows")
                    }
                    .accessibilityValue(homeRowsStyle.title)
                }
                .accessibilityIdentifier("settings.homeRows")
                NavigationLink {
                    List {
                        NativeDetailStyleChoices(selection: detailStyle, accessibilityPrefix: "settings.detailStyle.style")
                    }
                    .navigationTitle("Detail Style")
                } label: {
                    LabeledContent {
                        detailStyle.wrappedValue.title
                    } label: {
                        Text("Detail Style")
                    }
                    .accessibilityValue(detailStyle.wrappedValue.title)
                }
                .accessibilityIdentifier("settings.detailStyle")
                NavigationLink {
                    ThemeStoreView()
                } label: {
                    Label("Theme Store", systemImage: "paintpalette")
                }
                .accessibilityIdentifier("settings.themeStore")
                if let previewScreensaver {
                    NavigationLink {
                        ScreensaverSettingsView(preview: previewScreensaver, server: accounts.active.map(MediaServer.init(session:)))
                    } label: {
                        Label("Screensaver", systemImage: "rectangle.on.rectangle")
                    }
                    .accessibilityIdentifier("settings.screensaver")
                }
            }
            #if os(iOS)
            Section("Downloads") {
                NavigationLink {
                    DownloadSettingsView()
                } label: {
                    Label("Download Settings", systemImage: "arrow.down.circle")
                }
                .accessibilityIdentifier("settings.downloads")
            }
            #endif
            Section("Playback") {
                if let watchParties, watchParties.available {
                    NavigationLink {
                        MoonbaseWatchPartiesView(coordinator: watchParties)
                    } label: {
                        Label("Watch Parties", systemImage: "person.2.badge.plus")
                    }
                }
                if let syncPlay {
                    NavigationLink {
                        SyncPlayGroupsView(coordinator: syncPlay)
                    } label: {
                        Label("SyncPlay", systemImage: "person.2.wave.2")
                    }
                    .accessibilityIdentifier("syncPlay.settings")
                }
                if demo || CinemaModePlan.supports(accounts.active?.kind) {
                    Toggle("Cinema Mode", isOn: cinemaPreference(\.enabled))
                        .accessibilityIdentifier("settings.playback.cinema.enabled")
                    Toggle("Cinema Mode for episodes", isOn: cinemaPreference(\.episodes))
                        .accessibilityIdentifier("settings.playback.cinema.episodes")
                    if cinemaMode.enabled || cinemaMode.episodes {
                        Toggle("Cinema Mode Skip Button", isOn: cinemaPreference(\.skipButton))
                            .accessibilityIdentifier("settings.playback.cinema.skip")
                    }
                }
                Toggle("Resume from Last Position", isOn: $resume)
                Picker("Resume Rewind", selection: rewindPreference($resumeRewindData)) {
                    ForEach(PlaybackRewindInterval.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("settings.playback.resumeRewind")
                Picker("Unpause Rewind", selection: rewindPreference($unpauseRewindData)) {
                    ForEach(PlaybackRewindInterval.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("settings.playback.unpauseRewind")
                Picker("Skip Back Length", selection: playbackSkips.$backward) {
                    ForEach(PlaybackSkipInterval.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("settings.playback.skipBack")
                Picker("Skip Forward Length", selection: playbackSkips.$forward) {
                    ForEach(PlaybackSkipInterval.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("settings.playback.skipForward")
                NavigationLink {
                    Form {
                        PlaybackMarkerPreferencePickers(kinds: [.intro, .credits], identifierPrefix: "playback.marker-settings")
                    }
                    .navigationTitle("Skip Segments")
                } label: {
                    Label("Skip Segments", systemImage: "forward.end")
                }
                .accessibilityIdentifier("settings.playback.skipSegments")
                Toggle("Open Trailers Externally", isOn: opensTrailersExternally)
                    .accessibilityIdentifier("settings.externalTrailers")
                Toggle("Autoplay Next Episode", isOn: automationPreference(\.autoplay, edit: PlaybackAutomationEdit.autoplay))
                    .accessibilityIdentifier("settings.autoplayNextEpisode")
                let nextUpDisplay = automationPreference(\.display, edit: PlaybackAutomationEdit.display)
                Picker("Next Up Display", selection: nextUpDisplay) {
                    ForEach(PlaybackNextUpDisplay.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityValue(Text(nextUpDisplay.wrappedValue.title))
                .accessibilityIdentifier("settings.playback.nextUpDisplay")
                if nextUpDisplay.wrappedValue != .disabled {
                    if let kind = accounts.active?.kind, PlaybackUpcomingEpisodeLookup.supports(kind) {
                        Toggle("Next Air Date at End",
                               isOn: automationPreference(\.showsUpcomingEpisode, edit: PlaybackAutomationEdit.showUpcomingEpisode))
                            .accessibilityHint("Shows when the next episode airs if it’s still missing from your library.")
                            .accessibilityIdentifier("settings.playback.upcomingEpisodeAirDate")
                    }
                    let nextUpTimeout = automationPreference(\.timeout, edit: PlaybackAutomationEdit.timeout)
                    Picker("Next Up Timeout", selection: nextUpTimeout) {
                        ForEach(PlaybackNextUpTimeout.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityValue(Text(nextUpTimeout.wrappedValue.title))
                    .accessibilityIdentifier("settings.playback.nextUpTimeout")
                }
                if let account = accounts.active {
                    NavigationLink {
                        NativeGameDownloadsView(accountID: account.accountID)
                    } label: {
                        Label("Downloaded Games", systemImage: "arrow.down.circle")
                    }
                    .accessibilityIdentifier("settings.downloadedGames")
                }
                NavigationLink {
                    CaptionSettingsView()
                } label: {
                    Label("Subtitle Appearance", systemImage: "captions.bubble")
                }
                let stillWatching = automationPreference(\.stillWatching, edit: PlaybackAutomationEdit.stillWatching)
                Picker("Still Watching Prompt", selection: stillWatching) {
                    ForEach(StillWatchingBehavior.allCases) { behavior in
                        if behavior == .disabled {
                            Text("Off").tag(behavior)
                        } else {
                            Text("After \(behavior.rawValue) Episodes").tag(behavior)
                        }
                    }
                }
                .accessibilityValue(stillWatching.wrappedValue == .disabled
                    ? Text("Off") : Text("After \(stillWatching.wrappedValue.rawValue) Episodes"))
                .accessibilityIdentifier("settings.stillWatching")
                if demo || accounts.active?.kind == .jellyfin {
                    Toggle("Apply Jellyfin Edit Decision Lists", isOn: $applyEDL)
                }
                Picker("Maximum Streaming Quality", selection: $maximumBitrate) {
                    Text("Automatic").tag(0)
                    Text("4 Mbps").tag(4_000_000)
                    Text("8 Mbps").tag(8_000_000)
                    Text("20 Mbps").tag(20_000_000)
                    Text("40 Mbps").tag(40_000_000)
                }
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")
                Link("Moonfin on GitHub", destination: URL(string: "https://github.com/Moonfin-Client/Moonfin-Core")!)
            }
        }
        .navigationTitle("Settings")
        .task(id: calendarContext) {
            guard let context = calendarContext else { return }
            let client = ReleaseCalendarClient(server: MediaServer(session: context.session), companion: context.companion)
            let status = try? await client.availability()
            guard !Task.isCancelled, context == calendarContext else { return }
            calendarEntitlement = status.flatMap { $0.isAvailable ? (context, $0.supportsReminders) : nil }
        }
        .task(id: gamesClient?.identity) {
            gamesAvailability = nil
            guard let gamesClient, let libraries = try? await gamesClient.libraries(),
                  !Task.isCancelled, !libraries.isEmpty else { return }
            gamesAvailability = (gamesClient.identity, libraries)
        }
        .task(id: accounts.active) {
            let account = accounts.active
            administrationAccount = nil
            if let account, account.kind != .plex, await ServerAdministrationClient(session: account).hasAccess(), !Task.isCancelled {
                administrationAccount = account
            }
        }
        .task(id: accounts.activeProfileRevision) {
            achievementScope = nil
            achievementConfiguration = nil
            guard let account = accounts.active, account.kind == .jellyfin else { return }
            let scope = AchievementProfileScope(session: account, revision: accounts.activeProfileRevision)
            guard scope.allows(in: accounts) else { return }
            let client = AchievementsClient(server: MediaServer(session: account))
            guard let configuration = await client.configuration(), !Task.isCancelled, scope.allows(in: accounts) else { return }
            if achievementQuestState?.revision != scope.revision {
                achievementQuestState = (scope.revision, AchievementQuestState())
            }
            achievementConfiguration = configuration
            achievementScope = scope
            await client.recordLogin()
        }
        .sheet(isPresented: $showAccounts) {
            NavigationStack {
                SignInView(accounts: accounts, cancel: { showAccounts = false })
            }
        }
        .sheet(isPresented: $showKidsModeSetup) {
            let accountID = accounts.active?.accountID ?? accounts.deviceID
            KidsModePINSheet(accounts: accounts, accountID: accountID)
        }
        .sheet(isPresented: $showQuickConnect) {
            QuickConnectApprovalView(account: accounts.active, demo: demo) { result in
                message = result
            }
        }
        .confirmationDialog("Remove this account from Moonfin?", isPresented: $showSignOut, titleVisibility: .visible) {
            Button("Remove Account", role: .destructive) {
                if let account = accounts.active { accounts.remove(account) }
            }
        }
        .alert("Quick Connect", isPresented: Binding(
            get: { message != nil && !showQuickConnect },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: Self { self }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct QuickConnectApprovalView: View {
    @Environment(\.dismiss) private var dismiss
    let account: ServerSession?
    let demo: Bool
    let finish: (String) -> Void
    @State private var text = ""
    @State private var error: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Six-Digit Code", text: $text)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("quickConnect.code")
                } footer: {
                    Text("Use the code shown on the device that’s signing in.")
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                if operation != nil {
                    ProgressView("Authorizing…")
                }
                Button("Authorize", action: authorize)
                    .accessibilityIdentifier("quickConnect.authorize")
                    .disabled(QuickConnectCode.normalized(text) == nil || operation != nil)
            }
            .navigationTitle("Quick Connect")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("quickConnect.cancel")
                }
            }
        }
        .onDisappear { operation?.cancel() }
    }

    private func authorize() {
        guard let code = QuickConnectCode.normalized(text) else { return }
        error = nil
        operation = Task {
            defer { operation = nil }
            do {
                let approved: Bool
                if demo {
                    approved = code == "482177"
                } else if let account {
                    approved = try await QuickConnectClient(baseURL: account.baseURL, deviceID: account.deviceID)
                        .authorize(code, account: account)
                } else {
                    throw ConnectionError.quickConnectUnavailable
                }
                try Task.checkCancellation()
                finish(approved ? "Quick Connect request authorized." : "No sign-in is waiting with that code.")
                dismiss()
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
