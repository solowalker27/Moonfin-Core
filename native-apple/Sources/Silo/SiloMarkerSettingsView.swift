import SwiftUI

struct SiloMarkerSettingsView: View {
    @Binding var autoplay: Bool
    @Binding var waitForPlayNext: Bool
    let allowsNextUp: Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SiloCreditSkip.replaceWithNextUpKey) private var replaceCreditsWithNextUp = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Skip Segments") {
                    PlaybackMarkerPreferencePickers(kinds: PlaybackMarkerKind.allCases,
                                                    identifierPrefix: "silo.marker-settings")
                }
                Section {
                    Toggle("Autoplay Next Episode", isOn: $autoplay)
                        .accessibilityIdentifier("silo.playback.autoplayNextEpisode")
                    if allowsNextUp {
                        Toggle("Wait for Play Next", isOn: $waitForPlayNext)
                            .accessibilityIdentifier("silo.playback.waitForPlayNext")
                    }
                    Toggle("Show Next Up During Credits", isOn: $replaceCreditsWithNextUp)
                        .accessibilityIdentifier("silo.marker-settings.next-up")
                }
            }
            .navigationTitle("Playback Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
