import SwiftUI

struct PlaybackMarkerPreferencePickers: View {
    let kinds: [PlaybackMarkerKind]
    let identifierPrefix: String

    @AppStorage(PlaybackMarkerPreferences.storageKey) private var raw = PlaybackMarkerPreferences.defaultValue

    var body: some View {
        ForEach(kinds) { kind in
            let selection = action(for: kind)
            Picker(kind.name, selection: selection) {
                ForEach(PlaybackMarkerAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
            .accessibilityValue(Text(selection.wrappedValue.title))
            .accessibilityIdentifier("\(identifierPrefix).\(kind.rawValue)")
        }
    }

    private func action(for kind: PlaybackMarkerKind) -> Binding<PlaybackMarkerAction> {
        Binding {
            PlaybackMarkerPreferences(raw: raw)[kind]
        } set: { value in
            var preferences = PlaybackMarkerPreferences(raw: raw)
            preferences[kind] = value
            raw = preferences.rawValue
        }
    }
}
