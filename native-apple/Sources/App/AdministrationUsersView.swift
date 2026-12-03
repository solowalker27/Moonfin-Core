import SwiftUI
import UIKit

struct AdministrationUsersView: View {
    let client: ServerAdministrationClient
    @State private var users: [AdministrationUser] = []
    @State private var query = ""
    @State private var loaded = false
    @State private var loading = false
    @State private var failure: String?
    @State private var showingCreation = false
    @State private var createdID: String?
    @State private var creationWarning: String?

    var body: some View {
        List {
            if loading && users.isEmpty { ProgressView("Loading Users") }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }
            }
            if loaded, matchingUsers.isEmpty, failure == nil, !loading {
                Text(users.isEmpty ? "No users." : "No users match your search.").foregroundStyle(.secondary)
            }
            ForEach(matchingUsers) { user in
                NavigationLink {
                    AdministrationUserEditor(client: client, id: user.id)
                } label: {
                    HStack {
                        AdministrationUserAvatar(client: client, user: user)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.name).font(.headline)
                            if user.isDisabled {
                                Text("Disabled").font(.caption).foregroundStyle(.secondary)
                            } else if user.isAdministrator {
                                Text("Administrator").font(.caption).foregroundStyle(.secondary)
                            }
                            if let date = user.lastActivity {
                                Text("Last active \(date, format: .dateTime.month().day().hour().minute())")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Manage Users")
        .searchable(text: $query, prompt: "Find Users")
        .toolbar {
            ToolbarItem {
                Button("Add User", systemImage: "person.badge.plus") { showingCreation = true }
            }
        }
        .task { await load() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
        .sheet(isPresented: $showingCreation) {
            NavigationStack {
                AdministrationNewUser(client: client) { result in
                    creationWarning = result.warning
                    createdID = result.user.id
                    showingCreation = false
                }
            }
        }
        .navigationDestination(item: $createdID) { id in
            AdministrationUserEditor(client: client, id: id, initialWarning: creationWarning)
        }
    }

    private var matchingUsers: [AdministrationUser] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return users.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let result = try await client.activityUsers()
            guard !Task.isCancelled else { return }
            users = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            loaded = true
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct AdministrationUserAvatar: View {
    let client: ServerAdministrationClient
    let user: AdministrationUser
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(.tertiary)
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: user.imageTag) {
            guard let tag = user.imageTag, let data = try? await client.userImage(id: user.id, tag: tag), !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}

private struct AdministrationNewUser: View {
    let client: ServerAdministrationClient
    let completed: (AdministrationCreatedUser) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var access = AdministrationUserAccess()
    @State private var choices: AdministrationUserChoices?
    @State private var updating = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section("Profile") {
                TextField("User Name", text: $name)
                SecureField("Password (Optional)", text: $password)
            }
            if let choices {
                AdministrationAccessSections(choices: choices, access: $access)
            } else if failure == nil {
                ProgressView("Loading Available Access")
            }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                if choices == nil {
                    Button("Retry") { Task { await loadChoices() } }
                }
            }
        }
        .navigationTitle("New User")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(updating) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }
                    .disabled(updating || choices == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .interactiveDismissDisabled(updating)
        .task { await loadChoices() }
    }

    private func loadChoices() async {
        failure = nil
        do {
            choices = try await client.userChoices()
            if choices?.channels.isEmpty != false { access.allChannels = nil }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func create() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let result = try await client.createUser(name: name, password: password, access: access)
            password = ""
            completed(result)
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct AdministrationUserEditor: View {
    let client: ServerAdministrationClient
    let id: String
    var initialWarning: String?
    @Environment(\.dismiss) private var dismiss
    @State private var user: AdministrationManagedUser?
    @State private var name = ""
    @State private var editingName = false
    @State private var deleting = false
    @State private var busy = false
    @State private var feedback: String?
    @State private var failure: String?

    var body: some View {
        List {
            if let user {
                Section("Profile") {
                    HStack {
                        AdministrationUserAvatar(client: client, user: user.profile)
                        Text(user.profile.name).font(.headline)
                    }
                    Button("Edit User Name", systemImage: "pencil") {
                        name = user.profile.name
                        editingName = true
                    }
                }
                Section("Account") {
                    NavigationLink("Permissions") { AdministrationPermissionEditor(client: client, user: user) }
                    NavigationLink("Library and Channel Access") { AdministrationAccessEditor(client: client, user: user) }
                    NavigationLink("Password") { AdministrationUserPasswordForm(client: client, user: user) }
                }
                if id.caseInsensitiveCompare(client.currentUserID) != .orderedSame {
                    Section {
                        Button("Delete User", systemImage: "trash", role: .destructive) { deleting = true }
                            .disabled(busy)
                    }
                }
            } else if failure == nil {
                ProgressView("Loading User")
            }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }
            }
        }
        .navigationTitle(user?.profile.name ?? "User")
        .task {
            feedback = initialWarning
            await load()
        }
        .sheet(isPresented: $editingName) { renameForm }
        .confirmationDialog("Delete User?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete User", role: .destructive) { Task { await delete() } }
        } message: {
            if let user { Text("Remove \(user.profile.name) and their user data from this server?") }
        }
        .alert("User", isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(feedback ?? "")
        }
    }

    private var renameForm: some View {
        NavigationStack {
            Form { TextField("User Name", text: $name) }
                .navigationTitle("Edit User Name")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingName = false }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await saveName() } }
                            .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .interactiveDismissDisabled(busy)
        }
    }

    private func load() async {
        failure = nil
        do {
            let fetched = try await client.manageUser(id: id)
            if !Task.isCancelled { user = fetched }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func saveName() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.renameUser(id: id, name: name)
            editingName = false
            await load()
        } catch {
            editingName = false
            feedback = error.localizedDescription
        }
    }

    private func delete() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.deleteUser(id: id)
            dismiss()
        } catch {
            feedback = error.localizedDescription
        }
    }
}

