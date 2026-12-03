import SwiftUI

struct AdministrationDevicesView: View {
    let client: ServerAdministrationClient
    @State private var devices: [AdministrationDevice] = []
    @State private var query = ""
    @State private var username: String?
    @State private var ongoing = false
    @State private var loaded = false
    @State private var failure: String?
    @State private var actionNotice: String?
    @State private var editing: AdministrationDevice?
    @State private var customName = ""
    @State private var deletion: DeviceRemoval?

    var body: some View {
        List {
            if !users.isEmpty {
                Picker("Last User", selection: $username) {
                    Text("All Users").tag(Optional<String>.none)
                    ForEach(users, id: \.self) { user in Text(user).tag(Optional(user)) }
                }
            }
            if ongoing { ProgressView(loaded ? "Updating Devices" : "Loading Devices") }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }.disabled(ongoing)
            }
            if loaded, filtered.isEmpty, failure == nil, !ongoing {
                Text(devices.isEmpty ? "No devices." : "No devices match your filters.").foregroundStyle(.secondary)
            }
            ForEach(filtered) { device in deviceRow(device) }
        }
        .navigationTitle("Devices")
        .searchable(text: $query, prompt: "Find Devices")
        .toolbar {
            ToolbarItem {
                Menu("Device Actions", systemImage: "ellipsis.circle") {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(ongoing)
                    Button("Remove Other Devices", systemImage: "trash", role: .destructive) {
                        deletion = .otherDevices(Set(otherDevices.map(\.id)))
                    }
                    .disabled(ongoing || otherDevices.isEmpty)
                }
            }
        }
        .task { await load() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
        .sheet(item: $editing) { device in renameForm(device) }
        .confirmationDialog("Remove Devices?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                            titleVisibility: .visible, presenting: deletion) { removal in
            Button(removal.title, role: .destructive) { Task { await remove(removal) } }
        } message: { removal in
            Text(removal.message)
        }
        .alert("Devices", isPresented: Binding(get: { actionNotice != nil }, set: { if !$0 { actionNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionNotice ?? "")
        }
    }

    private var users: [String] {
        Set(devices.compactMap(\.lastUserName).filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var filtered: [AdministrationDevice] { AdministrationDevice.matching(devices, query: query, username: username) }

    private var otherDevices: [AdministrationDevice] {
        devices.filter { !$0.isCurrentDevice(id: client.currentDeviceID) }
    }

    private func deviceRow(_ device: AdministrationDevice) -> some View {
        let current = device.isCurrentDevice(id: client.currentDeviceID)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Label(device.displayName, systemImage: "laptopcomputer.and.iphone").font(.headline)
                if current { Text("This Device").font(.caption).foregroundStyle(.tint) }
                if !device.app.isEmpty { Text(device.app).font(.subheadline).foregroundStyle(.secondary) }
                HStack {
                    if let user = device.lastUserName, !user.isEmpty { Label(user, systemImage: "person") }
                    if let date = device.dateLastActivity {
                        Label { Text(date, format: .dateTime.month().day().hour().minute()) } icon: { Image(systemName: "clock") }
                            .accessibilityLabel(Text("Last seen \(date, format: .dateTime.month().day().hour().minute())"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Edit Name", systemImage: "pencil") {
                    customName = device.displayName
                    editing = device
                }
                if !current {
                    Button("Remove Device", systemImage: "trash", role: .destructive) { deletion = .device(device) }
                }
            } label: {
                Label("Options for \(device.displayName)", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .disabled(ongoing)
        }
    }

    private func renameForm(_ device: AdministrationDevice) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Custom Name", text: $customName)
                        .onSubmit { Task { await rename(device) } }
                } footer: {
                    Text("Clear the name to restore the device’s original name.")
                }
            }
            .navigationTitle("Edit Device Name")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await rename(device) } }.disabled(ongoing)
                }
            }
            .interactiveDismissDisabled(ongoing)
        }
    }

    private func load() async {
        guard !ongoing else { return }
        ongoing = true
        defer { ongoing = false }
        await reloadDevices()
    }

    private func reloadDevices() async {
        failure = nil
        do {
            let fetched = try await client.devices()
            guard !Task.isCancelled else { return }
            devices = fetched
            if let username, !users.contains(username) { self.username = nil }
            loaded = true
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func rename(_ device: AdministrationDevice) async {
        guard !ongoing else { return }
        ongoing = true
        defer { ongoing = false }
        do {
            try await client.renameDevice(device, name: customName)
            editing = nil
            await reloadDevices()
        } catch {
            editing = nil
            actionNotice = error.localizedDescription
        }
    }

    private func remove(_ removal: DeviceRemoval) async {
        guard !ongoing else { return }
        ongoing = true
        defer { ongoing = false }
        do {
            switch removal {
            case .device(let device):
                guard !device.isCurrentDevice(id: client.currentDeviceID) else { return }
                try await client.deleteDevice(id: device.id)
                devices.removeAll { $0.id == device.id }
            case .otherDevices(let ids):
                let results = try await client.deleteOtherDevices(confirmedIDs: ids)
                let removed = Set(results.deletedIDs)
                devices.removeAll { removed.contains($0.id) }
                if !results.failedIDs.isEmpty {
                    actionNotice = "Removed \(results.deletedIDs.count) devices. \(results.failedIDs.count) could not be removed."
                }
            }
        } catch {
            actionNotice = error.localizedDescription
        }
        await reloadDevices()
    }

    private enum DeviceRemoval {
        case device(AdministrationDevice)
        case otherDevices(Set<String>)

        var title: String {
            switch self {
            case .device: "Remove Device"
            case .otherDevices: "Remove Other Devices"
            }
        }

        var message: String {
            switch self {
            case .device(let device): "Remove \(device.displayName) from this server?"
            case .otherDevices(let ids): "Remove the \(ids.count) other devices from this server?"
            }
        }
    }
}
