import SwiftUI

struct AdministrationLibrariesView: View {
    let client: ServerAdministrationClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var libraries: [AdministrationLibrary] = []
    @State private var scanTask: AdministrationTask?
    @State private var loading = false
    @State private var loaded = false
    @State private var startingScan = false
    @State private var creating = false
    @State private var failure: String?
    @State private var notice: String?

    var body: some View {
        List {
            Section("Library Scan") {
                Button("Scan All Libraries", systemImage: "arrow.clockwise") { Task { await scanAll() } }
                    .disabled(startingScan || scanTask?.state != "Idle")
                if let scanTask, scanTask.state != "Idle" {
                    if let progress = scanTask.progress {
                        ProgressView(value: min(100, max(0, progress)), total: 100) { Text("Scanning Libraries") }
                    } else {
                        ProgressView("Scanning Libraries")
                    }
                }
            }
            Section("Libraries") {
                if loading && libraries.isEmpty { ProgressView("Loading Libraries") }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }.disabled(loading)
                }
                if libraries.isEmpty && loaded && failure == nil {
                    Text("No libraries.").foregroundStyle(.secondary)
                }
                ForEach(libraries) { library in
                    NavigationLink {
                        AdministrationLibraryDetail(client: client, library: library) { await load() }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(library.name, systemImage: "rectangle.stack")
                            if let type = library.collectionType.flatMap(AdministrationLibraryKind.init(rawValue:)) {
                                Text(type.title).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Manage Libraries")
        .toolbar {
            ToolbarItem {
                Button("Add Library", systemImage: "plus") { creating = true }
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(loading)
            }
        }
        .task { await load() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                    scanTask = try await client.libraryScanTask()
                } catch is CancellationError {
                    return
                } catch {
                    continue
                }
            }
        }
        #if os(iOS)
        .refreshable { await load() }
        #endif
        .sheet(isPresented: $creating) {
            NavigationStack {
                AdministrationNewLibrary(client: client) {
                    creating = false
                    await load()
                }
            }
        }
        .alert("Library Scan", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        async let status = try? client.libraryScanTask()
        do {
            let fetched = try await client.managedLibraries()
            if !Task.isCancelled {
                libraries = fetched
                loaded = true
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        if let latest = await status { scanTask = latest }
    }

    private func scanAll() async {
        guard !startingScan else { return }
        startingScan = true
        defer { startingScan = false }
        do {
            _ = try await client.scanAllLibraries()
            scanTask = try await client.libraryScanTask()
        } catch {
            notice = error.localizedDescription
        }
    }
}

private struct AdministrationLibraryDetail: View {
    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var scanning = false
    @State private var removing = false
    @State private var notice: String?
    @State private var newName = ""
    @State private var busy = false

    var body: some View {
        List {
            Section("Library") {
                LabeledContent("Name", value: library.name)
                if let kind = library.collectionType {
                    LabeledContent("Type", value: AdministrationLibraryKind(rawValue: kind)?.title ?? kind)
                }
            }
            if let paths = library.locations, !paths.isEmpty {
                Section("Server Folders") {
                    ForEach(paths, id: \.self) { Label($0, systemImage: "folder") }
                }
            }
            Section("Actions") {
                Button("Scan Library", systemImage: "arrow.clockwise") { scanning = true }
                    .disabled(library.serverID == nil || busy)
                Button("Rename Library", systemImage: "pencil") {
                    newName = library.name
                    renaming = true
                }
                .disabled(busy)
                Button("Remove Library", systemImage: "trash", role: .destructive) { removing = true }
                    .disabled(busy)
            }
        }
        .navigationTitle(library.name)
        .sheet(isPresented: $renaming) { renameForm }
        .sheet(isPresented: $scanning) {
            if let id = library.serverID {
                AdministrationLibraryScanView(client: client, id: id, name: library.name)
            }
        }
        .sheet(isPresented: $removing) { removeForm }
        .alert("Library", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }

    private var renameForm: some View {
        NavigationStack {
            Form { TextField("Library Name", text: $newName) }
                .navigationTitle("Rename Library")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { renaming = false }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await rename() } }
                            .disabled(busy || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .interactiveDismissDisabled(busy)
        }
    }

    private var removeForm: some View {
        NavigationStack {
            Form {
                Text("Remove \(library.name) from this server? The media files in its folders will stay on the server.")
                if let locations = library.locations, !locations.isEmpty {
                    Section("Folders in This Library") {
                        ForEach(locations, id: \.self) { Text($0) }
                    }
                }
                Button("Remove Library", systemImage: "trash", role: .destructive) { Task { await remove() } }
                    .disabled(busy)
            }
            .navigationTitle("Remove Library")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { removing = false }.disabled(busy) }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func rename() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.renameLibrary(library, name: newName)
            renaming = false
            await changed()
            dismiss()
        } catch {
            renaming = false
            notice = error.localizedDescription
        }
    }

    private func remove() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.removeLibrary(library)
            removing = false
            await changed()
            dismiss()
        } catch {
            removing = false
            notice = error.localizedDescription
        }
    }
}

private struct AdministrationLibraryScanView: View {
    let client: ServerAdministrationClient
    let id: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var mode = AdministrationLibraryScanMode.scan
    @State private var replaceImages = false
    @State private var regenerateTrickplay = false
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(name) {
                    Picker("Refresh Mode", selection: $mode) {
                        ForEach(AdministrationLibraryScanMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if mode != .scan {
                        Toggle("Replace Images", isOn: $replaceImages)
                        Toggle("Regenerate Trickplay Images", isOn: $regenerateTrickplay)
                    }
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .navigationTitle("Scan Library")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Scan") { Task { await start() } }.disabled(sending)
                }
            }
            .interactiveDismissDisabled(sending)
        }
    }

