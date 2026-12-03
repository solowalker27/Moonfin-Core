import SwiftUI

struct AdministrationAPIKeysView: View {
    let client: ServerAdministrationClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var keys: [AdministrationAPIKey] = []
    @State private var revealed: Set<String> = []
    @State private var applicationName = ""
    @State private var creating = false
    @State private var revoke: AdministrationAPIKey?
    @State private var isLoading = false
    @State private var isMutating = false
    @State private var failure: String?
    @State private var actionError: String?

    var body: some View {
        List {
            if isLoading { ProgressView("Loading API Keys") }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }
            }
            if keys.isEmpty && !isLoading && failure == nil {
                Text("No API keys.").foregroundStyle(.secondary)
            }
            ForEach(keys) { key in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(appName(key)).font(.headline)
                        Text(revealed.contains(key.id) ? key.token : key.maskedToken).font(.callout.monospaced())
                            .privacySensitive()
                        if let date = key.createdAt {
                            Text(date, format: .dateTime.year().month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        actions(for: key)
                    } label: {
                        Label("Options for \(appName(key))", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                }
                #if os(iOS)
                .swipeActions {
                    Button("Revoke", systemImage: "trash", role: .destructive) { revoke = key }
                        .disabled(isMutating || isLoading)
                }
                #endif
            }
        }
        .navigationTitle("API Keys")
        .toolbar {
            ToolbarItem {
                Button("Add API Key", systemImage: "plus") {
                    applicationName = ""
                    creating = true
                }
                .disabled(isMutating || isLoading)
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                    .disabled(isMutating)
            }
        }
        .task { await load() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
        .onChange(of: scenePhase) { _, phase in if phase != .active { revealed = [] } }
        .sheet(isPresented: $creating) { newKeyForm }
        .confirmationDialog("Revoke API Key?", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }),
                            titleVisibility: .visible, presenting: revoke) { key in
            Button("Revoke Key", role: .destructive) { Task { await revokeKey(key) } }
        } message: { key in
            Text("\(appName(key)) will lose access through this key.")
        }
        .alert("API Key Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder private func actions(for key: AdministrationAPIKey) -> some View {
        if revealed.contains(key.id) {
            Button("Hide Key", systemImage: "eye.slash") { revealed.remove(key.id) }
        } else {
            Button("Reveal Key", systemImage: "eye") { revealed.insert(key.id) }
        }
        #if os(iOS)
        Button("Copy Key", systemImage: "doc.on.doc") {
            copyAdministrationText(key.token, expiration: .now.addingTimeInterval(120))
        }
        #endif
        Button("Revoke Key", systemImage: "trash", role: .destructive) { revoke = key }
            .disabled(isMutating || isLoading)
    }

    private var newKeyForm: some View {
        NavigationStack {
            Form {
                TextField("Application Name", text: $applicationName)
                    .onSubmit {
                        guard !applicationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        Task { await addKey() }
                    }
            }
            .navigationTitle("New API Key")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { creating = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await addKey() } }
                        .disabled(applicationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isMutating)
                }
            }
            .interactiveDismissDisabled(isMutating)
        }
    }

    private func appName(_ key: AdministrationAPIKey) -> String { key.appName.isEmpty ? "Unknown Application" : key.appName }

    private func load() async {
        guard !isLoading, !isMutating else { return }
        await reload()
    }

    private func reload() async {
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            let fetched = try await client.apiKeys()
            guard !Task.isCancelled else { return }
            keys = fetched
            revealed.formIntersection(keys.map(\.id))
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func addKey() async {
        guard !isMutating, !isLoading else { return }
        isMutating = true
        defer { isMutating = false }
        do {
            try await client.createAPIKey(appName: applicationName)
            creating = false
            await reload()
        } catch {
            creating = false
            actionError = error.localizedDescription
        }
    }

    private func revokeKey(_ key: AdministrationAPIKey) async {
        guard !isMutating, !isLoading else { return }
        isMutating = true
        defer { isMutating = false }
        do {
            try await client.revokeAPIKey(token: key.token)
            keys.removeAll { $0.id == key.id }
            revealed.remove(key.id)
            await reload()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
