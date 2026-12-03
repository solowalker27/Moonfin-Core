import SwiftUI

struct AdministrationPluginRepositoriesView: View {
    let client: ServerAdministrationClient
    let changed: () async -> Void
    @State private var repositories: [AdministrationPluginRepository] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var failure: String?
    @State private var adding = false
    @State private var removal: AdministrationPluginRepository?

    var body: some View {
        List {
            if loading { ProgressView("Loading Repositories") }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }.disabled(loading)
            }
            if loaded && repositories.isEmpty && failure == nil { Text("No plugin repositories.").foregroundStyle(.secondary) }
            ForEach(repositories) { repository in
                Section {
                    Toggle(isOn: Binding(get: { repository.enabled }, set: { enabled in
                        Task { await apply(.setEnabled(url: repository.url, enabled: enabled)) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(repository.name)
                            Text(repository.url).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(loading)
                    Button("Remove Repository", systemImage: "trash", role: .destructive) { removal = repository }.disabled(loading)
                }
            }
        }
        .navigationTitle("Plugin Repositories")
        .toolbar {
            ToolbarItem {
                Button("Add Repository", systemImage: "plus") { adding = true }.disabled(loading)
            }
        }
        .task { await load() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
        .sheet(isPresented: $adding) {
            AdministrationAddRepositoryView(client: client) {
                adding = false
                await load()
                await changed()
            }
        }
        .confirmationDialog("Remove Repository?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { repository in
            Button("Remove", role: .destructive) { Task { await apply(.remove(url: repository.url)) } }
        } message: { repository in
            Text("Remove \(repository.name) from the server’s plugin sources?")
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        await reload()
    }

    private func reload() async {
        failure = nil
        do {
            let result = try await client.pluginRepositories()
            if !Task.isCancelled {
                repositories = result
                loaded = true
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func apply(_ change: AdministrationRepositoryChange) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            try await client.editPluginRepository(change)
            await reload()
            await changed()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct AdministrationAddRepositoryView: View {
    let client: ServerAdministrationClient
    let completed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Manifest URL", text: $url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .navigationTitle("Add Repository")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { Task { await add() } }.disabled(busy || name.isEmpty || url.isEmpty)
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func add() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.editPluginRepository(.add(name: name, url: url))
            await completed()
        } catch {
            failure = error.localizedDescription
        }
    }
}
