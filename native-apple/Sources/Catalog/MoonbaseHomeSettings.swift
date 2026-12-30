import CoreFoundation
import Foundation

enum MoonbaseHomeDeviceProfile: String {
    case mobile, tv

    static var current: Self {
        #if os(tvOS)
        .tv
        #else
        .mobile
        #endif
    }
}

struct MoonbaseHomeLayoutSnapshot: Equatable {
    let profile: MoonbaseHomeDeviceProfile
    let revision: Int64?
    let sections: MoonbaseHomeSections?
    let activityMerged: Bool?
    let seasonal: MoonbaseSeasonalPreferences

    init(envelope: Data, profile: MoonbaseHomeDeviceProfile) throws {
        self.profile = profile
        let settings = try MoonbaseHomeJSON.object(envelope)
        revision = MoonbaseHomeJSON.positiveRevision(in: settings)
        let device = MoonbaseHomeJSON.value(profile.rawValue, in: settings) as? [String: Any]
        sections = try device.flatMap { try MoonbaseHomeSections.fromProfile($0) }
        activityMerged = try? MoonbaseActivityGrouping.value(in: device ?? [:])
        seasonal = try MoonbaseSeasonalPreferences.fromProfile(device ?? [:])
    }

    func matchesRevision(of current: Self) -> Bool {
        guard let revision, revision > 0, let sections else { return false }
        return profile == current.profile && revision == current.revision && sections == current.sections
    }
}

struct MoonbaseShelfVisibilityPreview {
    fileprivate let snapshot: MoonbaseHomeLayoutSnapshot
    let requested: [String: Bool]
    let changes: [String: Bool]
}

struct MoonbaseLinkedRowOrderEntry: Equatable {
    let row: ExternalHomeRow
    let receipt: Data
}

enum MoonbaseHomeOrderBuiltin: String, CaseIterable {
    case genres, studios, seasonal
    case recentlyReleased = "recentlyreleased"
    case favoriteMovies = "favoritemovies"
    case favoriteShows = "favoriteseries"
    case resume
    case nextUp = "nextup"

    var isActivity: Bool { self == .resume || self == .nextUp }

    var supportsVisibilityImport: Bool {
        switch self {
        case .favoriteMovies, .favoriteShows, .genres, .studios, .recentlyReleased: true
        case .seasonal, .resume, .nextUp: false
        }
    }

    var homeRowID: String {
        switch self {
        case .genres: HomeLayout.genres
        case .studios: HomeLayout.studios
        case .seasonal: HomeLayout.seasonal
        case .recentlyReleased: HomeLayout.recentlyReleased
        case .favoriteMovies: HomeSupplement.favoriteMovies.id
        case .favoriteShows: HomeSupplement.favoriteShows.id
        case .resume: HomeLayout.resume
        case .nextUp: HomeLayout.nextUp
        }
    }

    var title: String {
        switch self {
        case .genres: String(localized: "Genres")
        case .studios: String(localized: "Studios")
        case .seasonal: String(localized: "Seasonal Row")
        case .recentlyReleased: String(localized: "Recently Released")
        case .favoriteMovies: HomeSupplement.favoriteMovies.title
        case .favoriteShows: HomeSupplement.favoriteShows.title
        case .resume: String(localized: "Continue Watching")
        case .nextUp: String(localized: "Next Up")
        }
    }
}

struct MoonbaseHomeOrderEntry: Equatable {
    enum Target: Equatable {
        case linked(ExternalHomeRow)
        case builtin(MoonbaseHomeOrderBuiltin)

        var key: String {
            switch self {
            case .linked(let row): "linked:" + row.moonbaseSectionID.lowercased()
            case .builtin(let row): "builtin:" + row.rawValue
            }
        }
    }

    let target: Target
    let receipt: Data
    var activityMerged: Bool? = nil

    var previewTitle: String? {
        guard activityMerged == true else { return title }
        return target == .builtin(.nextUp) ? nil : String(localized: CombinedHomeActivity.title)
    }

    var title: String {
        switch target {
        case .linked(let row): row.title
        case .builtin(let row): row.title
        }
    }
}

struct MoonbasePeerHomeOrder: Equatable {
    let rows: [String]
    var activityMerged: Bool? = nil
}

struct MoonbaseHomeOrderReview: Equatable {
    fileprivate let snapshot: MoonbaseHomeLayoutSnapshot
    let order: MoonbasePeerHomeOrder
}

struct MoonbaseHomeSections: Equatable, Sendable {
    struct ImportedRow {
        let row: ExternalHomeRow
        let enabled: Bool
        var receipt: Data? = nil
    }

    struct Append {
        let layout: MoonbaseHomeSections
        let added: [String]
    }

    private let bytes: Data

    private init(_ sections: [[String: Any]]) throws {
        bytes = try JSONSerialization.data(withJSONObject: sections, options: [.sortedKeys])
    }

    fileprivate static func fromProfile(_ profile: [String: Any]) throws -> Self? {
        let raw = MoonbaseHomeJSON.value("homeSections", in: profile)
        guard let items = raw as? [[String: Any]] else { return nil }
        return try Self(items)
    }

