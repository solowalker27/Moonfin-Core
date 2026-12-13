import Foundation

private extension VideoPlaybackTimeLayout.Position {
    var moonbaseField: String {
        switch self {
        case .aboveLeft: "playbackTimeAboveLeft"
        case .aboveCenter: "playbackTimeAboveCenter"
        case .aboveRight: "playbackTimeAboveRight"
        case .belowLeft: "playbackTimeBelowLeft"
        case .belowCenter: "playbackTimeBelowCenter"
        case .belowRight: "playbackTimeBelowRight"
        }
    }
}

struct MoonbaseVideoTimeChoices: Equatable {
    typealias Position = VideoPlaybackTimeLayout.Position
    let slots: [Position: VideoPlaybackTimeSlot]

    init(slots: [Position: VideoPlaybackTimeSlot]) {
        self.slots = slots
    }

    init(layout: VideoPlaybackTimeLayout) {
        slots = Dictionary(uniqueKeysWithValues: Position.allCases.map { ($0, layout[$0]) })
    }

    var wire: [String: String] {
        Dictionary(uniqueKeysWithValues: slots.map { ($0.key.moonbaseField, $0.value.rawValue) })
    }

    func apply(to layout: inout VideoPlaybackTimeLayout) {
        for (position, slot) in slots { layout[position] = slot }
    }
}

struct VideoTimelineSyncPreferences {
    static let storageKey = "videoTimelineSyncByProfile"
    private var locations: [String: String]

    init(data: Data) {
        locations = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func isEnabled(for context: MoonbaseFeatureContext) -> Bool {
        locations[context.session.accountID] == location(for: context)
    }

    mutating func setEnabled(_ enabled: Bool, for context: MoonbaseFeatureContext) {
        locations[context.session.accountID] = enabled ? location(for: context) : nil
    }

    var data: Data { (try? JSONEncoder().encode(locations)) ?? Data() }

    private func location(for context: MoonbaseFeatureContext) -> String {
        (context.companion?.baseURL ?? context.session.baseURL).absoluteString
    }
}

struct MoonbaseVideoTimePublication {
    let localChoices: MoonbaseVideoTimeChoices
    let changes: MoonbaseVideoTimeChoices
    fileprivate let scope: MoonbaseFeatureContext
    fileprivate let snapshot: MoonbaseVideoTimeSnapshot
}

private struct MoonbaseVideoTimeSnapshot: Equatable {
    struct Raw: Equatable {
        let revision: Int64
        let hasMobileProfile: Bool
        let slots: [MoonbaseVideoTimeChoices.Position: String]

        init(_ settings: [String: Any]) throws {
            guard let revision = MoonbaseHomeJSON.positiveRevision(in: settings) else {
                throw MoonbaseVideoTimeSyncError.missingRevision
            }
            let profile = MoonbaseHomeJSON.value("mobile", in: settings)
            guard profile == nil || profile is NSNull || profile is [String: Any] else {
                throw MediaServerError.invalidResponse
            }
            let mobile = profile as? [String: Any]
            self.revision = revision
            hasMobileProfile = mobile != nil
            slots = try videoTimeSlots(in: mobile ?? [:])
        }
    }

    let raw: Raw
    let resolved: [MoonbaseVideoTimeChoices.Position: String]

