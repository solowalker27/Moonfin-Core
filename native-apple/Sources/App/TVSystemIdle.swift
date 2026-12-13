#if os(tvOS)
import AVFoundation
import SwiftUI
import UIKit

enum TVSleepDelay: Int, CaseIterable, Identifiable {
    case off = 0, fifteen = 15, thirty = 30, oneHour = 60, twoHours = 120

    var id: Self { self }
    var seconds: TimeInterval? { self == .off ? nil : TimeInterval(rawValue * 60) }
}

struct TVSleepPreferences {
    static let storageKey = "screensaver.tvSleepDelays"
    private var delays: [String: Int]

    init(data: Data) {
        delays = (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    func delay(for profile: String) -> TVSleepDelay {
        delays[profile].flatMap(TVSleepDelay.init(rawValue:)) ?? .off
    }

    mutating func setDelay(_ delay: TVSleepDelay, for profile: String) {
        delays[profile] = delay == .off ? nil : delay.rawValue
    }

    var data: Data { (try? JSONEncoder().encode(delays)) ?? Data() }
}

struct TVIdleHandoff {
    private var ownsScreen = false
    private var isPlaying = false
    private var delay = TVSleepDelay.off
    private var handedBack = false
    private(set) var deadline: TimeInterval?

    var holdsScreen: Bool { ownsScreen && !handedBack }

    mutating func configure(ownsScreen: Bool, isPlaying: Bool, delay: TVSleepDelay, at now: TimeInterval) {
        guard self.ownsScreen != ownsScreen || self.isPlaying != isPlaying || self.delay != delay else { return }
        self.ownsScreen = ownsScreen
        self.isPlaying = isPlaying
        self.delay = delay
        activity(at: now)
    }

    mutating func activity(at now: TimeInterval) {
        handedBack = false
        deadline = ownsScreen && !isPlaying ? delay.seconds.map { now + $0 } : nil
    }

    mutating func advance(to now: TimeInterval) {
        guard let deadline, now >= deadline else { return }
        self.deadline = nil
        handedBack = true
    }
}

@MainActor
@Observable
final class TVIdleTimerController {
    @ObservationIgnored private var screenClaims: Set<UUID> = []
    @ObservationIgnored private var previousSetting: Bool?
    private var activePlayers: Set<UUID> = []

    var isPlaying: Bool { !activePlayers.isEmpty }

    func setScreenClaim(_ claim: Bool, for owner: UUID) {
        if claim {
            if screenClaims.isEmpty {
                previousSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            }
            screenClaims.insert(owner)
        } else if screenClaims.remove(owner) != nil, screenClaims.isEmpty, let previousSetting {
            UIApplication.shared.isIdleTimerDisabled = previousSetting
            self.previousSetting = nil
        }
    }

    func setPlaying(_ playing: Bool, for owner: UUID) {
        if playing { activePlayers.insert(owner) }
        else { activePlayers.remove(owner) }
    }
}

@MainActor
struct TVAVPlayerIdleControl {
    let player: AVPlayer
    private let previousSetting: Bool

    init(player: AVPlayer) {
        self.player = player
        previousSetting = player.preventsDisplaySleepDuringVideoPlayback
    }

    func update(status: AVPlayer.TimeControlStatus) {
        player.preventsDisplaySleepDuringVideoPlayback = previousSetting && status != .paused
    }

    func restore() {
        player.preventsDisplaySleepDuringVideoPlayback = previousSetting
    }
}

struct TVPlaybackIdleHandling: ViewModifier {
    let player: AVPlayer
    @Environment(TVIdleTimerController.self) private var timer: TVIdleTimerController?
    @State private var owner = UUID()
    @State private var idleControl: TVAVPlayerIdleControl?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if idleControl == nil { idleControl = TVAVPlayerIdleControl(player: player) }
                updateIdleState()
            }
            .onReceive(player.publisher(for: \.timeControlStatus, options: [.new]).receive(on: RunLoop.main)) { _ in
                updateIdleState()
            }
            .onDisappear {
                idleControl?.restore()
                idleControl = nil
                timer?.setPlaying(false, for: owner)
            }
    }

    private func updateIdleState() {
        guard let idleControl else { return }
        let status = player.timeControlStatus
        idleControl.update(status: status)
        timer?.setPlaying(status != .paused, for: owner)
    }
}
#endif
