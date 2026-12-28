#if os(iOS)
import SwiftUI

struct PlaybackChromeVisibility {
    static let idleDelay: Duration = .seconds(5)

    private(set) var isVisible = true
    private(set) var activityID = UUID()

    mutating func reveal() {
        isVisible = true
        activityID = UUID()
    }

    mutating func toggle() {
        if isVisible { isVisible = false }
        else { reveal() }
    }

    mutating func expire(_ expectedActivity: UUID) {
        guard activityID == expectedActivity else { return }
        isVisible = false
    }
}

struct PlaybackControlsLock {
    private(set) var isLocked = false
    private(set) var ownsTransport = false
    private(set) var hintID: UUID?

    mutating func lock(revealingHint: Bool) {
        guard !isLocked else { return }
        isLocked = true
        ownsTransport = true
        if revealingHint { revealHint() }
    }

    mutating func revealHint() {
        if isLocked { hintID = UUID() }
    }

    func showsUnlockHint(voiceOverEnabled: Bool) -> Bool {
        isLocked && (voiceOverEnabled || hintID != nil)
    }

    mutating func hideHint(_ expected: UUID) {
        if hintID == expected { hintID = nil }
    }

    mutating func unlock() {
        isLocked = false
        hintID = nil
    }

    mutating func reset() { self = Self() }
}

struct PlaybackControlsLockPreferences {
    static let storageKey = "playback.controlsLockByAccount"
    private var choices: [String: Bool]

    init(data: Data = Data()) {
        choices = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
    }

    func isEnabled(for accountID: String?) -> Bool {
        guard let accountID else { return false }
        return choices[accountID] == true
    }

    mutating func set(_ enabled: Bool, for accountID: String) {
        choices[accountID] = enabled ? true : nil
    }

    var data: Data { (try? JSONEncoder().encode(choices)) ?? Data() }
}

struct PlaybackControlsLockOverlay: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Binding var lock: PlaybackControlsLock
    let unlock: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { lock.revealHint() }
            .ignoresSafeArea()
            .accessibilityHidden(true)
            .overlay(alignment: .topTrailing) {
                if lock.showsUnlockHint(voiceOverEnabled: voiceOverEnabled) {
                    let prompt = voiceOverEnabled
                        ? LocalizedStringKey("Unlock playback controls")
                        : LocalizedStringKey("Long press to unlock")
                    Label {
                        Text(prompt).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "lock.fill")
                    }
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(minWidth: 44, minHeight: 44)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .contentShape(.interaction, Capsule())
                        .onLongPressGesture(perform: unlock)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Unlock playback controls")
                        .accessibilityHint("Restores the playback controls.")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(.default, unlock)
                        .accessibilityIdentifier("playback.controlsLock.unlock")
                        .padding([.top, .horizontal], 16)
                }
            }
            .task(id: voiceOverEnabled ? nil : lock.hintID) {
                guard !voiceOverEnabled, let hint = lock.hintID else { return }
                do {
                    try await Task.sleep(for: PlaybackChromeVisibility.idleDelay)
                    guard !Task.isCancelled else { return }
                    lock.hideHint(hint)
                } catch {}
            }
    }
}

extension View {
    func playbackChromeAutoHide(_ visibility: Binding<PlaybackChromeVisibility>, while playing: Bool,
                                onExpire: @escaping () -> Void = {}) -> some View {
        let activity = playing && visibility.wrappedValue.isVisible ? visibility.wrappedValue.activityID : nil
        return task(id: activity) {
            guard let activity else { return }
            do {
                try await Task.sleep(for: PlaybackChromeVisibility.idleDelay)
                guard !Task.isCancelled, visibility.wrappedValue.activityID == activity else { return }
                visibility.wrappedValue.expire(activity)
                onExpire()
            } catch {}
        }
    }

    func playbackChromeVisibility(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!visible)
            .animation(.easeInOut(duration: 0.2), value: visible)
    }
}

struct PlaybackPauseDescriptionCard: View {
    let title: String
    let description: Text
    var titleIdentifier = ""
    let descriptionIdentifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paused")
                .textCase(.uppercase)
                .font(.caption.weight(.semibold))
            if !title.isEmpty {
                Text(verbatim: title)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .accessibilityIdentifier(titleIdentifier)
            }
            description
                .font(.subheadline)
                .lineLimit(6)
                .accessibilityIdentifier(descriptionIdentifier)
        }
        .foregroundStyle(.white)
        .shadow(color: .black, radius: 4)
        .padding()
        .frame(maxWidth: 480, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

struct PlaybackPauseDescriptionPreview: View {
    let showsDescription: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(.linearGradient(colors: [Color(white: 0.1), Color(white: 0.25)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            if showsDescription {
                PlaybackPauseDescriptionCard(title: String(localized: "Movie Preview"),
                                             description: Text("A story appears while the video is paused."),
                                             descriptionIdentifier: "settings.playback.pauseDescription.previewDescription")
            } else {
                HStack(spacing: 24) {
                    Image(systemName: "gobackward.15")
                    Image(systemName: "play.fill")
                    Image(systemName: "goforward.30")
                }
                .font(.title2)
                .foregroundStyle(.white)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback controls preview")
                .accessibilityIdentifier("settings.playback.pauseDescription.previewControls")
            }
        }
        .frame(minHeight: 145)
    }
}

#endif
