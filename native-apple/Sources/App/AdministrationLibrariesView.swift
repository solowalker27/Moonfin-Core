import SwiftUI

struct AdministrationLibrariesView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope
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
                        AdministrationLibraryDetail(client: client, library: library, isCurrent: isCurrent,
                                                    foldersChanged: { updated in
                            if let index = libraries.firstIndex(where: { $0.id == updated.id }) { libraries[index] = updated }
                        }) { await load() }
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
    let isCurrent: ServerAdministrationClient.CurrentScope
    let foldersChanged: (AdministrationLibrary) -> Void
    let changed: () async -> Void
    @State private var library: AdministrationLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var scanning = false
    @State private var removing = false
    @State private var notice: String?
    @State private var newName = ""
    @State private var busy = false
    @State private var browsingFolders = false
    @State private var confirmingFolder = false
    @State private var pendingFolder: String?
    @State private var pendingFolderRemoval: String?
    @State private var confirmingFolderRemoval = false
    @State private var folderWork: Task<Void, Never>?
    @State private var needsFolderRefresh = false
    @State private var folderAccessDenied = false

    init(client: ServerAdministrationClient, library: AdministrationLibrary,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope,
         foldersChanged: @escaping (AdministrationLibrary) -> Void, changed: @escaping () async -> Void) {
        self.client = client
        self.isCurrent = isCurrent
        self.foldersChanged = foldersChanged
        self.changed = changed
        _library = State(initialValue: library)
    }

    var body: some View {
        List {
            Section("Library") {
                LabeledContent("Name", value: library.name)
                if let kind = library.collectionType {
                    LabeledContent("Type", value: AdministrationLibraryKind(rawValue: kind)?.title ?? kind)
                }
            }
            Section("Server Folders") {
                ForEach(Array((library.locations ?? []).enumerated()), id: \.offset) { _, path in
                    libraryFolderRow(path)
                }
                if library.locations?.isEmpty == true {
                    Text("No server folders configured").foregroundStyle(.secondary)
                }
                if client.isEmby || client.providerKind == .jellyfin {
                    Button("Add Server Folder", systemImage: "folder.badge.plus") {
                        pendingFolder = nil
                        browsingFolders = true
                    }
                    .disabled(!canChangeServerFolders)
                    .accessibilityIdentifier("admin.library.addFolder")
                    if needsFolderRefresh, !folderAccessDenied {
                        Button("Refresh Folders", systemImage: "arrow.clockwise") {
                            updateFolders { try await client.refreshLibraryFolders(for: library, isCurrent: isCurrent) }
                        }
                        .disabled(busy || !isCurrent())
                    }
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
        .sheet(isPresented: $browsingFolders, onDismiss: {
            if isCurrent() && pendingFolder != nil { confirmingFolder = true }
        }) {
            AdministrationServerPathPicker(client: client, isCurrent: isCurrent) { folder in
                pendingFolder = folder
                browsingFolders = false
            }
        }
        .alert("Add Server Folder", isPresented: $confirmingFolder, presenting: pendingFolder) { folder in
            Button("Cancel", role: .cancel) { pendingFolder = nil }
            Button("Add Folder") {
                pendingFolder = nil
                updateFolders { try await client.addLibraryFolder(folder, to: library, isCurrent: isCurrent) }
            }
        } message: { folder in
            Text("Add \(folder) to \(library.name)?")
        }
        .alert("Remove Server Folder", isPresented: $confirmingFolderRemoval, presenting: pendingFolderRemoval) { path in
            Button("Cancel", role: .cancel) { pendingFolderRemoval = nil }
            Button("Remove Folder", role: .destructive) {
                pendingFolderRemoval = nil
                updateFolders { try await client.removeLibraryFolder(path, from: library, isCurrent: isCurrent) }
            }
        } message: { path in
            if library.locations?.count == 1 {
                Text("Remove \(path) from \(library.name)? The library will have no server folders. The files stay on the server.")
            } else {
                Text("Remove \(path) from \(library.name)? The files stay on the server.")
            }
        }
        .onChange(of: isCurrent()) { _, current in
            if !current {
                pendingFolder = nil
                pendingFolderRemoval = nil
                confirmingFolder = false
                confirmingFolderRemoval = false
                browsingFolders = false
                folderWork?.cancel()
            }
        }
        .onDisappear { folderWork?.cancel() }
        .alert("Library", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }

    private var canChangeServerFolders: Bool {
        (client.isEmby || client.providerKind == .jellyfin) && isCurrent() && !busy && !folderAccessDenied
            && !needsFolderRefresh && library.serverID != nil
    }

    private func libraryFolderRow(_ path: String) -> some View {
        Label(path, systemImage: "folder")
            .accessibilityIdentifier("admin.library.folder.\(path)")
        #if os(iOS)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if canChangeServerFolders { folderRemovalAction(path).tint(.red) }
            }
        #else
            .focusable()
            .contextMenu {
                if canChangeServerFolders { folderRemovalAction(path, role: .destructive) }
            }
        #endif
    }

    private func folderRemovalAction(_ path: String, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard canChangeServerFolders else { return }
            pendingFolderRemoval = path
            confirmingFolderRemoval = true
        } label: {
            Label("Remove Folder", systemImage: "trash")
        }
        .accessibilityIdentifier("admin.library.removeFolder.\(path)")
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

    private func updateFolders(_ operation: @escaping @MainActor () async throws -> AdministrationLibrary) {
        guard isCurrent(), !busy, !folderAccessDenied else { return }
        busy = true
        folderWork = Task {
            defer {
                busy = false
                folderWork = nil
            }
            do {
                let updated = try await operation()
                guard !Task.isCancelled, isCurrent() else { return }
                library = updated
                needsFolderRefresh = false
                foldersChanged(updated)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    folderAccessDenied = true
                    notice = String(localized: "Administrator Access Required")
                } else {
                    if let error = error as? AdministrationLibraryError {
                        switch error {
                        case .libraryChanged, .folderAddUnconfirmed, .folderRemovalUnconfirmed: needsFolderRefresh = true
                        default: break
                        }
                    }
                    notice = error.localizedDescription
                }
            }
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
            AdministrationServerPathPicker(client: client) { path in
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

struct AdministrationServerPathPicker: View {
    enum Selection {
        case folder(writable: Bool)
        case jellyfinFile
        case embyFile
        case jellyfinWritableFolder

        var selectsFile: Bool {
            switch self {
            case .jellyfinFile, .embyFile: true
            case .folder, .jellyfinWritableFolder: false
            }
        }
    }

    let client: ServerAdministrationClient
    let selected: (String) -> Void
    private let selection: Selection
    private let isCurrent: ServerAdministrationClient.CurrentScope?

    @Environment(\.dismiss) private var dismiss
    @State private var path: String?
    @State private var typedPath: String
    @State private var entries: [AdministrationServerPathEntry] = []
    @State private var loading = false
    @State private var selecting: Task<Void, Never>?
    @State private var navigating: Task<Void, Never>?
    @State private var browsingFailure: String?
    @State private var validationFailure: LocalizedStringResource?
    @State private var accessDenied = false

    init(client: ServerAdministrationClient, path: String? = nil, selection: Selection = .folder(writable: false),
         isCurrent: ServerAdministrationClient.CurrentScope? = nil, selected: @escaping (String) -> Void) {
        self.client = client
        self.selection = selection
        self.isCurrent = isCurrent
        self.selected = selected
        _path = State(initialValue: path)
        _typedPath = State(initialValue: path ?? "")
    }

    private var busy: Bool { selecting != nil || navigating != nil }

    var body: some View {
        NavigationStack {
            Form {
                if accessDenied {
                    Label("Administrator Access Required", systemImage: "lock")
                } else {
                    typedSelection
                    if let path { currentLocation(path) }
                    listing
                }
            }
            .navigationTitle(selection.selectsFile ? Text("Server File") : Text("Server Folder"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .accessibilityIdentifier("admin.server-path.cancel")
                }
            }
            .task(id: path) { await load() }
            .onChange(of: isCurrent?() ?? true) { _, current in
                if !current { cancel() }
            }
            .onDisappear {
                selecting?.cancel()
                navigating?.cancel()
            }
        }
    }

    private var typedSelection: some View {
        Section {
            TextField(selection.selectsFile ? "Server File Path" : "Server Folder Path", text: $typedPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                choose(typedPath.trimmingCharacters(in: .whitespacesAndNewlines))
            } label: {
                if selection.selectsFile { Text("Select File") } else { Text("Add This Path") }
            }
            .disabled(typedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            if let validationFailure {
                Text(validationFailure).foregroundStyle(.secondary)
            }
        } header: {
            if selection.selectsFile { Text("Enter a File Path") } else { Text("Enter a Folder Path") }
        }
    }

    private func currentLocation(_ path: String) -> some View {
        Section("Current Folder") {
            Text(verbatim: path).foregroundStyle(.secondary)
            if !selection.selectsFile {
                Button("Use This Folder", systemImage: "checkmark") { choose(path) }.disabled(busy)
            }
            Button("Go to Parent Folder", systemImage: "arrow.up") { goUp(from: path) }.disabled(loading || busy)
                .accessibilityIdentifier("admin.server-path.parent")
            Button("Show Drives", systemImage: "externaldrive") { self.path = nil }.disabled(busy)
        }
    }

    private var listing: some View {
        Section {
            if loading { ProgressView(selection.selectsFile ? "Loading Server Files" : "Loading Folders") }
            if let browsingFailure {
                Text(verbatim: browsingFailure).foregroundStyle(.secondary)
                Button {
                    Task { await load() }
                } label: {
                    if selection.selectsFile { Text("Retry File Listing") } else { Text("Retry Folder Listing") }
                }
                .disabled(loading || busy)
            }
            ForEach(entries) { entry in
                let selectsEntry = selection.selectsFile && entry.kind == .file
                Button(entry.name, systemImage: selectsEntry ? "doc" : "folder") {
                    if selectsEntry { choose(entry.path) }
                    else { path = entry.path }
                }
                .accessibilityIdentifier("admin.server-path.entry.\(entry.path)")
                .disabled(busy)
            }
            if !loading && entries.isEmpty && browsingFailure == nil {
                if selection.selectsFile { Text("No files or folders to display.").foregroundStyle(.secondary) }
                else { Text("No folders to display.").foregroundStyle(.secondary) }
            }
        } header: {
            if path == nil { Text("Server Drives") }
            else if selection.selectsFile { Text("Files and Folders") }
            else { Text("Subfolders") }
        }
    }

    private func load() async {
        guard !accessDenied, isCurrent?() ?? true else { return }
        let requested = path
        loading = true
        browsingFailure = nil
        validationFailure = nil
        entries = []
        do {
            let results: [AdministrationServerPathEntry]
            switch selection {
            case .jellyfinFile:
                guard let isCurrent else { throw CancellationError() }
                results = try await client.jellyfinServerFiles(path: requested, isCurrent: isCurrent)
            case .embyFile:
                guard let isCurrent else { throw CancellationError() }
                results = try await client.embyServerFiles(path: requested, isCurrent: isCurrent)
            case .folder, .jellyfinWritableFolder:
                results = try await client.libraryFolders(path: requested, isCurrent: isCurrent)
            }
            guard requested == path, !Task.isCancelled else { return }
            entries = results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            loading = false
        } catch {
            guard requested == path, !Task.isCancelled else { return }
            loading = false
            if selection.selectsFile && administrationLiveTVAccessDenied(error) { accessDenied = true }
            else { browsingFailure = error.localizedDescription }
        }
    }

    private func goUp(from path: String) {
        guard !busy, isCurrent?() ?? true else { return }
        navigating = Task {
            defer { navigating = nil }
            do {
                let parent = try await client.libraryParentPath(path, isCurrent: isCurrent)
                guard !Task.isCancelled, self.path == path, isCurrent?() ?? true else { return }
                self.path = parent == path ? nil : parent
            } catch {
                guard !Task.isCancelled else { return }
                if selection.selectsFile && administrationLiveTVAccessDenied(error) { accessDenied = true }
                else { browsingFailure = error.localizedDescription }
            }
        }
    }

    private func choose(_ path: String) {
        guard !path.isEmpty, !busy, !accessDenied, isCurrent?() ?? true else { return }
        validationFailure = nil
        selecting = Task {
            defer { selecting = nil }
            do {
                switch selection {
                case let .folder(writable):
                    try await client.validateLibraryFolder(path, writable: writable, isCurrent: isCurrent)
                case .jellyfinWritableFolder:
                    guard let isCurrent else { throw CancellationError() }
                    try await client.validateJellyfinWritableFolder(path, isCurrent: isCurrent)
                case .jellyfinFile:
                    guard let isCurrent else { throw CancellationError() }
                    try await client.validateJellyfinServerFile(path, isCurrent: isCurrent)
                case .embyFile:
                    guard let isCurrent else { throw CancellationError() }
                    try await client.validateEmbyServerFile(path, isCurrent: isCurrent)
                }
                guard !Task.isCancelled, isCurrent?() ?? true else { return }
                selected(path)
            } catch {
                guard !Task.isCancelled, isCurrent?() ?? true else { return }
                if selection.selectsFile {
                    if administrationLiveTVAccessDenied(error) { accessDenied = true }
                    else if error is AdministrationServerPathError { validationFailure = "Enter a local server file path" }
                    else { validationFailure = "Could not validate this server file" }
                } else {
                    browsingFailure = error.localizedDescription
                }
            }
        }
    }

    private func cancel() {
        selecting?.cancel()
        navigating?.cancel()
        dismiss()
    }
}
