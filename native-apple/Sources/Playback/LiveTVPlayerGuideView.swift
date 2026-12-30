import AVFoundation
import CoreImage
import QuartzCore
import SwiftUI

struct LiveTVOnNowSchedule {
    let current: LiveTVProgram?
    let next: LiveTVProgram?
    let refreshDate: Date

    init(programs: [LiveTVProgram], channelID: String, at now: Date) {
        let entries = programs.compactMap { program -> (program: LiveTVProgram, start: Date, end: Date)? in
            guard !program.id.isEmpty, program.channelID == channelID,
                  let start = program.start, let end = program.end, start < end, now < end else { return nil }
            return (program, start, end)
        }.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.program.id < rhs.program.id : lhs.start < rhs.start
        }
        let currentEntry = entries.first { $0.start <= now }
        let nextEntry = entries.first { $0.start > now }
        current = currentEntry?.program
        next = nextEntry?.program
        refreshDate = [currentEntry?.end, nextEntry?.start, now.addingTimeInterval(60)].compactMap { $0 }.min()
            ?? now.addingTimeInterval(60)
    }
}

typealias LiveTVGuideRecordingWatch = (LiveTVItem, Int64) async throws -> Void

struct LiveTVGuideRecordingPlayback: Identifiable {
    let id = UUID()
    let request: PlaybackRequest
    let automation: PlaybackAutomationOptions
    let isAuthorized: () -> Bool
    let onFinish: (PlaybackRequest) -> Void
    let onPosition: (PlaybackRequest, Int64) -> Void
    let catalog: CatalogModel?
}

struct LiveTVPlayerGuideView: View {
    let client: LiveTVClient
    let channelID: String
    let previewPlayer: AVPlayer
    let authorizesChannelWatch: () -> Bool
    let selectChannel: (LiveTVItem) -> Void
    var liveChannelRetired = false
    var openRecordings: (() async throws -> Void)? = nil
    var prepareRecording: ((LiveTVItem, Int64) async throws -> LiveTVGuideRecordingPlayback)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var schedule: LiveTVOnNowSchedule?
    @State private var recordingRevision = 0
    @State private var lineupRevision = 0
    #if os(iOS)
    @State private var openingRecordings = false
    @State private var recordingsError: String?
    #endif

