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

struct DownloadSettingsView: View {
    @Environment(DownloadLibrary.self) private var downloads
    @AppStorage(DownloadNetworkPolicy.wifiOnlyKey) private var wifiOnly = false
    @AppStorage(DownloadStoragePolicy.limitMBKey) private var storageLimitMB = 0
    @AppStorage(DownloadQueuePolicy.preferenceKey) private var maximumConcurrent = DownloadQueuePolicy.defaultLimit

    private var concurrencySelection: Binding<Int> {
        Binding(get: { DownloadQueuePolicy.effectiveLimit(maximumConcurrent) }, set: { limit in
            maximumConcurrent = limit
            downloads.downloadConcurrencyChanged()
        })
    }

    var body: some View {
        Form {
            Section("Network") {
                Toggle("Wi-Fi Only Downloads", isOn: $wifiOnly)
                    .accessibilityIdentifier("settings.downloads.wifiOnly")
            }
            Section("Transfers") {
                Picker("Concurrent Downloads", selection: concurrencySelection) {
                    ForEach(DownloadQueuePolicy.options, id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.maximumConcurrent")
            }
            Section("Storage") {
                Picker("Storage Limit", selection: $storageLimitMB) {
                    ForEach(DownloadStoragePolicy.options(including: storageLimitMB), id: \.self) { amount in
                        Text(storageLimitTitle(amount)).tag(amount)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.storageLimit")
            }
        }
        .navigationTitle("Download Settings")
    }

    private func storageLimitTitle(_ amount: Int) -> String {
        guard amount > 0 else { return String(localized: "No Limit") }
        let capacity = (Double(amount) / 1_024).formatted(.number.precision(.fractionLength(0...3)))
        return String(localized: "\(capacity) GB")
    }
}
#endif
