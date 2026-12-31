import SwiftUI

#if os(iOS) || os(tvOS)
struct JellyfinTitleLink: Equatable {
    enum Action: String { case display = "item", play }

    let action: Action
    let itemID: String
    let server: URL?
    let viewerID: String?

    init?(_ url: URL) {
        guard url.absoluteString.utf8.count <= 1024,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "moonfin",
              let host = components.host?.lowercased(), let action = Action(rawValue: host),
              components.percentEncodedPath.isEmpty, components.fragment == nil,
              components.user == nil, components.password == nil, components.port == nil,
              let query = components.queryItems else { return nil }
        var values: [String: String] = [:]
        for field in query {
            guard ["id", "serverId", "userId"].contains(field.name), values[field.name] == nil,
                  let value = field.value, !value.isEmpty else { return nil }
            values[field.name] = value
        }
        guard let id = values["id"].flatMap(Self.identifier) else { return nil }
        if action == .play, values["serverId"] == nil || values["userId"] == nil { return nil }
        self.action = action
        itemID = id
        if let address = values["serverId"] {
            guard address == address.trimmingCharacters(in: .whitespacesAndNewlines),
                  address.contains("://"), let url = try? ServerAddress.parse(address) else { return nil }
            server = url
        } else {
            server = nil
        }
        if let viewer = values["userId"] {
            guard let id = Self.identifier(viewer) else { return nil }
            viewerID = id
        } else {
            viewerID = nil
        }
    }

    static func identifier(_ raw: String) -> String? {
        if raw.utf8.count == 32, raw.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) {
            return raw.lowercased()
        }
        return UUID(uuidString: raw)?.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    func permits(_ session: ServerSession) -> Bool {
        guard session.kind == .jellyfin, !session.token.isEmpty, !session.userID.isEmpty,
              viewerID == nil || Self.identifier(session.userID) == viewerID else { return false }
        guard let server else { return true }
        guard let savedURL = try? ServerAddress.parse(session.baseURL.absoluteString) else { return false }
        return PlaybackHTTP.sameOrigin(server, savedURL)
            && URLComponents(url: server, resolvingAgainstBaseURL: false)?.percentEncodedPath
                == URLComponents(url: savedURL, resolvingAgainstBaseURL: false)?.percentEncodedPath
    }

    #if os(iOS)
    static func canDisplayOnIPhone(_ item: MediaItem) -> Bool {
        ["Movie", "Series", "Episode"].contains(item.type) && !item.isTrailer
            && item.isVirtualItem != true && item.isMissing != true && item.isPlaceholder != true
    }
    #endif

    func resolve(on session: ServerSession) async throws -> MediaItem {
        guard permits(session) else { throw MediaServerError.invalidURL }
        var request = try MediaServer(session: session).request(for: .detail(itemID))
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else {
            throw MediaServerError.invalidURL
        }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                  limit: 4 * 1024 * 1024, oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            bytes.task.cancel()
        }
        let item = try JSONDecoder().decode(MediaItem.self, from: data)
        guard Self.identifier(item.id) == itemID else { throw MediaServerError.invalidResponse }
        return item
    }
}

#if os(tvOS)
typealias JellyfinTVTitleLink = JellyfinTitleLink
#endif

struct JellyfinTitleDelivery: Equatable, Identifiable {
    let id = UUID()
    let link: JellyfinTitleLink
    let profileRevision: UUID?
}

extension EnvironmentValues {
    @Entry var jellyfinTitleDelivery: Binding<JellyfinTitleDelivery?> = .constant(nil)
}
#endif

@main
struct MoonfinNativeApp: App {
    @State private var accounts: Accounts
    #if os(tvOS)
    @State private var tvIdleTimer = TVIdleTimerController()
    #endif
    #if os(iOS)
    @UIApplicationDelegateAdaptor(MoonfinDownloadAppDelegate.self) private var downloadDelegate
    @State private var downloads: DownloadLibrary
    #endif
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage(NativeBuiltInTheme.storageKey) private var builtInTheme = NativeBuiltInTheme.moonfin
    @AppStorage(ThemeStoreLibrary.storageKey) private var themeData = Data()
    private let demo: Bool
    private let fresh: Bool

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        demo = arguments.contains("--demo")
        fresh = arguments.contains("--fresh")
        _accounts = State(initialValue: Accounts(demo: demo))
        #if os(tvOS)
        JellyfinTVTopShelfPublisher.shared.invalidate()
        #endif
        #if os(iOS)
        _downloads = State(initialValue: demo ? DownloadLibrary(demo: true) : .production)
        #endif
    }

    var body: some Scene {
        let theme = ThemeStoreLibrary(data: themeData).active
        WindowGroup {
            MoonfinRootView(accounts: accounts, demo: demo, fresh: fresh)
                .environment(accounts)
                #if os(tvOS)
                .environment(tvIdleTimer)
                #endif
                .preferredColorScheme(theme.map { $0.usesDarkAppearance ? .dark : .light } ?? appearance.colorScheme)
                .modifier(NativeThemeStyle(builtInTheme: builtInTheme, communityTheme: theme))
                #if os(iOS)
                .environment(downloads)
                #endif
        }
    }
}

