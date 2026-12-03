import SwiftUI

struct ScreensaverPreferences: DynamicProperty {
    @AppStorage("screensaver.enabled") var enabled = ScreensaverConfiguration().enabled
    @AppStorage("screensaver.delay") var delay = ScreensaverDelay.five
    @AppStorage("screensaver.backdrop") var backdrop = ScreensaverBackdrop.library
    @AppStorage("screensaver.component") var component = ScreensaverComponent.logo
    @AppStorage("screensaver.movement") var movement = ScreensaverMovement.moderate
    @AppStorage("screensaver.size") var size = ScreensaverSize.medium
    @AppStorage("screensaver.position") var position = ScreensaverPosition.bottomRight
    @AppStorage("screensaver.artwork") var artwork = ScreensaverArtwork.moviesAndShows
    @AppStorage("screensaver.dimming") var dimming = 30

    var configuration: ScreensaverConfiguration {
        ScreensaverConfiguration(enabled: enabled, delay: delay, backdrop: backdrop, component: component,
                                  movement: movement, size: size, position: position, artwork: artwork, dimming: dimming)
    }
}

struct ScreensaverSettingsView: View {
    let preview: () -> Void
    private var preferences = ScreensaverPreferences()

    var body: some View {
        Form {
            Section {
                Button("Preview Screensaver", systemImage: "play.rectangle") { preview() }
                    .accessibilityIdentifier("screensaver.preview")
                Toggle("Start Automatically", isOn: preferences.$enabled)
                    .accessibilityIdentifier("screensaver.enabled")
                if preferences.enabled {
                    Picker("Idle Delay", selection: preferences.$delay) {
                        ForEach(ScreensaverDelay.allCases) { delay in
                            Text(Duration.seconds(delay.seconds).formatted(.units(allowed: [.minutes]))).tag(delay)
                        }
                    }
                    .accessibilityIdentifier("screensaver.delay")
                }
            }
            Section("Appearance") {
                Picker("Backdrop", selection: preferences.$backdrop) {
                    ForEach(ScreensaverBackdrop.allCases) { Text($0.rawValue).tag($0) }
                }
                if preferences.backdrop == .library {
                    Picker("Library Artwork", selection: preferences.$artwork) {
                        ForEach(ScreensaverArtwork.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Picker("Backdrop Dimming", selection: preferences.$dimming) {
                    ForEach(Array(stride(from: 0, through: 90, by: 10)), id: \.self) { dimming in
                        Text(dimming == 0 ? "Off" : (Double(dimming) / 100).formatted(.percent)).tag(dimming)
                    }
                }
                Picker("Component", selection: preferences.$component) {
                    ForEach(ScreensaverComponent.allCases) { Text($0.rawValue).tag($0) }
                }
                if preferences.component != .none {
                    Picker("Movement", selection: preferences.$movement) {
                        ForEach(ScreensaverMovement.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Position", selection: preferences.$position) {
                        ForEach(ScreensaverPosition.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Size", selection: preferences.$size) {
                        ForEach(ScreensaverSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
        .navigationTitle("Screensaver")
    }
}