    fileprivate func items() throws -> [[String: Any]] {
        guard let items = try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]] else {
            throw MediaServerError.invalidResponse
        }
        return items
    }

    func importedRows(owning owned: Self? = nil) throws -> [ImportedRow] {
        let receipts = try owned?.rowReceipts() ?? [:]
        return try items().enumerated().sorted { left, right in
            let a = MoonbaseHomeJSON.value("order", in: left.element) as? Int ?? left.offset
            let b = MoonbaseHomeJSON.value("order", in: right.element) as? Int ?? right.offset
            return a == b ? left.offset < right.offset : a < b
        }.compactMap { entry in
            guard var imported = Self.imported(entry.element) else { return nil }
            let id = imported.row.moonbaseSectionID.lowercased()
            if let receipt = receipts[id], try Self.receipt(for: entry.element) == receipt { imported.receipt = receipt }
            return imported
        }
    }

    func rowReceipts() throws -> [String: Data] {
        let named = Dictionary(grouping: try namedItems(), by: \.id)
        return try named.compactMapValues { candidates in
            guard candidates.count == 1, let section = candidates.first?.section, Self.imported(section) != nil else { return nil }
            return try Self.receipt(for: section)
        }
    }

    func removing(_ removals: [String: Data]) throws -> Self {
        guard !removals.isEmpty else { return self }
        let named = Dictionary(grouping: try namedItems(), by: \.id)
        var removedIndexes = Set<Int>()
        for (id, expected) in removals {
            guard let candidates = named[id] else { continue }
            guard candidates.count == 1, let candidate = candidates.first,
                  Self.imported(candidate.section) != nil,
                  try Self.receipt(for: candidate.section) == expected else { throw MoonbaseHomeSyncError.rowChanged }
            removedIndexes.insert(candidate.index)
        }
        return try Self(items().enumerated().compactMap { removedIndexes.contains($0.offset) ? nil : $0.element })
    }

    fileprivate func editing(_ row: ExternalHomeRow, replacing original: ExternalHomeRow, receipt: Data) throws
        -> (layout: Self, receipt: Data) {
        guard row.id == original.id, Self.receipt(receipt, matches: original) else {
            throw MoonbaseHomeSyncError.linkedRowChanged
        }
        var amended = try MoonbaseHomeJSON.object(receipt)
        if row.title != original.title {
            try MoonbaseHomeJSON.set("pluginDisplayText", to: row.title, in: &amended)
        }
        if row.kind != original.kind || row.parameters != original.parameters || row.sort != original.sort ||
            row.order != original.order || row.showsUserRatings != original.showsUserRatings {
            guard let stored = MoonbaseHomeJSON.text("pluginAdditionalData", in: amended) else {
                throw MoonbaseHomeSyncError.linkedRowChanged
            }
            var definition = try MoonbaseHomeJSON.object(Data(stored.utf8))
            if row.kind != original.kind {
                try MoonbaseHomeJSON.set("source", to: row.kind.source.rawValue, in: &definition)
                try MoonbaseHomeJSON.set("type", to: row.kind.requestType, in: &definition)
            }
            if row.kind != original.kind || row.parameters != original.parameters {
                var parameters = row.parameters
                if row.kind == original.kind, let stored = MoonbaseHomeJSON.value("params", in: definition) as? [String: String] {
                    let opaque = stored.filter { original.parameters[$0.key] == nil }
                    parameters.merge(opaque) { edited, _ in edited }
                }
                try MoonbaseHomeJSON.set("params", to: parameters, in: &definition)
            }
            if row.sort != original.sort {
                try MoonbaseHomeJSON.set("sort_by", to: row.sort == .original ? "none" : row.sort.rawValue, in: &definition)
            }
            if row.order != original.order {
                try MoonbaseHomeJSON.set("sort_order", to: row.order == .ascending ? "asc" : "desc", in: &definition)
            }
            if row.showsUserRatings != original.showsUserRatings {
                try MoonbaseHomeJSON.set("show_user_ratings", to: row.showsUserRatings, in: &definition)
            }
            let bytes = try JSONSerialization.data(withJSONObject: definition, options: [.sortedKeys])
            try MoonbaseHomeJSON.set("pluginAdditionalData", to: String(decoding: bytes, as: UTF8.self), in: &amended)
        }

        var linked = row
        linked.linkedMoonbaseSectionID = original.linkedMoonbaseSectionID
        return try replacing(original, receipt: receipt, with: amended, matching: linked)
    }

    fileprivate func changingVisibility(_ enabled: Bool, of row: ExternalHomeRow, receipt: Data) throws
        -> (layout: Self, receipt: Data) {
        guard Self.receipt(receipt, matches: row) else { throw MoonbaseHomeSyncError.linkedRowChanged }
        var amended = try MoonbaseHomeJSON.object(receipt)
        if let value = MoonbaseHomeJSON.value("enabled", in: amended), !(value is NSNull) {
            guard MoonbaseHomeJSON.boolean("enabled", in: amended) != nil else {
                throw MoonbaseHomeSyncError.linkedRowChanged
            }
            try MoonbaseHomeJSON.set("enabled", to: enabled, in: &amended)
        } else if !enabled {
            try MoonbaseHomeJSON.set("enabled", to: false, in: &amended)
        }
        return try replacing(row, receipt: receipt, with: amended, matching: row)
    }

    private func replacing(_ original: ExternalHomeRow, receipt: Data, with amended: [String: Any],
                           matching updated: ExternalHomeRow) throws -> (layout: Self, receipt: Data) {
        let id = original.moonbaseSectionID.lowercased()
        let candidates = try namedItems().filter { $0.id == id }
        let confirmed = try Self.receipt(for: amended)
        guard candidates.count == 1, let candidate = candidates.first,
              Self.receipt(confirmed, matches: updated) else { throw MoonbaseHomeSyncError.linkedRowChanged }
        let actual = try Self.receipt(for: candidate.section)
        if actual == confirmed { return (self, confirmed) }
        guard actual == receipt else { throw MoonbaseHomeSyncError.linkedRowChanged }
        var sections = try items()
        sections[candidate.index] = amended
        return (try Self(sections), confirmed)
    }

    static func reorderRank(_ data: Data, matching row: ExternalHomeRow) -> Int? {
        orderRank(MoonbaseHomeOrderEntry(target: .linked(row), receipt: data))
    }

    private static func orderRank(_ entry: MoonbaseHomeOrderEntry) -> Int? {
        guard let raw = try? MoonbaseHomeJSON.object(entry.receipt) else { return nil }
        switch entry.target {
        case .linked(let row):
            guard receipt(entry.receipt, matches: row) else { return nil }
        case .builtin(let row):
            let pluginFields = ["pluginSection", "pluginSource", "serverId"]
            guard orderBuiltin(raw) == row, pluginFields.allSatisfy({ key in
                let value = MoonbaseHomeJSON.value(key, in: raw)
                return value == nil || value is NSNull || (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == ""
            }) else { return nil }
        }
        let enabled = MoonbaseHomeJSON.value("enabled", in: raw)
        let visible = MoonbaseHomeJSON.boolean("enabled", in: raw)
        let hiddenPartner = entry.target == .builtin(.nextUp) && entry.activityMerged == true && visible == false
        guard enabled == nil || enabled is NSNull || visible == true || hiddenPartner else { return nil }
        return MoonbaseHomeJSON.integer("order", in: raw)
    }

    private static func orderBuiltin(_ section: [String: Any]) -> MoonbaseHomeOrderBuiltin? {
        let keys = section.keys.map { $0.lowercased() }
        let kind = MoonbaseHomeJSON.value("kind", in: section)
        guard keys.filter({ $0 == "kind" }).count < 2, keys.filter({ $0 == "type" }).count == 1,
              kind == nil || kind is NSNull || (kind as? String) == "builtin",
              let type = MoonbaseHomeJSON.value("type", in: section) as? String else { return nil }
        return MoonbaseHomeOrderBuiltin(rawValue: type)
    }

    private static func orderIndex(of target: MoonbaseHomeOrderEntry.Target, in sections: [[String: Any]]) -> Int? {
        let matches = sections.indices.filter { index in
            switch target {
            case .linked(let row):
                MoonbaseHomeJSON.text("pluginSection", in: sections[index])?.caseInsensitiveCompare(row.moonbaseSectionID) == .orderedSame
            case .builtin(let row):
                orderBuiltin(sections[index]) == row
            }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func hasCustomRows(_ sections: [[String: Any]]) -> Bool {
        sections.contains { MoonbaseHomeJSON.text("pluginSource", in: $0)?.lowercased() == "custom" }
    }

    fileprivate func builtinVisibility(available: Set<String>) throws -> [String: Bool] {
        let sections = try items()
        let pluginKeys: Set<String> = ["pluginsection", "pluginsource", "serverid", "pluginadditionaldata", "plugindisplaytext"]
        let entries = MoonbaseHomeOrderBuiltin.allCases.compactMap { row -> (String, Bool)? in
            guard row.supportsVisibilityImport, available.contains(row.homeRowID),
                  let index = Self.orderIndex(of: .builtin(row), in: sections) else { return nil }
            let section = sections[index]
            let hasPluginData = section.contains { key, value in
                guard pluginKeys.contains(key.lowercased()), !(value is NSNull) else { return false }
                return (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) != ""
            }
            guard !hasPluginData,
                  section.keys.filter({ $0.caseInsensitiveCompare("enabled") == .orderedSame }).count < 2 else { return nil }
            if let value = MoonbaseHomeJSON.value("enabled", in: section), !(value is NSNull) {
                guard let enabled = MoonbaseHomeJSON.boolean("enabled", in: section) else { return nil }
                return (row.homeRowID, enabled)
            }
            return (row.homeRowID, true)
        }
        return Dictionary(uniqueKeysWithValues: entries)
    }

    fileprivate func changingBuiltinVisibility(_ changes: [String: Bool]) throws -> Self {
        let present = try builtinVisibility(available: Set(changes.keys))
        guard present.count == changes.count else { throw MoonbaseHomeSyncError.changed }
        var sections = try items()
        for row in MoonbaseHomeOrderBuiltin.allCases {
            guard let enabled = changes[row.homeRowID], present[row.homeRowID] != enabled,
                  let index = Self.orderIndex(of: .builtin(row), in: sections) else { continue }
            try MoonbaseHomeJSON.set("enabled", to: enabled, in: &sections[index])
        }
        return try Self(sections)
    }

    private static func hasAdjacentActivityPair(in sections: [[String: Any]]) -> Bool {
        guard let resume = orderIndex(of: .builtin(.resume), in: sections),
              let nextUp = orderIndex(of: .builtin(.nextUp), in: sections), nextUp == resume + 1,
              let first = MoonbaseHomeJSON.integer("order", in: sections[resume]),
              let second = MoonbaseHomeJSON.integer("order", in: sections[nextUp]), first < second else { return false }
        let pairRanks = first...second
        return !sections.enumerated().contains { index, section in
            guard index != resume, index != nextUp else { return false }
            let order = MoonbaseHomeJSON.integer("order", in: section)
            return pairRanks.contains(order ?? index) || (order == nil && pairRanks.contains(0))
        }
    }

    private static func hasSplitActivityPair(in sections: [[String: Any]], available: Set<String>) throws -> Bool {
        try [MoonbaseHomeOrderBuiltin.resume, .nextUp].allSatisfy { row in
            guard available.contains(row.homeRowID), let index = orderIndex(of: .builtin(row), in: sections) else { return false }
            let entry = MoonbaseHomeOrderEntry(target: .builtin(row), receipt: try receipt(for: sections[index]), activityMerged: false)
            guard let rank = orderRank(entry) else { return false }
            return !sections.enumerated().contains { other, section in
                guard other != index else { return false }
                let order = MoonbaseHomeJSON.integer("order", in: section)
                return (order ?? other) == rank || (order == nil && rank == 0)
            }
        }
    }

    fileprivate func peerMixedOrder(available: Set<String>, linked: [MoonbaseLinkedRowOrderEntry],
                                    activityMerged: Bool?, allowsBuiltinOnly: Bool) throws -> MoonbasePeerHomeOrder? {
        let builtinsOnly = linked.isEmpty
        guard !builtinsOnly || allowsBuiltinOnly else { return nil }
        let sections = try items()
        guard !builtinsOnly || !Self.hasCustomRows(sections) else { return nil }
        let allowsSplitActivity = !builtinsOnly || activityMerged != false
            ? true : try Self.hasSplitActivityPair(in: sections, available: available)
        let rankedSlots = sections.enumerated().flatMap { index, section in
            MoonbaseHomeJSON.integer("order", in: section).map { [$0] } ?? (index == 0 ? [0] : [0, index])
        }
        let uniqueRanks = Dictionary(grouping: rankedSlots, by: { $0 })

        func rank(_ target: MoonbaseHomeOrderEntry.Target, activityMode: Bool? = nil) throws -> Int? {
            guard let index = Self.orderIndex(of: target, in: sections) else { return nil }
            let entry = MoonbaseHomeOrderEntry(target: target, receipt: try Self.receipt(for: sections[index]),
                                               activityMerged: activityMode)
            guard let value = Self.orderRank(entry), uniqueRanks[value]?.count == 1 else { return nil }
            return value
        }

        let hasMergedPartner: Bool
        if activityMerged == true, Self.hasAdjacentActivityPair(in: sections) {
            hasMergedPartner = try rank(.builtin(.nextUp), activityMode: true) != nil
        } else {
            hasMergedPartner = false
        }

        let named = try linked.compactMap { entry -> (id: String, rank: Int)? in
            let id = entry.row.chart.homeRowID
            guard available.contains(id), let rank = try rank(.linked(entry.row)) else { return nil }
            return (id, rank)
        }
        let builtins = try MoonbaseHomeOrderBuiltin.allCases.compactMap { row -> (row: MoonbaseHomeOrderBuiltin, rank: Int)? in
            guard available.contains(row.homeRowID) else { return nil }
            if row.isActivity {
                guard let activityMerged, activityMerged ? row == .resume && hasMergedPartner : allowsSplitActivity else { return nil }
            }
            guard let rank = try rank(.builtin(row), activityMode: row.isActivity ? activityMerged : nil) else { return nil }
            return (row, rank)
        }
        guard named.count == linked.count, builtins.count >= (builtinsOnly ? 2 : 1) else { return nil }
        let order = named + builtins.map { (id: $0.row.homeRowID, rank: $0.rank) }
        let includesActivity = builtins.contains { $0.row.isActivity }
        return MoonbasePeerHomeOrder(rows: order.sorted { $0.rank < $1.rank }.map(\.id),
                                     activityMerged: includesActivity ? activityMerged : nil)
    }

    fileprivate func mixedOrderPreview(homeOrder: [String], linked: [MoonbaseLinkedRowOrderEntry],
                                       activityMerged: Bool?, allowsBuiltinOnly: Bool) throws -> [MoonbaseHomeOrderEntry]? {
        guard Set(homeOrder).count == homeOrder.count else { throw MoonbaseHomeSyncError.linkedOrderChanged }
        let builtinsOnly = linked.isEmpty
        guard !builtinsOnly || allowsBuiltinOnly else { return nil }
        let sections = try items()
        guard !builtinsOnly || !Self.hasCustomRows(sections) else { return nil }
        let allowsSplitActivity = !builtinsOnly || activityMerged != false
            ? true : try Self.hasSplitActivityPair(in: sections, available: Set(homeOrder))
        let linkedByID = Dictionary(grouping: linked, by: \.row.chart.homeRowID)
        let builtins = Dictionary(uniqueKeysWithValues: MoonbaseHomeOrderBuiltin.allCases.map { ($0.homeRowID, $0) })
        var proposed: [MoonbaseHomeOrderEntry] = []
        var builtinCount = 0
        var linkedRankChanged = false
        for id in homeOrder {
            if let matches = linkedByID[id] {
                guard matches.count == 1, let prior = matches.first, let rank = Self.reorderRank(prior.receipt, matching: prior.row),
                      let index = Self.orderIndex(of: .linked(prior.row), in: sections) else {
                    throw MoonbaseHomeSyncError.linkedOrderChanged
                }
                let actual = try Self.receipt(for: sections[index])
                if actual != prior.receipt {
                    var unchanged = sections[index]
                    try MoonbaseHomeJSON.set("order", to: rank, in: &unchanged)
                    guard try Self.receipt(for: unchanged) == prior.receipt else { throw MoonbaseHomeSyncError.linkedOrderChanged }
                    linkedRankChanged = true
                }
                proposed.append(MoonbaseHomeOrderEntry(target: .linked(prior.row), receipt: actual))
            } else if let builtin = builtins[id] {
                let members: [MoonbaseHomeOrderBuiltin]
                if builtin.isActivity {
                    guard let activityMerged, activityMerged || allowsSplitActivity else { continue }
                    if activityMerged {
                        guard builtin == .resume, Self.hasAdjacentActivityPair(in: sections) else { continue }
                        members = [.resume, .nextUp]
                    } else {
                        members = [builtin]
                    }
                } else {
                    members = [builtin]
                }
                let entries = try members.compactMap { row -> MoonbaseHomeOrderEntry? in
                    guard let index = Self.orderIndex(of: .builtin(row), in: sections) else { return nil }
                    let entry = MoonbaseHomeOrderEntry(target: .builtin(row), receipt: try Self.receipt(for: sections[index]),
                                                       activityMerged: row.isActivity ? activityMerged : nil)
                    return Self.orderRank(entry) == nil ? nil : entry
                }
                if entries.count == members.count {
                    proposed.append(contentsOf: entries)
                    builtinCount += entries.count
                }
            }
        }
        let visibleCount = proposed.filter { $0.target != .builtin(.nextUp) || $0.activityMerged != true }.count
        guard builtinsOnly ? visibleCount > 1 : builtinCount > 0 && proposed.count > builtinCount else { return nil }
        let ranks = proposed.compactMap(Self.orderRank)
        guard ranks.count == proposed.count, Set(ranks).count == ranks.count,
              !linkedRankChanged || ranks == ranks.sorted() else { throw MoonbaseHomeSyncError.linkedOrderChanged }
        let mergesActivity = proposed.contains { $0.activityMerged == true }
        if builtinsOnly || mergesActivity {
            _ = try reordering(proposed, mergedActivity: mergesActivity, builtinsOnly: builtinsOnly)
        }
        return proposed
    }

    fileprivate func reordering(_ proposed: [MoonbaseHomeOrderEntry], mergedActivity: Bool = false, builtinsOnly: Bool = false) throws
        -> (layout: Self, receipt: [String: Data]) {
        let ids = proposed.map(\.target.key)
        let ranks = proposed.compactMap(Self.orderRank).sorted()
        guard ids.count > 1, Set(ids).count == ids.count, ranks.count == ids.count, Set(ranks).count == ranks.count else {
            throw MoonbaseHomeSyncError.linkedOrderChanged
        }

        var sections = try items()
        guard !builtinsOnly || !Self.hasCustomRows(sections) else { throw MoonbaseHomeSyncError.linkedOrderChanged }
        guard !mergedActivity || Self.hasAdjacentActivityPair(in: sections) else { throw MoonbaseHomeSyncError.activityOrderChanged }
        let slots = try proposed.map { entry -> (index: Int, rank: Int, receipt: Data) in
            guard let index = Self.orderIndex(of: entry.target, in: sections),
                  let rank = MoonbaseHomeJSON.integer("order", in: sections[index]) else {
                throw MoonbaseHomeSyncError.linkedOrderChanged
            }
            return (index, rank, try Self.receipt(for: sections[index]))
        }
        let rankedSlots = slots.sorted { $0.rank < $1.rank }
        guard rankedSlots.map(\.rank) == ranks else { throw MoonbaseHomeSyncError.linkedOrderChanged }

        let indices = Set(slots.map(\.index))
        for (index, section) in sections.enumerated() where !indices.contains(index) {
            // Flutter defaults a missing order to zero, while native imports
            // use its array offset. Protect either interpretation of a tie.
            let order = MoonbaseHomeJSON.integer("order", in: section)
            guard !ranks.contains(order ?? index), order != nil || !ranks.contains(0) else {
                throw MoonbaseHomeSyncError.linkedOrderChanged
            }
        }

        var updated: [String: Data] = [:]
        for (entry, slot) in zip(proposed, rankedSlots) {
            var section = try MoonbaseHomeJSON.object(entry.receipt)
            try MoonbaseHomeJSON.set("order", to: slot.rank, in: &section)
            sections[slot.index] = section
            updated[entry.target.key] = try Self.receipt(for: section)
        }

        let actual = Dictionary(uniqueKeysWithValues: zip(ids, slots.map(\.receipt)))
        let previous = Dictionary(uniqueKeysWithValues: zip(ids, proposed.map(\.receipt)))
        if actual == updated { return (self, updated) }
        guard actual == previous else { throw MoonbaseHomeSyncError.linkedOrderChanged }
        guard !mergedActivity || Self.hasAdjacentActivityPair(in: sections) else { throw MoonbaseHomeSyncError.activityOrderChanged }
        return (try Self(sections), updated)
    }

    static func receipt(_ data: Data, matches row: ExternalHomeRow) -> Bool {
        guard let raw = try? MoonbaseHomeJSON.object(data), let imported = imported(raw),
              row.linkedMoonbaseSectionID?.caseInsensitiveCompare(imported.row.moonbaseSectionID) == .orderedSame else { return false }
        return ExternalHomeRow.Draft(row) == ExternalHomeRow.Draft(imported.row)
    }

    private static func receipt(for section: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: section, options: [.sortedKeys])
    }

    private func namedItems() throws -> [(id: String, index: Int, section: [String: Any])] {
        try items().enumerated().compactMap { index, section in
            guard let id = MoonbaseHomeJSON.text("pluginSection", in: section)?.lowercased() else { return nil }
            return (id, index, section)
        }
    }

    func appending(_ rows: [ExternalHomeRow], enabled: (ExternalHomeRow) -> Bool) throws -> Append? {
        var all = try items()
        var ids = Set(all.compactMap(Self.sectionID).map { $0.lowercased() })
        var order = max(all.count - 1, all.compactMap { MoonbaseHomeJSON.value("order", in: $0) as? Int }.max() ?? -1)
        var added: [String] = []
        for row in rows where row.linkedMoonbaseSectionID == nil {
            let id = row.moonbaseSectionID
            guard ids.insert(id.lowercased()).inserted else { continue }
            guard order < Int.max else { throw MediaServerError.invalidResponse }
            order += 1
            all.append(try Self.section(row, enabled: enabled(row), order: order))
            added.append(id)
        }
        guard !added.isEmpty else { return nil }
        return try Append(layout: Self(all), added: added)
    }

    fileprivate func contains(_ ids: [String]) throws -> Bool {
        let present = Set(try items().compactMap(Self.sectionID).map { $0.lowercased() })
        return ids.allSatisfy { present.contains($0.lowercased()) }
    }

    func seasonalVisibility() throws -> Bool? {
        try items().first(where: Self.isSeasonal).flatMap { MoonbaseHomeJSON.boolean("enabled", in: $0) }
    }

    func updatingSeasonalVisibility(_ enabled: Bool) throws -> Self? {
        var all = try items()
        guard let index = all.firstIndex(where: Self.isSeasonal),
              MoonbaseHomeJSON.boolean("enabled", in: all[index]) != enabled else { return nil }
        let key = all[index].keys.first { $0.caseInsensitiveCompare("enabled") == .orderedSame } ?? "enabled"
        all[index][key] = enabled
        return try Self(all)
    }

    private static func isSeasonal(_ row: [String: Any]) -> Bool {
        let kind = MoonbaseHomeJSON.text("kind", in: row)?.lowercased() ?? "builtin"
        return kind == "builtin" && MoonbaseHomeJSON.text("type", in: row)?.lowercased() == "seasonal"
    }

    private static func sectionID(_ section: [String: Any]) -> String? {
        guard MoonbaseHomeJSON.text("kind", in: section)?.lowercased() == "plugindynamic",
              MoonbaseHomeJSON.text("pluginSource", in: section)?.lowercased() == "custom" else { return nil }
        return MoonbaseHomeJSON.text("pluginSection", in: section)
    }

    private static func section(_ row: ExternalHomeRow, enabled: Bool, order: Int) throws -> [String: Any] {
        let definition: [String: Any] = [
            "source": row.kind.source.rawValue,
            "type": row.kind.requestType,
            "params": row.parameters,
            "sort_by": row.sort == .original ? "none" : row.sort.rawValue,
            "sort_order": row.order == .ascending ? "asc" : "desc",
            "show_user_ratings": row.showsUserRatings
        ]
        let bytes = try JSONSerialization.data(withJSONObject: definition, options: [.sortedKeys])
        return [
            "kind": "pluginDynamic", "type": "none", "pluginSource": "custom", "serverId": "custom",
            "pluginSection": row.moonbaseSectionID, "pluginDisplayText": row.title,
            "pluginAdditionalData": String(decoding: bytes, as: UTF8.self), "enabled": enabled, "order": order
        ]
    }

    private static func imported(_ section: [String: Any]) -> ImportedRow? {
        guard let id = sectionID(section),
              let title = MoonbaseHomeJSON.text("pluginDisplayText", in: section),
              let additional = MoonbaseHomeJSON.text("pluginAdditionalData", in: section),
              let definition = try? MoonbaseHomeJSON.object(Data(additional.utf8)),
              let source = MoonbaseHomeJSON.text("source", in: definition),
              let type = MoonbaseHomeJSON.text("type", in: definition),
              let kind = ExternalHomeRow.Kind.allCases.first(where: { $0.source.rawValue == source && $0.requestType == type }),
              let parameters = MoonbaseHomeJSON.value("params", in: definition) as? [String: String] else { return nil }
        let sort = MoonbaseHomeJSON.text("sort_by", in: definition).flatMap(ExternalHomeRow.Sort.init(rawValue:)) ?? .original
        let order: ExternalHomeRow.Order = MoonbaseHomeJSON.text("sort_order", in: definition) == "asc" ? .ascending : .descending
        let raw = ExternalHomeRow(id: UUID(), title: title, kind: kind, parameters: parameters, sort: sort, order: order,
                                  showsUserRatings: MoonbaseHomeJSON.value("show_user_ratings", in: definition) as? Bool == true)
        // Reapply the same provider-domain and identifier validation used by
        // the editor before accepting settings authored on another client.
        guard var validated = try? ExternalHomeRow.Draft(raw).row(id: raw.id) else { return nil }
        validated.linkedMoonbaseSectionID = id
        return ImportedRow(row: validated, enabled: MoonbaseHomeJSON.value("enabled", in: section) as? Bool ?? true)
    }
}

struct MoonbaseSeasonalPreferences: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var country: String? = nil
    var allYear: Bool? = nil
    var hiddenHolidays: Set<String>? = nil

    var isEmpty: Bool { self == Self() }

    fileprivate var fields: [String: Any] {
        var fields: [String: Any] = [:]
        fields["seasonalRowEnabled"] = enabled
        fields["seasonalRowCountry"] = country
        fields["seasonalRowAllYear"] = allYear
        fields["seasonalRowHiddenHolidays"] = hiddenHolidays?.sorted()
        return fields
    }

    static func fromProfile(_ profile: [String: Any]) throws -> Self {
        let sections = try MoonbaseHomeSections.fromProfile(profile)
        let hidden = MoonbaseHomeJSON.value("seasonalRowHiddenHolidays", in: profile) as? [Any]
        let rawCountry = MoonbaseHomeJSON.text("seasonalRowCountry", in: profile)?.lowercased()
        let country = switch rawCountry {
        case "auto", "other": rawCountry
        default: SeasonalHomePreferences.countryCode(rawCountry)
        }
        return try Self(enabled: sections?.seasonalVisibility() ?? MoonbaseHomeJSON.boolean("seasonalRowEnabled", in: profile),
                        country: country, allYear: MoonbaseHomeJSON.boolean("seasonalRowAllYear", in: profile),
                        hiddenHolidays: hidden.map { Set($0.compactMap { $0 as? String }) })
    }

    func updating(_ changes: Self) -> Self {
        Self(enabled: changes.enabled ?? enabled, country: changes.country ?? country,
             allYear: changes.allYear ?? allYear, hiddenHolidays: changes.hiddenHolidays ?? hiddenHolidays)
    }
}

