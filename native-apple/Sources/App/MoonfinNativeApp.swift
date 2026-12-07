import SwiftUI

@main
struct MoonfinNativeApp: App {
    @State private var accounts: Accounts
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
        .task {
            #if os(iOS)
            if !demo { SeerrSystemNotifications.shared.bind(to: accounts) }
            #endif
            await accounts.restoreStartupAccount()
        }
        .onChange(of: accounts.active?.accountID, initial: true) { _, id in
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
