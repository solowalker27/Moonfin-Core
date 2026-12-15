import Foundation
import SwiftUI

enum AdministrationJellyfinTunerError: Error {
    case sourceRequired, invalidText, invalidCount, invalidBitrate, invalidHDHomeRunAddress
    case m3uUnavailable, hdHomeRunUnavailable, discoveryChanged, unconfirmed, removalUnconfirmed

    var description: LocalizedStringResource {
        switch self {
        case .sourceRequired: "Enter a file or URL."
        case .invalidText: "Enter each text value on one line."
        case .invalidCount: "Enter a whole connection limit of zero or more."
        case .invalidBitrate: "Enter a fallback bitrate between 0 and 2147.483647 Mbps."
        case .invalidHDHomeRunAddress: "Enter a valid HDHomeRun IP address or HTTP URL."
        case .m3uUnavailable: "The server does not currently offer M3U tuners."
        case .hdHomeRunUnavailable: "The server does not currently offer HDHomeRun tuners."
        case .discoveryChanged: "Discovered tuner changed or is no longer available"
        case .unconfirmed: "The server did not confirm the tuner save. Refresh the tuner list before trying again."
        case .removalUnconfirmed: "The server did not confirm the tuner removal. Refresh the tuner list before trying again."
        }
    }
}

enum AdministrationJellyfinTunerField: String, CaseIterable {
    case url = "Url"
    case friendlyName = "FriendlyName"
    case userAgent = "UserAgent"
    case deviceID = "DeviceId"
    case tunerCount = "TunerCount"
    case maxBitrate = "FallbackMaxStreamingBitrate"
    case allowFmp4 = "AllowFmp4TranscodingContainer"
    case allowStreamSharing = "AllowStreamSharing"
    case enableLooping = "EnableStreamLooping"
    case ignoreDts = "IgnoreDts"
    case readAtNativeFramerate = "ReadAtNativeFramerate"
    case importFavoritesOnly = "ImportFavoritesOnly"
    case allowHWTranscoding = "AllowHWTranscoding"

    static func bitrateText(_ value: Int) -> String {
        if value <= 0 { return "30" }
        if value.isMultiple(of: 1_000_000) { return String(value / 1_000_000) }
        return String(Double(value) / 1_000_000)
    }

    static func bitrate(_ input: String) throws -> Int {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let rate = Double(text.isEmpty ? "30" : text), rate >= 0,
              let bits = Int32(exactly: (rate * 1_000_000).rounded()) else {
            throw AdministrationJellyfinTunerError.invalidBitrate
        }
        return Int(bits)
    }

    static func singleLine(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AdministrationJellyfinTunerError.invalidText
        }
        return value
    }
}

enum AdministrationJellyfinTunerKind: String, Sendable {
    case m3u
    case hdHomeRun = "hdhomerun"

    var unavailable: AdministrationJellyfinTunerError {
        switch self {
        case .m3u: .m3uUnavailable
        case .hdHomeRun: .hdHomeRunUnavailable
        }
    }
}

struct AdministrationJellyfinDiscoveredTuner: Identifiable, Sendable {
    let deviceID: String
    let address: String
    let name: String
    fileprivate let accountID: String
    fileprivate let normalizedAddress: String
    fileprivate let tunerCount: Int?

    var id: String { deviceID.lowercased() }

    var draft: AdministrationHDHomeRunTunerDraft {
        var draft = AdministrationHDHomeRunTunerDraft()
        draft.address = address
        draft.friendlyName = name
        return draft
    }

    fileprivate func matches(_ other: Self) -> Bool {
        id == other.id && normalizedAddress == other.normalizedAddress && accountID == other.accountID
    }
}

struct AdministrationM3UTunerDraft: Equatable, Sendable {
    var url = ""
    var friendlyName = ""
    var userAgent = ""
    var tunerCount = ""
    var maxBitrateMbps = ""
    var allowFmp4 = false
    var allowStreamSharing = true
    var enableLooping = false
    var ignoreDts = true
    var readAtNativeFramerate = true

    init() {}

