import Observation

enum RemotePlaybackVolume: Equatable {
    case set(Float)
    case step(Int)
    case mute(Bool)
    case toggleMute
}

@MainActor @Observable
final class RemotePlaybackVolumeControl {
    @ObservationIgnored private weak var player: NativePlayerSession?

    func attach(_ session: NativePlayerSession) { player = session }
    func detach(_ session: NativePlayerSession) {
        if player === session { player = nil }
    }

    func apply(_ command: RemotePlaybackVolume) { player?.applyRemoteVolume(command) }
}