    private struct ScheduleIdentity: Hashable {
        let channelID: String
        let recordingRevision: Int
    }
    #if os(tvOS)
    @FocusState private var previewFocused: Bool
    @State private var recordingPlayback: LiveTVGuideRecordingPlayback?
    @State private var focusedDetails: LiveTVGuideFocusDetails?
    #endif

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                guideHeader
                guideGrid
            }
            .navigationTitle("Program Guide")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("playback.guide.close")
                }
                #if os(iOS)
                if openRecordings != nil, authorizesChannelWatch() {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Recordings", systemImage: "record.circle") { openingRecordings = true }
                            .disabled(openingRecordings)
                            .accessibilityIdentifier("liveGuide.player.recordings")
                    }
                }
                #endif
            }
            #if os(iOS)
            .task(id: openingRecordings) {
                guard openingRecordings, let openRecordings else { return }
                defer { openingRecordings = false }
                do {
                    try await openRecordings()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    recordingsError = error.localizedDescription
                }
            }
            .alert("Recordings", isPresented: .init(get: { recordingsError != nil }, set: {
                if !$0 { recordingsError = nil }
            })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(recordingsError ?? "")
            }
            #endif
            .task(id: ScheduleIdentity(channelID: channelID, recordingRevision: recordingRevision)) {
                await loadPrograms()
            }
            #if os(tvOS)
            .defaultFocus($previewFocused, !liveChannelRetired)
            #endif
        }
        #if os(tvOS)
        .environment(\.tvPlaybackIsPresented, recordingPlayback != nil)
        .fullScreenCover(item: $recordingPlayback) { playback in
            QueuePlayerView(request: playback.request, autoplay: playback.automation.autoplay,
                            automation: playback.automation, authorizesAutomation: playback.isAuthorized,
                            onFinish: playback.onFinish, onPosition: playback.onPosition,
                            onClose: { recordingPlayback = nil }, catalog: playback.catalog)
                .id(playback.id)
        }
        #endif
    }

    #if os(tvOS)
    private var watchRecording: LiveTVGuideRecordingWatch? {
        guard let prepareRecording else { return nil }
        return { item, ticks in
            guard recordingPlayback == nil, authorizesChannelWatch() else { return }
            recordingPlayback = try await prepareRecording(item, ticks)
        }
    }
    #endif

    private var guideGrid: some View {
        #if os(tvOS)
        LiveTVGuideView(client: client, currentChannelID: channelID,
                        authorizesChannelWatch: authorizesChannelWatch, recordingRevision: recordingRevision,
                        lineupRevision: lineupRevision, onRecordingChanged: recordingChanged,
                        onFavoriteChanged: favoriteChanged, watchRecordingInPlayer: watchRecording,
                        liveChannelRetired: liveChannelRetired,
                        onFocusedDetailsChanged: { focusedDetails = $0 }, tune: selectChannel)
        #else
        LiveTVGuideView(client: client, currentChannelID: channelID,
                        authorizesChannelWatch: authorizesChannelWatch, recordingRevision: recordingRevision,
                        lineupRevision: lineupRevision, onRecordingChanged: recordingChanged,
                        onFavoriteChanged: favoriteChanged, tune: selectChannel)
        #endif
    }

    private var guideHeader: some View {
        HStack(spacing: 14) {
            if liveChannelRetired {
                Label("Live Channel Stopped", systemImage: "tv")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("playback.guide.retiredChannel")
            } else {
                LiveTVGuideMiniPlayer(player: previewPlayer) { dismiss() }
                    #if os(tvOS)
                    .focused($previewFocused)
                    #endif
            }
            #if os(tvOS)
            if let focusedDetails, authorizesChannelWatch() {
                LiveTVGuideFocusedProgram(details: focusedDetails)
            } else {
                programSchedule
            }
            if client.session.kind == .jellyfin, authorizesChannelWatch() {
                LiveTVPlaybackRecordingButton(client: client, channelID: channelID,
                    guideScope: LiveTVGuideProgramWatch(channelID: channelID, authorized: authorizesChannelWatch, tune: selectChannel),
                    onRecordingChanged: recordingChanged)
            }
            #else
            programSchedule
            #endif
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        #if os(tvOS)
        .focusSection()
        #endif
    }

    @ViewBuilder private var programSchedule: some View {
        if let schedule {
            VStack(alignment: .leading, spacing: 10) {
                if let current = schedule.current {
                    programLink(current, label: "On Now", icon: "play.circle", identifier: "playback.guide.current")
                }
                if let next = schedule.next {
                    programLink(next, label: "Up Next", icon: "clock", identifier: "playback.guide.next")
                }
                if schedule.current == nil, schedule.next == nil {
                    Text("No Program Information").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func programLink(_ program: LiveTVProgram, label: LocalizedStringKey, icon: String,
                             identifier: String) -> some View {
        NavigationLink {
            LiveTVProgramView(client: client, program: program, tune: { dismiss() }, requiresFreshSchedule: true,
                              guideWatch: LiveTVGuideProgramWatch(channelID: channelID, authorized: authorizesChannelWatch,
                                                                 tune: selectChannel),
                              onGuideRecordingChanged: recordingChanged, onGuideFavoriteChanged: favoriteChanged)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(program.title).font(.headline)
                    if let start = program.start, let end = program.end, start < end {
                        Text(start..<end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: icon)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(identifier)
    }

    private func recordingChanged() {
        recordingRevision += 1
    }

    private func favoriteChanged() {
        lineupRevision += 1
    }

    private func loadPrograms() async {
        var programs: [LiveTVProgram] = []
        while !Task.isCancelled {
            if schedule != nil {
                schedule = LiveTVOnNowSchedule(programs: programs, channelID: channelID, at: .now)
            }
            do {
                let loaded = try await client.playerGuidePrograms(channelID: channelID, at: .now)
                try Task.checkCancellation()
                programs = loaded
            } catch where Task.isCancelled {
                return
            } catch {
                // The guide can still use previously loaded airings until their scheduled end.
            }
            let updated = LiveTVOnNowSchedule(programs: programs, channelID: channelID, at: .now)
            schedule = updated
            let delay = max(0.1, updated.refreshDate.timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }
}

#if os(iOS) || os(tvOS)
struct LiveTVGuideFocusedProgram: View {
    let details: LiveTVGuideFocusDetails
    var accessibilityPrefix = "playback.guide.focus"
    var showsRecordingStatus = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(details.title)
                .font(.headline)
                .lineLimit(1)
                .accessibilityIdentifier(accessibilityPrefix + ".title")
            HStack {
                if let time = details.time {
                    Text(time, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened))
                        .accessibilityIdentifier(accessibilityPrefix + ".time")
                }
                if details.channel != details.title {
                    Text(details.channel)
                        .accessibilityIdentifier(accessibilityPrefix + ".channel")
                }
                if showsRecordingStatus, let recording = details.recording {
                    let series = recording == .series
                    Image(systemName: series ? "calendar.badge.checkmark" : "checkmark.circle")
                        .accessibilityLabel(series ? Text("Series Recording Scheduled") : Text("Recording Scheduled"))
                        .accessibilityIdentifier(accessibilityPrefix + ".recording")
                }
            }
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            if let episode = details.episode {
                Text(episode)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(accessibilityPrefix + ".episode")
            }
            if let overview = details.overview {
                Text(overview)
                    .font(.caption)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(accessibilityPrefix + ".overview")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

private struct LiveTVGuideMiniPlayer: View {
    private struct Sampling: Equatable {
        let scene: ScenePhase
        let reduceMotion: Bool
    }

    let player: AVPlayer
    let showLiveTV: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var frame: CGImage?

    var body: some View {
        Button(action: showLiveTV) {
            Color.black
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay {
                    if let frame {
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(systemName: "tv").foregroundStyle(.white.opacity(0.65))
                    }
                }
                .clipShape(.rect(cornerRadius: 12))
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        .frame(width: 320)
        #else
        .buttonStyle(.plain)
        .frame(width: horizontalSizeClass == .regular ? 176 : 128)
        #endif
        .accessibilityLabel("Return to Live TV")
        .accessibilityValue(previewStatus)
        .accessibilityIdentifier("playback.guide.preview")
        .task(id: Sampling(scene: scenePhase, reduceMotion: reduceMotion)) {
            await captureFrames()
        }
    }

    private var previewStatus: Text {
        if frame == nil { return Text("Waiting for video") }
        return reduceMotion ? Text("Current video frame") : Text("Live video")
    }

    private func captureFrames() async {
        frame = nil
        guard scenePhase == .active else { return }
        let mirror = LiveTVGuideVideoMirror(player: player)
        defer { mirror.stop() }
        while !Task.isCancelled {
            if mirror.followCurrentItem() { frame = nil }
            if !reduceMotion || frame == nil, let image = mirror.frame(at: CACurrentMediaTime()) {
                frame = image
            }
            do { try await Task.sleep(for: .milliseconds(reduceMotion ? 300 : 160)) } catch { return }
        }
    }
}

@MainActor
final class LiveTVGuideVideoMirror {
    private let player: AVPlayer
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private lazy var context = CIContext(options: [.cacheIntermediates: false])

    init(player: AVPlayer) { self.player = player }

    @discardableResult
    func followCurrentItem() -> Bool {
        let current = player.currentItem
        guard current !== item else { return false }
        stop()
        if let current {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            // The full-size AVKit surface stays attached, including its native PiP controls.
            output.suppressesPlayerRendering = false
            current.add(output)
            item = current
            self.output = output
        }
        return true
    }

    func frame(at hostTime: CFTimeInterval) -> CGImage? {
        guard let item, item === player.currentItem, let output else { return nil }
        let time = output.itemTime(forHostTime: hostTime)
        guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        let width = image.extent.width
        let height = image.extent.height
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, 320 / max(width, height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(scaled, from: scaled.extent.integral)
    }

    func stop() {
        if let item, let output { item.remove(output) }
        item = nil
        output = nil
    }
}