private struct AdministrationPermissionEditor: View {
    let client: ServerAdministrationClient
    let user: AdministrationManagedUser
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [AdministrationUserPermission: Bool]
    @State private var saving = false
    @State private var failure: String?

    init(client: ServerAdministrationClient, user: AdministrationManagedUser) {
        self.client = client
        self.user = user
        _draft = State(initialValue: user.permissions)
    }

    var body: some View {
        Form {
            permissionSection("Account", [.administrator, .hidden, .hiddenRemotely, .hiddenFromUnusedDevices, .disabled, .remoteAccess])
            permissionSection("Playback", [.mediaPlayback, .audioTranscoding, .videoTranscoding, .remuxing, .forceRemoteTranscoding])
            permissionSection("Content", [.downloads, .publicSharing, .syncTranscoding, .mediaConversion, .cameraUpload])
            permissionSection("Live TV", [.liveTV, .manageLiveTV])
            permissionSection("Devices", [.remoteControl, .sharedDeviceControl])
            if let failure { Text(failure).foregroundStyle(.secondary) }
        }
        .navigationTitle("Permissions")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(saving || draft == user.permissions)
            }
        }
    }

    @ViewBuilder private func permissionSection(_ title: String, _ permissions: [AdministrationUserPermission]) -> some View {
        let shown = permissions.filter { user.permissions[$0] != nil }
        if !shown.isEmpty {
            Section(title) {
                ForEach(shown) { permission in
                    Toggle(permission.title, isOn: Binding(
                        get: { draft[permission] == true }, set: { draft[permission] = $0 }
                    ))
                    .disabled(saving)
                }
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await client.updateUserPermissions(id: user.id, changes: draft.filter { user.permissions[$0.key] != $0.value })
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct AdministrationAccessEditor: View {
    let client: ServerAdministrationClient
    let user: AdministrationManagedUser
    @Environment(\.dismiss) private var dismiss
    @State private var access: AdministrationUserAccess
    @State private var choices: AdministrationUserChoices?
    @State private var saving = false
    @State private var failure: String?

    init(client: ServerAdministrationClient, user: AdministrationManagedUser) {
        self.client = client
        self.user = user
        _access = State(initialValue: user.access)
    }

    var body: some View {
        Form {
            if let choices {
                AdministrationAccessSections(choices: choices, access: $access).disabled(saving)
            } else if failure == nil {
                ProgressView("Loading Available Access")
            }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                if choices == nil { Button("Retry") { Task { await load() } } }
            }
        }
        .navigationTitle("Library and Channel Access")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(saving || choices == nil || access == user.access)
            }
        }
        .task { await load() }
    }

    private func load() async {
        failure = nil
        do {
            choices = try await client.userChoices()
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            var update = access
            if choices?.channels.isEmpty != false { update.allChannels = nil }
            try await client.updateUserAccess(id: user.id, access: update)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct AdministrationAccessSections: View {
    let choices: AdministrationUserChoices
    @Binding var access: AdministrationUserAccess

    var body: some View {
        Section("Library Access") {
            Toggle("Allow All Libraries", isOn: $access.allFolders)
            if !access.allFolders { accessRows(choices.libraries, selection: $access.folders) }
        }
        if !choices.channels.isEmpty {
            Section("Channel Access") {
                Toggle("Allow All Channels", isOn: Binding(get: { access.allChannels == true }, set: { access.allChannels = $0 }))
                if access.allChannels != true { accessRows(choices.channels, selection: $access.channels) }
            }
        }
    }

    private func accessRows(_ choices: [AdministrationUserChoice], selection: Binding<Set<String>>) -> some View {
        ForEach(choices) { option in
            Toggle(option.name, isOn: Binding(get: { selection.wrappedValue.contains(option.id) }, set: { selected in
                if selected { selection.wrappedValue.insert(option.id) } else { selection.wrappedValue.remove(option.id) }
            }))
        }
    }
}

private struct AdministrationUserPasswordForm: View {
    let client: ServerAdministrationClient
    let user: AdministrationManagedUser
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var presentingReset = false
    @State private var saving = false
    @State private var feedback: String?

    private var isSelf: Bool { user.id.caseInsensitiveCompare(client.currentUserID) == .orderedSame }

    var body: some View {
        Form {
            Section("Change Password") {
                if isSelf { SecureField("Current Password", text: $current) }
                SecureField("New Password", text: $new)
                SecureField("Confirm Password", text: $confirmation)
                Button("Set Password") { Task { await save(.set(new: new, current: isSelf ? current : nil)) } }
                    .disabled(saving || new != confirmation || (new.isEmpty && user.isAdministrator))
                if new != confirmation { Text("The new passwords must match.").foregroundStyle(.secondary) }
            }
            Section {
                Button("Reset Password", systemImage: "key", role: .destructive) { presentingReset = true }
                    .disabled(saving)
            }
        }
        .navigationTitle("Password")
        .confirmationDialog("Reset Password?", isPresented: $presentingReset, titleVisibility: .visible) {
            Button("Reset Password", role: .destructive) { Task { await save(.reset) } }
        } message: {
            Text("Reset the password for \(user.profile.name)?")
        }
        .alert("Password", isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(feedback ?? "")
        }
    }

    private func save(_ change: AdministrationUserPasswordChange) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await client.changeUserPassword(id: user.id, change: change)
            current = ""
            new = ""
            confirmation = ""
            feedback = "Password updated."
        } catch {
            feedback = error.localizedDescription
        }
    }
}
