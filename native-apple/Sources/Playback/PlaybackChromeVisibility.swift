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

#endif