    fileprivate init(values: [String: Any]) {
        url = values[AdministrationJellyfinTunerField.url.rawValue] as? String ?? ""
        friendlyName = values[AdministrationJellyfinTunerField.friendlyName.rawValue] as? String ?? ""
        userAgent = values[AdministrationJellyfinTunerField.userAgent.rawValue] as? String ?? ""
        tunerCount = String(values[AdministrationJellyfinTunerField.tunerCount.rawValue] as? Int ?? 0)
        maxBitrateMbps = AdministrationJellyfinTunerField.bitrateText(values[AdministrationJellyfinTunerField.maxBitrate.rawValue] as? Int ?? 0)
        allowFmp4 = values[AdministrationJellyfinTunerField.allowFmp4.rawValue] as? Bool ?? false
        allowStreamSharing = values[AdministrationJellyfinTunerField.allowStreamSharing.rawValue] as? Bool ?? true
        enableLooping = values[AdministrationJellyfinTunerField.enableLooping.rawValue] as? Bool ?? false
        ignoreDts = values[AdministrationJellyfinTunerField.ignoreDts.rawValue] as? Bool ?? true
        readAtNativeFramerate = values[AdministrationJellyfinTunerField.readAtNativeFramerate.rawValue] as? Bool ?? true
    }

    private var flags: [AdministrationJellyfinTunerField: Bool] {
        [.allowFmp4: allowFmp4, .allowStreamSharing: allowStreamSharing, .enableLooping: enableLooping,
         .ignoreDts: ignoreDts, .readAtNativeFramerate: readAtNativeFramerate]
    }

    fileprivate func edits(from original: Self?) throws -> [AdministrationJellyfinTunerField: AdministrationConfigurationEdit] {
        let source = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw AdministrationJellyfinTunerError.sourceRequired }
        var edits: [AdministrationJellyfinTunerField: AdministrationConfigurationEdit] = [:]
        if original?.url != url {
            edits[.url] = .string(try AdministrationJellyfinTunerField.singleLine(source))
        }
        if original?.friendlyName != friendlyName {
            let name = try AdministrationJellyfinTunerField.singleLine(friendlyName)
            edits[.friendlyName] = name.isEmpty ? .null : .string(name)
        }
        if original?.userAgent != userAgent {
            let agent = try AdministrationJellyfinTunerField.singleLine(userAgent)
            edits[.userAgent] = agent.isEmpty ? .null : .string(agent)
        }
        if original?.tunerCount != tunerCount {
            let text = tunerCount.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let count = Int32(text.isEmpty ? "0" : text), count >= 0 else {
                throw AdministrationJellyfinTunerError.invalidCount
            }
            edits[.tunerCount] = .integer(Int(count))
        }
        if original?.maxBitrateMbps != maxBitrateMbps {
            edits[.maxBitrate] = .integer(try AdministrationJellyfinTunerField.bitrate(maxBitrateMbps))
        }
        for (field, value) in flags where original?.flags[field] != value {
            edits[field] = .bool(value)
        }
        return edits
    }

}

struct AdministrationJellyfinTuner: Identifiable, Sendable {
    let id: String
    let type: String
    let draft: AdministrationM3UTunerDraft
    let hdHomeRunDraft: AdministrationHDHomeRunTunerDraft?
    fileprivate let accountID: String
    fileprivate let baseline: [AdministrationJellyfinTunerField: Data]

    var displaySource: String { administrationLiveTVDisplayLocation(draft.url) }

    func matchesSavedDevice(_ other: Self) -> Bool {
        id == other.id && type == other.type && accountID == other.accountID
            && baseline[.deviceID] == other.baseline[.deviceID] && baseline[.url] == other.baseline[.url]
    }

    init?(values: [String: Any], accountID: String) throws {
        guard let id = values["Id"] as? String, !id.isEmpty, let type = values["Type"] as? String else { return nil }
        self.id = id
        self.type = type
        self.accountID = accountID
        draft = AdministrationM3UTunerDraft(values: values)
        hdHomeRunDraft = type == AdministrationJellyfinTunerKind.hdHomeRun.rawValue ? AdministrationHDHomeRunTunerDraft(values: values) : nil
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationJellyfinTunerField.allCases, in: values)
    }
}

struct AdministrationJellyfinTunerInventory: Sendable {
    let hosts: [AdministrationJellyfinTuner]
    let advertised: Set<AdministrationJellyfinTunerKind>

    var supportsM3U: Bool { advertised.contains(.m3u) }
    var supportsHDHomeRun: Bool { advertised.contains(.hdHomeRun) }

    func canEdit(_ tuner: AdministrationJellyfinTuner) -> Bool {
        guard let kind = AdministrationJellyfinTunerKind(rawValue: tuner.type) else { return false }
        return advertised.contains(kind) && canRemove(tuner)
    }

    func canRemove(_ tuner: AdministrationJellyfinTuner) -> Bool {
        !tuner.type.isEmpty && hosts.filter { $0.id == tuner.id }.count == 1
    }
}