private struct MoonfinRootView: View {
    let accounts: Accounts
    let demo: Bool
    let fresh: Bool
    @AppStorage("finishedWelcome") private var finishedWelcome = false
    @AppStorage(NativeDetailStylePreferences.storageKey) private var detailStyleData = Data()
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @State private var finishedDemoWelcome = false
    #if os(iOS) || os(tvOS)
    @State private var jellyfinTitleDelivery: JellyfinTitleDelivery?
    #endif

    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DownloadLibrary.self) private var downloads
    @AppStorage(AutoDownloadBackgroundRefresh.enabledKey) private var backgroundDownloadEnabled = false
    @AppStorage(AutoDownloadPreferences.enabledKey) private var followEnabled = true
    @AppStorage(DownloadTransportPreferencesByAccount.storageKey) private var accountDownloadTransportData = Data()
    @AppStorage(OfflineDownloadQuality.smartDefaultKey) private var smartDefaultQuality = OfflineDownloadQuality.original.rawValue
    @State private var hasEnteredForeground = false
    @State private var pendingStartupTitle: JellyfinTitleLink?
    @State private var restoredStartupTitle: (item: MediaItem, revision: UUID)?

    private var recoveredDownloadNoticeOwner: String? {
        guard !demo, hasEnteredForeground, !accounts.isRestoring, !accounts.kidsMode.isEnabled else { return nil }
        return accounts.active?.accountID
    }

    private struct BackgroundDownloadContext: Equatable {
        let canConfigure: Bool
        let candidate: ServerSession?
        let pinPolicyRevision: Int
    }

    private var backgroundDownloadContext: BackgroundDownloadContext {
        let candidate = accounts.active.flatMap { session in
            let eligibleStartup = accounts.startupBehavior == .lastUsed || accounts.usesActiveProfileAtStartup
            let scopedOwner = DownloadTransportPreferencesByAccount.supports(session.accountID) ? session.accountID : nil
            let legacy = DownloadTransportPreferences(quality: .smartDefault(smartDefaultQuality),
                                                     wifiOnly: false, storageLimitMB: 0)
            let policy = DownloadTransportPreferencesByAccount(data: accountDownloadTransportData)
                .effective(for: scopedOwner, legacy: legacy)
            let hasWork = downloads.hasBackgroundAutomaticDownloadWork(
                for: session.accountID, followEnabled: followEnabled, smartQuality: policy.quality
            )
            return backgroundDownloadEnabled && eligibleStartup && hasWork
                && !accounts.alwaysAuthenticate && !accounts.kidsMode.isEnabled ? session : nil
        }
        return BackgroundDownloadContext(canConfigure: !demo && scenePhase == .active && !accounts.isRestoring,
                                       candidate: candidate, pinPolicyRevision: accounts.profilePINPolicyRevision)
    }

    private func configureBackgroundDownload(_ context: BackgroundDownloadContext) {
        guard context.canConfigure, UIApplication.shared.isProtectedDataAvailable else { return }
        let owner = context.candidate.flatMap { candidate -> String? in
            guard AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: .standard) == candidate.accountID,
                  AutoDownloadBackgroundRefresh.permitsLocalProfile(candidate) else { return nil }
            return candidate.accountID
        }
        AutoDownloadBackgroundRefresh.shared.configure(authorizedAccountID: owner)
    }
    #endif

    private var openingProfile: Bool {
        #if os(iOS)
        accounts.isRestoring || pendingStartupTitle != nil
        #else
        accounts.isRestoring
        #endif
    }

    private var initialRestoredJellyfinTitle: MediaItem? {
        #if os(iOS)
        guard let restoredStartupTitle, restoredStartupTitle.revision == accounts.activeProfileRevision,
              !accounts.kidsMode.isEnabled else { return nil }
        return restoredStartupTitle.item
        #else
        nil
        #endif
    }

    private var canRestoreStartupAccount: Bool {
        #if os(iOS)
        hasEnteredForeground
        #else
        true
        #endif
    }

    var body: some View {
        Group {
            if demo {
                if fresh && !finishedDemoWelcome {
                    WelcomeView(detailAccountID: NativeDetailStylePreferences.demoAccountID,
                                skip: finishDemoWelcome, proceed: finishDemoWelcome)
                } else {
                    MoonfinLibraryShell(accounts: accounts, session: nil, demo: true)
                }
            } else if openingProfile {
                ProgressView("Opening Profile…")
            } else if let session = accounts.active {
                MoonfinLibraryShell(accounts: accounts, session: session, demo: false,
                                    initialRestoredJellyfinTitle: initialRestoredJellyfinTitle)
                    .id(session.accountID)
            } else if accounts.kidsMode.isEnabled {
                KidsModeLockedProfileView(accounts: accounts)
            } else if let destination = accounts.siloStartup {
                NavigationStack {
                    SiloConnectionView(address: "", accounts: accounts, saved: destination.account,
                                       store: accounts.siloStore, startup: destination, onExit: accounts.dismissSiloStartup)
                }
                .id(destination.reference.id)
            } else if finishedWelcome || !accounts.saved.isEmpty {
                NavigationStack { SignInView(accounts: accounts) }
            } else {
                WelcomeView(skip: nil) { finishedWelcome = true }
            }
        }
        #if os(iOS)
        .modifier(AchievementForegroundMessagesHost(accounts: accounts, demo: demo))
        #endif
        .task(id: canRestoreStartupAccount) {
            guard canRestoreStartupAccount else { return }
            #if os(iOS)
            if !demo {
                SeerrSystemNotifications.shared.bind(to: accounts)
                DownloadActivity.shared.bind(to: accounts)
                DownloadTerminalNotices.shared.bind(to: accounts)
            }
            #endif
            await accounts.restoreStartupAccount()
        }
        #if os(iOS)
        .task(id: accounts.isRestoring ? nil : pendingStartupTitle) {
            await resolveRestoredStartupTitle()
        }
        .task(id: recoveredDownloadNoticeOwner) {
            guard let owner = recoveredDownloadNoticeOwner else { return }
            await downloads.deliverRecoveredDownloadNotices(for: owner)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { hasEnteredForeground = true }
            if phase == .background, hasEnteredForeground, !demo {
                AutoDownloadBackgroundRefresh.shared.rescheduleWhenBackgrounded()
            }
        }
        .onChange(of: backgroundDownloadContext, initial: true) { _, context in
            configureBackgroundDownload(context)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            configureBackgroundDownload(backgroundDownloadContext)
        }
        #endif
        .onChange(of: accounts.active?.accountID, initial: true) { previous, id in
            #if os(iOS) || os(tvOS)
            if previous != nil && previous != id { jellyfinTitleDelivery = nil }
            #endif
            #if os(iOS)
            if !demo, let previous, previous != id {
                restoredStartupTitle = nil
                DownloadStorageAlerts.shared.closeProfile(previous)
                DownloadActivity.shared.closeProfile(previous)
                Task { await DownloadTerminalNotices.shared.closeProfile(previous) }
            }
            if !demo, let id, previous != id {
                Task { await DownloadTerminalNotices.shared.openProfile(id) }
            }
            #endif
            guard !demo, let id else { return }
            var preferences = NativeDetailStylePreferences(data: detailStyleData)
            if preferences.claimSetupChoice(for: id) { detailStyleData = preferences.data }
            var mediaBar = NativeMediaBarPreferences(data: mediaBarData)
            if mediaBar.claimSetupChoice(for: id) { mediaBarData = mediaBar.data }
        }
        .alert("Saved Accounts", isPresented: Binding(
            get: { accounts.error != nil },
            set: { if !$0 { accounts.error = nil } }
        )) {
            Button("OK", role: .cancel) { accounts.error = nil }
        } message: {
            Text(accounts.error ?? "")
        }
        #if os(iOS) || os(tvOS)
        .environment(\.jellyfinTitleDelivery, $jellyfinTitleDelivery)
        .onOpenURL { url in
            guard !demo, !accounts.kidsMode.isEnabled,
                  accounts.isRestoring || accounts.active?.kind == .jellyfin,
                  let link = JellyfinTitleLink(url) else { return }
            #if os(iOS)
            guard UIDevice.current.userInterfaceIdiom == .phone,
                  link.action == .display, link.server != nil else { return }
            pendingStartupTitle = nil
            guard let active = accounts.active else {
                guard link.viewerID != nil, let expected = accounts.jellyfinTitleStartupAccount,
                      link.permits(expected) else { return }
                pendingStartupTitle = link
                return
            }
            guard link.permits(active) else { return }
            #endif
            jellyfinTitleDelivery = .init(link: link, profileRevision: accounts.active.map { _ in accounts.activeProfileRevision })
        }
        .onChange(of: accounts.isRestoring) { _, restoring in
            if !restoring && accounts.active == nil { jellyfinTitleDelivery = nil }
        }
        #endif
    }

    #if os(iOS)
    private func resolveRestoredStartupTitle() async {
        guard !accounts.isRestoring, let link = pendingStartupTitle else { return }
        defer {
            if pendingStartupTitle == link { pendingStartupTitle = nil }
        }
        let revision = accounts.activeProfileRevision
        guard !demo, !accounts.kidsMode.isEnabled, !accounts.alwaysAuthenticate,
              let active = accounts.active, accounts.jellyfinTitleRestoredRevision == revision,
              let item = try? await link.resolve(on: active), JellyfinTitleLink.canDisplayOnIPhone(item),
              !Task.isCancelled, pendingStartupTitle == link, accounts.active == active,
              accounts.activeProfileRevision == revision, !accounts.kidsMode.isEnabled,
              !accounts.alwaysAuthenticate else { return }
        restoredStartupTitle = (item, revision)
    }
    #endif

    private func finishDemoWelcome() {
        finishedDemoWelcome = true
    }
}
