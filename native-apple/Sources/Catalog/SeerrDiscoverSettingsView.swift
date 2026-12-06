import SwiftUI

struct SeerrDiscoverSettingsView: View {
    let accountID: String

    @Environment(\.seerrNotificationAccess) private var notifications
    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var preferenceData = Data()

    var body: some View {
        Form {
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
    }
}
