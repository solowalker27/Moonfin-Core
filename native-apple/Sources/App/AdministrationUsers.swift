import Foundation

extension ServerAdministrationClient {
    func manageUser(id: String) async throws -> AdministrationManagedUser {
        let data = try await administrationRequest(path: ["Users", id])
        return try AdministrationManagedUser(data: data)
    }

    func userChoices() async throws -> AdministrationUserChoices {
        let route = isEmby ? ["Library", "VirtualFolders", "Query"] : ["Library", "VirtualFolders"]
        async let libraryData = administrationRequest(path: route)
        async let channels = userChannels()
        let libraries = try await JSONDecoder().decode(AdministrationRecords<AdministrationLibrary>.self, from: libraryData).items
        return try await AdministrationUserChoices(
            libraries: libraries.map { AdministrationUserChoice(id: $0.id, name: $0.name) }, channels: channels
        )
    }

    func userImage(id: String, tag: String) async throws -> Data {
        try await administrationRequest(path: ["Users", id, "Images", "Primary"], query: [
            URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "maxWidth", value: "128")
        ], accept: "image/*")
    }

    func createUser(name: String, password: String?, access: AdministrationUserAccess) async throws -> AdministrationCreatedUser {
        let name = try userName(name)
        let password = password.flatMap { $0.isEmpty ? nil : $0 }
        var body = ["Name": name]
        if !isEmby { body["Password"] = password }
        let data = try await administrationRequest(path: ["Users", "New"], method: "POST", body: JSONEncoder().encode(body))
        let created = try AdministrationManagedUser(data: data)
        guard !created.id.isEmpty else { throw MediaServerError.invalidResponse }
        var warnings: [String] = []
        do {
            try await updateUserAccess(id: created.id, access: access)
        } catch {
            warnings.append("Library and channel access could not be saved. \(error.localizedDescription)")
        }
        if isEmby, let password {
            do {
                try await sendPassword(id: created.id, change: .set(new: password, current: nil))
            } catch {
                warnings.append("The password could not be set. \(error.localizedDescription)")
            }
        }
        let warning = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
        return AdministrationCreatedUser(user: created, warning: warning)
    }

    func renameUser(id: String, name: String) async throws {
        let name = try userName(name)
        var values = try await userObject(id: id)
        guard values["Name"] as? String != name else { return }
        values["Name"] = name
        try await postUser(id: id, action: nil, body: JSONSerialization.data(withJSONObject: values))
    }

    func updateUserPermissions(id: String, changes: [AdministrationUserPermission: Bool]) async throws {
        guard !changes.isEmpty else { return }
        try await updateUserPolicy(id: id, values: Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value) }))
    }

    func updateUserAccess(id: String, access: AdministrationUserAccess) async throws {
        var values: [String: Any] = [
            "EnableAllFolders": access.allFolders,
            "EnabledFolders": access.allFolders ? [] : access.folders.sorted()
        ]
        if let allChannels = access.allChannels {
            values["EnableAllChannels"] = allChannels
            values["EnabledChannels"] = allChannels ? [] : access.channels.sorted()
        }
        try await updateUserPolicy(id: id, values: values)
    }

    func changeUserPassword(id: String, change: AdministrationUserPasswordChange) async throws {
        if case .set(let new, _) = change, new.isEmpty {
            let user = try await manageUser(id: id)
            guard !user.isAdministrator else { throw AdministrationUsersError.emptyAdministratorPassword }
        }
        try await sendPassword(id: id, change: change)
    }

    func deleteUser(id: String) async throws {
        guard id.caseInsensitiveCompare(currentUserID) != .orderedSame else {
            throw AdministrationUsersError.currentUserDeletion
        }
        _ = try await administrationRequest(path: ["Users", id], method: "DELETE")
    }

    private func userChannels() async throws -> [AdministrationUserChoice] {
        do {
            let data = try await administrationRequest(path: ["Channels"])
            return try JSONDecoder().decode(AdministrationRecords<AdministrationUserChoice>.self, from: data).items
        } catch MediaServerError.http(404) {
            return []
        }
    }

    private func userName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AdministrationUsersError.emptyName }
        return name
    }

    private func userObject(id: String) async throws -> [String: Any] {
        let data = try await administrationRequest(path: ["Users", id])
        return try AdministrationManagedUser.object(data)
    }

    private func updateUserPolicy(id: String, values: [String: Any]) async throws {
        let user = try await userObject(id: id)
        guard var policy = user["Policy"] as? [String: Any] else { throw MediaServerError.invalidResponse }
        policy.merge(values) { _, updated in updated }
        _ = try await administrationRequest(path: ["Users", id, "Policy"], method: "POST",
                                            body: JSONSerialization.data(withJSONObject: policy))
    }

    private func sendPassword(id: String, change: AdministrationUserPasswordChange) async throws {
        var body: [String: Any]
        switch change {
        case .set(let password, let current):
            body = ["NewPw": password, "ResetPassword": false]
            if let current { body["CurrentPw"] = current }
        case .reset:
            body = ["ResetPassword": true]
        }
        try await postUser(id: id, action: "Password", body: JSONSerialization.data(withJSONObject: body))
    }

    private func postUser(id: String, action: String?, body: Data) async throws {
        let suffix = action.map { [$0] } ?? []
        let legacy = ["Users", id] + suffix
        if !isEmby {
            do {
                _ = try await administrationRequest(path: ["Users"] + suffix, query: [URLQueryItem(name: "userId", value: id)],
                                                    method: "POST", body: body)
                return
            } catch MediaServerError.http(let status) where [400, 404, 405].contains(status) {
                // Older Jellyfin releases put the user ID in the path.
            }
        }
        _ = try await administrationRequest(path: legacy, method: "POST", body: body)
    }
}

