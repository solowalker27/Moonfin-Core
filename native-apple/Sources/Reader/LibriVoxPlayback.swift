import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class LibriVoxPlayback {
    let chapters: [LibriVoxChapter]
    private(set) var currentIndex: Int?
    private(set) var elapsed: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isFinished = false
    private(set) var failure: String?
    private(set) var speed: Float = 1

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var clockObserver: Any?
    @ObservationIgnored private var itemObserver: NSKeyValueObservation?
    @ObservationIgnored private var controlObserver: NSKeyValueObservation?
    @ObservationIgnored private var completionObserver: NSObjectProtocol?
    @ObservationIgnored private var failureObserver: NSObjectProtocol?
    @ObservationIgnored private var pendingSeek: TimeInterval?
    @ObservationIgnored private var initialSeekID = UUID()
    @ObservationIgnored private var wantsPlayback = false
    @ObservationIgnored private var audioActivation: Task<Bool, Never>?
    private static var audioTransition: Task<Bool, Never>?

    var currentChapter: LibriVoxChapter? { currentIndex.map { chapters[$0] } }
    var canGoBack: Bool { (currentIndex ?? 0) > 0 }
    var canGoForward: Bool { (currentIndex ?? chapters.count) + 1 < chapters.count }

    init(chapters: [LibriVoxChapter]) { self.chapters = chapters }

    func play(chapterAt index: Int, from position: TimeInterval = 0) {
        guard chapters.indices.contains(index) else { return }
        activateAudio()
        observePlayer()
        removeItemObservers()
        player.pause()
        failure = nil
        isFinished = false
        currentIndex = index
        elapsed = position.isFinite ? max(0, position) : 0
        duration = chapters[index].duration.map { TimeInterval(max(0, $0)) } ?? 0
        pendingSeek = elapsed > 0 ? elapsed : nil
        wantsPlayback = true
        isPlaying = false
        isBuffering = true

        let item = AVPlayerItem(url: chapters[index].url)
        player.replaceCurrentItem(with: item)
        itemObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in self?.itemStatusChanged(item) }
        }
        completionObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.completed(item) }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, player.currentItem === item else { return }
                fail(message)
            }
        }
    }

    func toggle() {
        guard let index = currentIndex else { play(chapterAt: 0); return }
        if failure != nil {
            play(chapterAt: index, from: elapsed)
        } else if isFinished {
            play(chapterAt: 0)
        } else if wantsPlayback {
            wantsPlayback = false
            player.pause()
            isPlaying = false
            isBuffering = false
        } else {
            wantsPlayback = true
            if let item = player.currentItem, item.status == .readyToPlay, pendingSeek == nil {
                startPlaying(item)
            } else {
                isBuffering = true
            }
        }
    }

    func changeSpeed(_ newSpeed: Float) {
        guard newSpeed.isFinite, (0.5...3).contains(newSpeed) else { return }
        speed = newSpeed
        if wantsPlayback, let item = player.currentItem, item.status == .readyToPlay, pendingSeek == nil { startPlaying(item) }
    }

    func seek(to position: TimeInterval) {
        guard position.isFinite, let item = player.currentItem else { return }
        let target = clamped(position)
        elapsed = target
        if item.status != .readyToPlay {
            pendingSeek = target
        } else if pendingSeek != nil {
            finishInitialSeek(in: item, to: target)
        } else {
            player.seek(to: CMTime(seconds: target, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func goBack() {
        guard let index = currentIndex, canGoBack else { return }
        play(chapterAt: index - 1)
    }

    func goForward() {
        guard let index = currentIndex, canGoForward else { return }
        play(chapterAt: index + 1)
    }

    func stop() {
        wantsPlayback = false
        player.pause()
        removeItemObservers()
        controlObserver = nil
        if let clockObserver {
            player.removeTimeObserver(clockObserver)
            self.clockObserver = nil
        }
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        isBuffering = false
        deactivateAudio()
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard player.currentItem === item else { return }
        switch item.status {
        case .readyToPlay:
            let length = item.duration.seconds
            if length.isFinite, length > 0 { duration = length }
            if let position = pendingSeek {
                finishInitialSeek(in: item, to: clamped(position))
            } else if wantsPlayback {
                startPlaying(item)
            }
        case .failed:
            fail(item.error?.localizedDescription)
        default:
            break
        }
    }

    private func finishInitialSeek(in item: AVPlayerItem, to position: TimeInterval) {
        let id = UUID()
        initialSeekID = id
        pendingSeek = position
        let time = CMTime(seconds: position, preferredTimescale: 1_000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, player.currentItem === item, initialSeekID == id else { return }
                pendingSeek = nil
                if wantsPlayback && finished { startPlaying(item) }
            }
        }
    }

    private func completed(_ item: AVPlayerItem) {
        guard player.currentItem === item, wantsPlayback else { return }
        if canGoForward {
            goForward()
        } else {
            wantsPlayback = false
            isPlaying = false
            isBuffering = false
            isFinished = true
            if duration > 0 { elapsed = duration }
            deactivateAudio()
        }
    }

    private func fail(_ message: String?) {
        wantsPlayback = false
        isPlaying = false
        isBuffering = false
        failure = message ?? "Moonfin couldn’t play this chapter."
        deactivateAudio()
    }

    private func clamped(_ position: TimeInterval) -> TimeInterval {
        duration > 0 ? min(duration, max(0, position)) : max(0, position)
    }

    private func observePlayer() {
        guard clockObserver == nil else { return }
        clockObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 1_000), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let item = player.currentItem, item.status == .readyToPlay, pendingSeek == nil,
                      !isFinished else { return }
                let position = player.currentTime().seconds
                if position.isFinite { elapsed = clamped(position) }
                let length = item.duration.seconds
                if length.isFinite, length > 0 { duration = length }
            }
        }
        controlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, player.currentItem != nil else { return }
                isPlaying = player.timeControlStatus == .playing
                isBuffering = wantsPlayback && (player.timeControlStatus == .waitingToPlayAtSpecifiedRate || player.currentItem?.status == .unknown)
            }
        }
    }

    private func removeItemObservers() {
        itemObserver = nil
        if let completionObserver { NotificationCenter.default.removeObserver(completionObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        completionObserver = nil
        failureObserver = nil
    }

    private func activateAudio() {
        guard audioActivation == nil else { return }
        audioActivation = Self.queueAudioTransition()
    }

    private func deactivateAudio() {
        guard let audioActivation else { return }
        self.audioActivation = nil
        _ = Self.queueAudioTransition(deactivating: audioActivation)
    }

    private func startPlaying(_ item: AVPlayerItem) {
        let activation = audioActivation
        Task { @MainActor [weak self] in
            _ = await activation?.value
            guard let self, wantsPlayback, pendingSeek == nil, player.currentItem === item else { return }
            player.playImmediately(atRate: speed)
        }
    }

    private static func queueAudioTransition(deactivating activation: Task<Bool, Never>? = nil) -> Task<Bool, Never> {
        let previous = audioTransition
        let next = Task.detached {
            _ = await previous?.value
            let session = AVAudioSession.sharedInstance()
            do {
                if let activation {
                    guard await activation.value else { return false }
                    if #available(iOS 27, tvOS 27, *) {
                        _ = try await session.deactivate(options: .notifyOthersOnDeactivation)
                    } else {
                        try session.setActive(false, options: .notifyOthersOnDeactivation)
                    }
                    return false
                }
                try session.setCategory(.playback, mode: .spokenAudio)
                if #available(iOS 27, tvOS 27, *) {
                    return try await session.activate()
                }
                try session.setActive(true)
                return true
            } catch {
                // AVPlayer can still use the current audio session when an explicit activation fails.
                return false
            }
        }
        audioTransition = next
        return next
    }
}

struct LibriVoxListeningPosition: Codable, Equatable, Sendable {
    let chapterID: String
    let elapsed: TimeInterval
}