struct MoonbaseHomeSettingsClient {
    enum Endpoint {
        case ping, settings, resolved(MoonbaseHomeDeviceProfile), publish(MoonbaseHomeDeviceProfile, MoonbaseHomeSections)
        case publishRowImages(MoonbaseHomeDeviceProfile, MoonbaseHomeRowImages)
        case publishRatingSources(MoonbaseHomeDeviceProfile, [NativeMediaBarRatingSource])
        case publishSeasonalPreferences(MoonbaseHomeDeviceProfile, MoonbaseSeasonalPreferences, MoonbaseHomeSections?)
        case publishMusicPlaybackTime(MoonbaseHomeDeviceProfile, MusicPlaybackTimeDisplay)
        case publishVideoPlaybackTime(MoonbaseVideoTimeChoices)
        case publishActivityGrouping(MoonbaseHomeDeviceProfile, Bool)
    }

    struct Receipt {
        let incoming: [MoonbaseHomeSections.ImportedRow]
        let published: Int
        var deferred = false
        var confirmedRemovals: [String: Data] = [:]
        var peerMixedOrder: MoonbasePeerHomeOrder? = nil
    }

    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil
    var transport: ((URLRequest) async throws -> Data)? = nil

    private var connection: MoonbaseFeatureConnection { .init(server: server, companion: companion) }
    private static let musicTimeField = "musicPlaybackTimeDisplay"

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        guard !server.session.token.isEmpty else { throw MediaServerError.http(401) }
        var request: URLRequest
        switch endpoint {
        case .ping:
            request = try connection.request(path: ["Moonfin", "Ping"])
        case .settings:
            request = try connection.request(path: ["Moonfin", "Settings"])
        case .resolved(let profile):
            request = try connection.request(path: ["Moonfin", "Settings", "Resolved", profile.rawValue])
        case .publish(let profile, let sections):
            request = try profileRequest(profile, fields: ["homeSections": sections.items()])
        case .publishRowImages(let profile, let images):
            request = try profileRequest(profile, fields: [MoonbaseHomeRowImages.field: images.wire])
        case .publishRatingSources(let profile, let sources):
            request = try profileRequest(profile, fields: ["mediaBarMdblistRatingSources": sources.map(\.rawValue)])
        case .publishSeasonalPreferences(let profile, let preferences, let sections):
            var fields = preferences.fields
            fields["homeSections"] = try sections?.items()
            request = try profileRequest(profile, fields: fields)
        case .publishMusicPlaybackTime(let profile, let mode):
            request = try profileRequest(profile, fields: [Self.musicTimeField: mode.rawValue])
        case .publishVideoPlaybackTime(let choices):
            guard !choices.slots.isEmpty else { throw MediaServerError.invalidResponse }
            request = try profileRequest(.mobile, fields: choices.wire)
        case .publishActivityGrouping(let profile, let merged):
            guard MoonbaseActivityGrouping.supports(server.session.kind) else { throw MediaServerError.http(403) }
            request = try profileRequest(profile, fields: [MoonbaseActivityGrouping.field: merged])
        }
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func profileRequest(_ profile: MoonbaseHomeDeviceProfile, fields: [String: Any]) throws -> URLRequest {
        let body = try JSONSerialization.data(withJSONObject: ["profile": fields, "clientId": "moonfin-native-apple"])
        return try connection.request(path: ["Moonfin", "Settings", "Profile", profile.rawValue], method: "POST", body: body)
    }

