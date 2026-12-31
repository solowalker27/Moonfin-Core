import SwiftUI

struct MoonfinSettingsView: View {
    let accounts: Accounts
    let demo: Bool
    var syncPlay: SyncPlayCoordinator? = nil
    var watchParties: MoonbaseWatchPartyCoordinator? = nil
    var previewScreensaver: (() -> Void)? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.locale) private var locale
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage(NativeHomeRowsStyle.storageKey) private var homeRowsStyle = NativeHomeRowsStyle.classic
    @AppStorage(HomeLayout.storageKey) private var homeLayoutData = Data()
    @AppStorage(PlaybackNextUpDisplay.replaceCreditsStorageKey) private var replacesCreditsWithNextUp = false
    @AppStorage(PlaybackMarkerPreferences.storageKey) private var mediaSegmentActions = PlaybackMarkerPreferences.defaultValue
    @AppStorage(PlaybackMarkerCountdownStyle.storageKey) private var markerCountdownStyle = PlaybackMarkerCountdownStyle.defaultValue
    @AppStorage(PlaybackMarkerAutoHide.storageKey) private var markerAutoHide = PlaybackMarkerAutoHide.defaultValue
    #if os(tvOS)
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var videoPlaybackTimeData = Data()
    @AppStorage(TVPlayerButtons.hiddenStorageKey) private var hiddenTVPlayerButtons = ""
    @AppStorage(TVClickpadSeekMode.storageKey) private var clickpadSeekMode = TVClickpadSeekMode.always
    @AppStorage(JellyfinTVTopShelfMode.storageKey) private var topShelfMode = JellyfinTVTopShelfMode.latestMedia
    @AppStorage(PlaybackVideoFitPreferences.storageKey) private var videoFitData = Data()
    #endif
    @AppStorage(JellyfinSavedSubtitleSearchLanguages.storageKey) private var savedSubtitleSearchLanguages = ""
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @AppStorage(NativeDetailStylePreferences.storageKey) private var detailStyleData = Data()
    @AppStorage(NativeBuiltInTheme.storageKey) private var builtInTheme = NativeBuiltInTheme.moonfin
    @AppStorage(ThemeStoreLibrary.storageKey) private var themeData = Data()
    @AppStorage("resumePlayback") private var resume = true
    @AppStorage(PlaybackRewindPreferences.resumeStorageKey) private var resumeRewindData = Data()
    @AppStorage(PlaybackRewindPreferences.unpauseStorageKey) private var unpauseRewindData = Data()
    @AppStorage(PlaybackPauseDescriptionPreferences.storageKey) private var pauseDescriptionData = Data()
    @AppStorage(LibraryCollectionGroupingDefaults.storageKey) private var collectionGroupingDefaultData = Data()
    #if os(iOS)
    @AppStorage(JellyfinBookSeries.Preferences.storageKey) private var bookSeriesPreferencesData = Data()
    @AppStorage(LibraryPosterPreferences.storageKey) private var libraryPosterData = Data()
    #endif
    #if os(iOS)
    @AppStorage(PlaybackControlsLockPreferences.storageKey) private var controlsLockData = Data()
    @AppStorage(IPhonePlaybackBrightnessPreferences.storageKey) private var brightnessSwipeData = Data()
    @AppStorage(IPhoneBrightnessIndicatorSide.storageKey) private var brightnessIndicatorSide = IPhoneBrightnessIndicatorSide.swipeSide
    @AppStorage(IPhonePlayerButtonPreferences.storageKey) private var iPhonePlayerButtonsData = Data()
    #endif
    @AppStorage(CinemaModePreferences.storageKey) private var cinemaModeData = Data()
    private var playbackSkips = PlaybackSkipPreferences()
    @AppStorage(TrailerPlaybackPreferences.storageKey) private var trailerPreferencesData = Data()
    @AppStorage(PersonalRatingPreferences.storageKey) private var ratingPreferencesData = Data()
    @AppStorage("applyEDL") private var applyEDL = true
    @AppStorage("maximumBitrate") private var maximumBitrate = 0
    @AppStorage(AchievementFriendsShortcuts.storageKey) private var friendsShortcutData = Data()
    @AppStorage(ServerMessageInbox.showHomeButtonKey) private var showServerMessages = false
    @AppStorage(RemoteReceiverClient.enabledKey) private var receivesRemoteControl = false
    @State private var showAccounts = false
    @State private var showQuickConnect = false
    @State private var showSignOut = false
    @State private var message: String?
    @State private var administrationAccess: (account: ServerSession, revision: UUID)?
    @State private var showKidsModeSetup = false
    @State private var achievementScope: AchievementProfileScope?
    @State private var achievementConfiguration: AchievementConfiguration?
    @State private var achievementState: (revision: UUID, quests: AchievementQuestState,
                                          shop: AchievementShopState, friends: AchievementFriendsState)?
    @State private var calendarEntitlement: (context: MoonbaseFeatureContext, supportsReminders: Bool)?
    @State private var gamesAvailability: (identity: MoonbaseGamesClient.Identity, libraries: [MoonbaseGameLibrary])?
    @State private var searchText = ""
    @State private var showsSearch = false
    @State private var searchSelection: SettingsSearchIndex.Selection?
    #if os(iOS)
    @State private var tabletSettingsCategory = TabletSettingsCategory.all
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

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

    private var currentAdministration: (account: ServerSession, revision: UUID)? {
        guard let access = administrationAccess, access.account == accounts.active,
              access.revision == accounts.activeProfileRevision, kidsModePolicy.allows(.administration) else { return nil }
        return access
    }

    private var offersCreditsNextUp: Bool {
        #if os(iOS)
        guard isPhone else { return false }
        #endif
        return accounts.active?.kind == .jellyfin && PlaybackMarkerPreferences(raw: mediaSegmentActions)[.credits] == .prompt
    }

    private var playbackMarkerKinds: [PlaybackMarkerKind] {
        #if os(iOS)
        if isPhone && accounts.active?.kind == .jellyfin { return PlaybackMarkerKind.allCases }
        #endif
        return PlaybackMarkerKind.introAndCredits
    }

    private var promptsForSegment: Bool {
        let preferences = PlaybackMarkerPreferences(raw: mediaSegmentActions)
        return playbackMarkerKinds.contains { preferences[$0] == .prompt }
    }

    private var offersSkipAutoHide: Bool {
        #if os(iOS)
        guard isPhone else { return false }
        #endif
        return accounts.active?.kind == .jellyfin && !demo && promptsForSegment
    }

    private var searchScope: SettingsSearchIndex.Scope {
        let active = accounts.active
        var verified = Set<SettingsSearchIndex.Scope.Feature>()
        if currentAdministration != nil { verified.insert(.administration) }
        if let active {
            if active.kind != .plex || accounts.plexFeatureMoonbaseEndpoint(for: active) != nil { verified.insert(.serverMessages) }
            if active.kind == .plex, active.plexHome != nil { verified.insert(.moonbaseAddress) }
            if PlaybackUpcomingEpisodeLookup.supports(active.kind) { verified.insert(.nextAirDate) }
            #if os(iOS)
            if ServerClientCertificateOrigin(active.baseURL) != nil { verified.insert(.certificate) }
            #endif
        }
        if let calendarContext, calendarEntitlement?.context == calendarContext { verified.insert(.calendar) }
        if previewScreensaver != nil { verified.insert(.screensaver) }
        if syncPlay != nil { verified.insert(.syncPlay) }
        if watchParties?.available == true { verified.insert(.watchParties) }
        if automationPreference(\.display, edit: PlaybackAutomationEdit.display).wrappedValue != .disabled { verified.insert(.nextUp) }
        #if os(iOS)
        let platform = SettingsSearchIndex.Scope.Platform.mobile
        #else
        let platform = SettingsSearchIndex.Scope.Platform.tv
        #endif
        if offersLibraryCollectionGrouping { verified.insert(.libraryCollectionGrouping) }
        if detailSectionsViewer != nil { verified.insert(.detailSections) }
        #if os(iOS)
        if libraryPosterViewer != nil { verified.insert(.libraryPosterPresentation) }
        #endif
        if offersSkipAutoHide { verified.insert(.skipAutoHide) }
        if offersCreditsNextUp { verified.insert(.replaceCreditsWithNextUp) }
        return .init(profileRevision: accounts.activeProfileRevision, kind: active?.kind, demo: demo,
                     kidsMode: kidsModePolicy.enabled || accounts.kidsMode.isEnabled, platform: platform,
                     phoneSecondarySubtitles: isPhone && active?.token.isEmpty == false,
                     phoneSubtitleDownloadLanguages: isPhone, phonePlayerButtons: isPhone && active?.token.isEmpty == false,
                     phoneCreditsNextUp: isPhone,
                     phoneSkipAutoHide: isPhone, verified: verified)
    }

    private var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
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
        let terms = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return settingsLayout(terms: terms)
        .navigationTitle("Settings")
        #if os(iOS)
        .searchable(text: $searchText, isPresented: $showsSearch, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Search settings"))
        #else
        .searchable(text: $searchText, prompt: Text("Search settings"))
        #endif
        .navigationDestination(item: $searchSelection, destination: searchDestination)
        .onChange(of: accounts.activeProfileRevision) {
            searchText = ""
            showsSearch = false
            searchSelection = nil
            #if os(iOS)
            tabletSettingsCategory = .all
            #endif
        }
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
        .task(id: accounts.activeProfileRevision) {
            administrationAccess = nil
            let revision = accounts.activeProfileRevision
            guard let account = accounts.active, account.kind != .plex,
                  await ServerAdministrationClient(session: account).hasAccess(),
                  !Task.isCancelled, accounts.activeProfileRevision == revision, accounts.active == account else { return }
            administrationAccess = (account, revision)
        }
        .task(id: accounts.activeProfileRevision) {
            achievementScope = nil
            achievementConfiguration = nil
            guard let account = accounts.active, account.kind == .jellyfin else { return }
            let scope = AchievementProfileScope(session: account, revision: accounts.activeProfileRevision)
            guard scope.allows(in: accounts) else { return }
            let client = AchievementsClient(server: MediaServer(session: account))
            guard let configuration = await client.configuration(), !Task.isCancelled, scope.allows(in: accounts) else { return }
            if achievementState?.revision != scope.revision {
                achievementState = (scope.revision, AchievementQuestState(), AchievementShopState(), AchievementFriendsState())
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

    @ViewBuilder
    private func settingsLayout(terms: String) -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad, !demo, accounts.active?.kind == .jellyfin {
            GeometryReader { geometry in
                if geometry.size.width >= 800, !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 0) {
                        tabletSettingsSidebar.frame(width: 220)
                        Divider()
                        settingsForm(terms: terms) { tabletSettingsSections }
                    }
                } else {
                    VStack(spacing: 0) {
                        tabletSettingsPicker
                        settingsForm(terms: terms) { tabletSettingsSections }
                    }
                }
            }
            .onChange(of: tabletSettingsCategory) {
                searchText = ""
                showsSearch = false
            }
        } else {
            settingsForm(terms: terms) { allSettingsSections }
        }
        #else
        settingsForm(terms: terms) { allSettingsSections }
        #endif
    }

    private func settingsForm<Sections: View>(terms: String, @ViewBuilder sections: () -> Sections) -> some View {
        Form {
            if terms.isEmpty {
                sections()
            } else {
                SettingsSearchResults(terms: terms, scope: searchScope, locale: locale, open: openSearchResult)
            }
        }
    }

    @ViewBuilder
    private var allSettingsSections: some View {
        accountSettings
        serverSettings
        familySettings
        calendarSection
        appearanceSettings
        librarySettings()
        #if os(tvOS)
        if !demo { topShelfSettings }
        #endif
        downloadsSettings
        playbackSettings
        aboutSettings
    }

    #if os(iOS)
    private var tabletSettingsSidebar: some View {
        List {
            ForEach(TabletSettingsCategory.allCases) { category in
                Button { tabletSettingsCategory = category } label: {
                    tabletSettingsLabel(category)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(category == tabletSettingsCategory ? Color.accentColor.opacity(0.16) : Color.clear)
                .accessibilityAddTraits(category == tabletSettingsCategory ? .isSelected : [])
                .accessibilityIdentifier("settings.tablet.category." + category.rawValue)
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("settings.tablet.categories")
    }

    private func tabletSettingsLabel(_ category: TabletSettingsCategory) -> some View {
        Label { Text(category.title) } icon: { Image(systemName: category.symbol) }
    }

    private var tabletSettingsPicker: some View {
        Picker("Category", selection: $tabletSettingsCategory) {
            ForEach(TabletSettingsCategory.allCases) { category in
                tabletSettingsLabel(category).tag(category)
            }
        }
        .pickerStyle(.menu)
        .accessibilityValue(Text(tabletSettingsCategory.title))
        .accessibilityIdentifier("settings.tablet.category-picker")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }

    @ViewBuilder
    private var tabletSettingsSections: some View {
        switch tabletSettingsCategory {
        case .all: allSettingsSections
        case .account:
            accountSettings
            serverSettings
        case .general:
            familySettings
            calendarSection
        case .appearance: appearanceSettings
        case .playback: playbackSettings
        case .downloads: downloadsSettings
        case .about: aboutSettings
        }
    }
    #endif

    private func openSearchResult(_ selection: SettingsSearchIndex.Selection) {
        guard searchScope.allows(selection) else { return }
        searchText = ""
        showsSearch = false
        if selection.result.route == .quickConnect { showQuickConnect = true }
        else { searchSelection = selection }
    }

    private func searchDestination(_ selection: SettingsSearchIndex.Selection) -> AnyView {
        guard searchScope.allows(selection) else {
            return AnyView(ContentUnavailableView("Setting Unavailable", systemImage: "lock"))
        }
        let anchor = selection.result.anchor
        switch selection.result.route {
        case .account, .serverPassword, .serverMessages:
            return AnyView(focusedSettings("Account", anchor: anchor) { accountSettings })
        case .libraryCollectionGrouping:
            return AnyView(focusedSettings("Libraries", anchor: nil) { librarySettings(showHeader: false) })
        case .libraryPosterPresentation:
            #if os(iOS)
            return AnyView(focusedSettings("Libraries", anchor: anchor) { libraryPosterSettings() })
            #else
            return AnyView(EmptyView())
            #endif
        case .appearance, .personalRating:
            return AnyView(focusedSettings("Appearance", anchor: anchor) { appearanceSettings })
        case .playerButtons:
            if let viewer = accounts.active { return AnyView(playerButtonsSettings(for: viewer)) }
            return AnyView(EmptyView())
        case .clickpadSeeking:
            #if os(tvOS)
            if let viewer = accounts.active { return AnyView(tvClickpadSeekingSettings(for: viewer)) }
            #endif
            return AnyView(EmptyView())
        case .playerZoomMode:
            #if os(tvOS)
            if let viewer = accounts.active { return AnyView(tvPlayerZoomModeSettings(for: viewer)) }
            #endif
            return AnyView(EmptyView())
        case .videoTimeline:
            #if os(iOS)
            return AnyView(videoTimelineSettings(for: accounts.active?.accountID ?? "demo"))
            #else
            return AnyView(EmptyView())
            #endif
        case .playback, .musicPlaybackTime, .cinemaMode, .edl, .nextUpTimeout, .replaceCreditsWithNextUp, .nextAirDate:
            return AnyView(focusedSettings("Playback", anchor: anchor) { playbackSettings })
        case .skipBack:
            #if os(tvOS)
            if accounts.active?.kind == .jellyfin {
                return AnyView(TVSkipBackLengthSettings(selection: playbackSkips.$backward))
            }
            #endif
            return AnyView(focusedSettings("Playback", anchor: anchor) { playbackSettings })
        case .family: return AnyView(focusedSettings("Family", anchor: anchor) { familySettings })
        case .about: return AnyView(focusedSettings("About", anchor: anchor) { aboutSettings })
        case .profilePIN: return AnyView(profilePINSettings)
        case .certificate: return AnyView(certificateSettings)
        case .remoteControl: return AnyView(remoteControlSettings)
        case .moonbaseAddress: return AnyView(moonbaseAddressSettings)
        case .administration: return AnyView(administrationSettings)
        case .calendar: return AnyView(calendarSettings)
        case .appTheme: return AnyView(appThemeSettings)
        case .themeStore: return AnyView(ThemeStoreView())
        case .homeRows: return AnyView(homeRowsSettings)
        case .mediaBar: return AnyView(mediaBarSettings)
        case .mediaBarSources: return AnyView(mediaBarSourcesSettings)
        case .detailStyle: return AnyView(detailStyleSettings)
        case .detailSections:
            if let owner = detailSectionsViewer {
                return AnyView(JellyfinDetailSectionsSettings(owner: owner, isCurrent: { detailSectionsViewer == owner }))
            }
            return AnyView(EmptyView())
        case .screensaver: return AnyView(screensaverSettings)
        case .topShelf:
            #if os(tvOS)
            return AnyView(focusedSettings("Apple TV Home Screen", anchor: nil) {
                Section("Top Shelf") { topShelfPicker.pickerStyle(.inline).labelsHidden() }
            })
            #else
            return AnyView(EmptyView())
            #endif
        case .downloads: return AnyView(downloadPreferences)
        case .skipSegments: return AnyView(skipSegmentSettings)
        case .skipAutoHide: return AnyView(MarkerAutoHideSettings(selection: $markerAutoHide))
        case .subtitles: return AnyView(CaptionSettingsView())
        case .subtitleDownloadLanguages:
            if let account = accounts.active {
                return AnyView(subtitleDownloadLanguageSettings(for: account))
            }
            return AnyView(ContentUnavailableView("Setting Unavailable", systemImage: "lock"))
        case .secondarySubtitles:
            #if os(tvOS)
            if let account = accounts.active, account.kind == .jellyfin {
                return AnyView(tvSecondarySubtitleSettings(for: account))
            }
            #elseif os(iOS)
            if searchScope.permits(.secondarySubtitles), let account = accounts.active {
                return AnyView(iPhoneSecondarySubtitleSettings(for: account))
            }
            #endif
            return AnyView(ContentUnavailableView("Setting Unavailable", systemImage: "lock"))
        case .watchParties: return AnyView(watchPartiesSettings)
        case .syncPlay: return AnyView(syncPlaySettings)
        case .quickConnect: return AnyView(EmptyView())
        }
    }

    private func focusedSettings<Content: View>(_ title: LocalizedStringResource, anchor: String?,
                                                @ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            Form(content: content)
                .navigationTitle(Text(title))
                .task(id: anchor) {
                    guard let anchor else { return }
                    await Task.yield()
                    proxy.scrollTo(anchor, anchor: .center)
                }
        }
    }

    private var offersLibraryCollectionGrouping: Bool {
        #if os(iOS)
        guard isPhone else { return false }
        #endif
        return !demo && !kidsModePolicy.enabled && !accounts.kidsMode.isEnabled &&
            accounts.active?.kind == .jellyfin && accounts.active?.token.isEmpty == false
    }

    @ViewBuilder private func librarySettings(showHeader: Bool = true) -> some View {
        if offersLibraryCollectionGrouping, let viewer = accounts.active {
            let revision = accounts.activeProfileRevision
            Section {
                Toggle("Group Items into Collections", isOn: Binding(get: {
                    LibraryCollectionGroupingDefaults(data: collectionGroupingDefaultData).isEnabled(for: viewer.accountID)
                }, set: { enabled in
                    guard offersLibraryCollectionGrouping, accounts.active == viewer,
                          accounts.activeProfileRevision == revision else { return }
                    var defaults = LibraryCollectionGroupingDefaults(data: collectionGroupingDefaultData)
                    defaults.setEnabled(enabled, for: viewer.accountID)
                    collectionGroupingDefaultData = defaults.data
                }))
                .accessibilityIdentifier("settings.library.group-collections")
            } header: {
                if showHeader { Text("Libraries") }
            } footer: {
                Text("Use View Options to override this default in a movie or TV show library.")
            }
            #if os(iOS)
            libraryPosterSettings()
            Section {
                Toggle("Treat Book Folders as Series", isOn: Binding(get: {
                    JellyfinBookSeries.Preferences(data: bookSeriesPreferencesData).usesFolders(accountID: viewer.accountID)
                }, set: { enabled in
                    guard offersLibraryCollectionGrouping, accounts.active == viewer,
                          accounts.activeProfileRevision == revision else { return }
                    var preferences = JellyfinBookSeries.Preferences(data: bookSeriesPreferencesData)
                    preferences.setUsesFolders(enabled, accountID: viewer.accountID)
                    bookSeriesPreferencesData = preferences.data
                }))
                .accessibilityIdentifier("settings.library.book-folders-as-series")
            }
            #endif
        }
    }

    #if os(iOS)
    private var libraryPosterViewer: ServerSession? {
        guard isPhone, offersLibraryCollectionGrouping, let viewer = accounts.active,
              !viewer.userID.isEmpty else { return nil }
        return viewer
    }

    @ViewBuilder private func libraryPosterSettings() -> some View {
        if let viewer = libraryPosterViewer {
            let revision = accounts.activeProfileRevision
            Section {
                Toggle("Hide Watch Progress", isOn: libraryPosterSetting(\.hidesWatchProgress, viewer: viewer, revision: revision))
                    .accessibilityIdentifier("settings.library.hideWatchProgress")
                    .id("library-watch-progress")
                Toggle("Hide Unwatched Count", isOn: libraryPosterSetting(\.hidesUnwatchedCount, viewer: viewer, revision: revision))
                    .accessibilityIdentifier("settings.library.hideUnwatchedCount")
                    .id("library-unwatched-count")
            }
        }
    }

    private func libraryPosterSetting(_ field: WritableKeyPath<LibraryPosterPresentation, Bool>, viewer: ServerSession,
                                      revision: UUID) -> Binding<Bool> {
        Binding(get: {
            LibraryPosterPreferences(data: libraryPosterData).presentation(for: viewer.accountID)[keyPath: field]
        }, set: { enabled in
            guard libraryPosterViewer == viewer, accounts.activeProfileRevision == revision else { return }
            var preferences = LibraryPosterPreferences(data: libraryPosterData)
            var presentation = preferences.presentation(for: viewer.accountID)
            presentation[keyPath: field] = enabled
            preferences.set(presentation, for: viewer.accountID)
            libraryPosterData = preferences.data
        })
    }
    #endif

    @ViewBuilder private var accountSettings: some View {
        Section("Account") {
            if let account = accounts.active {
                LabeledContent("Server", value: account.serverName)
                LabeledContent("Signed In As", value: account.userName)
                #if os(iOS)
                if ServerClientCertificateOrigin(account.baseURL) != nil {
                    NavigationLink {
                        certificateSettings
                    } label: {
                        Label("Client Certificate", systemImage: "checkmark.shield")
                    }
                    .accessibilityIdentifier("settings.clientCertificate")
                }
                #endif
                Button("Switch or Add Account", systemImage: "person.2") { showAccounts = true }
                    .id("switch-account")
                Picker("On Launch", selection: Binding(get: { accounts.startupBehavior }, set: accounts.setStartupBehavior)) {
                    ForEach(AccountStartupBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                }
                .id("startup")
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
                        .id("server-messages")
                }
                if account.kind != .plex {
                    NavigationLink {
                        remoteControlSettings
                    } label: {
                        Label("Remote Control", systemImage: "appletvremote.gen4")
                    }
                    .accessibilityIdentifier("settings.remoteControl")
                    Toggle("Receive Remote Control", isOn: $receivesRemoteControl)
                        .accessibilityIdentifier("settings.receiveRemoteControl")
                    Toggle("Require Server Password", isOn: Binding(get: { accounts.alwaysAuthenticate },
                                                                    set: accounts.setAlwaysAuthenticate))
                        .accessibilityIdentifier("settings.alwaysAuthenticate")
                        .id("server-password")
                }
                NavigationLink {
                    profilePINSettings
                } label: {
                    Label("Profile PIN", systemImage: "lock")
                }
                if let gamesClient, let gamesAvailability, gamesAvailability.identity == gamesClient.identity {
                    MoonbaseGamesLink(client: gamesClient, libraries: gamesAvailability.libraries)
                }
                if let achievementScope, achievementScope.allows(in: accounts), let achievementConfiguration,
                   let achievementState, achievementState.revision == achievementScope.revision {
                    let client = AchievementsClient(server: MediaServer(session: account))
                    NavigationLink {
                        AchievementsView(client: client, configuration: achievementConfiguration, profileScope: achievementScope,
                                         questState: achievementState.quests, shopState: achievementState.shop,
                                         friendsState: achievementState.friends)
                            .id(achievementScope.revision)
                    } label: {
                        Label("Achievements", systemImage: "trophy")
                    }
                    .accessibilityIdentifier("settings.achievements")
                    if achievementConfiguration.showsFriends,
                       AchievementFriendsShortcuts(data: friendsShortcutData).showsShortcut(for: account.accountID) {
                        NavigationLink {
                            AchievementFriendsView(client: client, configuration: achievementConfiguration,
                                                   profileScope: achievementScope, state: achievementState.friends)
                                .id(achievementScope.revision)
                        } label: {
                            Label("Friends", systemImage: "person.2")
                        }
                        .accessibilityIdentifier("settings.friends")
                    }
                }
                if account.kind == .plex, account.plexHome != nil {
                    NavigationLink {
                        moonbaseAddressSettings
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
    }

    @ViewBuilder private var serverSettings: some View {
        if currentAdministration != nil {
            Section("Server") {
                NavigationLink {
                    administrationSettings
                } label: {
                    Label("Server Administration", systemImage: "server.rack")
                }
            }
        }
    }

    @ViewBuilder private var familySettings: some View {
        if accounts.active != nil || demo {
            Section("Family") {
                Button("Kids Mode", systemImage: "person.2.fill") { showKidsModeSetup = true }
                    .accessibilityIdentifier("settings.kids.enable")
            }
        }
    }

    @ViewBuilder private var calendarSection: some View {
        if let context = calendarContext, calendarEntitlement?.context == context {
            Section("Calendar") {
                NavigationLink {
                    calendarSettings
                } label: {
                    Label("Calendar Settings", systemImage: "calendar")
                }
                .accessibilityIdentifier("settings.release-calendar")
            }
        }
    }

    private var detailSectionsViewer: JellyfinDetailSections.Viewer? {
        guard !demo else { return nil }
        return .init(accounts: accounts, session: accounts.active, restricted: kidsModePolicy.enabled)
    }

    @ViewBuilder private var appearanceSettings: some View {
        Section("Appearance") {
            if let account = accounts.active, account.kind != .plex {
                Picker("Personal Rating Style", selection: ratingStyle(accountID: account.accountID)) {
                    ForEach(PersonalRatingPreferences.Style.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .accessibilityIdentifier("settings.personalRatingStyle")
                .id("personal-rating")
            }
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .id("appearance")
            NavigationLink {
                appThemeSettings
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
                mediaBarSettings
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
                homeRowsSettings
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
                detailStyleSettings
            } label: {
                LabeledContent {
                    detailStyle.wrappedValue.title
                } label: {
                    Text("Detail Style")
                }
                .accessibilityValue(detailStyle.wrappedValue.title)
            }
            .accessibilityIdentifier("settings.detailStyle")
            if let owner = detailSectionsViewer {
                NavigationLink {
                    JellyfinDetailSectionsSettings(owner: owner, isCurrent: { detailSectionsViewer == owner })
                } label: {
                    Label("Details Sections", systemImage: "square.grid.1x2")
                }
                .accessibilityIdentifier("settings.details-sections")
            }
            NavigationLink {
                ThemeStoreView()
            } label: {
                Label("Theme Store", systemImage: "paintpalette")
            }
            .accessibilityIdentifier("settings.themeStore")
            if previewScreensaver != nil {
                NavigationLink {
                    screensaverSettings
                } label: {
                    Label("Screensaver", systemImage: "rectangle.on.rectangle")
                }
                .accessibilityIdentifier("settings.screensaver")
            }
        }
    }

    private func subtitleDownloadLanguageSettings(for account: ServerSession) -> SubtitleDownloadLanguagesSettings {
        let revision = accounts.activeProfileRevision
        return SubtitleDownloadLanguagesSettings(saved: JellyfinSavedSubtitleSearchLanguages.selected(in: savedSubtitleSearchLanguages)) {
            guard !kidsModePolicy.enabled, accounts.active == account, accounts.activeProfileRevision == revision else { return false }
            savedSubtitleSearchLanguages = $0.joined(separator: ",")
            return true
        }
    }

    @ViewBuilder private func playerButtonsSettings(for viewer: ServerSession) -> some View {
        #if os(tvOS)
        tvPlayerButtonsSettings(for: viewer)
        #elseif os(iOS)
        let revision = accounts.activeProfileRevision
        let visibility: (IPhonePlayerButtonPreferences.Button) -> Binding<Bool> = { button in
            Binding(get: {
                IPhonePlayerButtonPreferences(data: iPhonePlayerButtonsData).isShown(button, for: viewer.accountID)
            }, set: { shown in
                guard accounts.active == viewer, accounts.activeProfileRevision == revision,
                      searchScope.permits(.playerButtons) else { return }
                var preferences = IPhonePlayerButtonPreferences(data: iPhonePlayerButtonsData)
                preferences.setShown(shown, for: button, accountID: viewer.accountID)
                iPhonePlayerButtonsData = preferences.data
            })
        }
        List {
            Toggle("Playback Speed", isOn: visibility(.speed))
                .accessibilityIdentifier("settings.playback.playerButtons.speed")
            Toggle("Playback Information", isOn: visibility(.info))
                .accessibilityIdentifier("settings.playback.playerButtons.info")
            Toggle("Quality", isOn: visibility(.quality))
                .accessibilityIdentifier("settings.playback.playerButtons.quality")
        }
        .navigationTitle("Player Buttons")
        #endif
    }

    #if os(tvOS)
    private func tvPlayerButtonsSettings(for viewer: ServerSession) -> some View {
        let revision = accounts.activeProfileRevision
        func visibility(for button: TVPlayerButtons) -> Binding<Bool> {
            Binding(get: {
                button.isShown(in: hiddenTVPlayerButtons)
            }, set: { show in
                guard accounts.active == viewer, accounts.activeProfileRevision == revision,
                      viewer.kind == .jellyfin, !kidsModePolicy.enabled else { return }
                hiddenTVPlayerButtons = button.settingShown(show, in: hiddenTVPlayerButtons)
            })
        }
        return List {
            Toggle("Playback Speed", isOn: visibility(for: .speed))
                .accessibilityIdentifier("settings.playback.playerButtons.speed")
            Toggle("Playback Information", isOn: visibility(for: .info))
                .accessibilityIdentifier("settings.playback.playerButtons.info")
            Toggle("Zoom Mode", isOn: visibility(for: .zoom))
                .accessibilityIdentifier("settings.playback.playerButtons.zoom")
            Toggle("Quality", isOn: visibility(for: .quality))
                .accessibilityIdentifier("settings.playback.playerButtons.quality")
            Toggle("Favorite", isOn: visibility(for: .favorite))
                .accessibilityIdentifier("settings.playback.playerButtons.favorite")
        }
        .navigationTitle("Player Buttons")
    }

    private func tvClickpadSeekingSettings(for viewer: ServerSession) -> some View {
        let revision = accounts.activeProfileRevision
        let choice = Binding(get: {
            clickpadSeekMode
        }, set: { mode in
            guard accounts.active == viewer, accounts.activeProfileRevision == revision,
                  viewer.kind == .jellyfin, !kidsModePolicy.enabled else { return }
            clickpadSeekMode = mode
        })
        return List {
            Section {
                Picker("Allow Clickpad Seeking", selection: choice) {
                    ForEach(TVClickpadSeekMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text("When Left, Right and touchpad swipes can seek. Otherwise the first one brings up the controls.")
            }
        }
        .navigationTitle("Allow Clickpad Seeking")
    }

    private func tvPlayerZoomPreference(for viewer: ServerSession) -> Binding<PlaybackVideoFit> {
        let revision = accounts.activeProfileRevision
        return Binding(get: {
            PlaybackVideoFitPreferences(data: videoFitData).mode(for: viewer.accountID)
        }, set: { mode in
            guard accounts.active?.accountID == viewer.accountID, accounts.activeProfileRevision == revision,
                  viewer.kind == .jellyfin, !kidsModePolicy.enabled else { return }
            var preferences = PlaybackVideoFitPreferences(data: videoFitData)
            preferences.set(mode, for: viewer.accountID)
            videoFitData = preferences.data
        })
    }

    private func tvPlayerZoomModeSettings(for viewer: ServerSession) -> some View {
        List {
            Picker("Player Zoom Mode", selection: tvPlayerZoomPreference(for: viewer)) {
                ForEach(PlaybackVideoFit.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .navigationTitle("Player Zoom Mode")
    }

    private var topShelfSettings: some View {
        Section("Apple TV Home Screen") { topShelfPicker }
    }

    private var topShelfPicker: some View {
        Picker("Top Shelf", selection: Binding(get: { topShelfMode }, set: { mode in
            guard mode != topShelfMode else { return }
            JellyfinTVTopShelfPublisher.shared.invalidate()
            topShelfMode = mode
        })) {
            Text("Latest Media").tag(JellyfinTVTopShelfMode.latestMedia)
            Text("App Banner").tag(JellyfinTVTopShelfMode.appBanner)
        }
        .accessibilityIdentifier("settings.tv.top-shelf")
    }
    #endif

    @ViewBuilder private var downloadsSettings: some View {
        #if os(iOS)
        Section("Downloads") {
            NavigationLink {
                downloadPreferences
            } label: {
                Label("Download Settings", systemImage: "arrow.down.circle")
            }
            .accessibilityIdentifier("settings.downloads")
        }
        #endif
    }

    #if os(iOS)
    private func pauseDescriptionPreference(for accountID: String) -> Binding<Bool> {
        let revision = accounts.activeProfileRevision
        return Binding {
            PlaybackPauseDescriptionPreferences(data: pauseDescriptionData).showsDescription(for: accountID)
        } set: { enabled in
            guard accounts.activeProfileRevision == revision, accounts.active?.kind == .jellyfin,
                  accounts.active?.accountID == accountID, !kidsModePolicy.enabled else { return }
            var preferences = PlaybackPauseDescriptionPreferences(data: pauseDescriptionData)
            preferences.set(enabled, for: accountID)
            pauseDescriptionData = preferences.data
        }
    }

    private func controlsLockPreference(for accountID: String) -> Binding<Bool> {
        let revision = accounts.activeProfileRevision
        return Binding {
            PlaybackControlsLockPreferences(data: controlsLockData).isEnabled(for: accountID)
        } set: { enabled in
            guard accounts.activeProfileRevision == revision, accounts.active?.kind == .jellyfin,
                  accounts.active?.accountID == accountID, !kidsModePolicy.enabled else { return }
            var preferences = PlaybackControlsLockPreferences(data: controlsLockData)
            preferences.set(enabled, for: accountID)
            controlsLockData = preferences.data
        }
    }

    private func brightnessSwipePreference(for accountID: String) -> Binding<Bool> {
        let revision = accounts.activeProfileRevision
        return Binding {
            IPhonePlaybackBrightnessPreferences(data: brightnessSwipeData).isEnabled(for: accountID)
        } set: { enabled in
            guard accounts.activeProfileRevision == revision, accounts.active?.kind == .jellyfin,
                  accounts.active?.accountID == accountID, !kidsModePolicy.enabled else { return }
            var preferences = IPhonePlaybackBrightnessPreferences(data: brightnessSwipeData)
            preferences.set(enabled, for: accountID)
            brightnessSwipeData = preferences.data
        }
    }

    private func videoTimelineSettings(for accountID: String) -> VideoPlaybackTimeSettingsView {
        let revision = accounts.activeProfileRevision
        let context = kidsModePolicy.enabled ? nil : accounts.featureMoonbaseContext(for: accounts.active)
        return VideoPlaybackTimeSettingsView(accountID: accountID, canEdit: {
            accounts.activeProfileRevision == revision && (accounts.active?.accountID ?? "demo") == accountID
        }, supportsJellyfinStoryboardPreviews: UIDevice.current.userInterfaceIdiom == .phone && accounts.active?.kind == .jellyfin,
           supportsPlexSeekPreview: accounts.active?.kind == .plex, moonbaseSync: context.map {
            VideoPlaybackTimeSyncView(accounts: accounts, context: $0, profileRevision: revision)
        })
    }
    #endif

    #if os(iOS)
    private func iPhoneSecondarySubtitleSettings(for account: ServerSession) -> IPhoneSecondarySubtitleSettings {
        let revision = accounts.activeProfileRevision
        return IPhoneSecondarySubtitleSettings(accountID: account.accountID) {
            !kidsModePolicy.enabled && !accounts.kidsMode.isEnabled
                && accounts.active == account && accounts.activeProfileRevision == revision
        }
    }
    #endif

    #if os(tvOS)
    private func tvSecondarySubtitleSettings(for account: ServerSession) -> TVSecondarySubtitleSettings {
        let revision = accounts.activeProfileRevision
        return TVSecondarySubtitleSettings(accountID: account.accountID) {
            accounts.activeProfileRevision == revision && accounts.active?.accountID == account.accountID
        }
    }

    private func tvTrickPlayPreferences(for account: ServerSession) -> Binding<VideoPlaybackTimeLayout> {
        let revision = accounts.activeProfileRevision
        return Binding(get: {
            VideoPlaybackTimePreferences(data: videoPlaybackTimeData).layout(for: account.accountID)
        }, set: { layout in
            guard accounts.activeProfileRevision == revision, accounts.active == account, !kidsModePolicy.enabled else { return }
            var preferences = VideoPlaybackTimePreferences(data: videoPlaybackTimeData)
            preferences.set(layout, for: account.accountID)
            videoPlaybackTimeData = preferences.data
        })
    }
    #endif

    @ViewBuilder private var playbackSettings: some View {
        Section("Playback") {
            if let watchParties, watchParties.available {
                NavigationLink {
                    watchPartiesSettings
                } label: {
                    Label("Watch Parties", systemImage: "person.2.badge.plus")
                }
            }
            if syncPlay != nil {
                NavigationLink {
                    syncPlaySettings
                } label: {
                    Label("SyncPlay", systemImage: "person.2.wave.2")
                }
                .accessibilityIdentifier("syncPlay.settings")
            }
            if demo || CinemaModePlan.supports(accounts.active?.kind) {
                Toggle("Cinema Mode", isOn: cinemaPreference(\.enabled))
                    .accessibilityIdentifier("settings.playback.cinema.enabled")
                    .id("cinema-mode")
                Toggle("Cinema Mode for episodes", isOn: cinemaPreference(\.episodes))
                    .accessibilityIdentifier("settings.playback.cinema.episodes")
                if cinemaMode.enabled || cinemaMode.episodes {
                    Toggle("Cinema Mode Skip Button", isOn: cinemaPreference(\.skipButton))
                        .accessibilityIdentifier("settings.playback.cinema.skip")
                }
            }
            Toggle("Resume from Last Position", isOn: $resume)
                .id("resume")
            #if os(iOS)
            if let profile = accounts.active, profile.kind == .jellyfin, !kidsModePolicy.enabled {
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle("OSD Lock Button", isOn: controlsLockPreference(for: profile.accountID))
                        .accessibilityHint("Show a lock button that blocks touch input until long-pressed")
                        .accessibilityIdentifier("settings.playback.controlsLock")
                    let brightnessSwipe = brightnessSwipePreference(for: profile.accountID)
                    Toggle("Brightness Swipes", isOn: brightnessSwipe)
                        .accessibilityHint("Swipe up or down on the left side of the video to adjust screen brightness.")
                        .accessibilityIdentifier("settings.playback.brightnessSwipe")
                    if brightnessSwipe.wrappedValue {
                        Picker("Brightness Indicator", selection: $brightnessIndicatorSide) {
                            Text("Swipe Side").tag(IPhoneBrightnessIndicatorSide.swipeSide)
                            Text("Opposite Side").tag(IPhoneBrightnessIndicatorSide.oppositeSide)
                        }
                        .accessibilityIdentifier("settings.playback.brightnessIndicator")
                    }
                }
                let choice = pauseDescriptionPreference(for: profile.accountID)
                Toggle("Show Description on Pause", isOn: choice)
                    .accessibilityIdentifier("settings.playback.pauseDescription")
                PlaybackPauseDescriptionPreview(showsDescription: choice.wrappedValue)
            }
            #endif
            Picker("Resume Rewind", selection: rewindPreference($resumeRewindData)) {
                ForEach(PlaybackRewindInterval.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.playback.resumeRewind")
            .id("resume-rewind")
            Picker("Unpause Rewind", selection: rewindPreference($unpauseRewindData)) {
                ForEach(PlaybackRewindInterval.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.playback.unpauseRewind")
            .id("unpause-rewind")
            Picker("Skip Back Length", selection: playbackSkips.$backward) {
                ForEach(PlaybackSkipInterval.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.playback.skipBack")
            .id("skip-back")
            Picker("Skip Forward Length", selection: playbackSkips.$forward) {
                ForEach(PlaybackSkipInterval.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.playback.skipForward")
            .id("skip-forward")
            if let account = accounts.active, searchScope.permits(.playerButtons) {
                NavigationLink {
                    playerButtonsSettings(for: account)
                } label: {
                    Label("Player Buttons", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("settings.playback.playerButtons.open")
            }
            #if os(tvOS)
            if let account = accounts.active, account.kind == .jellyfin {
                if searchScope.permits(.clickpadSeeking) {
                    NavigationLink {
                        tvClickpadSeekingSettings(for: account)
                    } label: {
                        LabeledContent {
                            Text(clickpadSeekMode.title)
                        } label: {
                            Label("Allow Clickpad Seeking", systemImage: "appletvremote.gen4")
                        }
                    }
                }
                if searchScope.permits(.playerZoomMode) {
                    NavigationLink {
                        tvPlayerZoomModeSettings(for: account)
                    } label: {
                        LabeledContent {
                            Text(tvPlayerZoomPreference(for: account).wrappedValue.title)
                        } label: {
                            Label("Player Zoom Mode", systemImage: "aspectratio")
                        }
                    }
                }
                let layout = tvTrickPlayPreferences(for: account)
                let mode = layout.wrappedValue.storyboard.mode
                NavigationLink {
                    TVTrickPlaySettings(layout: layout)
                } label: {
                    HStack {
                        Label("Trick Play", systemImage: "film")
                        Spacer()
                        Text(mode.title).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Trick Play")
                .accessibilityValue(Text(mode.title))
                .accessibilityIdentifier("settings.playback.trickPlay")
            }
            #endif
            #if os(iOS)
            if let accountID = accounts.active?.accountID ?? (demo ? "demo" : nil) {
                NavigationLink {
                    videoTimelineSettings(for: accountID)
                } label: {
                    Label("Video Timeline", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("settings.playback.videoTimeline")
                MusicPlaybackTimePicker(accounts: accounts, accountID: accountID)
                    .id("music-playback-time")
            }
            if let context = accounts.featureMoonbaseContext(for: accounts.active), !kidsModePolicy.enabled {
                NavigationLink {
                    MusicPlaybackTimeSyncView(accounts: accounts, context: context)
                } label: {
                    Label("Music Playback Time Sync", systemImage: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("settings.playback.musicTime.sync")
            }
            #endif
            NavigationLink {
                skipSegmentSettings
            } label: {
                Label("Skip Segments", systemImage: "forward.end")
            }
            .accessibilityIdentifier("settings.playback.skipSegments")
            Toggle("Open Trailers Externally", isOn: opensTrailersExternally)
                .accessibilityIdentifier("settings.externalTrailers")
            Toggle("Autoplay Next Episode", isOn: automationPreference(\.autoplay, edit: PlaybackAutomationEdit.autoplay))
                .accessibilityIdentifier("settings.autoplayNextEpisode")
                .id("autoplay")
            let nextUpDisplay = automationPreference(\.display, edit: PlaybackAutomationEdit.display)
            Picker("Next Up Display", selection: nextUpDisplay) {
                ForEach(PlaybackNextUpDisplay.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityValue(Text(nextUpDisplay.wrappedValue.title))
            .accessibilityIdentifier("settings.playback.nextUpDisplay")
            .id("next-up-display")
            if nextUpDisplay.wrappedValue != .disabled {
                if let kind = accounts.active?.kind, PlaybackUpcomingEpisodeLookup.supports(kind) {
                    Toggle("Next Air Date at End",
                           isOn: automationPreference(\.showsUpcomingEpisode, edit: PlaybackAutomationEdit.showUpcomingEpisode))
                        .accessibilityHint("Shows when the next episode airs if it’s still missing from your library.")
                        .accessibilityIdentifier("settings.playback.upcomingEpisodeAirDate")
                        .id("next-air-date")
                }
                let nextUpTimeout = automationPreference(\.timeout, edit: PlaybackAutomationEdit.timeout)
                Picker("Next Up Timeout", selection: nextUpTimeout) {
                    ForEach(PlaybackNextUpTimeout.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityValue(Text(nextUpTimeout.wrappedValue.title))
                .accessibilityIdentifier("settings.playback.nextUpTimeout")
                .id("next-up-timeout")
                if offersCreditsNextUp {
                    Toggle("Replace Skip Credits with Next Up", isOn: $replacesCreditsWithNextUp)
                        .accessibilityHint("Offers the next episode when the current episode reaches its credits.")
                        .accessibilityIdentifier("settings.playback.replaceCreditsWithNextUp")
                        .id("replace-credits-with-next-up")
                }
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
            if searchScope.permits(.subtitleDownloadLanguages), let account = accounts.active {
                NavigationLink {
                    subtitleDownloadLanguageSettings(for: account)
                } label: {
                    LabeledContent {
                        Text(JellyfinSavedSubtitleSearchLanguages.summary(
                            for: JellyfinSavedSubtitleSearchLanguages.selected(in: savedSubtitleSearchLanguages), locale: locale
                        ))
                    } label: {
                        Label("Subtitle Download Languages", systemImage: "captions.bubble.fill")
                    }
                }
                .accessibilityIdentifier("settings.playback.subtitleDownloadLanguages")
            }
            #if os(tvOS)
            if let account = accounts.active, account.kind == .jellyfin {
                NavigationLink {
                    tvSecondarySubtitleSettings(for: account)
                } label: {
                    Label("Secondary Subtitles", systemImage: "text.line.2.alt")
                }
                .accessibilityIdentifier("settings.playback.secondarySubtitles")
            }
            #elseif os(iOS)
            if searchScope.permits(.secondarySubtitles), let account = accounts.active {
                NavigationLink {
                    iPhoneSecondarySubtitleSettings(for: account)
                } label: {
                    Label("Secondary Subtitles", systemImage: "text.line.2.alt")
                }
                .accessibilityIdentifier("settings.playback.secondarySubtitles")
            }
            #endif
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
            .id("still-watching")
            if demo || accounts.active?.kind == .jellyfin {
                Toggle("Apply Jellyfin Edit Decision Lists", isOn: $applyEDL)
                    .id("edl")
            }
            Picker("Maximum Streaming Quality", selection: $maximumBitrate) {
                Text("Automatic").tag(0)
                Text("4 Mbps").tag(4_000_000)
                Text("8 Mbps").tag(8_000_000)
                Text("20 Mbps").tag(20_000_000)
                Text("40 Mbps").tag(40_000_000)
            }
            .id("streaming-quality")
        }
    }

    @ViewBuilder private var aboutSettings: some View {
        Section("About") {
            LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")
            Link("Moonfin on GitHub", destination: URL(string: "https://github.com/Moonfin-Client/Moonfin-Core")!)
        }
    }

    @ViewBuilder private var appThemeSettings: some View {
        List {
            NativeBuiltInThemeChoices(accessibilityPrefix: "settings.appTheme.option")
        }
        .navigationTitle("App Theme")
    }

    @ViewBuilder private var profilePINSettings: some View {
        if let account = accounts.active { AccountPINSettingsView(account: account, accounts: accounts) }
    }

    @ViewBuilder private var certificateSettings: some View {
        #if os(iOS)
        if let account = accounts.active, let origin = ServerClientCertificateOrigin(account.baseURL) {
            ServerClientCertificateView(origin: origin)
        }
        #endif
    }

    @ViewBuilder private var remoteControlSettings: some View {
        if let account = accounts.active, account.kind != .plex { RemoteControlView(accounts: accounts, session: account) }
    }

    @ViewBuilder private var moonbaseAddressSettings: some View {
        if let account = accounts.active, account.kind == .plex, account.plexHome != nil {
            PlexMoonbaseSettingsView(account: account, accounts: accounts)
        }
    }

    @ViewBuilder private var administrationSettings: some View {
        if let access = currentAdministration {
            ServerAdministrationView(session: access.account, isCurrent: { [accounts] in
                accounts.active == access.account && accounts.activeProfileRevision == access.revision && !accounts.kidsMode.isEnabled
            })
        }
    }

    @ViewBuilder private var calendarSettings: some View {
        if let context = calendarContext, let calendarEntitlement, calendarEntitlement.context == context {
            ReleaseCalendarSettingsView(accountID: context.session.accountID,
                                        seerrClient: SeerrClient(server: MediaServer(session: context.session), companion: context.companion),
                                        supportsReminders: calendarEntitlement.supportsReminders,
                                        calendarLibrarySession: context.session)
        }
    }

    @ViewBuilder private var screensaverSettings: some View {
        if let previewScreensaver {
            let viewer = accounts.active
            let revision = accounts.activeProfileRevision
            ScreensaverSettingsView(preview: previewScreensaver, server: viewer.map(MediaServer.init(session:))) {
                accounts.active == viewer && accounts.activeProfileRevision == revision
            }
        }
    }

    @ViewBuilder private var watchPartiesSettings: some View {
        if let watchParties, watchParties.available { MoonbaseWatchPartiesView(coordinator: watchParties) }
    }

    @ViewBuilder private var syncPlaySettings: some View {
        if let syncPlay { SyncPlayGroupsView(coordinator: syncPlay) }
    }

    @ViewBuilder private var downloadPreferences: some View {
        #if os(iOS)
        DownloadSettingsView()
        #endif
    }

    @ViewBuilder private var mediaBarSourcesSettings: some View {
        if let session = accounts.active, !kidsModePolicy.enabled {
            let saved = NativeMediaBarPreferences(data: mediaBarData).sourceSettings(for: session.accountID)
            NativeMediaBarSourceView(accounts: accounts, session: session, settings: saved ?? .init())
        }
    }

    @ViewBuilder private var mediaBarSettings: some View {
        List {
            NativeMediaBarChoices(selection: mediaBarMode, accessibilityPrefix: "settings.mediaBar.mode")
            if accounts.active != nil, !kidsModePolicy.enabled {
                Section {
                    NavigationLink("Media Bar Sources") {
                        mediaBarSourcesSettings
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
    }

    #if os(iOS)
    private var showsTabletAppearancePreviews: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && !demo && accounts.active?.kind == .jellyfin
    }
    #endif

    private var homeRowsChoices: NativeHomeRowsChoices {
        NativeHomeRowsChoices(selection: $homeRowsStyle, accessibilityPrefix: "settings.homeRows.style")
    }

    @ViewBuilder private var homeRowsSettings: some View {
        Group {
            #if os(iOS)
            if showsTabletAppearancePreviews {
                TabletAppearancePreviewLayout(selection: $homeRowsStyle, choices: homeRowsChoices) { style in
                    NativeHomeRowsPreview(style: style, identifier: "settings.homeRows.preview")
                }
            } else {
                homeRowsSettingsList
            }
            #else
            homeRowsSettingsList
            #endif
        }
        .navigationTitle("Home Rows")
    }

    private var homeRowsSettingsList: some View {
        #if os(tvOS)
        let supportsCardPresentation = true
        #else
        let supportsCardPresentation = isPhone
        #endif
        return List {
            homeRowsChoices
            if supportsCardPresentation, let owner = accounts.active, owner.kind == .jellyfin, !owner.token.isEmpty {
                let revision = accounts.activeProfileRevision
                Toggle("Hide Media Description", isOn: homeCardPresentation(\.hidesDescription, owner: owner, revision: revision))
                    .accessibilityIdentifier("settings.homeRows.hideDescription")
                Toggle("Hide Watch Progress", isOn: homeCardPresentation(\.hidesWatchProgress, owner: owner, revision: revision))
                    .accessibilityIdentifier("settings.homeRows.hideWatchProgress")
                Toggle("Hide Unwatched Count", isOn: homeCardPresentation(\.hidesUnwatchedCount, owner: owner, revision: revision))
                    .accessibilityIdentifier("settings.homeRows.hideUnwatchedCount")
            }
        }
    }

    private func homeCardPresentation(_ key: WritableKeyPath<HomeCardPresentation, Bool>,
                                      owner: ServerSession, revision: UUID) -> Binding<Bool> {
        Binding {
            guard accounts.activeProfileRevision == revision, accounts.active == owner else { return false }
            return HomeLayout(data: homeLayoutData).cardPresentation(accountID: owner.accountID)[keyPath: key]
        } set: { value in
            guard accounts.activeProfileRevision == revision, accounts.active == owner else { return }
            var layout = HomeLayout(data: homeLayoutData)
            var presentation = layout.cardPresentation(accountID: owner.accountID)
            presentation[keyPath: key] = value
            layout.setCardPresentation(presentation, accountID: owner.accountID)
            homeLayoutData = layout.data
        }
    }

    @ViewBuilder private var detailStyleSettings: some View {
        let choices = NativeDetailStyleChoices(selection: detailStyle, accessibilityPrefix: "settings.detailStyle.style")
        Group {
            #if os(iOS)
            if showsTabletAppearancePreviews {
                TabletAppearancePreviewLayout(selection: detailStyle, choices: choices) { style in
                    NativeDetailStylePreview(style: style, identifier: "settings.detailStyle.preview")
                }
            } else {
                List { choices }
            }
            #else
            List { choices }
            #endif
        }
        .navigationTitle("Detail Style")
    }

    @ViewBuilder private var skipSegmentSettings: some View {
        Form {
            PlaybackMarkerPreferencePickers(kinds: playbackMarkerKinds, identifierPrefix: "playback.marker-settings")
            let showsNextUp = automationPreference(\.display, edit: PlaybackAutomationEdit.display).wrappedValue != .disabled
            #if os(iOS)
            let offersCountdown = isPhone && (promptsForSegment || showsNextUp)
            #else
            let offersCountdown = promptsForSegment || showsNextUp
            #endif
            if accounts.active?.kind == .jellyfin && offersCountdown {
                NavigationLink {
                    MarkerCountdownSettings(selection: $markerCountdownStyle)
                } label: {
                    HStack {
                        Text("Media Segment Countdown")
                        Spacer()
                        Text(markerCountdownStyle.title).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Media Segment Countdown")
                .accessibilityValue(Text(markerCountdownStyle.title))
                .accessibilityIdentifier("playback.marker-settings.countdown")
            }
            if offersSkipAutoHide {
                NavigationLink {
                    MarkerAutoHideSettings(selection: $markerAutoHide)
                } label: {
                    HStack {
                        Text("Auto Hide Skip Button")
                        Spacer()
                        Text(markerAutoHide.title).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Auto Hide Skip Button")
                .accessibilityValue(Text(markerAutoHide.title))
                .accessibilityHint(playbackMarkerKinds.count > 2
                                   ? Text("Automatically dismiss the skip button after a few seconds.")
                                   : Text("Automatically dismiss the skip intro and outro button after a few seconds."))
                .accessibilityIdentifier("playback.marker-settings.autoHide")
            }
        }
        .navigationTitle("Skip Segments")
    }
}

private struct MarkerCountdownSettings: View {
    @Binding var selection: PlaybackMarkerCountdownStyle
    #if os(tvOS)
    @FocusState private var focusedStyle: PlaybackMarkerCountdownStyle?
    #endif

    var body: some View {
        Form {
            ForEach(PlaybackMarkerCountdownStyle.allCases) { style in
                Button {
                    selection = style
                } label: {
                    HStack {
                        Text(style.title)
                        Spacer()
                        if style == selection {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(style == selection ? .isSelected : [])
                .accessibilityIdentifier("playback.marker-settings.countdown.\(style.rawValue)")
                #if os(tvOS)
                .focused($focusedStyle, equals: style)
                #endif
            }
        }
        #if os(tvOS)
        .defaultFocus($focusedStyle, selection)
        #endif
        .navigationTitle("Media Segment Countdown")
    }
}

private struct MarkerAutoHideSettings: View {
    @Binding var selection: PlaybackMarkerAutoHide
    #if os(tvOS)
    @FocusState private var focusedChoice: PlaybackMarkerAutoHide?
    #endif

    var body: some View {
        Form {
            ForEach(PlaybackMarkerAutoHide.allCases) { choice in
                Button {
                    selection = choice
                } label: {
                    HStack {
                        Text(choice.title)
                        Spacer()
                        if choice == selection {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(choice == selection ? .isSelected : [])
                .accessibilityIdentifier("playback.marker-settings.autoHide.\(choice.rawValue)")
                #if os(tvOS)
                .focused($focusedChoice, equals: choice)
                #endif
            }
        }
        #if os(tvOS)
        .defaultFocus($focusedChoice, selection)
        #endif
        .navigationTitle("Auto Hide Skip Button")
    }
}

#if os(tvOS)
private struct TVTrickPlaySettings: View {
    @Binding var layout: VideoPlaybackTimeLayout
    @FocusState private var focusedMode: VideoTimelineStoryboardMode?

    var body: some View {
        let selection = layout.storyboard.mode
        Form {
            ForEach(VideoTimelineStoryboardMode.allCases) { mode in
                Button {
                    layout.storyboard.mode = mode
                } label: {
                    HStack {
                        Text(mode.title)
                        Spacer()
                        if mode == selection {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(mode == selection ? .isSelected : [])
                .accessibilityIdentifier("settings.playback.trickPlay.\(mode.rawValue)")
                .focused($focusedMode, equals: mode)
            }
            if selection.showsCompactOptions {
                percentageSetting("Preview Size", selection: $layout.storyboard.sizePercent,
                                  range: VideoTimelineStoryboardPreferences.sizeRange,
                                  identifier: "settings.playback.trickPlay.size")
                percentageSetting("Distance From Seekbar", selection: $layout.storyboard.distancePercent,
                                  range: VideoTimelineStoryboardPreferences.distanceRange,
                                  identifier: "settings.playback.trickPlay.distance")
                Toggle("Follow Scrub Position", isOn: $layout.storyboard.followsPosition)
                    .accessibilityIdentifier("settings.playback.trickPlay.followsPosition")
            }
            if selection.showsPreview {
                Toggle("Pause While Scrubbing", isOn: $layout.pauseWhileScrubbing)
                    .accessibilityIdentifier("settings.playback.trickPlay.pauseWhileScrubbing")
            }
        }
        .defaultFocus($focusedMode, selection)
        .navigationTitle("Trick Play")
    }

    private func percentageSetting(_ title: LocalizedStringResource, selection: Binding<Int>,
                                   range: ClosedRange<Int>, identifier: String) -> some View {
        let percentage = Text(Double(selection.wrappedValue) / 100, format: .percent)
        return NavigationLink {
            TVTrickPlayPercentageSettings(title: title, range: range, identifier: identifier, selection: selection)
        } label: {
            LabeledContent {
                percentage
            } label: {
                Text(title)
            }
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(percentage)
        .accessibilityIdentifier(identifier)
    }
}

private struct TVTrickPlayPercentageSettings: View {
    let title: LocalizedStringResource
    let range: ClosedRange<Int>
    let identifier: String
    @Binding var selection: Int
    @FocusState private var focusedValue: Int?

    private var choices: [Int] {
        let standard = stride(from: range.lowerBound, through: range.upperBound, by: 5)
        return Set(standard).union([selection]).sorted()
    }

    var body: some View {
        Form {
            ForEach(choices, id: \.self) { value in
                Button {
                    selection = value
                } label: {
                    HStack {
                        Text(Double(value) / 100, format: .percent)
                        Spacer()
                        if value == selection {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(value == selection ? .isSelected : [])
                .accessibilityIdentifier("\(identifier).\(value)")
                .focused($focusedValue, equals: value)
            }
        }
        .defaultFocus($focusedValue, selection)
        .navigationTitle(Text(title))
    }
}

private struct TVSkipBackLengthSettings: View {
    @Binding var selection: PlaybackSkipInterval
    @FocusState private var focusedInterval: PlaybackSkipInterval?

    var body: some View {
        Form {
            ForEach(PlaybackSkipInterval.allCases) { interval in
                Button {
                    selection = interval
                } label: {
                    HStack {
                        Text(interval.title)
                        Spacer()
                        if interval == selection {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(interval == selection ? .isSelected : [])
                .accessibilityIdentifier("settings.playback.skipBack.\(interval.id)")
                .focused($focusedInterval, equals: interval)
            }
        }
        .defaultFocus($focusedInterval, selection)
        .navigationTitle("Skip Back Length")
    }
}
#endif

#if os(iOS)
private enum TabletSettingsCategory: String, CaseIterable, Identifiable {
    case all, account, general, appearance, playback, downloads, about

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All Settings"
        case .account: "Account"
        case .general: "General"
        case .appearance: "Appearance"
        case .playback: "Playback"
        case .downloads: "Downloads"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .all: "gearshape"
        case .account: "person.crop.circle"
        case .general: "slider.horizontal.3"
        case .appearance: "swatchpalette"
        case .playback: "play.circle"
        case .downloads: "arrow.down.circle"
        case .about: "info.circle"
        }
    }
}

private struct TabletAppearancePreviewLayout<Selection, Choices: View, Preview: View>: View {
    @Binding var selection: Selection
    let choices: Choices
    let preview: (Selection) -> Preview
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 20
            let minimumChoicesWidth: CGFloat = 320
            let minimumPreviewWidth: CGFloat = 320
            let width = geometry.size.width
            let availableWidth = width - spacing - 2 * CatalogLayout.inset
            if !dynamicTypeSize.isAccessibilitySize, width >= geometry.size.height,
               availableWidth >= minimumChoicesWidth + minimumPreviewWidth {
                HStack(alignment: .top, spacing: spacing) {
                    List { choices }
                        .listStyle(.insetGrouped)
                    ScrollView {
                        preview(selection).padding(.vertical, 12)
                    }
                    .frame(width: min(420, max(minimumPreviewWidth, availableWidth * 0.45)))
                }
                .padding(.horizontal, CatalogLayout.inset)
            } else {
                List {
                    Section {
                        preview(selection)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    Section { choices }
                }
                .listStyle(.insetGrouped)
            }
        }
    }
}
#endif

private struct SettingsSearchResults: View {
    let terms: String
    let scope: SettingsSearchIndex.Scope
    let locale: Locale
    let open: (SettingsSearchIndex.Selection) -> Void

    var body: some View {
        let results = SettingsSearchIndex.results(matching: terms, scope: scope, locale: locale)
        if results.isEmpty {
            ContentUnavailableView("No Settings Found", systemImage: "magnifyingglass")
        } else {
            ForEach(results) { entry in
                Button {
                    open(.init(result: entry, profileRevision: scope.profileRevision))
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(entry.title)
                            let breadcrumb = entry.breadcrumb(locale: locale)
                            if !breadcrumb.isEmpty { Text(breadcrumb).font(.caption).foregroundStyle(.secondary) }
                        }
                    } icon: {
                        Image(systemName: entry.route.symbol)
                    }
                }
                .accessibilityIdentifier("settings.search.result.\(entry.id)")
            }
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