extension ServerAdministrationClient {
    private static let tunerRoute = ["LiveTv", "TunerHosts"]

    func jellyfinTunerAdministration(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationJellyfinTunerInventory {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let rows = try await jellyfinTunerRows(isCurrent: isCurrent)
        let hosts = try rows.compactMap { try AdministrationJellyfinTuner(values: $0, accountID: currentAccountID) }
        let advertised: Set<AdministrationJellyfinTunerKind>
        do { advertised = try await jellyfinTunerKinds(isCurrent: isCurrent) }
        catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { throw error }
            advertised = []
        }
        return AdministrationJellyfinTunerInventory(hosts: hosts, advertised: advertised)
    }

    func saveJellyfinM3UTuner(_ draft: AdministrationM3UTunerDraft, replacing original: AdministrationJellyfinTuner?,
                             isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationJellyfinTuner {
        guard providerKind == .jellyfin, original == nil || original?.type == "m3u" else {
            throw AdministrationConfigurationError.unsupported
        }
        guard !Task.isCancelled, await isCurrent(), original == nil || original?.accountID == currentAccountID else {
            throw CancellationError()
        }
        let edits = try draft.edits(from: original?.draft)
        return try await saveJellyfinTuner(.m3u, edits: edits, replacing: original, isCurrent: isCurrent)
    }

    func saveJellyfinHDHomeRunTuner(_ draft: AdministrationHDHomeRunTunerDraft, replacing original: AdministrationJellyfinTuner?,
                                   discovered: AdministrationJellyfinDiscoveredTuner? = nil,
                                   isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationJellyfinTuner {
        guard providerKind == .jellyfin, original == nil || original?.hdHomeRunDraft != nil else {
            throw AdministrationConfigurationError.unsupported
        }
        guard !Task.isCancelled, await isCurrent(), original == nil || original?.accountID == currentAccountID else {
            throw CancellationError()
        }
        if let discovered {
            guard discovered.accountID == currentAccountID else { throw CancellationError() }
            guard original == nil, draft.address == discovered.address else { throw AdministrationJellyfinTunerError.discoveryChanged }
        }
        let edits = try draft.edits(from: original?.hdHomeRunDraft)
        return try await saveJellyfinTuner(.hdHomeRun, edits: edits, replacing: original, discovered: discovered, isCurrent: isCurrent)
    }

    private func saveJellyfinTuner(_ kind: AdministrationJellyfinTunerKind,
                                   edits: [AdministrationJellyfinTunerField: AdministrationConfigurationEdit],
                                   replacing original: AdministrationJellyfinTuner?,
                                   discovered: AdministrationJellyfinDiscoveredTuner? = nil,
                                   isCurrent: @escaping CurrentScope) async throws -> AdministrationJellyfinTuner {
        if let original, edits.isEmpty { return original }
        guard try await jellyfinTunerKinds(isCurrent: isCurrent).contains(kind) else { throw kind.unavailable }
        var values: [String: Any]
        if let original {
            let rows = try await jellyfinTunerRows(requiringCompleteInventory: kind == .hdHomeRun, isCurrent: isCurrent)
            // Jellyfin replaces tuner IDs case-insensitively. Reject collisions before an HDHomeRun write.
            let matches = rows.filter { row in
                let id = row["Id"] as? String
                if kind == .hdHomeRun { return id?.caseInsensitiveCompare(original.id) == .orderedSame }
                return id == original.id
            }
            guard matches.count == 1, let row = matches.first,
                  let current = try AdministrationJellyfinTuner(values: row, accountID: currentAccountID),
                  current.type == original.type, current.baseline[.deviceID] == original.baseline[.deviceID],
                  kind != .hdHomeRun || current.matchesSavedDevice(original) else {
                throw AdministrationConfigurationError.changed
            }
            values = row
        } else if let discovered {
            let fresh = try await jellyfinHDHomeRunDiscoveries(isCurrent: isCurrent)
            guard let confirmed = fresh.first(where: { $0.matches(discovered) }) else {
                throw AdministrationJellyfinTunerError.discoveryChanged
            }
            let configured = try await jellyfinTunerRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard !isConfigured(discovered, in: configured) else { throw AdministrationJellyfinTunerError.discoveryChanged }
            values = ["Type": kind.rawValue, "DeviceId": discovered.deviceID]
            if let count = confirmed.tunerCount { values["TunerCount"] = count }
        } else if kind == .m3u {
            values = ["Type": kind.rawValue, "DeviceId": NSNull(), "ImportFavoritesOnly": false, "AllowHWTranscoding": false]
        } else {
            values = ["Type": kind.rawValue, "DeviceId": NSNull()]
        }
        let changed = try AdministrationConfigurationDocument.merge(edits, baseline: original?.baseline ?? [:], into: &values)
        if let original, !changed { return original }
        let payload = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        let saved: AdministrationJellyfinTuner
        do {
            let data = try await administrationRequest(path: Self.tunerRoute, method: "POST", body: payload,
                                                       contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
            guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let response = try AdministrationJellyfinTuner(values: document, accountID: currentAccountID),
                  response.type == kind.rawValue, original == nil || response.id == original?.id else {
                throw AdministrationJellyfinTunerError.unconfirmed
            }
            if let discovered {
                guard let assignedDevice = document["DeviceId"] as? String,
                      assignedDevice.caseInsensitiveCompare(discovered.deviceID) == .orderedSame else {
                    throw AdministrationJellyfinTunerError.unconfirmed
                }
            }
            saved = response
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            throw AdministrationJellyfinTunerError.unconfirmed
        }
        if kind == .hdHomeRun {
            var fields = Array(edits.keys)
            if discovered != nil, values["TunerCount"] != nil { fields.append(.tunerCount) }
            return try await confirmJellyfinHDHomeRunSave(saved, fields: fields, requested: values, isCurrent: isCurrent)
        }
        return saved
    }

    private func confirmJellyfinHDHomeRunSave(_ saved: AdministrationJellyfinTuner, fields: [AdministrationJellyfinTunerField],
                                             requested: [String: Any], isCurrent: @escaping CurrentScope) async throws
        -> AdministrationJellyfinTuner {
        do {
            let rows = try await jellyfinTunerRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            let matches = rows.filter { ($0["Id"] as? String)?.caseInsensitiveCompare(saved.id) == .orderedSame }
            let expected = try AdministrationConfigurationDocument.fragments(fields, in: requested)
            let null = Data("null".utf8)
            guard matches.count == 1, let row = matches.first,
                  let current = try AdministrationJellyfinTuner(values: row, accountID: currentAccountID),
                  current.matchesSavedDevice(saved),
                  fields.allSatisfy({ expected[$0] == current.baseline[$0] || (expected[$0] == null && current.baseline[$0] == nil) })
            else { throw AdministrationJellyfinTunerError.unconfirmed }
            return current
        } catch {
            if error is CancellationError || administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationJellyfinTunerError.unconfirmed
        }
    }

    func removeJellyfinTuner(_ tuner: AdministrationJellyfinTuner, isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationJellyfinTuner] {
        guard providerKind == .jellyfin, !tuner.type.isEmpty else { throw AdministrationConfigurationError.unsupported }
        guard tuner.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let rows = try await jellyfinTunerRows(isCurrent: isCurrent)
        let matches = rows.filter { $0["Id"] as? String == tuner.id }
        let identity: [AdministrationJellyfinTunerField] = [.deviceID, .url, .friendlyName]
        guard matches.count == 1, let row = matches.first,
              let current = try AdministrationJellyfinTuner(values: row, accountID: currentAccountID),
              current.type == tuner.type, identity.allSatisfy({ current.baseline[$0] == tuner.baseline[$0] }) else {
            throw AdministrationConfigurationError.changed
        }
        do {
            _ = try await administrationRequest(path: Self.tunerRoute, query: [URLQueryItem(name: "id", value: tuner.id)],
                                                method: "DELETE", isCurrent: isCurrent, cacheControl: "no-store")
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            // The server may have applied the removal before the connection failed.
        }
        do {
            let remaining = try await jellyfinTunerRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard !remaining.contains(where: { $0["Id"] as? String == tuner.id }) else {
                throw AdministrationJellyfinTunerError.removalUnconfirmed
            }
            return try remaining.compactMap { try AdministrationJellyfinTuner(values: $0, accountID: currentAccountID) }
        } catch {
            if error is CancellationError || administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationJellyfinTunerError.removalUnconfirmed
        }
    }

    func jellyfinLiveTVConfiguration(isCurrent: @escaping CurrentScope) async throws -> [String: Any] {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["System", "Configuration", "livetv"],
                                                   isCurrent: isCurrent, cacheControl: "no-store")
        guard let configuration = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return configuration
    }

    private func jellyfinTunerRows(requiringCompleteInventory: Bool = false,
                                   isCurrent: @escaping CurrentScope) async throws -> [[String: Any]] {
        let configuration = try await jellyfinLiveTVConfiguration(isCurrent: isCurrent)
        guard let stored = configuration["TunerHosts"], !(stored is NSNull) else {
            if requiringCompleteInventory { throw MediaServerError.invalidResponse }
            return []
        }
        guard let hosts = stored as? [Any] else { throw MediaServerError.invalidResponse }
        let rows = hosts.compactMap { $0 as? [String: Any] }
        let complete = rows.count == hosts.count && rows.allSatisfy {
            ($0["Id"] as? String)?.isEmpty == false && $0["Type"] is String
        }
        if requiringCompleteInventory, !complete { throw MediaServerError.invalidResponse }
        return rows
    }

    func jellyfinDiscoverHDHomeRunTuners(isCurrent: @escaping CurrentScope = { true }) async throws
        -> [AdministrationJellyfinDiscoveredTuner] {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard try await jellyfinTunerKinds(isCurrent: isCurrent).contains(.hdHomeRun) else {
            throw AdministrationJellyfinTunerError.hdHomeRunUnavailable
        }
        let discoveries = try await jellyfinHDHomeRunDiscoveries(isCurrent: isCurrent)
        guard !discoveries.isEmpty else { return [] }
        let configured = try await jellyfinTunerRows(requiringCompleteInventory: true, isCurrent: isCurrent)
        return discoveries.filter { !isConfigured($0, in: configured) }
    }

    private func jellyfinHDHomeRunDiscoveries(isCurrent: @escaping CurrentScope) async throws
        -> [AdministrationJellyfinDiscoveredTuner] {
        let data = try await administrationRequest(path: ["LiveTv", "Tuners", "Discover"],
                                                    query: [URLQueryItem(name: "NewDevicesOnly", value: "true")],
                                                    isCurrent: isCurrent, cacheControl: "no-store")
        guard let records = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw MediaServerError.invalidResponse }
        let candidates: [AdministrationJellyfinDiscoveredTuner] = records.compactMap { record in
            guard let row = record as? [String: Any], row["Type"] as? String == AdministrationJellyfinTunerKind.hdHomeRun.rawValue,
                  row["Id"] == nil || row["Id"] is NSNull || (row["Id"] as? String)?.isEmpty == true,
                  let deviceID = row["DeviceId"] as? String, !deviceID.isEmpty,
                  deviceID.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  let address = row["Url"] as? String, let normalized = AdministrationHDHomeRunTunerDraft.normalizedAddress(address)
            else { return nil }
            let name = (try? AdministrationJellyfinTunerField.singleLine(row["FriendlyName"] as? String ?? "")) ?? ""
            let tunerCount = (row["TunerCount"] as? Int).flatMap { (0...Int(Int32.max)).contains($0) ? $0 : nil }
            return AdministrationJellyfinDiscoveredTuner(deviceID: deviceID, address: address, name: name,
                                                         accountID: currentAccountID, normalizedAddress: normalized,
                                                         tunerCount: tunerCount)
        }
        let byID = Dictionary(grouping: candidates, by: \.id)
        let byAddress = Dictionary(grouping: candidates, by: \.normalizedAddress)
        var seen: Set<String> = []
        return candidates.filter { candidate in
            byID[candidate.id]?.allSatisfy { $0.normalizedAddress == candidate.normalizedAddress } == true
                && byAddress[candidate.normalizedAddress]?.allSatisfy { $0.id == candidate.id } == true
                && seen.insert(candidate.id).inserted
        }
    }

    private func isConfigured(_ device: AdministrationJellyfinDiscoveredTuner, in rows: [[String: Any]]) -> Bool {
        rows.contains { row in
            let sameDevice = (row["DeviceId"] as? String)?.caseInsensitiveCompare(device.deviceID) == .orderedSame
            let address = (row["Url"] as? String).flatMap(AdministrationHDHomeRunTunerDraft.normalizedAddress)
            let sameKind = (row["Type"] as? String)?.caseInsensitiveCompare(AdministrationJellyfinTunerKind.hdHomeRun.rawValue) == .orderedSame
            return sameDevice || (sameKind && address == device.normalizedAddress)
        }
    }

    private func jellyfinTunerKinds(isCurrent: @escaping CurrentScope) async throws -> Set<AdministrationJellyfinTunerKind> {
        struct TunerType: Decodable {
            let id: String?
            enum CodingKeys: String, CodingKey { case id = "Id" }
        }
        do {
            let data = try await administrationRequest(path: Self.tunerRoute + ["Types"], isCurrent: isCurrent)
            let rows = (try? JSONDecoder().decode([TunerType].self, from: data)) ?? []
            return Set(rows.compactMap { $0.id.flatMap(AdministrationJellyfinTunerKind.init(rawValue:)) })
        } catch MediaServerError.http(404) {
            return []
        }
    }
}

struct AdministrationJellyfinTunersView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var inventory: AdministrationJellyfinTunerInventory?
    @State private var failure: LocalizedStringResource?
    @State private var revision = 0
    @State private var removalCandidate: AdministrationJellyfinTuner?
    @State private var confirmingRemoval = false
    @State private var removal: Task<Void, Never>?
    @State private var refreshRequired = false
    @State private var inventoryLoadGeneration = 0
    @State private var discovering: Task<Void, Never>?
    @State private var discovered: [AdministrationJellyfinDiscoveredTuner] = []
    @State private var discoveryFinished = false
    @State private var discoveryFailure: LocalizedStringResource?