    func changes(from local: MoonbaseVideoTimeChoices) -> MoonbaseVideoTimeChoices {
        MoonbaseVideoTimeChoices(slots: local.slots.filter { position, selection in
            // Opaque values belong to a newer client and should survive older Moonfin writes.
            if let existing = resolved[position] { return VideoPlaybackTimeSlot(rawValue: existing).map { $0 != selection } ?? false }
            return position.defaultSlot != selection
        })
    }
}

private func videoTimeSlots(in profile: [String: Any]) throws -> [MoonbaseVideoTimeChoices.Position: String] {
    var slots: [MoonbaseVideoTimeChoices.Position: String] = [:]
    for position in MoonbaseVideoTimeChoices.Position.allCases {
        guard let value = MoonbaseHomeJSON.value(position.moonbaseField, in: profile), !(value is NSNull) else { continue }
        guard let text = value as? String else { throw MediaServerError.invalidResponse }
        slots[position] = text
    }
    return slots
}

extension MoonbaseHomeSettingsClient {
    @MainActor
    func readVideoPlaybackTime(canSync: () -> Bool) async throws -> MoonbaseVideoTimeChoices {
        try checkPlaybackTimeScope(canSync)
        let resolved = try await settingsJSON(.resolved(.mobile))
        try checkPlaybackTimeScope(canSync)
        return MoonbaseVideoTimeChoices(slots: try videoTimeSlots(in: resolved).compactMapValues(VideoPlaybackTimeSlot.init))
    }

    @MainActor
    func prepareVideoPlaybackTime(_ layout: VideoPlaybackTimeLayout,
                                  canSync: () -> Bool) async throws -> MoonbaseVideoTimePublication {
        guard let scope = MoonbaseFeatureContext(session: server.session, companion: companion) else { throw CancellationError() }
        let snapshot = try await videoTimeSnapshot(canSync: canSync)
        let choices = MoonbaseVideoTimeChoices(layout: layout)
        return MoonbaseVideoTimePublication(localChoices: choices, changes: snapshot.changes(from: choices),
                                            scope: scope, snapshot: snapshot)
    }

    @MainActor
    func publishVideoPlaybackTime(_ approved: MoonbaseVideoTimePublication, canSync: () -> Bool) async throws {
        try checkPlaybackTimeScope(canSync)
        guard MoonbaseFeatureContext(session: server.session, companion: companion) == approved.scope else {
            throw CancellationError()
        }
        guard !approved.changes.slots.isEmpty else { return }
        let current = try await videoTimeSnapshot(canSync: canSync)
        guard current == approved.snapshot else { throw MoonbaseVideoTimeSyncError.changed }
        try checkPlaybackTimeScope(canSync)
        let response = try await settingsJSON(.publishVideoPlaybackTime(approved.changes))
        guard MoonbaseHomeJSON.boolean("success", in: response) == true else { throw MediaServerError.invalidResponse }
        try checkPlaybackTimeScope(canSync)
        let stored = try MoonbaseVideoTimeSnapshot.Raw(await settingsJSON(.settings))
        try checkPlaybackTimeScope(canSync)
        guard approved.changes.slots.allSatisfy({ stored.slots[$0.key] == $0.value.rawValue }) else {
            throw MoonbaseVideoTimeSyncError.unconfirmed
        }
    }

    @MainActor
    private func videoTimeSnapshot(canSync: () -> Bool) async throws -> MoonbaseVideoTimeSnapshot {
        try checkPlaybackTimeScope(canSync)
        let before = try MoonbaseVideoTimeSnapshot.Raw(await settingsJSON(.settings))
        try checkPlaybackTimeScope(canSync)
        let resolved = try videoTimeSlots(in: await settingsJSON(.resolved(.mobile)))
        try checkPlaybackTimeScope(canSync)
        let after = try MoonbaseVideoTimeSnapshot.Raw(await settingsJSON(.settings))
        try checkPlaybackTimeScope(canSync)
        guard before == after else { throw MoonbaseVideoTimeSyncError.changed }
        return MoonbaseVideoTimeSnapshot(raw: after, resolved: resolved)
    }
}

private enum MoonbaseVideoTimeSyncError: LocalizedError {
    case missingRevision, changed, unconfirmed

    var errorDescription: String? {
        switch self {
        case .missingRevision: "Moonbase needs an existing settings revision before it can publish Video Timeline labels."
        case .changed: "Moonbase settings changed during sync. Review the latest changes and try again."
        case .unconfirmed: "Moonbase couldn’t confirm the Video Timeline labels. Publish again to check the saved values."
        }
    }
}
