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

extension View {
    func playbackChromeAutoHide(_ visibility: Binding<PlaybackChromeVisibility>, while playing: Bool) -> some View {
        let activity = playing && visibility.wrappedValue.isVisible ? visibility.wrappedValue.activityID : nil
        return task(id: activity) {
            guard let activity else { return }
            do {
                try await Task.sleep(for: PlaybackChromeVisibility.idleDelay)
                guard !Task.isCancelled else { return }
                visibility.wrappedValue.expire(activity)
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
