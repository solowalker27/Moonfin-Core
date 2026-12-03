import AVFoundation
import SwiftUI

@MainActor @Observable
final class MoonbaseWatchPartyPlayer {
    let coordinator: MoonbaseWatchPartyCoordinator
    let selection: MoonbaseWatchPartySelection
    private(set) var attached = false
    private(set) var playing = false
    private(set) var position: Double = 0
    private(set) var duration: Double?
    private(set) var error: String?

    private var pendingAction: MoonbaseWatchPartyMessage?

    init(coordinator: MoonbaseWatchPartyCoordinator, selection: MoonbaseWatchPartySelection) {
        self.coordinator = coordinator
        self.selection = selection
    }

    var canControl: Bool {
        attached && coordinator.room?.canControlTransport == true && coordinator.playbackSelection?.id == selection.id
    }

    func request(_ action: MoonbaseWatchPartyAction, target: Double? = nil) {
        guard canControl else { return }
        let time = target ?? (action == .play ? coordinator.room?.anchorPosition ?? position : position)
        guard time.isFinite else { return }
        pendingAction = .transport(action, position: max(0, min(time, duration ?? time)), paused: !playing)
    }

    func follow(_ player: NativePlayerSession) async {
        await player.start()
        var attachSent: Date = .distantPast
        var sentReport: Date = .distantPast
        var sentPing: Date = .distantPast
        var sessionID: String?
        var appliedCommand: String?
        var fallbackApplied = false
        var reference: (position: Double, at: Date, playing: Bool)?
        var drift = SyncPlayDriftCorrection()
        var rateUntil: Date?
        var waitUntil: Date?

        while !Task.isCancelled, coordinator.playbackSelection?.id == selection.id, let room = coordinator.room {
            let now = Date.now
            playing = player.player.timeControlStatus == .playing
            position = player.navigationPosition
            duration = player.navigationDuration
            guard let actualSession = player.resolvedPlaySessionID, !actualSession.isEmpty, player.prompt == nil else {
                attached = false
                if sessionID == nil, !player.isLoading, player.prompt == nil {
                    error = "The server didn’t provide a playback session ID."
                }
                if !(await awaitNextTick()) { return }
                continue
            }
            if actualSession != sessionID {
                sessionID = actualSession
                attachSent = .distantPast
                appliedCommand = nil
                fallbackApplied = false
                reference = nil
                resetDrift(&drift, player: player)
            }
            attached = room.attachedSessionID == actualSession && player.isReadyForSyncPlay && !coordinator.reconnecting
            if coordinator.reconnecting {
                player.player.pause()
                fallbackApplied = false
                appliedCommand = nil
                reference = nil
                resetDrift(&drift, player: player)
                if !(await awaitNextTick()) { return }
                continue
            }

            var messages: [MoonbaseWatchPartyMessage] = []
            if now.timeIntervalSince(sentPing) >= 4 {
                messages.append(.ping(now))
                sentPing = now
            }
            if room.attachedSessionID != actualSession {
                player.player.pause()
                if now.timeIntervalSince(attachSent) >= 3 {
                    messages.append(.attach(sessionID: actualSession))
                    attachSent = now
                }
            } else if attached {
                let command = coordinator.playbackCommand.flatMap { candidate in
                    candidate.applies(to: actualSession, revision: selection.revision) ? candidate : nil
                }
                if let command, command.id != appliedCommand {
                    let execution = command.localExecutionTime(offset: coordinator.clockOffset)
                    if now >= execution {
                        rateUntil = nil
                        waitUntil = nil
                        resetDrift(&drift, player: player)
                        let target = command.targetPosition(at: now, offset: coordinator.clockOffset)
                        await player.applyWatchPartyPosition(target, playing: command.isPlaying,
                                                             tolerance: command.action == .seek ? 0.25 : 0.3)
                        appliedCommand = command.id
                        fallbackApplied = true
                        reference = (command.position, execution, command.isPlaying)
                    }
                } else if !fallbackApplied {
                    let anchor = room.anchorPosition ?? selection.position
                    let localAnchor = MoonbaseWatchPartyCommand.date(room.anchorDate)?
                        .addingTimeInterval(-coordinator.clockOffset) ?? now
                    let running = room.playbackState == "playing"
                    let target = anchor + (running ? max(0, now.timeIntervalSince(localAnchor)) : 0)
                    await player.applyWatchPartyPosition(target, playing: running, tolerance: 0.3)
                    fallbackApplied = true
                    reference = (anchor, localAnchor, running)
                } else if let reference, reference.playing, command?.id == appliedCommand || command == nil {
                    let expected = reference.position + max(0, now.timeIntervalSince(reference.at))
                    if let until = waitUntil, now >= until {
                        player.player.playImmediately(atRate: 1)
                        waitUntil = nil
                        rateUntil = nil
                        drift.resetForSyncPoint()
                    }
                    if let until = rateUntil, now >= until {
                        player.player.rate = 1
                        rateUntil = nil
                    }
                    let current = player.navigationPosition
                    drift.observe(now: now.timeIntervalSinceReferenceDate, position: current,
                                  playing: player.player.timeControlStatus == .playing)
                    switch drift.evaluate(now: now.timeIntervalSinceReferenceDate, position: current, expected: expected) {
                    case .seek(let target):
                        await player.applyWatchPartyPosition(target, playing: true, tolerance: 0.2)
                    case .rate(let rate, let interval):
                        player.player.rate = Float(rate)
                        rateUntil = now.addingTimeInterval(interval)
                    case .wait(let interval):
                        player.player.pause()
                        waitUntil = now.addingTimeInterval(interval)
                    case .hold:
                        break
                    }
                }

                if room.canRequestTransport(sessionID: actualSession, ready: attached), let pendingAction {
                    messages.append(pendingAction)
                    self.pendingAction = nil
                }
                if now.timeIntervalSince(sentReport) >= (room.playbackState == "waiting" ? 0.4 : 1.5) {
                    let current = player.navigationPosition
                    let target = command?.position ?? room.anchorPosition ?? selection.position
                    let commandApplied = command.map { $0.playbackState == "waiting" && $0.id == appliedCommand }
                    // The first event page may provide only the waiting room's anchor.
                    let atWaitingAnchor = commandApplied ?? fallbackApplied
                    let aligned = atWaitingAnchor && abs(current - target) <= 1
                    let ready = room.canReportReady(sessionID: actualSession, playerReady: attached, aligned: aligned)
                    let reportCommand = command == nil && ready ? nil : appliedCommand
                    messages.append(.report(sessionID: actualSession, commandID: reportCommand, position: max(0, current),
                                            paused: player.player.timeControlStatus != .playing, ready: ready,
                                            status: ready ? "ready" : "in_sync"))
                    sentReport = now
                }
            }
            if !messages.isEmpty {
                do {
                    try await coordinator.sendPlayback(messages, selection: selection)
                    error = nil
                } catch where !Task.isCancelled {
                    self.error = "Waiting for the Watch Party connection."
                    player.player.pause()
                    appliedCommand = nil
                    fallbackApplied = false
                } catch {
                    return
                }
            }
            do { try await Task.sleep(for: .milliseconds(230)) } catch { break }
        }
        player.player.pause()
    }

