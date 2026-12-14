import Foundation

enum MoonbaseActivityGrouping {
    static let field = "mergeContinueWatchingNextUp"

    static func supports(_ server: ServerKind) -> Bool {
        server == .jellyfin || server == .emby
    }

    fileprivate static func value(in profile: [String: Any]) throws -> Bool? {
        let values = profile.filter { $0.key.caseInsensitiveCompare(field) == .orderedSame }
        guard values.count <= 1 else { throw MediaServerError.invalidResponse }
        guard let raw = values.first?.value, !(raw is NSNull) else { return nil }
        guard let flag = MoonbaseHomeJSON.boolean(field, in: profile) else { throw MediaServerError.invalidResponse }
        return flag
    }
}

struct MoonbaseActivityGroupingPublication {
    let merged: Bool
    let profile: MoonbaseHomeDeviceProfile
    fileprivate let session: ServerSession
    fileprivate let snapshot: MoonbaseActivityGroupingSnapshot
}

private struct MoonbaseActivityGroupingSnapshot: Equatable {
    let revision: Int64
    let hasDeviceProfile: Bool
    let merged: Bool?

    init(_ settings: [String: Any], profile: MoonbaseHomeDeviceProfile) throws {
        guard let revision = MoonbaseHomeJSON.positiveRevision(in: settings) else {
            throw MoonbaseActivityGroupingError.missingRevision
        }
        let matches = settings.filter { $0.key.caseInsensitiveCompare(profile.rawValue) == .orderedSame }
        guard matches.count <= 1 else { throw MediaServerError.invalidResponse }
        let raw = matches.first?.value
        guard raw == nil || raw is NSNull || raw is [String: Any] else { throw MediaServerError.invalidResponse }
        let fields = raw as? [String: Any]
        self.revision = revision
        hasDeviceProfile = fields != nil
        merged = try MoonbaseActivityGrouping.value(in: fields ?? [:])
    }
}

extension MoonbaseHomeSettingsClient {
    @MainActor
    func readActivityGrouping(profile: MoonbaseHomeDeviceProfile = .current, canSync: () -> Bool) async throws -> Bool? {
        try await requireActivityGroupingCapability(canSync)
        let fields = try await settingsJSON(.resolved(profile))
        try checkGroupingScope(canSync)
        return try MoonbaseActivityGrouping.value(in: fields)
    }

    @MainActor
    func prepareActivityGrouping(_ merged: Bool, profile: MoonbaseHomeDeviceProfile = .current,
                                 canSync: () -> Bool) async throws -> MoonbaseActivityGroupingPublication? {
        try await requireActivityGroupingCapability(canSync)
        let snapshot = try MoonbaseActivityGroupingSnapshot(await settingsJSON(.settings), profile: profile)
        try checkGroupingScope(canSync)
        guard snapshot.merged != merged else { return nil }
        return MoonbaseActivityGroupingPublication(merged: merged, profile: profile, session: server.session, snapshot: snapshot)
    }

    @MainActor
    func publishActivityGrouping(_ approved: MoonbaseActivityGroupingPublication, canSync: () -> Bool) async throws {
        guard server.session == approved.session else { throw CancellationError() }
        try await requireActivityGroupingCapability(canSync)
        let current = try MoonbaseActivityGroupingSnapshot(await settingsJSON(.settings), profile: approved.profile)
        try checkGroupingScope(canSync)
        guard current == approved.snapshot else { throw MoonbaseActivityGroupingError.changed }

        let response = try await settingsJSON(.publishActivityGrouping(approved.profile, approved.merged))
        try checkGroupingScope(canSync)
        guard MoonbaseHomeJSON.boolean("success", in: response) == true else { throw MediaServerError.invalidResponse }
        let stored = try MoonbaseActivityGroupingSnapshot(await settingsJSON(.settings), profile: approved.profile)
        try checkGroupingScope(canSync)
        guard stored.merged == approved.merged else { throw MoonbaseActivityGroupingError.unconfirmed }
    }

    @MainActor
    private func requireActivityGroupingCapability(_ canSync: () -> Bool) async throws {
        try checkGroupingScope(canSync)
        guard MoonbaseActivityGrouping.supports(server.session.kind), try await supportsSettingsSync() else {
            throw MediaServerError.http(403)
        }
        try checkGroupingScope(canSync)
    }

    private func checkGroupingScope(_ canSync: () -> Bool) throws {
        try Task.checkCancellation()
        guard canSync() else { throw CancellationError() }
    }
}

private enum MoonbaseActivityGroupingError: LocalizedError {
    case missingRevision, changed, unconfirmed

    var errorDescription: String? {
        switch self {
        case .missingRevision: "Moonbase needs an existing settings revision before publishing Activity Grouping."
        case .changed: "Moonbase settings changed after review. Review the current grouping before publishing again."
        case .unconfirmed: "Moonbase couldn’t confirm Activity Grouping. Review it again to check the saved value."
        }
    }
}