enum AdministrationUsersError: LocalizedError {
    case emptyName
    case emptyAdministratorPassword
    case currentUserDeletion

    var errorDescription: String? {
        switch self {
        case .emptyName: "Enter a user name."
        case .emptyAdministratorPassword: "An administrator needs a password."
        case .currentUserDeletion: "You cannot delete the account you are using."
        }
    }
}

enum AdministrationUserPasswordChange: Sendable {
    case set(new: String, current: String?)
    case reset
}

struct AdministrationUserAccess: Equatable, Sendable {
    var allFolders = true
    var folders: Set<String> = []
    var allChannels: Bool? = true
    var channels: Set<String> = []
}

struct AdministrationUserChoices: Sendable {
    let libraries: [AdministrationUserChoice]
    let channels: [AdministrationUserChoice]
}

struct AdministrationUserChoice: Decodable, Identifiable, Sendable {
    let id: String
    let name: String

    enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
}

struct AdministrationCreatedUser: Sendable {
    let user: AdministrationManagedUser
    let warning: String?
}

enum AdministrationUserPermission: String, CaseIterable, Identifiable, Sendable {
    case administrator = "IsAdministrator"
    case hidden = "IsHidden"
    case hiddenRemotely = "IsHiddenRemotely"
    case hiddenFromUnusedDevices = "IsHiddenFromUnusedDevices"
    case disabled = "IsDisabled"
    case remoteAccess = "EnableRemoteAccess"
    case mediaPlayback = "EnableMediaPlayback"
    case audioTranscoding = "EnableAudioPlaybackTranscoding"
    case videoTranscoding = "EnableVideoPlaybackTranscoding"
    case remuxing = "EnablePlaybackRemuxing"
    case forceRemoteTranscoding = "ForceRemoteSourceTranscoding"
    case downloads = "EnableContentDownloading"
    case publicSharing = "EnablePublicSharing"
    case syncTranscoding = "EnableSyncTranscoding"
    case mediaConversion = "EnableMediaConversion"
    case cameraUpload = "AllowCameraUpload"
    case manageLiveTV = "EnableLiveTvManagement"
    case liveTV = "EnableLiveTvAccess"
    case remoteControl = "EnableRemoteControlOfOtherUsers"
    case sharedDeviceControl = "EnableSharedDeviceControl"

    var id: Self { self }

    var title: String {
        switch self {
        case .administrator: "Administrator"
        case .hidden: "Hide User"
        case .hiddenRemotely: "Hide Remotely"
        case .hiddenFromUnusedDevices: "Hide from Unused Devices"
        case .disabled: "Disable Sign-In"
        case .remoteAccess: "Remote Access"
        case .mediaPlayback: "Media Playback"
        case .audioTranscoding: "Audio Transcoding"
        case .videoTranscoding: "Video Transcoding"
        case .remuxing: "Playback Remuxing"
        case .forceRemoteTranscoding: "Force Remote Transcoding"
        case .downloads: "Content Downloads"
        case .publicSharing: "Public Sharing"
        case .syncTranscoding: "Sync Transcoding"
        case .mediaConversion: "Media Conversion"
        case .cameraUpload: "Camera Upload"
        case .manageLiveTV: "Manage Live TV"
        case .liveTV: "Live TV Access"
        case .remoteControl: "Control Other Users’ Devices"
        case .sharedDeviceControl: "Control Shared Devices"
        }
    }
}

struct AdministrationManagedUser: Sendable, Identifiable {
    let profile: AdministrationUser
    let permissions: [AdministrationUserPermission: Bool]
    let access: AdministrationUserAccess

    var id: String { profile.id }
    var isAdministrator: Bool { profile.isAdministrator }

    init(data: Data) throws {
        profile = try JSONDecoder().decode(AdministrationUser.self, from: data)
        let policy = try Self.object(data)["Policy"] as? [String: Any] ?? [:]
        permissions = Dictionary(uniqueKeysWithValues: AdministrationUserPermission.allCases.compactMap { permission in
            (policy[permission.rawValue] as? Bool).map { (permission, $0) }
        })
        access = AdministrationUserAccess(
            allFolders: policy["EnableAllFolders"] as? Bool ?? true,
            folders: Set(policy["EnabledFolders"] as? [String] ?? []),
            allChannels: policy["EnableAllChannels"] as? Bool ?? true,
            channels: Set(policy["EnabledChannels"] as? [String] ?? [])
        )
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return values
    }
}