    var body: some View {
        List {
            if !isCurrent() {
                unavailable("Administrator Access Required")
            } else if let inventory {
                if let failure {
                    Section {
                        unavailable(failure)
                        if refreshRequired {
                            Button("Refresh Tuner List") { revision += 1 }
                        }
                    }
                }
                if removal != nil { ProgressView("Removing tuner device…") }
                Section {
                    if inventory.hosts.isEmpty {
                        Text("No tuner hosts configured").foregroundStyle(.secondary)
                    }
                    ForEach(Array(inventory.hosts.enumerated()), id: \.offset) { _, tuner in
                        inventoryRow(tuner, inventory: inventory)
                    }
                }
                if !inventory.advertised.isEmpty && !refreshRequired {
                    Section {
                        if inventory.supportsM3U {
                            NavigationLink {
                                AdministrationM3UTunerEditor(client: client, isCurrent: isCurrent) { revision += 1 }
                            } label: {
                                Label("Add M3U Tuner", systemImage: "plus")
                            }
                            .accessibilityIdentifier("admin.livetv.tuner.add")
                        }
                        if inventory.supportsHDHomeRun {
                            NavigationLink {
                                AdministrationHDHomeRunTunerEditor(client: client, isCurrent: isCurrent) { revision += 1 }
                            } label: {
                                Label("Add HDHomeRun Tuner", systemImage: "plus")
                            }
                            .accessibilityIdentifier("admin.livetv.tuner.add.hdhomerun")
                        }
                    }
                }
                if inventory.supportsHDHomeRun && !refreshRequired {
                    discoverySection
                }
            } else if let failure {
                unavailable(failure)
            } else {
                ProgressView("Loading Tuners…")
            }
        }
        .navigationTitle("Tuner Devices")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || removal != nil)
            }
        }
        .disabled(removal != nil)
        .alert("Delete tuner device", isPresented: $confirmingRemoval, presenting: removalCandidate) { tuner in
            Button("Cancel", role: .cancel) { removalCandidate = nil }
            Button("Delete", role: .destructive) { remove(tuner) }
        } message: { tuner in
            let name = tuner.draft.friendlyName.isEmpty ? tuner.displaySource : tuner.draft.friendlyName
            Text("Delete \(name.isEmpty ? tuner.type : name) from this server?")
        }
        .task(id: revision) { await loadInventory() }
        .onDisappear {
            removal?.cancel()
            discovering?.cancel()
        }
        #if os(iOS)
        .refreshable { await loadInventory() }
        #endif
    }

    private var discoverySection: some View {
        Section {
            Button("Detect my devices", systemImage: "dot.radiowaves.left.and.right", action: discover)
                .disabled(discovering != nil)
                .accessibilityIdentifier("admin.livetv.tuner.discover")
            if discovering != nil {
                ProgressView("Discovering tuner devices…")
            } else if let discoveryFailure {
                unavailable(discoveryFailure)
            } else if discoveryFinished && discovered.isEmpty {
                Text("No new devices found").foregroundStyle(.secondary)
            }
            ForEach(discovered) { device in
                NavigationLink {
                    AdministrationHDHomeRunTunerEditor(client: client, discovered: device, isCurrent: isCurrent) {
                        discovered = []
                        discoveryFinished = false
                        revision += 1
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: device.name.isEmpty ? device.address : device.name)
                            if !device.name.isEmpty {
                                Text(verbatim: device.address).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                    }
                }
                .accessibilityHint("Opens the tuner to review before adding.")
                .accessibilityIdentifier("admin.livetv.tuner.discovered.\(device.id).add")
            }
        }
    }

    private func discover() {
        guard isCurrent(), discovering == nil, !refreshRequired, inventory?.supportsHDHomeRun == true else { return }
        discovered = []
        discoveryFinished = false
        discoveryFailure = nil
        discovering = Task {
            defer { discovering = nil }
            do {
                let results = try await client.jellyfinDiscoverHDHomeRunTuners(isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                discovered = results
                discoveryFinished = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                discoveryFailure = administrationLiveTVAccessDenied(error) ? "Administrator Access Required" : "Could not discover tuner devices"
            }
        }
    }

    private func inventoryRow(_ tuner: AdministrationJellyfinTuner, inventory: AdministrationJellyfinTunerInventory) -> some View {
        Group {
            if inventory.canEdit(tuner) && !refreshRequired {
                NavigationLink {
                    if tuner.hdHomeRunDraft != nil {
                        AdministrationHDHomeRunTunerEditor(client: client, original: tuner, isCurrent: isCurrent) { revision += 1 }
                    } else {
                        AdministrationM3UTunerEditor(client: client, original: tuner, isCurrent: isCurrent) { revision += 1 }
                    }
                } label: {
                    tunerRow(tuner)
                }
                .accessibilityIdentifier("admin.livetv.tuner.edit.\(tuner.id)")
            } else {
                tunerRow(tuner)
                    #if os(tvOS)
                    .focusable(inventory.canRemove(tuner) && !refreshRequired)
                    #endif
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if inventory.canRemove(tuner) && !refreshRequired {
                removalAction(tuner)
                    .tint(.red)
            }
        }
        #else
        .contextMenu {
            if inventory.canRemove(tuner) && !refreshRequired {
                removalAction(tuner, role: .destructive)
            }
        }
        #endif
    }

    private func removalAction(_ tuner: AdministrationJellyfinTuner, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard isCurrent(), removal == nil, !refreshRequired else { return }
            removalCandidate = tuner
            confirmingRemoval = true
        } label: {
            Label("Delete tuner device", systemImage: "trash")
        }
        .accessibilityIdentifier("admin.livetv.tuner.delete.\(tuner.id)")
    }

    private func remove(_ tuner: AdministrationJellyfinTuner) {
        removalCandidate = nil
        guard isCurrent(), removal == nil, !refreshRequired, let inventory, inventory.canRemove(tuner) else { return }
        inventoryLoadGeneration += 1
        failure = nil
        removal = Task {
            defer { removal = nil }
            do {
                let remaining = try await client.removeJellyfinTuner(tuner, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                self.inventory = AdministrationJellyfinTunerInventory(hosts: remaining, advertised: inventory.advertised)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    self.inventory = nil
                    failure = "Administrator Access Required"
                } else if case AdministrationConfigurationError.changed = error {
                    refreshRequired = true
                    failure = "Tuner changed on the server"
                } else if case AdministrationJellyfinTunerError.removalUnconfirmed = error {
                    refreshRequired = true
                    failure = AdministrationJellyfinTunerError.removalUnconfirmed.description
                } else {
                    failure = "Could not remove tuner device"
                }
            }
        }
    }

    private func tunerRow(_ tuner: AdministrationJellyfinTuner) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if !tuner.draft.friendlyName.isEmpty { Text(verbatim: tuner.draft.friendlyName) }
                else if tuner.type == "m3u" { Text("M3U Tuner") }
                else if tuner.hdHomeRunDraft != nil { Text("HDHomeRun") }
                else { Text(verbatim: tuner.type) }
                if !tuner.displaySource.isEmpty {
                    Text(verbatim: tuner.displaySource)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: "tv")
        }
    }

    private func unavailable(_ title: LocalizedStringResource) -> some View {
        Label { Text(title) } icon: { Image(systemName: "exclamationmark.circle") }
    }

    private func loadInventory() async {
        guard isCurrent(), removal == nil else { return }
        inventoryLoadGeneration += 1
        let generation = inventoryLoadGeneration
        do {
            let loaded = try await client.jellyfinTunerAdministration(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), inventoryLoadGeneration == generation else { return }
            inventory = loaded
            refreshRequired = false
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), inventoryLoadGeneration == generation else { return }
            inventory = nil
            failure = administrationLiveTVAccessDenied(error) ? "Administrator Access Required" : "Could not load tuner devices"
        }
    }
}