    private func resetDrift(_ drift: inout SyncPlayDriftCorrection, player: NativePlayerSession) {
        drift.resetForSyncPoint()
        if player.player.rate > 0 { player.player.rate = 1 }
    }

    private func awaitNextTick() async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(250))
            return true
        } catch {
            return false
        }
    }
}

struct MoonbaseWatchPartyControls: View {
    let playback: MoonbaseWatchPartyPlayer
    @State private var target: Double = 0
    @State private var editing = false

    var body: some View {
        VStack(spacing: 10) {
            if let error = playback.error {
                Text(error)
            } else if !playback.attached {
                ProgressView("Joining Playback")
            } else if playback.canControl {
                HStack {
                    Button(playback.playing ? "Pause" : "Play", systemImage: playback.playing ? "pause.fill" : "play.fill") {
                        playback.request(playback.playing ? .pause : .play)
                    }
                    .accessibilityIdentifier("watchParty.transport")
                    if let duration = playback.duration, duration > 0 {
                        #if os(tvOS)
                        Button("Back 15 Seconds", systemImage: "gobackward.15") {
                            playback.request(.seek, target: max(0, playback.position - 15))
                        }
                        ProgressView(value: max(0, min(playback.position, duration)), total: duration)
                        Button("Forward 15 Seconds", systemImage: "goforward.15") {
                            playback.request(.seek, target: min(duration, playback.position + 15))
                        }
                        #else
                        Slider(value: $target, in: 0...duration) { changing in
                            editing = changing
                            if !changing { playback.request(.seek, target: target) }
                        }
                        .onChange(of: playback.position) { _, position in
                            if !editing { target = min(position, duration) }
                        }
                        .accessibilityLabel("Party Playback Position")
                        #endif
                    }
                }
            } else {
                Label("The host controls playback.", systemImage: "person.crop.circle")
            }
            MoonbaseWatchPartyReactionBanner(coordinator: playback.coordinator)
            MoonbaseWatchPartyConversationButton(coordinator: playback.coordinator)
        }
        .padding()
        .frame(maxWidth: 620)
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
        .padding()
    }
}
