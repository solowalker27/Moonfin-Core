import SwiftUI

struct AdministrationPluginsView: View {
    let client: ServerAdministrationClient
    @State private var page = Page.installed
    @State private var installed: [AdministrationPlugin] = []
    @State private var catalog: [AdministrationPluginPackage] = []
    @State private var status: AdministrationPluginStatus?
    @State private var category: String?
    @State private var query = ""
    @State private var loading = true
    @State private var installedError: String?
    @State private var catalogError: String?

    var body: some View {
        List {
            Section {
                Picker("Plugins", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if page == .installed {
                installedRows
            } else {
                catalogRows
            }
        }
        .navigationTitle("Plugins")
        .searchable(text: $query, prompt: "Find Plugins")
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
            }
            if !client.isEmby {
                ToolbarItem {
                    NavigationLink {
                        AdministrationPluginRepositoriesView(client: client) { await load() }
                    } label: {
                        Label("Plugin Repositories", systemImage: "link")
                    }
                }
            }
        }
        .task { await load() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
    }

    @ViewBuilder private var installedRows: some View {
        if !client.isEmby {
            Section {
                Picker("Status", selection: $status) {
                    Text("All Plugins").tag(Optional<AdministrationPluginStatus>.none)
                    ForEach(AdministrationPluginStatus.allCases) { Text($0.title).tag(Optional($0)) }
                }
            }
        }
        Section("Installed Plugins") {
            if loading { ProgressView("Loading Plugins") }
            if let installedError { retryRow(installedError) }
            if filteredInstalled.isEmpty && !loading && installedError == nil {
                Text(status.map { "No plugins with status \($0.title)." } ?? "No matching installed plugins.")
                    .foregroundStyle(.secondary)
            }
            ForEach(filteredInstalled, id: \.recordID) { plugin in
                let package = catalog.first { $0.assemblyID == plugin.id.lowercased() }
                NavigationLink {
                    AdministrationInstalledPluginView(client: client, plugin: plugin, package: package) { await load() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(plugin.name, systemImage: "puzzlepiece.extension")
                        HStack {
                            if !plugin.version.isEmpty { Text(plugin.version) }
                            if !client.isEmby { Text(plugin.status.title) }
                            if let update = package?.update(after: plugin) {
                                Text("Update \(update.version)").foregroundStyle(.tint)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var catalogRows: some View {
        if !categories.isEmpty {
            Section {
                Picker("Category", selection: $category) {
                    Text("All Categories").tag(Optional<String>.none)
                    ForEach(categories, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
        }
        Section("Plugin Catalog") {
            if loading { ProgressView("Loading Catalog") }
            if let catalogError { retryRow(catalogError) }
            if filteredCatalog.isEmpty && !loading && catalogError == nil {
                Text("No matching packages.").foregroundStyle(.secondary)
            }
            ForEach(filteredCatalog) { package in
                NavigationLink {
                    AdministrationPluginPackageView(client: client, package: package) { await load() }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(package.name, systemImage: "shippingbox")
                        if !package.description.isEmpty {
                            Text(package.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if package.premium {
                            Text("Requires Emby Premiere").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var categories: [String] {
        Set(catalog.compactMap(\.category).filter { !$0.isEmpty }).sorted()
    }

    private var filteredInstalled: [AdministrationPlugin] {
        AdministrationPlugin.matching(installed, status: client.isEmby ? nil : status)
            .filter { matchesSearch([$0.name, $0.description]) }
    }

    private var filteredCatalog: [AdministrationPluginPackage] {
        catalog.filter { (category == nil || $0.category == category) && matchesSearch([$0.name, $0.description, $0.owner ?? ""]) }
    }

    private func matchesSearch(_ fields: [String]) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(term) }
    }

    @ViewBuilder private func retryRow(_ description: String) -> some View {
        Text(description).foregroundStyle(.secondary)
        Button("Retry") { Task { await load() } }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        async let refreshInstalled: Void = loadInstalled()
        async let refreshCatalog: Void = loadCatalog()
        _ = await (refreshInstalled, refreshCatalog)
    }

    private func loadInstalled() async {
        installedError = nil
        do {
            let result = try await client.installedPlugins()
            if !Task.isCancelled { installed = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        } catch {
            if !Task.isCancelled { installedError = error.localizedDescription }
        }
    }

    private func loadCatalog() async {
        catalogError = nil
        do {
            let result = try await client.pluginCatalog()
            if !Task.isCancelled {
                catalog = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                if let category, !categories.contains(category) { self.category = nil }
            }
        } catch {
            if !Task.isCancelled { catalogError = error.localizedDescription }
        }
    }

    private enum Page: String, CaseIterable {
        case installed = "Installed"
        case catalog = "Catalog"
    }
}

private struct AdministrationInstalledPluginView: View {
    let client: ServerAdministrationClient
    let plugin: AdministrationPlugin
    let package: AdministrationPluginPackage?
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var uninstalling = false
    @State private var failure: String?

    private var toggle: AdministrationPluginAction { plugin.status == .disabled ? .enable : .disable }

    var body: some View {
        List {
            Section("Plugin") {
                if !plugin.description.isEmpty { Text(plugin.description) }
                if !plugin.version.isEmpty { LabeledContent("Installed Version", value: plugin.version) }
                if !client.isEmby { LabeledContent("Status", value: plugin.status.title) }
            }
            if let package, let update = package.update(after: plugin) {
                Section("Update") {
                    NavigationLink("Install Update \(update.version)") {
                        AdministrationPluginInstallView(client: client, package: package, version: update, changed: changed)
                    }
                }
            }
            if plugin.supports(.uninstall, isEmby: client.isEmby) {
                Section("Management") {
                    if plugin.supports(toggle, isEmby: client.isEmby) {
                        Button(toggle.rawValue, systemImage: "power") { Task { await apply(toggle) } }.disabled(busy)
                    }
                    Button("Uninstall Plugin", systemImage: "trash", role: .destructive) { uninstalling = true }.disabled(busy)
                }
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
        }
        .navigationTitle(plugin.name)
        .confirmationDialog("Uninstall Plugin?", isPresented: $uninstalling, titleVisibility: .visible) {
            Button("Uninstall", role: .destructive) { Task { await apply(.uninstall) } }
        } message: {
            Text("Remove \(plugin.name) from this server?")
        }
    }

    private func apply(_ action: AdministrationPluginAction) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.changePlugin(plugin, action: action)
            await changed()
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct AdministrationPluginPackageView: View {
    let client: ServerAdministrationClient
    let package: AdministrationPluginPackage
    let changed: () async -> Void

    var body: some View {
        List {
            Section("Package") {
                let overview = package.overview.isEmpty ? package.description : package.overview
                if !overview.isEmpty { Text(overview) }
                if let owner = package.owner, !owner.isEmpty { LabeledContent("Author", value: owner) }
                if let category = package.category, !category.isEmpty { LabeledContent("Category", value: category) }
                if package.premium { Label("Requires Emby Premiere", systemImage: "star") }
            }
            Section("Versions") {
                if package.newestVersions.isEmpty { Text("No versions are available.").foregroundStyle(.secondary) }
                ForEach(package.newestVersions) { version in
                    NavigationLink {
                        AdministrationPluginInstallView(client: client, package: package, version: version, changed: changed)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(version.version)
                            if let channel = version.classification, !channel.isEmpty { Text(channel).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .navigationTitle(package.name)
    }
}

private struct AdministrationPluginInstallView: View {
    let client: ServerAdministrationClient
    let package: AdministrationPluginPackage
    let version: AdministrationPluginVersion
    let changed: () async -> Void
    @State private var confirming = false
    @State private var busy = false
    @State private var installed = false
    @State private var failure: String?

    var body: some View {
        List {
            Section("Version") {
                LabeledContent("Version", value: version.version)
                if let channel = version.classification, !channel.isEmpty { LabeledContent("Channel", value: channel) }
                if let repository = version.repositoryName, !repository.isEmpty {
                    LabeledContent("Repository", value: repository)
                }
                if !version.repositoryURL.isEmpty { Text(version.repositoryURL).font(.subheadline).foregroundStyle(.secondary) }
                if let changes = version.changelog, !changes.isEmpty { Text(changes) }
            }
            Section {
                if installed {
                    Label("Installation Requested", systemImage: "checkmark.circle")
                } else {
                    Button("Install", systemImage: "arrow.down.circle") {
                        if version.requiresConfirmation {
                            confirming = true
                        } else {
                            Task { await install(confirmed: false) }
                        }
                    }
                    .disabled(busy)
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            } footer: {
                if installed { Text("The server may need to restart before this version is available.") }
            }
        }
        .navigationTitle(package.name)
        .confirmationDialog("Install Plugin?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Install Plugin") { Task { await install(confirmed: true) } }
        } message: {
            Text("This will install \(package.name) \(version.version) on your server from the selected catalog source.")
        }
    }

    private func install(confirmed: Bool) async {
        guard !busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await client.installPlugin(package, version: version, confirmed: confirmed)
            installed = true
            await changed()
        } catch {
            failure = error.localizedDescription
        }
    }
}