private struct AdministrationM3UTunerEditor: View {
    let client: ServerAdministrationClient
    let original: AdministrationJellyfinTuner?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let reload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: AdministrationM3UTunerDraft
    @State private var saving: Task<Void, Never>?
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var needsRefresh = false
    @State private var browsingFile = false

    init(client: ServerAdministrationClient, original: AdministrationJellyfinTuner? = nil,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope, reload: @escaping () -> Void) {
        self.client = client
        self.original = original
        self.isCurrent = isCurrent
        self.reload = reload
        _draft = State(initialValue: original?.draft ?? AdministrationM3UTunerDraft())
    }

    private var canSave: Bool {
        guard saving == nil, !needsRefresh, !denied, isCurrent(),
              let edits = try? draft.edits(from: original?.draft) else { return false }
        return !edits.isEmpty
    }

    private var canBrowseFile: Bool {
        saving == nil && !needsRefresh && !denied && isCurrent()
    }

    private var title: LocalizedStringResource {
        original == nil ? "Add tuner device" : "Edit tuner device"
    }

    var body: some View {
        Form {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let failure {
                    Section {
                        Label { Text(failure) } icon: { Image(systemName: "exclamationmark.circle") }
                        if needsRefresh {
                            Button("Refresh Tuner List", action: returnToInventory)
                        }
                    }
                }
                Section {
                    LabeledContent("Tuner type") { Text("M3U Tuner") }
                        .accessibilityIdentifier("admin.livetv.tuner.type.m3u")
                    TextField("File or URL", text: $draft.url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("admin.livetv.tuner.field.Url")
                    Button("Browse Server Files", systemImage: "folder") {
                        guard canBrowseFile else { return }
                        browsingFile = true
                    }
                    .disabled(!canBrowseFile)
                    .accessibilityIdentifier("admin.livetv.tuner.browseFile")
                    TextField("Friendly name", text: $draft.friendlyName)
                        .accessibilityIdentifier("admin.livetv.tuner.field.FriendlyName")
                    TextField("User agent", text: $draft.userAgent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("admin.livetv.tuner.field.UserAgent")
                }
                Section {
                    TextField("Simultaneous connection limit", text: $draft.tunerCount, prompt: Text("0"))
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .accessibilityIdentifier("admin.livetv.tuner.field.TunerCount")
                    Text("The maximum number of streams the tuner allows at once. Set to 0 for unlimited.").font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("Fallback max streaming bitrate") {
                        HStack {
                            TextField("Fallback max streaming bitrate", text: $draft.maxBitrateMbps, prompt: Text("30"))
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("admin.livetv.tuner.field.FallbackMaxStreamingBitrate")
                            Text("Mbps")
                        }
                    }
                }
                Section {
                    Toggle("Allow fMP4 transcoding container", isOn: $draft.allowFmp4)
                    Toggle("Allow stream sharing", isOn: $draft.allowStreamSharing)
                    Toggle("Enable stream looping", isOn: $draft.enableLooping)
                    Toggle("Ignore DTS", isOn: $draft.ignoreDts)
                    Toggle("Read input at native frame rate", isOn: $draft.readAtNativeFramerate)
                }
                .disabled(saving != nil || needsRefresh)
            }
        }
        .disabled(saving != nil)
        .navigationTitle(Text(title))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("admin.livetv.tuner.save")
            }
        }
        .sheet(isPresented: $browsingFile) {
            if canBrowseFile {
                AdministrationServerPathPicker(client: client, selection: .jellyfinFile, isCurrent: isCurrent) { selected in
                    guard browsingFile, canBrowseFile else { return }
                    draft.url = selected
                    browsingFile = false
                }
            }
        }
        .onDisappear { saving?.cancel() }
    }

    private func save() {
        guard canSave else { return }
        let staged = draft
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                _ = try await client.saveJellyfinM3UTuner(staged, replacing: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                returnToInventory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    denied = true
                    draft = AdministrationM3UTunerDraft()
                } else if case AdministrationConfigurationError.changed = error {
                    failure = "Tuner changed on the server"
                    needsRefresh = true
                } else if let tunerError = error as? AdministrationJellyfinTunerError {
                    failure = tunerError.description
                    if case .unconfirmed = tunerError { needsRefresh = true }
                } else {
                    failure = "Could not save tuner device"
                }
            }
        }
    }

    private func returnToInventory() {
        reload()
        dismiss()
    }
}

func administrationLiveTVAccessDenied(_ error: any Error) -> Bool {
    if case MediaServerError.http(let status) = error { return status == 401 || status == 403 }
    return false
}


func administrationLiveTVDisplayLocation(_ value: String) -> String {
    guard var address = URLComponents(string: value), address.host != nil else { return value }
    address.user = nil
    address.password = nil
    address.query = nil
    address.fragment = nil
    return address.string ?? ""
}
