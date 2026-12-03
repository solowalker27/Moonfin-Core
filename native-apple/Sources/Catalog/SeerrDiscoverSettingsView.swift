import SwiftUI

struct SeerrDiscoverSettingsView: View {
    let accountID: String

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
        }
        .navigationTitle("Discover Settings")
    }
}
