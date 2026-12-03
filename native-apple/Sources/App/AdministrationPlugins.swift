import Foundation

extension ServerAdministrationClient {
    func installedPlugins() async throws -> [AdministrationPlugin] {
        let data = try await administrationRequest(path: ["Plugins"])
        return try JSONDecoder().decode(AdministrationRecords<AdministrationPlugin>.self, from: data).items
            .filter { !$0.id.isEmpty }
    }

    func pluginCatalog() async throws -> [AdministrationPluginPackage] {
        let query = isEmby ? [
            URLQueryItem(name: "TargetSystems", value: "Server"), URLQueryItem(name: "IsAdult", value: "false"),
            URLQueryItem(name: "PackageType", value: "UserInstalled")
        ] : []
        let data = try await administrationRequest(path: ["Packages"], query: query)
        return try JSONDecoder().decode(AdministrationRecords<AdministrationPluginPackage>.self, from: data).items
            .filter { !$0.name.isEmpty }
    }

    func changePlugin(_ plugin: AdministrationPlugin, action: AdministrationPluginAction) async throws {
        guard plugin.supports(action, isEmby: isEmby) else { throw AdministrationPluginError.unsupportedAction }
        if isEmby {
            _ = try await administrationRequest(path: ["Plugins", plugin.id, "Delete"], method: "POST")
            return
        }
        let version = plugin.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { throw AdministrationPluginError.missingVersion }
        func request(version: String) async throws {
            let path = ["Plugins", plugin.id, version]
            if action == .uninstall {
                _ = try await administrationRequest(path: path, method: "DELETE")
            } else {
                _ = try await administrationRequest(path: path + [action.rawValue], method: "POST")
            }
        }
        do {
            try await request(version: version)
        } catch MediaServerError.http(404) {
            guard let range = version.range(of: #"^\d+(?:\.\d+){1,3}"#, options: .regularExpression),
                  String(version[range]) != version else { throw MediaServerError.http(404) }
            try await request(version: String(version[range]))
        }
    }

    func installPlugin(_ package: AdministrationPluginPackage, version: AdministrationPluginVersion, confirmed: Bool) async throws {
        guard !version.requiresConfirmation || confirmed else { throw AdministrationPluginError.confirmationRequired }
        guard !version.version.isEmpty, package.versions.contains(version) else { throw AdministrationPluginError.missingVersion }
        var query = [URLQueryItem(name: isEmby ? "Version" : "version", value: version.version)]
        if !package.assemblyID.isEmpty {
            query.append(URLQueryItem(name: isEmby ? "AssemblyGuid" : "assemblyGuid", value: package.assemblyID))
        }
        if isEmby {
            if let classification = version.classification {
                query.append(URLQueryItem(name: "UpdateClass", value: classification))
            }
        } else if !version.repositoryURL.isEmpty {
            query.append(URLQueryItem(name: "repositoryUrl", value: version.repositoryURL))
        }
        _ = try await administrationRequest(path: ["Packages", "Installed", package.name], query: query, method: "POST")
    }

    func pluginRepositories() async throws -> [AdministrationPluginRepository] {
        guard !isEmby else { return [] }
        let data = try await administrationRequest(path: ["Repositories"])
        return try JSONDecoder().decode([AdministrationPluginRepository].self, from: data)
    }

    func editPluginRepository(_ change: AdministrationRepositoryChange) async throws {
        guard !isEmby else { throw AdministrationPluginError.unsupportedAction }
        let data = try await administrationRequest(path: ["Repositories"])
        guard var repositories = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw MediaServerError.invalidResponse
        }
        switch change {
        case .add(let name, let url):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let components = URLComponents(string: url), let scheme = components.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), components.host != nil, components.user == nil,
                  components.password == nil, components.url != nil else { throw AdministrationPluginError.invalidRepository }
            guard !repositories.contains(where: { $0["Url"] as? String == url }) else {
                throw AdministrationPluginError.duplicateRepository
            }
            repositories.append(["Name": name, "Url": url, "Enabled": true])
        case .setEnabled(let url, let enabled):
            guard let index = repositories.firstIndex(where: { $0["Url"] as? String == url }) else {
                throw AdministrationPluginError.missingRepository
            }
            guard repositories[index]["Enabled"] as? Bool != enabled else { return }
            repositories[index]["Enabled"] = enabled
        case .remove(let url):
            guard let index = repositories.firstIndex(where: { $0["Url"] as? String == url }) else {
                throw AdministrationPluginError.missingRepository
            }
            repositories.remove(at: index)
        }
        let payload = try JSONSerialization.data(withJSONObject: repositories)
        _ = try await administrationRequest(path: ["Repositories"], method: "POST", body: payload)
    }
}

enum AdministrationPluginError: LocalizedError {
    case unsupportedAction
    case missingVersion
    case confirmationRequired
    case invalidRepository
    case duplicateRepository
    case missingRepository

    var errorDescription: String? {
        switch self {
        case .unsupportedAction: "This server does not support that action for this plugin."
        case .missingVersion: "The server did not provide a selectable version."
        case .confirmationRequired: "Confirm the repository before installing this version."
        case .invalidRepository: "Enter a repository name and a valid HTTP or HTTPS manifest URL."
        case .duplicateRepository: "This repository is already on the server."
        case .missingRepository: "The repository changed on the server. Refresh and try again."
        }
    }
}

enum AdministrationPluginAction: String, Sendable {
    case enable = "Enable"
    case disable = "Disable"
    case uninstall = "Uninstall"
}

