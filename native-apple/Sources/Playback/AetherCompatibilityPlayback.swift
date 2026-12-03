import Foundation

enum AetherCompatibilityPolicy {
    static func isEligible(method: String, isAudio: Bool, isLive: Bool, hasEDL: Bool, synchronized: Bool,
                           airPlayActive: Bool, multipart: Bool, playedFirstFrame: Bool,
                           hasUnsupportedFormatError: Bool) -> Bool {
        method == "DirectPlay" && !isAudio && !isLive && !hasEDL && !synchronized && !airPlayActive
            && !multipart && !playedFirstFrame && hasUnsupportedFormatError
    }
}

#if MOONFIN_AETHER_COMPATIBILITY
import AetherEngine
import Observation
import SwiftUI

@MainActor @Observable
final class AetherCompatibilityPlayback {
    @ObservationIgnored let engine: AetherEngine
    private(set) var position: Double = 0
    private(set) var hasFirstFrame = false
    private(set) var paused = false

    init() throws { engine = try AetherEngine() }

    func open(url: URL, position: Double) async throws {
        self.position = position
        try await engine.load(url: url, startPosition: position)
    }

    func sample() {
        position = engine.sourceTime
        hasFirstFrame = engine.hasFirstFrameReadyForDisplay
        paused = engine.state == .paused
    }
}

struct AetherCompatibilityVideoSurface: View {
    let session: NativePlayerSession

    var body: some View {
        if let playback = session.compatibilityPlayback {
            AetherPlayerSurface(engine: playback.engine)
        }
    }
}
#endif
