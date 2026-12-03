enum StillWatchingBehavior: Int, CaseIterable, Identifiable {
    case disabled = 0
    case afterTwo = 2
    case afterThree = 3
    case afterFive = 5
    case afterEight = 8

    var id: Self { self }
}

struct StillWatchingState {
    enum Decision: Equatable {
        case none
        case advance(PlaybackQueue.NextUp)
        case exit
    }

    private(set) var consecutiveEpisodes = 0
    private(set) var pending: PlaybackQueue.NextUp?

    mutating func recordCompletion(isEpisode: Bool) {
        consecutiveEpisodes = isEpisode ? consecutiveEpisodes + 1 : 0
    }

    mutating func noteActivity() {
        consecutiveEpisodes = 0
    }

    mutating func holdAdvance(_ prompt: PlaybackQueue.NextUp, behavior: StillWatchingBehavior, nextIsEpisode: Bool) -> Bool {
        if pending == prompt { return true }
        guard nextIsEpisode, behavior != .disabled, consecutiveEpisodes >= behavior.rawValue else { return false }
        pending = prompt
        return true
    }

    mutating func resolve(continueWatching: Bool, current: PlaybackQueue.NextUp?) -> Decision {
        guard let pending else { return .none }
        self.pending = nil
        noteActivity()
        if !continueWatching { return .exit }
        return current == pending ? .advance(pending) : .none
    }
}
