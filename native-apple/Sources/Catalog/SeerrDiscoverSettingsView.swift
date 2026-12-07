import SwiftUI

struct SeerrDiscoverSettingsView: View {
    struct Account {
        let client: SeerrClient
        let displayName: String?
        let isCurrent: @MainActor @Sendable () -> Bool
    }

    let accountID: String
    let account: Account
    var shelvesAccess: SeerrDiscoverShelfAccess? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingSignOut = false
    @State private var signingOut = false
    @State private var signOutError = false

    @Environment(\.seerrNotificationAccess) private var notifications
    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var preferenceData = Data()

    var body: some View {
        Form {
            if account.isCurrent() {
                Section("Seerr Account") {
                    if let name = account.displayName, !name.isEmpty {
                        LabeledContent("Signed In As", value: name)
                    }
                    Button("Sign Out of Seerr", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmingSignOut = true
                    }
                    .accessibilityIdentifier("seerr.account.signout")
                    .disabled(signingOut)
                    if signingOut { ProgressView() }
                    if signOutError { Text("Couldn’t sign out of Seerr.").foregroundStyle(.secondary) }
                }
            }
            if let shelvesAccess, shelvesAccess.isCurrent(account.isCurrent) {
                NavigationLink {
                    SeerrDiscoverShelvesEditor(access: shelvesAccess, accountIsCurrent: account.isCurrent)
                } label: {
                    Label("Discover Shelves", systemImage: "rectangle.stack")
                }
                .accessibilityIdentifier("seerr.discovery.shelves.settings")
            }
            Toggle("Hide Adult Content", systemImage: "eye.slash", isOn: Binding(
                get: { SeerrDiscoveryPreferences(data: preferenceData).hidesAdultContent(accountID: accountID) },
                set: { value in
                    var preferences = SeerrDiscoveryPreferences(data: preferenceData)
                    preferences.setHidesAdultContent(value, accountID: accountID)
                    preferenceData = preferences.data
                }
            ))
            .accessibilityIdentifier("seerr.discovery.hideAdult")
            if let notifications, notifications.client.server.session.accountID == accountID {
                NavigationLink {
                    SeerrNotificationSettingsView(access: notifications)
                } label: {
                    Label("Notification Settings", systemImage: "bell")
                }
                .accessibilityIdentifier("seerr.notifications.settings")
            }
        }
        .navigationTitle("Discover Settings")
        .confirmationDialog("Sign Out of Seerr?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await signOut() } }
                .accessibilityIdentifier("seerr.account.signout.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your media server account will stay signed in.")
        }
    }

    private func signOut() async {
        guard !signingOut, account.isCurrent() else { return }
        signingOut = true
        signOutError = false
        defer { signingOut = false }
        do {
            try await account.client.signOut(authorized: account.isCurrent)
            if account.isCurrent() { dismiss() }
        } catch where account.isCurrent() && !Task.isCancelled {
            signOutError = true
        } catch {}
    }
}