    func supportsSettingsSync() async throws -> Bool {
        let status = try await settingsJSON(.ping)
        let installed = MoonbaseHomeJSON.boolean("installed", in: status)
        let enabled = MoonbaseHomeJSON.boolean("settingsSyncEnabled", in: status) == true
        return enabled && installed != false && (server.session.kind != .plex || installed == true)
    }

    @MainActor
    func readMusicPlaybackTime(canSync: () -> Bool) async throws -> MusicPlaybackTimeDisplay? {
        try checkPlaybackTimeScope(canSync)
        let resolved = try await settingsJSON(.resolved(.mobile))
        try checkPlaybackTimeScope(canSync)
        return MoonbaseHomeJSON.value(Self.musicTimeField, in: resolved).flatMap { $0 as? String }
            .flatMap(MusicPlaybackTimeDisplay.init)
    }

    @MainActor
    func publishMusicPlaybackTime(_ mode: MusicPlaybackTimeDisplay, canSync: () -> Bool) async throws {
        try checkPlaybackTimeScope(canSync)
        let initial = try await musicTimeSnapshot()
        try checkPlaybackTimeScope(canSync)
        if initial.value == mode.rawValue { return }
        guard initial == (try await musicTimeSnapshot()) else { throw MoonbaseMusicTimeSyncError.changed }
        try checkPlaybackTimeScope(canSync)

        let reply = try await settingsJSON(.publishMusicPlaybackTime(.mobile, mode))
        guard MoonbaseHomeJSON.boolean("success", in: reply) == true else { throw MediaServerError.invalidResponse }
        try checkPlaybackTimeScope(canSync)
        let written = try await musicTimeSnapshot()
        try checkPlaybackTimeScope(canSync)
        guard written.value == mode.rawValue else { throw MoonbaseMusicTimeSyncError.unconfirmed }
    }

