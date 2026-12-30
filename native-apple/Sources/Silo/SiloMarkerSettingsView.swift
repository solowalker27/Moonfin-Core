import SwiftUI

struct SiloMarkerSettingsView: View {
    @Binding var autoplay: Bool
    @Binding var waitForPlayNext: Bool
    @Binding var nextUpCountdown: PlaybackNextUpTimeout?
    @Binding var nextUpDisplay: PlaybackNextUpDisplay
    @Binding var stillWatching: StillWatchingBehavior
    var videoTimelineScope: String?
    var canEditVideoTimeline: () -> Bool = { false }
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SiloCreditSkip.replaceWithNextUpKey) private var replaceCreditsWithNextUp = false

    var body: some View {
        NavigationStack {
            Form {
                #if os(iOS)
                if let videoTimelineScope {
                    Section {
                        NavigationLink {
                            VideoPlaybackTimeSettingsView(accountID: videoTimelineScope, canEdit: canEditVideoTimeline,
                                                          supportsStoryboardPreviews: true)
                        } label: {
                            Label("Video Timeline", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityIdentifier("settings.playback.videoTimeline")
                    }
                }
                #endif
                Section("Skip Segments") {
                    PlaybackMarkerPreferencePickers(kinds: PlaybackMarkerKind.siloKinds,
                                                    identifierPrefix: "silo.marker-settings")
                }
                Section {
                    Toggle("Autoplay Next Episode", isOn: $autoplay)
                        .accessibilityIdentifier("silo.playback.autoplayNextEpisode")
                    Picker("Next Up Display", selection: $nextUpDisplay) {
                        ForEach(PlaybackNextUpDisplay.allCases) { display in
                            Text(display.title).tag(display)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("silo.playback.nextUpDisplay")
                    if nextUpDisplay != .disabled {
                        Toggle("Wait for Play Next", isOn: $waitForPlayNext)
                            .accessibilityIdentifier("silo.playback.waitForPlayNext")
                        Picker("Next Up Countdown", selection: $nextUpCountdown) {
                            Text("Immediately").tag(nil as PlaybackNextUpTimeout?)
                            ForEach(PlaybackNextUpTimeout.allCases.dropFirst()) { timeout in
                                Text(timeout.title).tag(Optional(timeout))
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(waitForPlayNext)
                        .accessibilityIdentifier("silo.playback.nextUpTiming")
                    }
                    Picker("Still Watching Prompt", selection: $stillWatching) {
                        ForEach(StillWatchingBehavior.allCases) { behavior in
                            if behavior == .disabled {
                                Text("Off").tag(behavior)
                            } else {
                                Text("After \(behavior.rawValue) Episodes").tag(behavior)
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("silo.playback.stillWatching")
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
