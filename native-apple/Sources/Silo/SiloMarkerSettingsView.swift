import SwiftUI

struct SiloMarkerSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SiloMarkerPreferences.storageKey) private var raw = SiloMarkerPreferences.defaultValue
    @AppStorage(SiloCreditSkip.replaceWithNextUpKey) private var replaceCreditsWithNextUp = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Skip Segments") {
                    ForEach(SiloMarkerKind.allCases) { kind in
                        Picker(kind.name, selection: action(for: kind)) {
                            ForEach(SiloMarkerAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }
                        .accessibilityIdentifier("silo.marker-settings.\(kind.rawValue)")
                    }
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

    private func action(for kind: SiloMarkerKind) -> Binding<SiloMarkerAction> {
        Binding {
            SiloMarkerPreferences(raw: raw)[kind]
        } set: { value in
            var preferences = SiloMarkerPreferences(raw: raw)
            preferences[kind] = value
            raw = preferences.rawValue
        }
    }
}
