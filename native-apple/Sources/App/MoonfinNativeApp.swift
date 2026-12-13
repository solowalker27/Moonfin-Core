import SwiftUI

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

    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DownloadLibrary.self) private var downloads
    @AppStorage(AutoDownloadBackgroundRefresh.enabledKey) private var backgroundDownloadEnabled = false
    @AppStorage(AutoDownloadPreferences.enabledKey) private var followEnabled = true
    @AppStorage(OfflineDownloadQuality.smartDefaultKey) private var smartDefaultQuality = OfflineDownloadQuality.original.rawValue
    @State private var hasEnteredForeground = false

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
            let hasWork = downloads.hasBackgroundAutomaticDownloadWork(
                for: session.accountID, followEnabled: followEnabled,
                smartQuality: OfflineDownloadQuality.smartDefault(smartDefaultQuality)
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
            } else if accounts.isRestoring {
                ProgressView("Opening Profile…")
            } else if let session = accounts.active {
                MoonfinLibraryShell(accounts: accounts, session: session, demo: false)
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
            #if os(iOS)
            if !demo, let previous, previous != id {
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
    }

    private func finishDemoWelcome() {
        finishedDemoWelcome = true
    }
}