    @MainActor
    func checkPlaybackTimeScope(_ canSync: () -> Bool) throws {
        try Task.checkCancellation()
        guard canSync() else { throw CancellationError() }
    }

    private struct MusicTimeSnapshot: Equatable {
        let revision: Int64
        let hasProfile: Bool
        let value: String?
    }

    private func musicTimeSnapshot() async throws -> MusicTimeSnapshot {
        let settings = try await settingsJSON(.settings)
        guard let revision = MoonbaseHomeJSON.positiveRevision(in: settings) else { throw MoonbaseMusicTimeSyncError.missingRevision }
        let profile = MoonbaseHomeJSON.value("mobile", in: settings) as? [String: Any]
        let value = profile.flatMap { MoonbaseHomeJSON.value(Self.musicTimeField, in: $0) }
        guard value == nil || value is NSNull || value is String else { throw MediaServerError.invalidResponse }
        return MusicTimeSnapshot(revision: revision, hasProfile: profile != nil, value: value as? String)
    }

    func settingsJSON(_ endpoint: Endpoint) async throws -> [String: Any] {
        try MoonbaseHomeJSON.object(await settingsData(endpoint))
    }

    private func settingsData(_ endpoint: Endpoint) async throws -> Data {
        var request = try request(endpoint)
        if request.httpMethod == "GET" { request.cachePolicy = .reloadIgnoringLocalCacheData }
        if let transport { return try await transport(request) }
        return try await connection.send(request)
    }

