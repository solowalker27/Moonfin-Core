import SwiftUI

struct AudiobookTransportView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("audiobookSleepPresetMinutes") private var presetMinutes = 15

    let session: NativePlayerSession
    let changeSpeed: (Double) -> Void
    let close: () -> Void

    static let durationPresets = [5, 15, 30, 45, 60, 90, 120]

    var body: some View {
        NavigationStack {
            List {
                if let key = session.request.savedPlacesKey {
                    NavigationLink {
                        AudiobookSavedPlacesView(session: session, key: key, close: close)
                    } label: {
                        Label("Bookmarks and Notes", systemImage: "bookmark")
                    }
                    .accessibilityIdentifier("playback.audio.savedPlaces")
                }
                speedSection
                sleepSection
            }
            .navigationTitle("Audiobook Controls")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("playback.audio.controls.done")
                }
            }
        }
    }

    private var speedSection: some View {
        Section("Playback speed") {
            HStack {
                Button("Slow Down", systemImage: "minus.circle") {
                    changeSpeed(AudiobookPlaybackSpeed.step(from: session.audiobookSpeed, by: -1))
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(session.audiobookSpeed <= AudiobookPlaybackSpeed.minimum)

                Spacer()
                rateLabel(session.audiobookSpeed)
                    .monospacedDigit()
                    .accessibilityIdentifier("playback.audio.speed.current")
                Spacer()

                Button("Speed Up", systemImage: "plus.circle") {
                    changeSpeed(AudiobookPlaybackSpeed.step(from: session.audiobookSpeed, by: 1))
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(session.audiobookSpeed >= AudiobookPlaybackSpeed.maximum)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))]) {
                ForEach(AudiobookPlaybackSpeed.presets, id: \.self) { speed in
                    Button {
                        changeSpeed(speed)
                    } label: {
                        rateLabel(speed)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(session.audiobookSpeed == speed ? .accentColor : .secondary)
                    .accessibilityAddTraits(session.audiobookSpeed == speed ? .isSelected : [])
                    .accessibilityIdentifier("playback.audio.speed.\(speed.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))))")
                }
            }
        }
    }

    private var sleepSection: some View {
        Section("Sleep timer") {
            if let status = session.audiobookSleepStatus {
                LabeledContent {
                    Text(Duration.seconds(status.remainingSeconds), format: .time(pattern: .hourMinuteSecond))
                        .monospacedDigit()
                } label: {
                    Text("Remaining")
                }
                if status.isSuspended {
                    Button("Resume Timer", systemImage: "play") { session.setAudiobookSleepSuspended(false) }
                } else {
                    Button("Pause Timer", systemImage: "pause") { session.setAudiobookSleepSuspended(true) }
                }
                if case .duration = status.setting {
                    Button("Add 5 Minutes", systemImage: "plus") { session.extendAudiobookSleep() }
                }
                Button("Stop Timer", systemImage: "stop", role: .destructive) { session.cancelAudiobookSleep() }
            }

            Button("End of chapter", systemImage: "moon") {
                session.beginAudiobookSleep(.endOfChapter)
            }
            .disabled(!session.canSleepAtChapterEnd)
            .accessibilityIdentifier("playback.audio.sleep.chapter")

            Picker("Duration", selection: $presetMinutes) {
                ForEach(Self.durationPresets, id: \.self) { minutes in
                    Text(Duration.seconds(minutes * 60), format: .units(allowed: [.minutes], width: .abbreviated))
                        .tag(minutes)
                }
            }
            Button("Start Timer", systemImage: "timer") {
                let minutes = Self.durationPresets.contains(presetMinutes) ? presetMinutes : 15
                session.beginAudiobookSleep(.duration(.seconds(minutes * 60)))
            }
        }
    }

    private func rateLabel(_ speed: Double) -> Text {
        Text(verbatim: "\(speed.formatted(.number.precision(.fractionLength(0...2))))×")
    }
}

#if os(tvOS)
struct AudiobookSleepReplacementView: View {
    @AppStorage("audiobookSleepPresetMinutes") private var presetMinutes = 15

    let canSleepAtChapterEnd: Bool
    let choose: (AudiobookSleepTimer.Setting) -> Bool
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("End of chapter", systemImage: "moon") { _ = choose(.endOfChapter) }
                        .disabled(!canSleepAtChapterEnd)
                    ForEach(AudiobookTransportView.durationPresets, id: \.self) { minutes in
                        Button {
                            if choose(.duration(.seconds(minutes * 60))) { presetMinutes = minutes }
                        } label: {
                            Text(Duration.seconds(minutes * 60), format: .units(allowed: [.minutes], width: .abbreviated))
                        }
                    }
                }
                Button("Cancel", role: .cancel, action: cancel)
            }
            .navigationTitle("Sleep timer")
        }
        .onExitCommand(perform: cancel)
    }
}
#endif
