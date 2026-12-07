import SwiftUI

struct SiloMarkerSettingsView: View {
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
