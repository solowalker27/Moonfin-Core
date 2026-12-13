import Foundation

struct PlaybackAutomationOptions: Equatable {
    var autoplay = true
    var display = PlaybackNextUpDisplay.extended
    var timeout = PlaybackNextUpTimeout.sevenSeconds
    var stillWatching = StillWatchingBehavior.disabled
    var siloWaitForPlayNext: Bool?
    var siloNextUpCountdown: PlaybackNextUpTimeout?
    var showsUpcomingEpisode = true

    var siloNextUpTimeout: PlaybackNextUpTimeout? {
        guard display != .disabled else { return nil }
        return waitsForSiloNextEpisode ? .off : siloNextUpCountdown
    }

    var waitsForSiloNextEpisode: Bool {
        display != .disabled && (siloWaitForPlayNext ?? (timeout == .off))
    }
}

enum PlaybackAutomationEdit {
    case autoplay(Bool)
    case display(PlaybackNextUpDisplay)
    case timeout(PlaybackNextUpTimeout)
    case stillWatching(StillWatchingBehavior)
    case siloWaitForPlayNext(Bool)
    case siloNextUpCountdown(PlaybackNextUpTimeout?)
    case showUpcomingEpisode(Bool)
}

struct PlaybackAutomationSelection: Equatable {
    let scope: String
    let revision: UUID

    @MainActor
    static func permitsTransition(
        after stop: Task<Bool, Never>, requiresSuccessfulStop: Bool = false, ifCurrent isCurrent: () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        let stopped = await stop.value
        return (!requiresSuccessfulStop || stopped) && !Task.isCancelled && isCurrent()
    }
}

struct PlaybackAutomationPreferences: Codable {
    static let storageKey = "playback.automationByProfile"
    static let demoScope = "demo"
    static let legacyKeys = ["autoplayNextEpisode", PlaybackNextUpDisplay.storageKey,
                             PlaybackNextUpTimeout.storageKey, "stillWatchingBehavior"]

    private struct Record: Codable {
        var autoplay: Bool?
        var display: String?
        var timeout: Int?
        var stillWatching: Int?
        var siloWaitForPlayNext: Bool?
        var siloNextUpCountdown: Int?
        var showsUpcomingEpisode: Bool?

        init(legacy: [String: Any] = [:]) {
            autoplay = Self.boolean(legacy["autoplayNextEpisode"])
            display = (legacy[PlaybackNextUpDisplay.storageKey] as? String)
                .flatMap(PlaybackNextUpDisplay.init(rawValue:))?.rawValue
            timeout = Self.integer(legacy[PlaybackNextUpTimeout.storageKey])
                .flatMap(PlaybackNextUpTimeout.init(rawValue:))?.rawValue
            stillWatching = Self.integer(legacy["stillWatchingBehavior"])
                .flatMap(StillWatchingBehavior.init(rawValue:))?.rawValue
        }

        mutating func set(_ edit: PlaybackAutomationEdit) {
            switch edit {
            case .autoplay(let value): autoplay = value
            case .display(let value): display = value.rawValue
            case .timeout(let value): timeout = value.rawValue
            case .stillWatching(let value): stillWatching = value.rawValue
            case .siloWaitForPlayNext(let value): siloWaitForPlayNext = value
            case .siloNextUpCountdown(let value):
                siloNextUpCountdown = value == .off ? nil : value?.rawValue
            case .showUpcomingEpisode(let value): showsUpcomingEpisode = value
            }
        }

        mutating func fillMissing(from other: Record) {
            autoplay = autoplay ?? other.autoplay
            display = display ?? other.display
            timeout = timeout ?? other.timeout
            stillWatching = stillWatching ?? other.stillWatching
            siloWaitForPlayNext = siloWaitForPlayNext ?? other.siloWaitForPlayNext
            siloNextUpCountdown = siloNextUpCountdown ?? other.siloNextUpCountdown
            showsUpcomingEpisode = showsUpcomingEpisode ?? other.showsUpcomingEpisode
        }

        var options: PlaybackAutomationOptions {
            PlaybackAutomationOptions(
                autoplay: autoplay ?? true,
                display: display.flatMap(PlaybackNextUpDisplay.init(rawValue:)) ?? .extended,
                timeout: timeout.flatMap(PlaybackNextUpTimeout.init(rawValue:)) ?? .sevenSeconds,
                stillWatching: stillWatching.flatMap(StillWatchingBehavior.init(rawValue:)) ?? .disabled,
                siloWaitForPlayNext: siloWaitForPlayNext,
                siloNextUpCountdown: siloNextUpCountdown.flatMap { value in
                    value > 0 ? PlaybackNextUpTimeout(rawValue: value) : nil
                },
                showsUpcomingEpisode: showsUpcomingEpisode ?? true
            )
        }

        private static func boolean(_ value: Any?) -> Bool? {
            if let value = value as? Bool { return value }
            switch (value as? String)?.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        }

        private static func integer(_ value: Any?) -> Int? {
            if let value = value as? Int { return value }
            return (value as? String).flatMap { Int($0) }
        }
    }

    private var profiles: [String: Record] = [:]
    private var legacyOwner: String?

    init(data: Data?) {
        if let data, let saved = try? JSONDecoder().decode(Self.self, from: data) { self = saved }
    }

    var data: Data? { try? JSONEncoder().encode(self) }

    func options(for scope: String, arguments: [String: Any] = [:]) -> PlaybackAutomationOptions {
        var result = Record(legacy: arguments)
        result.fillMissing(from: profiles[scope] ?? Record())
        return result.options
    }

    mutating func set(_ edit: PlaybackAutomationEdit, for scope: String) {
        profiles[scope, default: Record()].set(edit)
    }

    mutating func adoptLegacy(_ values: [String: Any], for scope: String) -> Bool {
        guard legacyOwner == nil, scope != Self.demoScope, !scope.isEmpty else { return false }
        profiles[scope, default: Record()].fillMissing(from: Record(legacy: values))
        legacyOwner = scope
        return true
    }
}
