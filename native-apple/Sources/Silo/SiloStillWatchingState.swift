import Foundation

struct SiloStillWatchingState {
    struct Occurrence: Equatable {
        let id: UUID
        let episodeID: String
        let profile: SiloClient.ProfileIdentity
    }

    struct Handoff: Equatable {
        let occurrence: Occurrence
        let planID: UUID
        let nextEpisodeID: String
    }

    enum Decision: Equatable {
        case none
        case advance
        case done
    }

    private var occurrence: Occurrence?
    private(set) var consecutiveEpisodes = 0
    private(set) var pending: Handoff?

    mutating func enter(_ next: Occurrence, viewerSelected: Bool = false) {
        guard occurrence != next else { return }
        if occurrence?.profile != next.profile { consecutiveEpisodes = 0 }
        occurrence = next
        pending = nil
        if viewerSelected { consecutiveEpisodes = 0 }
        else { consecutiveEpisodes += 1 }
    }

    mutating func noteActivity(in current: Occurrence) {
        guard occurrence == current, pending == nil else { return }
        consecutiveEpisodes = 0
    }

    mutating func hold(_ handoff: Handoff, behavior: StillWatchingBehavior) -> Bool {
        if pending == handoff { return true }
        guard pending == nil, occurrence == handoff.occurrence,
              behavior != .disabled, consecutiveEpisodes >= behavior.rawValue else { return false }
        pending = handoff
        return true
    }

    mutating func resolve(continueWatching: Bool, current: Handoff?) -> Decision {
        guard let pending else { return .none }
        self.pending = nil
        if continueWatching { consecutiveEpisodes = 0 }
        guard current == pending else { return .none }
        return continueWatching ? .advance : .done
    }

    mutating func cancel(_ current: Occurrence) {
        guard pending?.occurrence == current else { return }
        pending = nil
    }
}