    @MainActor
    func synchronizeSeasonalPreferences(profile: MoonbaseHomeDeviceProfile = .current,
                                        changes: MoonbaseSeasonalPreferences,
                                        canPublish: () -> Bool) async throws -> MoonbaseSeasonalPreferences {
        guard !changes.isEmpty else { return try await resolvedSeasonalPreferences(profile).preferences }
        let initial = try await snapshot(profile)
        let resolved = try await resolvedSeasonalPreferences(profile)
        let expected = resolved.preferences.updating(changes)
        if expected == resolved.preferences { return resolved.preferences }

        let sections = try changes.enabled.flatMap { enabled in
            try (initial?.sections ?? resolved.sections)?.updatingSeasonalVisibility(enabled)
        }
        guard initial.map({ ($0.revision ?? 0) > 0 }) != false,
              initial == (try await snapshot(profile)) else { throw MoonbaseHomeSyncError.changed }
        if sections != nil && initial?.sections == nil {
            guard resolved.sections == (try await resolvedSeasonalPreferences(profile).sections) else {
                throw MoonbaseHomeSyncError.changed
            }
        }
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        let reply = try MoonbaseHomeJSON.object(await connection.send(request(.publishSeasonalPreferences(profile, changes, sections))))
        guard MoonbaseHomeJSON.boolean("success", in: reply) == true else { throw MediaServerError.invalidResponse }
        let confirmed = try await resolvedSeasonalPreferences(profile).preferences
        guard confirmed.updating(changes) == confirmed else { throw MoonbaseHomeSyncError.unconfirmedSeasonal }
        return confirmed
    }

    private func resolvedSeasonalPreferences(_ profile: MoonbaseHomeDeviceProfile) async throws
        -> (preferences: MoonbaseSeasonalPreferences, sections: MoonbaseHomeSections?) {
        do {
            let raw = try MoonbaseHomeJSON.object(await connection.send(request(.resolved(profile))))
            return try (MoonbaseSeasonalPreferences.fromProfile(raw), MoonbaseHomeSections.fromProfile(raw))
        } catch MediaServerError.http(404) {
            return (.init(), nil)
        }
    }

    @MainActor
    func synchronizeRowImages(profile: MoonbaseHomeDeviceProfile = .current,
                              changes: [String: MoonbaseHomeRowImages.Change],
                              canPublish: () -> Bool) async throws -> MoonbaseHomeRowImages? {
        guard !changes.isEmpty else { return try await resolvedRowImages(profile) }
        let initial = try await rowImageSnapshot(profile)
        let resolved = try await resolvedRowImages(profile)
        let updated = (resolved ?? MoonbaseHomeRowImages(wire: "")).updating(changes)
        if updated.wire == (resolved?.wire ?? "") { return resolved }

        // Moonbase merges profile fields but writes the row image types as a whole.
        // Read again before saving and leave local choices pending if the document moved.
        guard initial.map({ ($0.revision ?? 0) > 0 }) != false,
              initial == (try await rowImageSnapshot(profile)) else {
            throw MoonbaseHomeSyncError.changed
        }
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        let response = try MoonbaseHomeJSON.object(await connection.send(request(.publishRowImages(profile, updated))))
        guard MoonbaseHomeJSON.value("success", in: response) as? Bool == true else { throw MediaServerError.invalidResponse }
        guard try await rowImageSnapshot(profile)?.device == updated else { throw MoonbaseHomeSyncError.unconfirmed }
        return updated
    }

    private func rowImageSnapshot(_ profile: MoonbaseHomeDeviceProfile) async throws -> MoonbaseHomeRowImageSnapshot? {
        do {
            return try MoonbaseHomeRowImageSnapshot(envelope: await connection.send(request(.settings)), profile: profile)
        } catch MediaServerError.http(404) {
            return nil
        }
    }

    private func resolvedRowImages(_ profile: MoonbaseHomeDeviceProfile) async throws -> MoonbaseHomeRowImages? {
        do {
            return try MoonbaseHomeRowImages.fromProfile(MoonbaseHomeJSON.object(
                await connection.send(request(.resolved(profile)))
            ))
        } catch MediaServerError.http(404) {
            return nil
        }
    }

    @MainActor
    func readBuiltinHomeVisibility(available: Set<String>, canSync: () -> Bool) async throws -> [String: Bool]? {
        let owned = try await ownedMobileHomeLayout(canSync: canSync)
        return try owned?.snapshot.sections?.builtinVisibility(available: available)
    }

    @MainActor
    func prepareBuiltinVisibility(_ edited: [String: Bool], canSync: () -> Bool) async throws -> MoonbaseShelfVisibilityPreview? {
        guard let owned = try await ownedMobileHomeLayout(canSync: canSync), let sections = owned.snapshot.sections else { return nil }
        let saved = try sections.builtinVisibility(available: Set(edited.keys))
        let changes = edited.filter { row, enabled in saved[row].map { $0 != enabled } == true }
        return .init(snapshot: owned.snapshot, requested: edited, changes: changes)
    }

    @MainActor
    func publishBuiltinVisibility(_ preview: MoonbaseShelfVisibilityPreview, willPublish: () -> Void,
                                  canSync: () -> Bool) async throws {
        guard server.session.kind == .jellyfin, !preview.changes.isEmpty else { return }
        try await saveLinkedChange(profile: .mobile, requiresResolvedLayout: true, expectedSnapshot: preview.snapshot,
                                  willPublish: willPublish, canPublish: canSync) {
            (try $0.changingBuiltinVisibility(preview.changes), ())
        }
    }

    @MainActor
    func reviewOwnedHomeOrder(layout: HomeLayout, defaults: [String], canSync: () -> Bool) async throws -> MoonbaseHomeOrderReview? {
        let accountID = server.session.accountID
        guard !layout.allowsPeerHomeOrder(accountID: accountID),
              let owned = try await ownedMobileHomeLayout(canSync: canSync), let sections = owned.snapshot.sections else { return nil }
        let linked = layout.linkedExternalRowOrder(accountID: accountID, companionURL: companion?.baseURL)
        let available = Set(defaults.filter { layout.isEnabled(row: $0, accountID: accountID) })
        let localMode = layout.mergesContinueWatchingAndNextUp(accountID: accountID)
        let verifiedMode = owned.activityMerged == localMode ? owned.activityMerged : nil
        guard let order = try sections.peerMixedOrder(available: available, linked: linked, activityMerged: verifiedMode,
                                                      allowsBuiltinOnly: true) else { return nil }
        return .init(snapshot: owned.snapshot, order: order)
    }

