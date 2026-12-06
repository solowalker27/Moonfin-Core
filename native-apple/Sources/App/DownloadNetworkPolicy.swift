#if os(iOS)
import Foundation
import SwiftUI

struct DownloadNetworkPolicy {
    static let wifiOnlyKey = "downloadWiFiOnly"

    enum WiFiAvailability: Equatable {
        case unknown
        case unavailable
        case available
    }

    let wifiOnly: Bool
    let availability: WiFiAvailability

    var rejection: String? {
        guard wifiOnly else { return nil }
        switch availability {
        case .unknown: return String(localized: "Checking Wi-Fi. Try again in a moment.")
        case .unavailable: return String(localized: "Connect to Wi-Fi to start this download.")
        case .available: return nil
        }
    }

    func applyingRestriction(to request: URLRequest) -> URLRequest {
        guard wifiOnly else { return request }
        var restricted = request
        restricted.allowsCellularAccess = false
        return restricted
    }
}

struct DownloadNetworkSettingsView: View {
    @AppStorage(DownloadNetworkPolicy.wifiOnlyKey) private var wifiOnly = false

    var body: some View {
        Form {
            Section("Network") {
                Toggle("Wi-Fi Only Downloads", isOn: $wifiOnly)
                    .accessibilityIdentifier("settings.downloads.wifiOnly")
            }
        }
        .navigationTitle("Download Settings")
    }
}
#endif
