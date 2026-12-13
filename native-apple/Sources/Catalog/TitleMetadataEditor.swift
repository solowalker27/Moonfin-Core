import Foundation

extension ServerAdministrationClient {
    func loadTitleMetadata(id: String, expectedType: String? = nil, isCurrent: CurrentScope? = nil) async throws -> TitleMetadataDraft {
        let item = try await titleMetadataItem(id: id, isCurrent: isCurrent)
        try requireExpectedMetadataIdentity(item, id: id, expectedType: expectedType)
        let data = try await administrationRequest(path: ["Items", id, "MetadataEditor"], isCurrent: isCurrent)
        let options = try JSONDecoder().decode(TitleMetadataDraft.Options.self, from: data)
        return try TitleMetadataDraft(item: item, options: options, accountID: currentAccountID, kind: providerKind)
    }

    func saveTitleMetadata(_ draft: TitleMetadataDraft, expectedType: String? = nil, isCurrent: CurrentScope? = nil) async throws {
        guard draft.accountID == currentAccountID, draft.kind == providerKind else { throw TitleMetadataError.invalidItem }
        guard draft.hasChanges else { return }
        let edits = try draft.validatedEdits()
        let latest = try await titleMetadataItem(id: draft.id, isCurrent: isCurrent)
        try requireExpectedMetadataIdentity(latest, id: draft.id, expectedType: expectedType)
        let body = try draft.updateBody(latest: latest, edits: edits)
        try Task.checkCancellation()
        _ = try await administrationRequest(path: ["Items", draft.id], method: "POST", body: body, isCurrent: isCurrent)
    }

    private func requireExpectedMetadataIdentity(_ item: [String: Any], id: String, expectedType: String?) throws {
        guard let expectedType else { return }
        guard let received = item["Id"] as? String, received.utf8.elementsEqual(id.utf8),
              item["Type"] as? String == expectedType else { throw TitleMetadataError.invalidItem }
    }

    func titleMetadataItem(id: String, isCurrent: CurrentScope? = nil) async throws -> [String: Any] {
        guard !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines), !id.contains("/") else {
            throw TitleMetadataError.invalidItem
        }
        let fields = isEmby ? [] : [URLQueryItem(name: "Fields", value: "Overview,Genres,People,DateCreated,ProviderIds")]
        let data = try await administrationRequest(path: ["Users", currentUserID, "Items", id], query: fields, isCurrent: isCurrent)
        guard let item = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let received = item["Id"] as? String, received.caseInsensitiveCompare(id) == .orderedSame,
              let type = item["Type"] as? String,
              TitleMetadataDraft.canEdit(kind: providerKind, itemType: type, kidsMode: false) else {
            throw TitleMetadataError.invalidItem
        }
        return item
    }
}

struct TitleMetadataDraft: Sendable {
    enum Field: String, CaseIterable, Identifiable, Sendable {
        case title = "Name", originalTitle = "OriginalTitle", sortTitle = "ForcedSortName"
        case originalLanguage = "OriginalLanguage", overview = "Overview", tagline = "Taglines"
        case genres = "Genres", tags = "Tags", productionLocations = "ProductionLocations"
        case productionYear = "ProductionYear", premiereDate = "PremiereDate", endDate = "EndDate"
        case communityRating = "CommunityRating", criticRating = "CriticRating"
        case officialRating = "OfficialRating", customRating = "CustomRating"
        case metadataLanguage = "PreferredMetadataLanguage", metadataCountry = "PreferredMetadataCountryCode"
        case album = "Album", seriesName = "SeriesName", indexNumber = "IndexNumber", parentIndexNumber = "ParentIndexNumber"

        var id: Self { self }

        var label: String {
            switch self {
            case .title: "Title"
            case .originalTitle: "Original Title"
            case .sortTitle: "Sort Title"
            case .originalLanguage: "Original Language"
            case .overview: "Overview"
            case .tagline: "Tagline"
            case .genres: "Genres"
            case .tags: "Tags"
            case .productionLocations: "Production Locations"
            case .productionYear: "Production Year"
            case .premiereDate: "Premiere Date"
            case .endDate: "End Date"
            case .communityRating: "Community Rating"
            case .criticRating: "Critic Rating"
            case .officialRating: "Official Rating"
            case .customRating: "Custom Rating"
            case .metadataLanguage: "Preferred Metadata Language"
            case .metadataCountry: "Preferred Metadata Country"
            case .album: "Album"
            case .seriesName: "Series Name"
            case .indexNumber: "Number"
            case .parentIndexNumber: "Parent Number"
            }
        }