    @MainActor
    private func ownedMobileHomeLayout(canSync: () -> Bool) async throws -> (snapshot: MoonbaseHomeLayoutSnapshot, activityMerged: Bool?)? {
        func checkScope() throws {
            try Task.checkCancellation()
            guard canSync() else { throw CancellationError() }
        }

        guard server.session.kind == .jellyfin else { throw MediaServerError.http(403) }
        try checkScope()
        let initial = try await snapshot(.mobile)
        try checkScope()
        guard let initial, initial.revision != nil, let sections = initial.sections else { return nil }
        let resolved = try await resolvedHomeLayout(.mobile)
        try checkScope()
        guard resolved.sections == sections else { throw MoonbaseHomeSyncError.changed }
        let current = try await snapshot(.mobile)
        try checkScope()
        guard let current, initial.matchesRevision(of: current) else { throw MoonbaseHomeSyncError.changed }
        let mode = initial.activityMerged == resolved.activityMerged && initial.activityMerged == current.activityMerged
            ? initial.activityMerged : nil
        return (initial, mode)
    }

    @MainActor
    func synchronize(profile: MoonbaseHomeDeviceProfile = .current, layout: HomeLayout,
                     peerOrderDefaults: [String] = [], allowsBuiltinOnly: Bool = false,
                     canPublish: () -> Bool) async throws -> Receipt {
        func checkScope() throws {
            try Task.checkCancellation()
            guard canPublish() else { throw CancellationError() }
        }

        let accountID = server.session.accountID
        func readReceipt(owning sections: MoonbaseHomeSections? = nil, verifyingOrderWith proof: MoonbaseHomeLayoutSnapshot? = nil,
                         deferred: Bool = false, confirmedRemovals: [String: Data] = [:]) async throws -> Receipt {
            try checkScope()
            let resolved = try await resolvedHomeLayout(profile)
            try checkScope()
            let incoming = try resolved.sections?.importedRows(owning: sections) ?? []
            var result = Receipt(incoming: incoming, published: 0, deferred: deferred, confirmedRemovals: confirmedRemovals)
            if let proof, let sections, resolved.sections == sections, !peerOrderDefaults.isEmpty,
               layout.allowsPeerHomeOrder(accountID: accountID) {
                let linked = layout.linkedExternalRowOrder(accountID: accountID, companionURL: companion?.baseURL)
                let visible = Set(peerOrderDefaults.filter { layout.isEnabled(row: $0, accountID: accountID) })
                let localMode = layout.mergesContinueWatchingAndNextUp(accountID: accountID)
                let activityMode = MoonbaseActivityGrouping.supports(server.session.kind)
                    && proof.activityMerged == localMode && resolved.activityMerged == localMode ? proof.activityMerged : nil
                if let order = try sections.peerMixedOrder(available: visible, linked: linked, activityMerged: activityMode,
                    allowsBuiltinOnly: allowsBuiltinOnly && profile == .mobile && server.session.kind == .jellyfin) {
                    // A resolved response can race another writer or fall back to an inherited layout.
                    let current = try? await snapshot(profile)
                    try checkScope()
                    if let current, proof.matchesRevision(of: current),
                       order.activityMerged == nil || current.activityMerged == order.activityMerged {
                        result.peerMixedOrder = order
                    }
                }
            }
            return result
        }

        try checkScope()
        let rows = layout.externalRows(accountID: accountID)
        let unlinked = rows.filter { $0.linkedMoonbaseSectionID == nil }
        let removals = layout.pendingMoonbaseExternalRemovals(accountID: accountID)
        guard !unlinked.isEmpty || !removals.isEmpty else {
            let proof = try? await snapshot(profile)
            return try await readReceipt(owning: proof?.revision == nil ? nil : proof?.sections, verifyingOrderWith: proof)
        }
        guard let initial = try await snapshot(profile), let revision = initial.revision, revision > 0,
              let remote = initial.sections else {
            return try await readReceipt(deferred: true)
        }

        let remaining = try remote.removing(removals)
        let orderedIDs = layout.rows(defaults: unlinked.map { $0.chart.homeRowID }, accountID: accountID)
        let ordered = orderedIDs.compactMap { id in unlinked.first { $0.chart.homeRowID == id } }
        let append = try remaining.appending(ordered, enabled: {
            layout.isEnabled(row: $0.chart.homeRowID, accountID: accountID)
        })
        let updated = append?.layout ?? remaining

        // Moonbase merges fields but replaces this array. The envelope
        // revision is metadata, so recheck the complete layout before POST.
        if updated == remote && removals.isEmpty {
            return try await readReceipt(owning: remote)
        }
        guard let current = try await snapshot(profile), initial.matchesRevision(of: current) else {
            throw MoonbaseHomeSyncError.changed
        }
        try checkScope()
        if updated == remote {
            return try await readReceipt(owning: remote, confirmedRemovals: removals)
        }

        let response = try MoonbaseHomeJSON.object(await connection.send(request(.publish(profile, updated))))
        guard MoonbaseHomeJSON.value("success", in: response) as? Bool == true else { throw MediaServerError.invalidResponse }
        let added = append?.added ?? []
        try checkScope()
        let written = try await snapshot(profile)?.sections
        try checkScope()
        guard let written, try written.contains(added), try written.removing(removals) == written else {
            throw MoonbaseHomeSyncError.unconfirmed
        }
        return try Receipt(incoming: written.importedRows(owning: written), published: added.count, confirmedRemovals: removals)
    }

    @MainActor
    func saveLinkedRow(_ row: ExternalHomeRow, replacing original: ExternalHomeRow, receipt: Data,
                       profile: MoonbaseHomeDeviceProfile = .current, canPublish: () -> Bool) async throws -> Data {
        try await saveLinkedChange(profile: profile, canPublish: canPublish) {
            try $0.editing(row, replacing: original, receipt: receipt)
        }
    }

    @MainActor
    func saveLinkedRowVisibility(_ enabled: Bool, row: ExternalHomeRow, receipt: Data,
                                 profile: MoonbaseHomeDeviceProfile = .current, canPublish: () -> Bool) async throws -> Data {
        try await saveLinkedChange(profile: profile, canPublish: canPublish) {
            try $0.changingVisibility(enabled, of: row, receipt: receipt)
        }
    }

    @MainActor
    func saveLinkedRowOrder(_ proposed: [MoonbaseLinkedRowOrderEntry],
                            profile: MoonbaseHomeDeviceProfile = .current, canPublish: () -> Bool) async throws -> [String: Data] {
        let rows = proposed.map { MoonbaseHomeOrderEntry(target: .linked($0.row), receipt: $0.receipt) }
        return try await saveMixedHomeOrder(rows, profile: profile, canPublish: canPublish)
    }

    @MainActor
    func prepareMixedHomeOrder(homeOrder: [String], linked: [MoonbaseLinkedRowOrderEntry],
                               localActivityMerged: Bool? = nil, profile: MoonbaseHomeDeviceProfile = .current,
                               allowsBuiltinOnly: Bool = false,
                               canPublish: () -> Bool)
        async throws -> [MoonbaseHomeOrderEntry]? {
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        guard try await supportsSettingsSync() else { throw MediaServerError.http(403) }
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        let initial = try await snapshot(profile)
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
        guard let initial, initial.revision != nil, let sections = initial.sections else { return nil }
        let supportsBuiltinOnly = allowsBuiltinOnly && profile == .mobile && server.session.kind == .jellyfin
        var activityMerged = initial.activityMerged == localActivityMerged ? localActivityMerged : nil
        if linked.isEmpty, supportsBuiltinOnly {
            let resolved = try await resolvedHomeLayout(profile)
            try Task.checkCancellation()
            guard canPublish() else { throw CancellationError() }
            guard resolved.sections == sections else { return nil }
            if resolved.activityMerged != activityMerged { activityMerged = nil }
        }
        return try sections.mixedOrderPreview(homeOrder: homeOrder, linked: linked, activityMerged: activityMerged,
                                              allowsBuiltinOnly: supportsBuiltinOnly)
    }

