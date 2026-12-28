import AVFoundation
import Foundation
import SwiftUI

enum PlaybackVideoSpeed: Float, CaseIterable, Identifiable {
    case half = 0.5
    case threeQuarters = 0.75
    case normal = 1
    case oneAndAQuarter = 1.25
    case oneAndAHalf = 1.5
    case oneAndThreeQuarters = 1.75
    case double = 2

    var id: Self { self }

    var title: String {
        rawValue.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    static func options(for item: AVPlayerItem, duration: Double? = nil) -> [Self] {
        let duration = duration ?? item.duration.seconds
        guard item.status == .readyToPlay, duration.isFinite, duration > 0 else { return [] }
        return allCases.filter { $0.rawValue >= 1 || item.canPlaySlowForward }
    }

    static func step(from rate: Float, by direction: Int, options: [Self]) -> Self? {
        guard let current = options.indices.min(by: {
            abs(options[$0].rawValue - rate) < abs(options[$1].rawValue - rate)
        }) else { return nil }
        return options[min(max(current + direction, 0), options.count - 1)]
    }

    @MainActor
    func apply(to player: AVPlayer) {
        guard player.defaultRate != rawValue else { return }
        let wantsPlayback = player.timeControlStatus != .paused
        player.defaultRate = rawValue
        if wantsPlayback { player.play() }
    }
}

struct IPhonePlayerButtonPreferences {
    static let storageKey = "nativeIPhoneHiddenOsdButtons"
    private static let speedID = "speed"
    private var hiddenByViewer: [String: String]

    init(data: Data = Data()) {
        hiddenByViewer = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(hiddenByViewer)) ?? Data() }

    func showsSpeed(for accountID: String) -> Bool {
        !hiddenButtons(for: accountID).contains(Self.speedID)
    }

    mutating func setSpeedShown(_ shown: Bool, for accountID: String) {
        guard !accountID.isEmpty else { return }
        var hidden = hiddenButtons(for: accountID)
        if shown {
            hidden.removeAll { $0 == Self.speedID }
        } else if !hidden.contains(Self.speedID) {
            hidden.append(Self.speedID)
        }
        hiddenByViewer[accountID] = hidden.isEmpty ? nil : hidden.joined(separator: ",")
    }

    private func hiddenButtons(for accountID: String) -> [String] {
        hiddenByViewer[accountID]?.split(separator: ",").map(String.init) ?? []
    }
}

@MainActor
final class PlaybackVideoSpeedSelection {
    static let shared = PlaybackVideoSpeedSelection()
    var speed = PlaybackVideoSpeed.normal
}

struct PlaybackVideoSpeedMenu: View {
    let options: [PlaybackVideoSpeed]
    let speed: PlaybackVideoSpeed
    let onSelect: (PlaybackVideoSpeed) -> Void

    var body: some View {
        Menu {
            Picker("Playback Speed", selection: Binding(get: { speed }, set: onSelect)) {
                ForEach(options) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Playback Speed", systemImage: "speedometer")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityValue(Text(speed.title))
    }
}
