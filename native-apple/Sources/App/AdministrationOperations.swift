import Foundation

extension ServerAdministrationClient {
    func activity(filter: AdministrationActivityFilter, startIndex: Int) async throws -> AdministrationActivityPage {
        let data = try await administrationRequest(
            path: ["System", "ActivityLog", "Entries"], query: filter.query(startIndex: startIndex, isEmby: isEmby)
        )
        let result = try JSONDecoder().decode(AdministrationRecords<AdministrationActivityEntry>.self, from: data)
        let followingIndex = startIndex + result.items.count
        let hasMore = !result.items.isEmpty && followingIndex < (result.totalCount ?? followingIndex)
        return AdministrationActivityPage(entries: result.items, totalCount: result.totalCount,
                                          nextIndex: hasMore ? followingIndex : nil)
    }

    func activityUsers() async throws -> [AdministrationUser] {
        let path = isEmby ? ["Users", "Query"] : ["Users"]
        let data = try await administrationRequest(path: path)
        return try JSONDecoder().decode(AdministrationRecords<AdministrationUser>.self, from: data).items
    }

    func activityUser(id: String) async throws -> AdministrationUser {
        let data = try await administrationRequest(path: ["Users", id])
        return try JSONDecoder().decode(AdministrationUser.self, from: data)
    }

    func logFiles() async throws -> [AdministrationLogFile] {
        let path = isEmby ? ["System", "Logs", "Query"] : ["System", "Logs"]
        let data = try await administrationRequest(path: path)
        return try JSONDecoder().decode(AdministrationRecords<AdministrationLogFile>.self, from: data).items
    }

    func logContents(name: String) async throws -> String {
        let path = ["System", "Logs", isEmby ? name : "Log"]
        let query = isEmby ? [] : [URLQueryItem(name: "name", value: name)]
        let data = try await administrationRequest(path: path, query: query, accept: "text/plain, */*")
        return String(decoding: data, as: UTF8.self)
    }

    func apiKeys() async throws -> [AdministrationAPIKey] {
        let data = try await administrationRequest(path: ["Auth", "Keys"])
        return try JSONDecoder().decode(AdministrationRecords<AdministrationAPIKey>.self, from: data).items
            .filter { !$0.token.isEmpty }
    }

    func createAPIKey(appName: String) async throws {
        let appName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appName.isEmpty else { throw AdministrationOperationsError.missingAppName }
        let app = URLQueryItem(name: isEmby ? "App" : "app", value: appName)
        _ = try await administrationRequest(path: ["Auth", "Keys"], query: [app], method: "POST")
    }

    func revokeAPIKey(token: String) async throws {
        guard !token.isEmpty else { throw AdministrationOperationsError.missingToken }
        _ = try await administrationRequest(path: ["Auth", "Keys", token], method: "DELETE")
    }
}

enum AdministrationOperationsError: LocalizedError {
    case missingAppName
    case missingToken

    var errorDescription: String? {
        switch self {
        case .missingAppName: "Enter a name for the application."
        case .missingToken: "The server did not provide a key to revoke."
        }
    }
}

private struct AdministrationRecords<Item: Decodable>: Decodable {
    let items: [Item]
    let totalCount: Int?

    private enum CodingKeys: String, CodingKey {
        case items = "Items", keys = "Keys", lowercaseItems = "items", lowercaseKeys = "keys"
        case totalCount = "TotalRecordCount"
    }

    init(from decoder: Decoder) throws {
        if let values = try? decoder.singleValueContainer().decode([Item].self) {
            items = values
            totalCount = nil
        } else {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            items = try values.decodeIfPresent([Item].self, forKey: .items)
                ?? values.decodeIfPresent([Item].self, forKey: .lowercaseItems)
                ?? values.decodeIfPresent([Item].self, forKey: .keys)
                ?? values.decodeIfPresent([Item].self, forKey: .lowercaseKeys)
                ?? []
            totalCount = try values.decodeIfPresent(Int.self, forKey: .totalCount)
        }
    }
}

enum AdministrationActivityMode: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case user = "User"
    case system = "System"

    var id: Self { self }

    var hasUser: String? {
        switch self {
        case .all: nil
        case .user: "true"
        case .system: "false"
        }
    }
}

enum AdministrationActivitySeverity: String, CaseIterable, Identifiable, Sendable {
    case trace = "Trace"
    case debug = "Debug"
    case information = "Information"
    case warning = "Warning"
    case error = "Error"
    case critical = "Critical"
    case none = "None"

    var id: Self { self }

    static func fromServer(_ value: String?) -> Self {
        switch value {
        case "Info": .information
        case "Warn": .warning
        case "Fatal": .critical
        case let value?: Self(rawValue: value) ?? .information
        case nil: .information
        }
    }
}

struct AdministrationActivityFilter: Equatable, Sendable {
    var mode: AdministrationActivityMode = .all
    var severity: AdministrationActivitySeverity?
    var username: String?
    var minimumDate: Date?
    var maximumDate: Date?