    private func start() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        do {
            try await client.scanLibrary(id: id, mode: mode, replaceImages: replaceImages, regenerateTrickplay: regenerateTrickplay)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct AdministrationNewLibrary: View {
    let client: ServerAdministrationClient
    let completed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = AdministrationLibraryKind.movies
    @State private var paths: [String] = []
    @State private var browsing = false
    @State private var creating = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section("Library") {
                TextField("Library Name", text: $name)
                Picker("Type", selection: $kind) {
                    ForEach(AdministrationLibraryKind.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                ForEach(paths, id: \.self) { path in
                    HStack {
                        Text(path)
                        Spacer()
                        Button("Remove Folder", systemImage: "minus.circle", role: .destructive) {
                            paths.removeAll { $0 == path }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                Button("Add Server Folder", systemImage: "folder.badge.plus") { browsing = true }
            } header: {
                Text("Server Folders")
            } footer: {
                Text("Choose folders on the media server.")
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
        }
        .navigationTitle("New Library")
        .disabled(creating)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(creating) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }
                    .disabled(creating || paths.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .sheet(isPresented: $browsing) {
            AdministrationLibraryFolderPicker(client: client) { path in
                if !paths.contains(path) { paths.append(path) }
                browsing = false
            }
        }
        .interactiveDismissDisabled(creating)
    }

    private func create() async {
        guard !creating else { return }
        creating = true
        failure = nil
        defer { creating = false }
        do {
            try await client.createLibrary(name: name, type: kind, paths: paths)
            await completed()
        } catch {
            failure = error.localizedDescription
        }
    }
}

struct AdministrationLibraryFolderPicker: View {
    let client: ServerAdministrationClient
    let selected: (String) -> Void
    private let writable: Bool
    private let isCurrent: ServerAdministrationClient.CurrentScope?
    @Environment(\.dismiss) private var dismiss
    @State private var path: String?
    @State private var typedPath: String
    @State private var entries: [AdministrationLibraryFolder] = []
    @State private var loading = false
    @State private var selecting = false
    @State private var failure: String?

    init(client: ServerAdministrationClient, path: String? = nil, writable: Bool = false,
         isCurrent: ServerAdministrationClient.CurrentScope? = nil, selected: @escaping (String) -> Void) {
        self.client = client
        self.writable = writable
        self.isCurrent = isCurrent
        self.selected = selected
        _path = State(initialValue: path)
        _typedPath = State(initialValue: path ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Enter a Folder Path") {
                    TextField("Server Folder Path", text: $typedPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add This Path") { Task { await choose(typedPath.trimmingCharacters(in: .whitespacesAndNewlines)) } }
                        .disabled(typedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selecting)
                }
                if let path {
                    Section("Current Folder") {
                        Text(path).foregroundStyle(.secondary)
                        Button("Use This Folder", systemImage: "checkmark") { Task { await choose(path) } }.disabled(selecting)
                        Button("Go to Parent Folder", systemImage: "arrow.up") { Task { await goUp(from: path) } }.disabled(loading)
                        Button("Show Drives", systemImage: "externaldrive") { self.path = nil }
                    }
                }
                Section(path == nil ? "Server Drives" : "Subfolders") {
                    if loading { ProgressView("Loading Folders") }
                    if let failure {
                        Text(failure).foregroundStyle(.secondary)
                        Button("Retry Folder Listing") { Task { await load() } }.disabled(loading)
                    }
                    ForEach(entries) { entry in
                        Button(entry.name, systemImage: "folder") { path = entry.path }
                    }
                    if !loading && entries.isEmpty && failure == nil { Text("No folders to display.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Server Folder")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: path) { await load() }
            .onChange(of: isCurrent?() ?? true) { _, current in
                if !current { dismiss() }
            }
        }
    }

    private func load() async {
        let requested = path
        loading = true
        failure = nil
        entries = []
        do {
            let results = try await client.libraryFolders(path: requested, isCurrent: isCurrent)
            guard requested == path, !Task.isCancelled else { return }
            entries = results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            loading = false
        } catch {
            guard requested == path, !Task.isCancelled else { return }
            failure = error.localizedDescription
            loading = false
        }
    }

    private func goUp(from path: String) async {
        do {
            let parent = try await client.libraryParentPath(path, isCurrent: isCurrent)
            if self.path == path { self.path = parent == path ? nil : parent }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func choose(_ path: String) async {
        guard !path.isEmpty, !selecting else { return }
        selecting = true
        failure = nil
        defer { selecting = false }
        do {
            try await client.validateLibraryFolder(path, writable: writable, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent?() ?? true else { return }
            selected(path)
        } catch {
            failure = error.localizedDescription
        }
    }
}