        var acceptsMultipleLines: Bool {
            self == .overview || isList
        }

        var isList: Bool { [.genres, .tags, .productionLocations].contains(self) }

        var prompt: String? {
            switch self {
            case .genres, .tags, .productionLocations: "One per line"
            case .premiereDate, .endDate: "YYYY-MM-DD"
            case .communityRating: "0–10"
            case .criticRating: "0–100"
            case .originalLanguage, .metadataLanguage: "Language code"
            case .metadataCountry: "Country code"
            default: nil
            }
        }
    }

    struct Options: Decodable, Sendable {
        struct Provider: Identifiable, Sendable {
            let id: String
            let name: String
        }

        private struct ExternalID: Decodable {
            let key: String?
            let name: String?
            enum CodingKeys: String, CodingKey { case key = "Key", name = "Name" }
        }

        let providers: [Provider]
        enum CodingKeys: String, CodingKey { case providers = "ExternalIdInfos" }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let entries = try container.decodeIfPresent([ExternalID].self, forKey: .providers) ?? []
            providers = entries.compactMap { entry in
                guard let key = entry.key, !key.isEmpty else { return nil }
                return Provider(id: key, name: entry.name ?? key)
            }
        }
    }

    let id: String
    let itemType: String
    let accountID: String
    let kind: ServerKind
    let providers: [Options.Provider]
    private let originalValues: [Field: String]
    private let originalProviderIDs: [String: String]
    private let originalLockState: Bool
    private var values: [Field: String]
    var providerIDs: [String: String]
    var locked: Bool

    init(item: [String: Any], options: Options, accountID: String, kind: ServerKind) throws {
        guard let id = item["Id"] as? String, let itemType = item["Type"] as? String,
              item["Name"] is String else { throw TitleMetadataError.invalidItem }
        self.id = id
        self.itemType = itemType
        self.accountID = accountID
        self.kind = kind
        var seen = Set<String>()
        providers = options.providers.filter { seen.insert($0.id.lowercased()).inserted }
        originalValues = Dictionary(uniqueKeysWithValues: Field.allCases.map { ($0, Self.display($0, in: item)) })
        let storedIDs = item["ProviderIds"] as? [String: String] ?? [:]
        originalProviderIDs = Dictionary(uniqueKeysWithValues: providers.map { provider in
            (provider.id, Self.providerKey(provider.id, in: storedIDs).flatMap { storedIDs[$0] } ?? "")
        })
        originalLockState = item["LockData"] as? Bool ?? false
        values = originalValues
        providerIDs = originalProviderIDs
        locked = originalLockState
    }

    subscript(_ field: Field) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }

    var hasChanges: Bool {
        values != originalValues || providers.contains { (providerIDs[$0.id] ?? "") != originalProviderIDs[$0.id] }
            || locked != originalLockState
    }

    static func canEdit(kind: ServerKind, itemType: String, kidsMode: Bool) -> Bool {
        guard !kidsMode, kind != .plex else { return false }
        return [
            "Movie", "Series", "Season", "Episode", "Trailer", "Video", "MusicVideo", "Audio", "MusicAlbum",
            "MusicArtist", "Book", "AudioBook", "Audiobook", "Person", "BoxSet", "Playlist", "Photo", "PhotoAlbum",
        ].contains(itemType)
    }

    func validatedEdits() throws -> [Field: Any] {
        var edits: [Field: Any] = [:]
        for field in Field.allCases where self[field] != originalValues[field] {
            let text = self[field].trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                guard field != .title else { throw TitleMetadataError.invalidField(field) }
                if [.tagline, .genres, .tags, .productionLocations].contains(field) {
                    edits[field] = [String]()
                } else {
                    edits[field] = NSNull()
                }
                continue
            }
            switch field {
            case .communityRating:
                guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite, (0...10).contains(value) else {
                    throw TitleMetadataError.invalidField(field)
                }
                edits[field] = value
            case .criticRating:
                guard let value = Int(text), (0...100).contains(value) else { throw TitleMetadataError.invalidField(field) }
                edits[field] = value
            case .productionYear, .indexNumber, .parentIndexNumber:
                let range = field == .productionYear ? 1...9999 : 0...Int(Int32.max)
                guard let value = Int(text), range.contains(value) else { throw TitleMetadataError.invalidField(field) }
                edits[field] = value
            case .premiereDate, .endDate:
                let dateStyle = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
                guard let date = try? dateStyle.parse(text), dateStyle.format(date) == text else {
                    throw TitleMetadataError.invalidField(field)
                }
                edits[field] = date.ISO8601Format()
            case .genres, .tags, .productionLocations:
                var seen = Set<String>()
                edits[field] = text.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && seen.insert($0).inserted }
            case .tagline:
                edits[field] = [text]
            default:
                edits[field] = text
            }
        }
        return edits
    }

    func updateBody(latest: [String: Any], edits: [Field: Any]) throws -> Data {
        guard let latestID = latest["Id"] as? String, latestID.caseInsensitiveCompare(id) == .orderedSame,
              latest["Type"] as? String == itemType else {
            throw TitleMetadataError.invalidItem
        }
        var output = latest.filter { Self.writableFields.contains($0.key) }
        for (field, value) in edits {
            let current = Self.display(field, in: latest)
            let edited = Self.display(field, in: [field.rawValue: value])
            guard current == originalValues[field] || current == edited else { throw TitleMetadataError.conflict }
            if field == .tagline, let taglines = value as? [String] {
                let otherTaglines = (latest[field.rawValue] as? [String] ?? []).dropFirst()
                output[field.rawValue] = taglines + otherTaglines
            } else {
                output[field.rawValue] = value
            }
        }
        if kind == .emby {
            if let tags = edits[.tags] as? [String] ?? (output["TagItems"] == nil ? latest["Tags"] as? [String] : nil) {
                let previous = latest["TagItems"] as? [[String: Any]] ?? []
                output["TagItems"] = tags.map { tag in previous.first { $0["Name"] as? String == tag } ?? ["Name": tag] }
            }
            output.removeValue(forKey: "Tags")
        } else {
            output.removeValue(forKey: "TagItems")
        }

        var identifiers = latest["ProviderIds"] as? [String: String] ?? [:]
        var identifiersEdited = false
        for provider in providers where (providerIDs[provider.id] ?? "") != originalProviderIDs[provider.id] {
            let key = Self.providerKey(provider.id, in: identifiers) ?? provider.id
            let current = identifiers[key] ?? ""
            let value = providerIDs[provider.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard current == originalProviderIDs[provider.id] || current == value else { throw TitleMetadataError.conflict }
            identifiers[key] = value.isEmpty ? nil : value
            identifiersEdited = true
        }
        if identifiersEdited { output["ProviderIds"] = identifiers }
        if locked != originalLockState {
            let current = latest["LockData"] as? Bool ?? false
            guard current == originalLockState || current == locked else { throw TitleMetadataError.conflict }
            output["LockData"] = locked
        }
        return try JSONSerialization.data(withJSONObject: output)
    }

    private static func display(_ field: Field, in item: [String: Any]) -> String {
        let stored = item[field.rawValue]
        switch field {
        case .premiereDate, .endDate:
            return (stored as? String).map { String($0.prefix(10)) } ?? ""
        case .tagline:
            return (stored as? [String])?.first ?? ""
        case .genres, .productionLocations:
            return (stored as? [String] ?? []).joined(separator: "\n")
        case .tags:
            let tags = stored as? [String] ?? (item["TagItems"] as? [[String: Any]])?.compactMap { $0["Name"] as? String } ?? []
            return tags.joined(separator: "\n")
        case .communityRating, .criticRating, .productionYear, .indexNumber, .parentIndexNumber:
            return (stored as? NSNumber)?.stringValue ?? ""
        default:
            return stored as? String ?? ""
        }
    }

    private static func providerKey(_ key: String, in identifiers: [String: String]) -> String? {
        if identifiers[key] != nil { return key }
        return identifiers.keys.first { $0.caseInsensitiveCompare(key) == .orderedSame }
    }

    private static let writableFields = Set(Field.allCases.map(\.rawValue) + [
        "Id", "AirsBeforeSeasonNumber", "AirsAfterSeasonNumber", "AirsBeforeEpisodeNumber", "DisplayOrder",
        "AlbumArtists", "ArtistItems", "Status", "AirDays", "AirTime", "TagItems", "Studios", "DateCreated",
        "Height", "AspectRatio", "Video3DFormat", "People", "LockData", "LockedFields", "ProviderIds", "RunTimeTicks",
    ])
}

enum TitleMetadataError: LocalizedError {
    case invalidItem, invalidField(TitleMetadataDraft.Field), conflict

    var errorDescription: String? {
        switch self {
        case .invalidItem: "This title’s metadata can’t be edited."
        case .invalidField(let field): "Enter a valid value for \(field.label)."
        case .conflict: "This title was edited on the server. Close and reopen the editor to load the latest metadata."
        }
    }
}