enum AdministrationPluginStatus: String, CaseIterable, Identifiable, Sendable {
    case active = "Active"
    case disabled = "Disabled"
    case restart = "Restart"
    case notSupported = "NotSupported"
    case malfunctioned = "Malfunctioned"
    case superseded = "Superseded"
    case deleted = "Deleted"

    var id: Self { self }

    var title: String {
        switch self {
        case .restart: "Restart Required"
        case .notSupported: "Not Supported"
        case .deleted: "Pending Removal"
        default: rawValue
        }
    }
}

struct AdministrationPlugin: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let version: String
    let description: String
    let canUninstall: Bool
    let status: AdministrationPluginStatus

    var recordID: String { "\(id)/\(version)" }

    func supports(_ action: AdministrationPluginAction, isEmby: Bool) -> Bool {
        if isEmby { return action == .uninstall }
        return canUninstall
    }

    static func matching(_ plugins: [Self], status: AdministrationPluginStatus?) -> [Self] {
        plugins.filter { status == nil || status == $0.status }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", version = "Version", description = "Description", canUninstall = "CanUninstall", status = "Status"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try values.decodeIfPresent(AdministrationString.self, forKey: .version)?.value ?? ""
        description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
        canUninstall = try values.decodeIfPresent(Bool.self, forKey: .canUninstall) == true
        let storedStatus = try values.decodeIfPresent(String.self, forKey: .status)
        status = storedStatus == "Superceded" ? .superseded : storedStatus.flatMap(AdministrationPluginStatus.init(rawValue:)) ?? .active
    }
}

struct AdministrationPluginPackage: Decodable, Identifiable, Sendable {
    let assemblyID: String
    let name: String
    let description: String
    let overview: String
    let owner: String?
    let category: String?
    let versions: [AdministrationPluginVersion]
    let premium: Bool

    var id: String { assemblyID.isEmpty ? name : assemblyID }

    func update(after plugin: AdministrationPlugin) -> AdministrationPluginVersion? {
        guard !assemblyID.isEmpty, assemblyID == plugin.id.lowercased() else { return nil }
        return newestVersions.first { AdministrationPluginVersion.compare($0.version, plugin.version) == .orderedDescending }
    }

    var newestVersions: [AdministrationPluginVersion] {
        versions.filter { !$0.version.isEmpty }.sorted {
            AdministrationPluginVersion.compare($0.version, $1.version) == .orderedDescending
        }
    }

    enum CodingKeys: String, CodingKey {
        case assemblyID = "guid", name, description, shortDescription, overview, owner, category, versions, premium = "isPremium"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        assemblyID = try values.decodeIfPresent(String.self, forKey: .assemblyID)?.lowercased() ?? ""
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try values.decodeIfPresent(String.self, forKey: .description)
            ?? values.decodeIfPresent(String.self, forKey: .shortDescription) ?? ""
        overview = try values.decodeIfPresent(String.self, forKey: .overview) ?? ""
        owner = try values.decodeIfPresent(String.self, forKey: .owner)
        category = try values.decodeIfPresent(String.self, forKey: .category)
        versions = try values.decodeIfPresent([AdministrationPluginVersion].self, forKey: .versions) ?? []
        premium = try values.decodeIfPresent(Bool.self, forKey: .premium) == true
    }
}

struct AdministrationPluginVersion: Decodable, Equatable, Identifiable, Sendable {
    let version: String
    let changelog: String?
    let repositoryName: String?
    let repositoryURL: String
    let classification: String?

    var id: String { [version, repositoryURL, classification ?? ""].joined(separator: "|") }

    var requiresConfirmation: Bool {
        guard let url = URLComponents(string: repositoryURL), url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "repo.jellyfin.org", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return true }
        return false
    }

    static func compare(_ first: String, _ second: String) -> ComparisonResult {
        func components(_ version: String) -> [Int] {
            version.split { !$0.isASCII || !$0.isNumber }.map { Int($0) ?? 0 }
        }
        let left = components(first)
        let right = components(second)
        for index in 0..<max(left.count, right.count) {
            let firstNumber = index < left.count ? left[index] : 0
            let secondNumber = index < right.count ? right[index] : 0
            if firstNumber != secondNumber { return firstNumber < secondNumber ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    enum CodingKeys: String, CodingKey {
        case version, versionString = "versionStr", changelog, description, repositoryName, repositoryURL = "repositoryUrl", classification
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try values.decodeIfPresent(String.self, forKey: .version)
            ?? values.decodeIfPresent(String.self, forKey: .versionString)
        version = stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        changelog = try values.decodeIfPresent(String.self, forKey: .changelog)
            ?? values.decodeIfPresent(String.self, forKey: .description)
        repositoryName = try values.decodeIfPresent(String.self, forKey: .repositoryName)
        repositoryURL = try values.decodeIfPresent(String.self, forKey: .repositoryURL) ?? ""
        classification = try values.decodeIfPresent(String.self, forKey: .classification)
    }
}

struct AdministrationPluginRepository: Decodable, Identifiable, Sendable {
    let name: String
    let url: String
    let enabled: Bool

    var id: String { url }

    private enum CodingKeys: String, CodingKey { case name = "Name", url = "Url", enabled = "Enabled" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        url = try values.decodeIfPresent(String.self, forKey: .url) ?? ""
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

enum AdministrationRepositoryChange: Sendable {
    case add(name: String, url: String)
    case setEnabled(url: String, enabled: Bool)
    case remove(url: String)
}