    func query(startIndex: Int, isEmby: Bool) -> [URLQueryItem] {
        var query = [
            URLQueryItem(name: isEmby ? "StartIndex" : "startIndex", value: String(startIndex)),
            URLQueryItem(name: isEmby ? "Limit" : "limit", value: "25")
        ]
        if let hasUser = mode.hasUser {
            query.append(URLQueryItem(name: isEmby ? "HasUserId" : "hasUserId", value: hasUser))
        }
        if let minimumDate {
            query.append(URLQueryItem(name: isEmby ? "MinDate" : "minDate", value: minimumDate.ISO8601Format()))
        }
        if !isEmby {
            if let maximumDate {
                query.append(URLQueryItem(name: "maxDate", value: maximumDate.ISO8601Format()))
            }
            if let severity {
                query.append(URLQueryItem(name: "severity", value: severity.rawValue))
            }
            if mode != .system, let username {
                query.append(URLQueryItem(name: "username", value: username))
            }
        }
        return query
    }
}

struct AdministrationActivityPage: Sendable {
    let entries: [AdministrationActivityEntry]
    let totalCount: Int?
    let nextIndex: Int?
}

struct AdministrationActivityEntry: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let overview: String?
    let shortOverview: String?
    let type: String?
    let date: Date?
    let userID: String?
    let itemID: String?
    let severity: AdministrationActivitySeverity

    private enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", overview = "Overview", shortOverview = "ShortOverview"
        case type = "Type", date = "Date", userID = "UserId", itemID = "ItemId", severity = "Severity"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(AdministrationString.self, forKey: .id).value
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        overview = try values.decodeIfPresent(String.self, forKey: .overview)
        shortOverview = try values.decodeIfPresent(String.self, forKey: .shortOverview)
        type = try values.decodeIfPresent(String.self, forKey: .type)
        date = parseAdministrationDate(try values.decodeIfPresent(String.self, forKey: .date))
        userID = try values.decodeIfPresent(AdministrationString.self, forKey: .userID)?.value
        let item = try values.decodeIfPresent(String.self, forKey: .itemID)
        itemID = item?.isEmpty == false ? item : nil
        severity = .fromServer(try values.decodeIfPresent(String.self, forKey: .severity))
    }
}

struct AdministrationLogFile: Decodable, Identifiable, Sendable {
    let name: String
    let size: Int64?
    private let modified: String?

    var id: String { name }
    var dateModified: Date? { parseAdministrationDate(modified) }

    private enum CodingKeys: String, CodingKey {
        case name = "Name", size = "Size", modified = "DateModified"
    }

    static func sorted(_ files: [Self], newestFirst: Bool) -> [Self] {
        files.map { (file: $0, date: $0.dateModified ?? .distantPast) }.sorted {
            if $0.date == $1.date { return $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending }
            return newestFirst ? $0.date > $1.date : $0.date < $1.date
        }.map(\.file)
    }
}

enum AdministrationLogLevel: String, CaseIterable, Identifiable, Sendable {
    case error = "Error"
    case warning = "Warning"
    case information = "Information"
    case debug = "Debug"

    var id: Self { self }

    fileprivate static func read(from line: String) -> Self? {
        switch line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true).dropFirst(2).first {
        case "Error", "Fatal": return .error
        case "Warn": return .warning
        case "Info": return .information
        case "Debug": return .debug
        default: break
        }
        for (tag, level) in [("[ERR]", Self.error), ("[WRN]", .warning), ("[INF]", .information), ("[DBG]", .debug)] {
            if line.range(of: tag, options: .caseInsensitive) != nil { return level }
        }
        return nil
    }
}

struct AdministrationLogLine: Identifiable, Sendable {
    let id: Int
    let text: String
    let level: AdministrationLogLevel?

    static func matching(_ contents: String, query: String, level: AdministrationLogLevel?) -> [Self] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return contents.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").enumerated().compactMap { index, line in
            guard !line.isEmpty, query.isEmpty || line.localizedCaseInsensitiveContains(query) else { return nil }
            let lineLevel = AdministrationLogLevel.read(from: line)
            guard level == nil || lineLevel == level else { return nil }
            return Self(id: index, text: line, level: lineLevel)
        }
    }
}

struct AdministrationAPIKey: Decodable, Identifiable, Sendable {
    let token: String
    let appName: String
    let createdAt: Date?

    var id: String { token }
    var maskedToken: String {
        guard token.count > 8 else { return String(repeating: "•", count: token.count) }
        return "\(token.prefix(4))••••\(token.suffix(4))"
    }

    private enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken", key = "Key", token = "Token", id = "Id"
        case appName = "AppName", app = "App", name = "Name", client = "Client"
        case createdAt = "DateCreated", lastActivity = "DateLastActivity"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        token = try [.accessToken, .key, .token, .id].lazy.compactMap { key in
            try values.decodeIfPresent(AdministrationString.self, forKey: key)?.value
        }.first ?? ""
        appName = try [.appName, .app, .name, .client].lazy.compactMap { key in
            try values.decodeIfPresent(AdministrationString.self, forKey: key)?.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.first ?? ""
        let created = try values.decodeIfPresent(String.self, forKey: .createdAt)
        let lastActivity = try values.decodeIfPresent(String.self, forKey: .lastActivity)
        createdAt = parseAdministrationDate(created) ?? parseAdministrationDate(lastActivity)
    }
}

private struct AdministrationString: Decodable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            value = text
        } else {
            value = String(try container.decode(Int64.self))
        }
    }
}
