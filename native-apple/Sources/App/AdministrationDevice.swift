import Foundation

extension ServerAdministrationClient {
    func devices(userID: String? = nil) async throws -> [AdministrationDevice] {
        let query = userID.flatMap { isEmby ? nil : URLQueryItem(name: "userId", value: $0) }
        let data = try await administrationRequest(path: ["Devices"], query: query.map { [$0] } ?? [])
        let records = try JSONDecoder().decode(AdministrationRecords<AdministrationDevice>.self, from: data)
        return records.items.filter { device in
            !device.id.isEmpty && (!isEmby || userID == nil || device.lastUserID == userID)
        }
    }

    func renameDevice(_ device: AdministrationDevice, name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != device.displayName, !name.isEmpty || device.customName != nil else { return }
        let payload = try JSONEncoder().encode(DeviceRename(customName: name.isEmpty ? nil : name))
        _ = try await administrationRequest(path: ["Devices", "Options"], query: [deviceQuery(id: device.id)],
                                            method: "POST", body: payload)
    }

    func deleteDevice(id: String) async throws {
        _ = try await administrationRequest(path: ["Devices"], query: [deviceQuery(id: id)], method: "DELETE")
    }

    func deleteOtherDevices(confirmedIDs: Set<String>) async throws -> AdministrationDeviceDeletion {
        guard !confirmedIDs.isEmpty else { return AdministrationDeviceDeletion(deletedIDs: [], failedIDs: []) }
        let latest = try await devices()
        var deletedIDs: [String] = []
        var failedIDs: [String] = []
        for device in latest where confirmedIDs.contains(device.id) && !device.isCurrentDevice(id: currentDeviceID) {
            try Task.checkCancellation()
            do {
                try await deleteDevice(id: device.id)
                deletedIDs.append(device.id)
            } catch MediaServerError.http(404) {
                deletedIDs.append(device.id)
            } catch {
                try Task.checkCancellation()
                failedIDs.append(device.id)
            }
        }
        return AdministrationDeviceDeletion(deletedIDs: deletedIDs, failedIDs: failedIDs)
    }

    private func deviceQuery(id: String) -> URLQueryItem {
        URLQueryItem(name: isEmby ? "Id" : "id", value: id)
    }

    private struct DeviceRename: Encodable {
        let customName: String?
        private enum CodingKeys: String, CodingKey { case customName = "CustomName" }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(customName, forKey: .customName)
        }
    }
}

struct AdministrationDeviceDeletion: Sendable {
    let deletedIDs: [String]
    let failedIDs: [String]
}

struct AdministrationDevice: Decodable, Identifiable, Sendable {
    let id: String
    let name: String?
    let customName: String?
    let appName: String?
    let appVersion: String?
    let lastUserName: String?
    let lastUserID: String?
    let reportedDeviceID: String?
    let dateLastActivity: Date?

    var displayName: String { customName ?? name ?? id }

    var app: String {
        [appName, appVersion].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func isCurrentDevice(id currentDeviceID: String) -> Bool {
        (reportedDeviceID ?? id) == currentDeviceID
    }

    static func matching(_ devices: [Self], query: String, username: String?) -> [Self] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return devices.filter { device in
            guard username == nil || username == device.lastUserName else { return false }
            return query.isEmpty || [device.displayName, device.appName, device.lastUserName]
                .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", customName = "CustomName", appName = "AppName", appVersion = "AppVersion"
        case lastUserName = "LastUserName", lastUserID = "LastUserId", reportedDeviceID = "ReportedDeviceId"
        case dateLastActivity = "DateLastActivity"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(AdministrationString.self, forKey: .id)?.value ?? ""
        name = try values.decodeIfPresent(String.self, forKey: .name)
        let custom = try values.decodeIfPresent(String.self, forKey: .customName)
        customName = custom?.isEmpty == false ? custom : nil
        appName = try values.decodeIfPresent(String.self, forKey: .appName)
        appVersion = try values.decodeIfPresent(AdministrationString.self, forKey: .appVersion)?.value
        lastUserName = try values.decodeIfPresent(String.self, forKey: .lastUserName)
        lastUserID = try values.decodeIfPresent(AdministrationString.self, forKey: .lastUserID)?.value
        let reported = try values.decodeIfPresent(AdministrationString.self, forKey: .reportedDeviceID)?.value
        reportedDeviceID = reported?.isEmpty == false ? reported : nil
        dateLastActivity = parseAdministrationDate(try values.decodeIfPresent(String.self, forKey: .dateLastActivity))
    }
}