    @MainActor
    func saveMixedHomeOrder(_ proposed: [MoonbaseHomeOrderEntry], profile: MoonbaseHomeDeviceProfile = .current,
                            allowsBuiltinOnly: Bool = false,
                            canPublish: () -> Bool) async throws -> [String: Data] {
        let activity = proposed.filter { entry in
            if case .builtin(let row) = entry.target { return row.isActivity }
            return false
        }
        let activityMerged = activity.first?.activityMerged
        if !activity.isEmpty {
            guard let activityMerged, activity.allSatisfy({ $0.activityMerged == activityMerged }),
                  !activityMerged || activity.map(\.target) == [.builtin(.resume), .builtin(.nextUp)] else {
                throw MoonbaseHomeSyncError.activityOrderChanged
            }
        }
        let builtinsOnly = proposed.allSatisfy { entry in
            if case .builtin = entry.target { return true }
            return false
        }
        if builtinsOnly {
            guard allowsBuiltinOnly, profile == .mobile, server.session.kind == .jellyfin,
                  activity.isEmpty || activity.count == 2 else {
                throw MoonbaseHomeSyncError.linkedOrderChanged
            }
        }

        let confirmed = try await saveLinkedChange(profile: profile, expectedActivityMerged: activityMerged,
                                                    requiresResolvedLayout: builtinsOnly, canPublish: canPublish) {
            try $0.reordering(proposed, mergedActivity: activityMerged == true, builtinsOnly: builtinsOnly)
        }
        var linked: [String: Data] = [:]
        for entry in proposed {
            if case .linked(let row) = entry.target { linked[row.moonbaseSectionID.lowercased()] = confirmed[entry.target.key] }
        }
        return linked
    }

    @MainActor
    private func saveLinkedChange<Receipt>(profile: MoonbaseHomeDeviceProfile, expectedActivityMerged: Bool? = nil,
                                           requiresResolvedLayout: Bool = false,
                                           expectedSnapshot: MoonbaseHomeLayoutSnapshot? = nil, willPublish: () -> Void = {},
                                           canPublish: () -> Bool, update: (MoonbaseHomeSections) throws -> (layout: MoonbaseHomeSections, receipt: Receipt))
        async throws -> Receipt {
        func checkScope() throws {
            try Task.checkCancellation()
            guard canPublish() else { throw CancellationError() }
        }

        try checkScope()
        guard try await supportsSettingsSync() else { throw MediaServerError.http(403) }
        try checkScope()
        let initial = try await snapshot(profile)
        try checkScope()
        guard let initial, initial.revision != nil, let remote = initial.sections else {
            throw MoonbaseHomeSyncError.linkedRowChanged
        }
        if let expectedSnapshot, !expectedSnapshot.matchesRevision(of: initial) { throw MoonbaseHomeSyncError.changed }
        guard expectedActivityMerged == nil || initial.activityMerged == expectedActivityMerged else {
            throw MoonbaseHomeSyncError.activityOrderChanged
        }
        if requiresResolvedLayout {
            let resolved = try await resolvedHomeLayout(profile)
            try checkScope()
            guard resolved.sections == remote else { throw MoonbaseHomeSyncError.changed }
            guard expectedActivityMerged == nil || resolved.activityMerged == expectedActivityMerged else {
                throw MoonbaseHomeSyncError.activityOrderChanged
            }
        }
        let edit = try update(remote)

        // Moonbase replaces this array. The latest revision and entire
        // profile layout must still match just before writing.
        let current = try await snapshot(profile)
        try checkScope()
        guard let current, initial.matchesRevision(of: current) else { throw MoonbaseHomeSyncError.changed }
        guard expectedActivityMerged == nil || current.activityMerged == expectedActivityMerged else {
            throw MoonbaseHomeSyncError.activityOrderChanged
        }
        if edit.layout == remote { return edit.receipt }

        willPublish()
        let response = try await settingsJSON(.publish(profile, edit.layout))
        try checkScope()
        guard MoonbaseHomeJSON.boolean("success", in: response) == true else { throw MediaServerError.invalidResponse }
        let written = try await snapshot(profile)
        try checkScope()
        guard written?.revision != nil, written?.sections == edit.layout,
              expectedActivityMerged == nil || written?.activityMerged == expectedActivityMerged else {
            throw MoonbaseHomeSyncError.unconfirmed
        }
        return edit.receipt
    }

    private func snapshot(_ profile: MoonbaseHomeDeviceProfile) async throws -> MoonbaseHomeLayoutSnapshot? {
        do {
            return try MoonbaseHomeLayoutSnapshot(envelope: await settingsData(.settings), profile: profile)
        } catch MediaServerError.http(404) {
            return nil
        }
    }

    private func resolvedHomeLayout(_ profile: MoonbaseHomeDeviceProfile)
        async throws -> (sections: MoonbaseHomeSections?, activityMerged: Bool?) {
        do {
            let fields = try await settingsJSON(.resolved(profile))
            return try (MoonbaseHomeSections.fromProfile(fields), try? MoonbaseActivityGrouping.value(in: fields))
        } catch MediaServerError.http(404) {
            return (nil, nil)
        }
    }
}

private enum MoonbaseMusicTimeSyncError: LocalizedError {
    case missingRevision, changed, unconfirmed

    var errorDescription: String? {
        switch self {
        case .missingRevision: "Moonbase needs an existing settings revision before it can publish Music Playback Time."
        case .changed: "Moonbase settings changed during sync. Try publishing again."
        case .unconfirmed: "Moonbase couldn’t confirm Music Playback Time. Publish again to check the saved value."
        }
    }
}

private enum MoonbaseHomeSyncError: LocalizedError {
    case changed, rowChanged, linkedRowChanged, linkedOrderChanged, activityOrderChanged, unconfirmed, unconfirmedSeasonal

    var errorDescription: String? {
        switch self {
        case .changed: "The server’s Home layout changed during sync. Try again to use its latest layout."
        case .rowChanged: "The row changed on Moonbase. Cancel its pending removal to keep the server version."
        case .linkedRowChanged: "This row changed on Moonbase. Sync External Rows to review the current version."
        case .linkedOrderChanged: "The linked rows or their order changed on Moonbase. Sync External Rows to review the current layout."
        case .activityOrderChanged: "Moonbase needs a matching activity setting and adjacent slots for the Continue Watching and Next Up pair."
        case .unconfirmed: "Moonbase couldn’t confirm the changes. Sync again to check its current layout."
        case .unconfirmedSeasonal: "Moonbase couldn’t confirm the seasonal settings."
        }
    }
}

enum MoonbaseHomeJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return object
    }

    static func value(_ key: String, in object: [String: Any]) -> Any? {
        object[key] ?? object.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    static func text(_ key: String, in object: [String: Any]) -> String? {
        guard let token = value(key, in: object) as? String else { return nil }
        let stripped = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    fileprivate static func set(_ key: String, to value: Any, in object: inout [String: Any]) throws {
        let keys = object.keys.filter { $0.caseInsensitiveCompare(key) == .orderedSame }
        guard keys.count < 2 else { throw MediaServerError.invalidResponse }
        object[keys.first ?? key] = value
    }

    fileprivate static func integer(_ key: String, in object: [String: Any]) -> Int? {
        guard let number = value(key, in: object) as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }

    static func positiveRevision(in object: [String: Any]) -> Int64? {
        guard let number = value("lastUpdated", in: object) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let revision = number as? Int64, revision > 0 else { return nil }
        return revision
    }

    static func boolean(_ key: String, in object: [String: Any]) -> Bool? {
        guard let number = value(key, in: object) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
