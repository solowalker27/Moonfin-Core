import Foundation

struct SiloCreditSkip {
    static let replaceWithNextUpKey = "siloCreditsReplaceWithNextUp"

    let marker: SiloPlaybackMarker
    let offset: Double
    let playerDuration: Double

    var sourceDuration: Double? {
        let duration = playerDuration + offset
        guard playerDuration.isFinite, playerDuration > 0, duration.isFinite, duration > 0 else { return nil }
        return (duration * 1_000).rounded() / 1_000
    }

    var isTerminal: Bool {
        guard marker.kind == .credits, let sourceDuration else { return false }
        return sourceDuration - marker.end <= 5
    }

    func reachedTarget(playerSeconds: Double) -> Bool {
        guard marker.kind == .credits, playerSeconds.isFinite,
              let target = marker.playerTarget(offset: offset, duration: playerDuration, position: 0) else { return false }
        return abs(playerSeconds - target) <= 0.5
    }
}
