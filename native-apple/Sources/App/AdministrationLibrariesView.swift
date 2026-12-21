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
                if client.isEmby || client.providerKind == .jellyfin {
                    NavigationLink {
                        AdministrationLibraryScanningView(client: client, library: library, isCurrent: isCurrent) { updated in
                            library = updated
                            foldersChanged(updated)
                        }
                    } label: {
                        Label("Library Scanning", systemImage: "gearshape")
                    }
                    .disabled(library.serverID == nil || busy || !isCurrent())
                    .accessibilityIdentifier("admin.library.scanning")

                    NavigationLink {
                        AdministrationLibraryMetadataView(client: client, library: library, isCurrent: isCurrent) { updated in
                            library = updated
                            foldersChanged(updated)
                        }
                    } label: {
                        Label("Library Metadata", systemImage: "text.bubble")
                    }
                    .disabled(library.serverID == nil || busy || !isCurrent())
                    .accessibilityIdentifier("admin.library.metadata")
                }
                if client.metadataSaversCollection(for: library) != nil {
                    NavigationLink {
                        AdministrationLibraryMetadataSaversView(client: client, library: library, isCurrent: isCurrent) { updated in
                            library = updated
                            foldersChanged(updated)
                        }
                    } label: {
                        Label("Metadata savers", systemImage: "square.and.arrow.down")
                    }
                    .disabled(library.serverID == nil || busy || !isCurrent())
                    .accessibilityIdentifier("admin.library.metadataSavers")
                }
                if let scope = client.downloaderScope(for: library) {
                    ForEach(AdministrationLibraryDownloaderKind.allCases, id: \.self) { kind in
                        NavigationLink {
                            AdministrationLibraryDownloadersView(client: client, library: library, kind: kind,
                                                                  initialScope: scope, isCurrent: isCurrent) { updated in
                                library = updated
                                foldersChanged(updated)
                            }
                        } label: {
                            Label(kind.linkTitle, systemImage: kind.linkIcon)
                        }
                        .disabled(library.serverID == nil || busy || !isCurrent())
                        .accessibilityIdentifier(kind.accessibilityIdentifier)
                    }
                }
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

private struct AdministrationLibraryScanningView: View {
    fileprivate enum Issue: Equatable {
        case permission, changed, unconfirmed, unavailable, failed

        init(_ error: any Error) {
            if administrationLiveTVAccessDenied(error) { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else if case AdministrationLibraryError.libraryChanged = error { self = .changed }
            else if case AdministrationLibraryError.scanningOptionsUnconfirmed = error { self = .unconfirmed }
            else if case AdministrationConfigurationError.unsupported = error { self = .unavailable }
            else { self = .failed }
        }

        var title: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "Library Scanning Settings Changed on the Server"
            case .unconfirmed: "The server did not confirm the library scanning settings."
            case .unavailable: "Library Scanning Settings Are Unavailable"
            case .failed: "Couldn’t Load Library Scanning Settings"
            }
        }
    }

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let isCurrent: ServerAdministrationClient.CurrentScope
    let updated: (AdministrationLibrary) -> Void

    @State private var original: AdministrationLibraryScanningSettings?
    @State private var monitor = false
    @State private var refreshDays = 0
    @State private var extractChapterImages = false
    @State private var extractChapterImagesDuringScan = false
    @State private var extractTrickplayImages = false
    @State private var extractTrickplayImagesDuringScan = false
    @State private var saveTrickplayWithMedia = false
    @State private var previewThumbnailInterval = -1
    @State private var savePreviewThumbnailsWithMedia = false
    @State private var saveSubtitlesWithMedia = false
    @State private var subtitleRules: [AdministrationLibraryScanningField: Bool] = [:]
    @State private var subtitleFetcherChoices: [Data: Bool] = [:]
    @State private var saved = false
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?

    private var edits: [AdministrationLibraryScanningField: AdministrationConfigurationEdit] {
        guard let original else { return [:] }
        var changes: [AdministrationLibraryScanningField: AdministrationConfigurationEdit] = [:]
        if let old = original.monitor, monitor != old { changes[.monitor] = .bool(monitor) }
        if let old = original.refreshDays, refreshDays != old { changes[.refreshDays] = .integer(refreshDays) }
        if let old = original.extractChapterImages, extractChapterImages != old {
            changes[.extractChapterImages] = .bool(extractChapterImages)
        }
        if let old = original.extractChapterImagesDuringScan, extractChapterImagesDuringScan != old {
            changes[.extractChapterImagesDuringScan] = .bool(extractChapterImagesDuringScan)
        }
        if let old = original.extractTrickplayImages, extractTrickplayImages != old {
            changes[.extractTrickplayImages] = .bool(extractTrickplayImages)
        }
        if let old = original.extractTrickplayImagesDuringScan, extractTrickplayImagesDuringScan != old {
            changes[.extractTrickplayImagesDuringScan] = .bool(extractTrickplayImagesDuringScan)
        }
        if let old = original.saveTrickplayWithMedia, saveTrickplayWithMedia != old {
            changes[.saveTrickplayWithMedia] = .bool(saveTrickplayWithMedia)
        }
        if let old = original.previewThumbnailInterval, previewThumbnailInterval != old {
            changes[.previewThumbnailInterval] = .integer(previewThumbnailInterval)
        }
        if let old = original.savePreviewThumbnailsWithMedia, savePreviewThumbnailsWithMedia != old {
            changes[.savePreviewThumbnailsWithMedia] = .bool(savePreviewThumbnailsWithMedia)
        }
        if let old = original.saveSubtitlesWithMedia, saveSubtitlesWithMedia != old {
            changes[.saveSubtitlesWithMedia] = .bool(saveSubtitlesWithMedia)
        }
        for (rule, old) in original.subtitleRules {
            if let enabled = subtitleRules[rule], enabled != old { changes[rule] = .bool(enabled) }
        }
        if let edit = original.subtitleFetcherEdit(subtitleFetcherChoices) {
            changes[.disabledSubtitleFetchers] = edit
        }
        return changes
    }

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label(issue.title, systemImage: issue == .permission ? "lock" : "exclamationmark.triangle")
                        if issue != .permission {
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                }
                if saved && edits.isEmpty { Label("Library Scanning Settings Saved", systemImage: "checkmark.circle") }
                if let original, issue != .permission {
                    if original.monitor != nil {
                        Section {
                            Toggle("Enable real-time monitoring", isOn: $monitor)
                                .accessibilityIdentifier("admin.library.scanning.monitor")
                        } footer: {
                            Text("Detect file changes and process them automatically.")
                        }
                        .disabled(saving != nil || issue != nil)
                    }
                    if let storedDays = original.refreshDays {
                        let presets = AdministrationLibraryScanningSettings.refreshPresets
                        let choices = presets.contains(storedDays) ? presets : presets + [storedDays]
                        Section {
                            Picker("Automatic metadata refresh", selection: $refreshDays) {
                                ForEach(choices, id: \.self) { days in
                                    if days == 0 { Text("Never").tag(days) }
                                    else { Text("\(days.formatted()) days").tag(days) }
                                }
                            }
                            #if os(iOS)
                            .pickerStyle(.menu)
                            #endif
                            .accessibilityIdentifier("admin.library.scanning.interval")
                        }
                        .disabled(saving != nil || issue != nil)
                    }
                    if original.hasImageSettings {
                        imagesSection(original)
                    }
                    let offeredRules = original.subtitleRules
                    if original.saveSubtitlesWithMedia != nil || !offeredRules.isEmpty || original.canEditSubtitleDownloadLanguages {
                        Section("Subtitles") {
                            if original.canEditSubtitleDownloadLanguages {
                                NavigationLink("Download languages") {
                                    AdministrationLibrarySubtitleLanguagesView(client: client, library: original.library,
                                                                                isCurrent: isCurrent)
                                }
                                .accessibilityIdentifier("admin.library.scanning.subtitleLanguages")
                            }
                            ForEach(AdministrationLibraryScanningField.subtitleRuleFields, id: \.self) { rule in
                                if let stored = offeredRules[rule], let title = rule.subtitleRuleTitle {
                                    Toggle(isOn: Binding(get: { subtitleRules[rule] ?? stored }, set: { subtitleRules[rule] = $0 })) {
                                        Text(title)
                                    }
                                    .accessibilityIdentifier("admin.library.scanning.subtitleRule.\(rule.rawValue)")
                                }
                            }
                            if original.saveSubtitlesWithMedia != nil {
                                Toggle("Save subtitles into media folders", isOn: $saveSubtitlesWithMedia)
                                    .accessibilityIdentifier("admin.library.scanning.subtitleStorage")
                            }
                        }
                        .disabled(saving != nil || issue != nil)
                    }
                    let fetchers = original.editableSubtitleFetchers
                    if !fetchers.isEmpty {
                        Section("Subtitle downloaders") {
                            ForEach(fetchers, id: \.self) { fetcher in
                                let name = String(decoding: fetcher, as: UTF8.self)
                                Toggle(isOn: Binding(
                                    get: { subtitleFetcherChoices[fetcher] ?? original.subtitleFetcherEnabled(fetcher) },
                                    set: { subtitleFetcherChoices[fetcher] = $0 }
                                )) {
                                    Text(verbatim: name)
                                }
                                .accessibilityIdentifier("admin.library.scanning.subtitleFetcher.\(name)")
                            }
                        }
                        .disabled(saving != nil || issue != nil)
                    }
                    if !edits.isEmpty {
                        Button("Discard Changes", role: .destructive) { present(original) }
                            .accessibilityIdentifier("admin.library.scanning.discard")
                            .disabled(saving != nil || issue != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle("Library Scanning")
        .toolbar {
            if original != nil, isCurrent() {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("admin.library.scanning.save")
                        .disabled(saving != nil || issue != nil || edits.isEmpty)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    private func imagesSection(_ settings: AdministrationLibraryScanningSettings) -> some View {
        Section("Images") {
            if settings.extractTrickplayImages != nil {
                Toggle("Enable trickplay image extraction", isOn: $extractTrickplayImages)
                    .accessibilityIdentifier("admin.library.scanning.trickplay")
            }
            if settings.extractTrickplayImagesDuringScan != nil {
                Toggle("Extract trickplay images during the library scan", isOn: $extractTrickplayImagesDuringScan)
                    .accessibilityIdentifier("admin.library.scanning.trickplayDuringScan")
            }
            if settings.saveTrickplayWithMedia != nil {
                Toggle("Save trickplay images into media folders", isOn: $saveTrickplayWithMedia)
                    .accessibilityIdentifier("admin.library.scanning.trickplayWithMedia")
            }
            if settings.extractChapterImages != nil {
                Toggle("Extract chapter images", isOn: $extractChapterImages)
                    .accessibilityIdentifier("admin.library.scanning.chapterImages")
            }
            if settings.extractChapterImagesDuringScan != nil {
                Toggle("Extract chapter images during the library scan", isOn: $extractChapterImagesDuringScan)
                    .accessibilityIdentifier("admin.library.scanning.chapterImagesDuringScan")
            }
            if settings.previewThumbnailInterval != nil {
                Picker("Preview thumbnail interval", selection: $previewThumbnailInterval) {
                    ForEach(settings.previewThumbnailIntervals, id: \.self) { seconds in
                        if seconds < 0 { Text("At chapter markers").tag(seconds) }
                        else { Text("Every \(seconds.formatted()) seconds").tag(seconds) }
                    }
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
                .accessibilityIdentifier("admin.library.scanning.previewThumbnailInterval")
            }
            if settings.savePreviewThumbnailsWithMedia != nil {
                Toggle("Save preview thumbnails into media folders", isOn: $savePreviewThumbnailsWithMedia)
                    .accessibilityIdentifier("admin.library.scanning.previewThumbnailsWithMedia")
            }
        }
        .disabled(saving != nil || issue != nil)
    }

    private func present(_ settings: AdministrationLibraryScanningSettings) {
        original = settings
        monitor = settings.monitor ?? false
        refreshDays = settings.refreshDays ?? 0
        extractChapterImages = settings.extractChapterImages ?? false
        extractChapterImagesDuringScan = settings.extractChapterImagesDuringScan ?? false
        extractTrickplayImages = settings.extractTrickplayImages ?? false
        extractTrickplayImagesDuringScan = settings.extractTrickplayImagesDuringScan ?? false
        saveTrickplayWithMedia = settings.saveTrickplayWithMedia ?? false
        previewThumbnailInterval = settings.previewThumbnailInterval ?? -1
        savePreviewThumbnailsWithMedia = settings.savePreviewThumbnailsWithMedia ?? false
        saveSubtitlesWithMedia = settings.saveSubtitlesWithMedia ?? false
        subtitleRules = settings.subtitleRules
        subtitleFetcherChoices = [:]
        saved = false
    }

    private func load() async {
        guard isCurrent() else { return }
        issue = nil
        original = nil
        saved = false
        do {
            let loaded = try await client.libraryScanningSettings(for: library, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            guard loaded.hasEditableSettings else { throw AdministrationConfigurationError.unsupported }
            present(loaded)
            updated(loaded.library)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        guard let original, isCurrent(), saving == nil, issue == nil, !edits.isEmpty else { return }
        let changes = edits
        saved = false
        saving = Task {
            defer { saving = nil }
            do {
                let confirmed = try await client.saveLibraryScanningSettings(changes, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(confirmed)
                updated(confirmed.library)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
        }
    }
}

private struct AdministrationLibrarySubtitleLanguagesView: View {
    private typealias Issue = AdministrationLibraryScanningView.Issue

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var original: AdministrationLibrarySubtitleLanguageSettings?
    @State private var selected: Set<String> = []
    @State private var saveTask: Task<Void, Never>?
    @State private var issue: Issue?
    @State private var saved = false
    @State private var revision = 0

    private var hasChanges: Bool {
        guard let original else { return false }
        return Set(original.selectedCodes) != selected
    }

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Label(issue.title, systemImage: issue == .permission ? "lock" : "exclamationmark.triangle")
                    if issue != .permission {
                        Button("Reload Settings") { revision += 1 }
                    }
                }
                if saved && !hasChanges {
                    Label("Library Scanning Settings Saved", systemImage: "checkmark.circle")
                }
                if let original, issue != .permission {
                    Section {
                        ForEach(original.choices) { choice in
                            Toggle(isOn: Binding(get: { selected.contains(choice.code) }, set: { enabled in
                                if enabled { selected.insert(choice.code) }
                                else { selected.remove(choice.code) }
                            })) {
                                Text(verbatim: choice.title)
                            }
                            .accessibilityIdentifier("admin.library.subtitleLanguage.\(choice.code)")
                        }
                    }
                    .disabled(issue != nil || saveTask != nil)
                    if hasChanges {
                        Button("Discard Changes", role: .destructive) {
                            selected = Set(original.selectedCodes)
                            saved = false
                        }
                        .accessibilityIdentifier("admin.library.subtitleLanguages.discard")
                        .disabled(issue != nil || saveTask != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle("Download languages")
        .toolbar {
            if original != nil, isCurrent() {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("admin.library.subtitleLanguages.save")
                        .disabled(!hasChanges || issue != nil || saveTask != nil)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saveTask?.cancel() }
    }

    private func load() async {
        guard isCurrent() else { return }
        original = nil
        issue = nil
        saved = false
        do {
            let loaded = try await client.librarySubtitleLanguageSettings(for: library, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            original = loaded
            selected = Set(loaded.selectedCodes)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        guard let original, hasChanges, issue == nil, saveTask == nil, isCurrent() else { return }
        let selection = original.choices.map(\.code).filter(selected.contains)
        saveTask = Task {
            defer { saveTask = nil }
            do {
                let updated = try await client.saveLibrarySubtitleLanguageSettings(selection, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                self.original = updated
                selected = Set(updated.selectedCodes)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
        }
    }
}

private struct AdministrationLibraryMetadataView: View {
    private typealias Field = AdministrationLibraryMetadataField

    private enum Issue {
        case permission, changed, unconfirmed, unavailable, failed

        init(_ error: any Error) {
            if administrationLiveTVAccessDenied(error) { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else if case AdministrationLibraryError.libraryChanged = error { self = .changed }
            else if case AdministrationLibraryError.metadataOptionsUnconfirmed = error { self = .unconfirmed }
            else if case AdministrationConfigurationError.unsupported = error { self = .unavailable }
            else { self = .failed }
        }

        var title: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "Library Metadata Settings Changed on the Server"
            case .unconfirmed: "The server did not confirm the library metadata settings."
            case .unavailable: "Library Metadata Settings Are Unavailable"
            case .failed: "Couldn’t Load Library Metadata Settings"
            }
        }
    }

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let isCurrent: ServerAdministrationClient.CurrentScope
    let updated: (AdministrationLibrary) -> Void

    @State private var original: AdministrationLibraryMetadataSettings?
    @State private var selection: [Field: String] = [:]
    @State private var embeddedSelection: [Field: Bool] = [:]
    @State private var saved = false
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?

    private var edits: [Field: AdministrationConfigurationEdit] {
        guard let original else { return [:] }
        var updates: [Field: AdministrationConfigurationEdit] = [:]
        for (field, value) in selection {
            if let stored = original.text(field), !stored.utf8.elementsEqual(value.utf8) {
                updates[field] = .string(value)
            }
        }
        for (field, value) in embeddedSelection {
            if let stored = original.embedded(field), stored != value {
                updates[field] = .bool(value)
            }
        }
        return updates
    }

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label(issue.title, systemImage: issue == .permission ? "lock" : "exclamationmark.triangle")
                        if issue != .permission {
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                }
                if saved && edits.isEmpty { Label("Library Metadata Settings Saved", systemImage: "checkmark.circle") }
                if let original, issue != .permission {
                    Section {
                        picker(.language, title: LocalizedStringResource("Preferred metadata language"), identifier: "admin.library.metadata.language", original)
                        picker(.country, title: LocalizedStringResource("Metadata country code"), identifier: "admin.library.metadata.country", original)
                    }
                    .disabled(saving != nil || issue != nil)

                    if original.embedded(.embeddedTitles) != nil || original.embedded(.embeddedEpisodeInfos) != nil {
                        Section("Embedded Info") {
                            embeddedToggle(.embeddedTitles, title: LocalizedStringResource("Use embedded titles"),
                                           identifier: "admin.library.metadata.embeddedTitles", original)
                            if (embeddedSelection[.embeddedTitles] ?? original.embedded(.embeddedTitles)) == true {
                                embeddedToggle(.embeddedExtrasTitles, title: LocalizedStringResource("Use embedded titles for extras"),
                                               identifier: "admin.library.metadata.embeddedExtrasTitles", original)
                            }
                            embeddedToggle(.embeddedEpisodeInfos, title: LocalizedStringResource("Use embedded episode information"),
                                           identifier: "admin.library.metadata.embeddedEpisodeInfos", original)
                        }
                        .disabled(saving != nil || issue != nil)
                    }

                    if !edits.isEmpty {
                        Button("Discard Changes", role: .destructive) { present(original) }
                            .accessibilityIdentifier("admin.library.metadata.discard")
                            .disabled(saving != nil || issue != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle("Library Metadata")
        .toolbar {
            if original != nil, isCurrent(), issue != .permission {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("admin.library.metadata.save")
                        .disabled(saving != nil || issue != nil || edits.isEmpty)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    @ViewBuilder private func picker(_ field: Field, title: LocalizedStringResource, identifier: String,
                                     _ settings: AdministrationLibraryMetadataSettings) -> some View {
        if let stored = settings.text(field) {
            let options = settings.choices[field, default: []]
            let binding = Binding(get: { selection[field, default: stored] }, set: { selection[field] = $0 })
            Picker(selection: binding) {
                Text("Default").tag("")
                ForEach(options) { Text($0.title).tag($0.code) }
                if !stored.isEmpty, !options.contains(where: { $0.code == stored }) {
                    Text(stored).tag(stored)
                }
            } label: {
                Text(title)
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier(identifier)
        }
    }

    @ViewBuilder private func embeddedToggle(_ field: Field, title: LocalizedStringResource, identifier: String,
                                             _ settings: AdministrationLibraryMetadataSettings) -> some View {
        if let stored = settings.embedded(field) {
            Toggle(isOn: Binding(get: { embeddedSelection[field] ?? stored }, set: { enabled in
                embeddedSelection[field] = enabled == stored ? nil : enabled
                if field == .embeddedTitles, !enabled {
                    embeddedSelection[.embeddedExtrasTitles] = nil
                }
                saved = false
            })) {
                Text(title)
            }
            .accessibilityIdentifier(identifier)
        }
    }

    private func present(_ settings: AdministrationLibraryMetadataSettings) {
        original = settings
        selection = [:]
        embeddedSelection = [:]
        saved = false
    }

    private func load() async {
        guard isCurrent() else { return }
        issue = nil
        original = nil
        saved = false
        do {
            let loaded = try await client.libraryMetadataSettings(for: library, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            guard Field.allCases.contains(where: { loaded.text($0) != nil || loaded.embedded($0) != nil }) else {
                throw AdministrationConfigurationError.unsupported
            }
            present(loaded)
            updated(loaded.library)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        let changes = edits
        guard let original, isCurrent(), saving == nil, issue == nil, !changes.isEmpty else { return }
        saved = false
        saving = Task {
            defer { saving = nil }
            do {
                let confirmed = try await client.saveLibraryMetadataSettings(changes, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(confirmed)
                updated(confirmed.library)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
        }
    }
}

private struct AdministrationLibraryMetadataSaversView: View {
    private enum Issue {
        case permission, changed, unconfirmed, unavailable, failed

        init(_ error: any Error) {
            if administrationLiveTVAccessDenied(error) { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else if case AdministrationLibraryError.libraryChanged = error { self = .changed }
            else if case AdministrationLibraryError.metadataSaversUnconfirmed = error { self = .unconfirmed }
            else if case AdministrationConfigurationError.unsupported = error { self = .unavailable }
            else { self = .failed }
        }

        var title: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "Metadata savers changed on the server"
            case .unconfirmed: "The server did not confirm the metadata savers."
            case .unavailable: "Metadata savers are unavailable"
            case .failed: "Couldn’t load metadata savers"
            }
        }
    }

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let isCurrent: ServerAdministrationClient.CurrentScope
    let updated: (AdministrationLibrary) -> Void

    @State private var original: AdministrationLibraryMetadataSaversSettings?
    @State private var selections: [Data: Bool] = [:]
    @State private var saved = false
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label(issue.title, systemImage: issue == .permission ? "lock" : "exclamationmark.triangle")
                        if issue != .permission {
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                }
                if saved && selections.isEmpty { Label("Metadata savers saved", systemImage: "checkmark.circle") }
                if let original, issue != .permission {
                    Section {
                        ForEach(original.providers) { provider in
                            let enabled = original.isEnabled(provider.id)
                            Toggle(provider.name, isOn: Binding(get: { selections[provider.id] ?? enabled }, set: {
                                selections[provider.id] = $0 == enabled ? nil : $0
                                saved = false
                            }))
                            .accessibilityIdentifier("admin.library.metadataSavers.\(provider.name)")
                        }
                    }
                    .disabled(saving != nil || issue != nil)

                    if !selections.isEmpty {
                        Button("Discard Changes", role: .destructive) { present(original) }
                            .accessibilityIdentifier("admin.library.metadataSavers.discard")
                            .disabled(saving != nil || issue != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle("Metadata savers")
        .toolbar {
            if original != nil, isCurrent(), issue != .permission {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("admin.library.metadataSavers.save")
                        .disabled(saving != nil || issue != nil || selections.isEmpty)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    private func present(_ settings: AdministrationLibraryMetadataSaversSettings) {
        original = settings
        selections = [:]
        saved = false
    }

    private func load() async {
        guard isCurrent() else { return }
        issue = nil
        original = nil
        saved = false
        do {
            let loaded = try await client.libraryMetadataSavers(for: library, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            present(loaded)
            updated(loaded.library)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        guard let original, isCurrent(), saving == nil, issue == nil, !selections.isEmpty else { return }
        let changes = selections
        saving = Task {
            defer { saving = nil }
            do {
                let confirmed = try await client.saveLibraryMetadataSavers(changes, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(confirmed)
                updated(confirmed.library)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
        }
    }
}

private struct AdministrationLibraryImageTypesView: View {
    private typealias ImageType = AdministrationLibraryImageType

    private enum Issue {
        case permission, changed, unconfirmed, unavailable, failed

        init(_ error: any Error) {
            if administrationLiveTVAccessDenied(error) { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else if case AdministrationLibraryError.libraryChanged = error { self = .changed }
            else if case AdministrationLibraryError.imageTypesUnconfirmed = error { self = .unconfirmed }
            else if case AdministrationConfigurationError.unsupported = error { self = .unavailable }
            else { self = .failed }
        }

        func title(for scope: AdministrationLibraryDownloaderScope) -> LocalizedStringResource {
            switch (self, scope) {
            case (.permission, _): "Administrator Access Required"
            case (.changed, .season): "Season Image Types Changed on the Server"
            case (.changed, .series): "Series Image Types Changed on the Server"
            case (.changed, _): "Movie Image Types Changed on the Server"
            case (.unconfirmed, .season): "The server did not confirm the season image types."
            case (.unconfirmed, .series): "The server did not confirm the series image types."
            case (.unconfirmed, _): "The server did not confirm the movie image types."
            case (.unavailable, .season): "Season Image Types Are Unavailable"
            case (.unavailable, .series): "Series Image Types Are Unavailable"
            case (.unavailable, _): "Movie Image Types Are Unavailable"
            case (.failed, .season): "Couldn’t Load Season Image Types"
            case (.failed, .series): "Couldn’t Load Series Image Types"
            case (.failed, _): "Couldn’t Load Movie Image Types"
            }
        }
    }

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let scope: AdministrationLibraryDownloaderScope
    let isCurrent: ServerAdministrationClient.CurrentScope
    let updated: (AdministrationLibrary) -> Void

    @State private var original: AdministrationLibraryImageTypeSettings?
    @State private var draft: [ImageType: Bool] = [:]
    @State private var saved = false
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?

    private var title: LocalizedStringResource {
        switch scope {
        case .season: "Season Image Types"
        case .series: "Series Image Types"
        default: "Movie Image Types"
        }
    }

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label {
                            Text(issue.title(for: scope))
                        } icon: {
                            Image(systemName: issue == .permission ? "lock" : "exclamationmark.triangle")
                        }
                        if issue != .permission {
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                }
                if saved && draft.isEmpty {
                    switch scope {
                    case .season: Label("Season Image Types Saved", systemImage: "checkmark.circle")
                    case .series: Label("Series Image Types Saved", systemImage: "checkmark.circle")
                    default: Label("Movie Image Types Saved", systemImage: "checkmark.circle")
                    }
                }
                if let original, issue != .permission {
                    Section {
                        ForEach(ImageType.allCases) { type in
                            if let row = original.rows[type] { imageRow(type, row: row) }
                        }
                    }
                    .disabled(saving != nil || issue != nil)
                    if original.rows.values.contains(where: { if case .inherited = $0 { true } else { false } }), issue == nil {
                        Section {
                            Text("Inherited image settings are read-only.").foregroundStyle(.secondary)
                            Button("Reload Settings") { revision += 1 }
                            .disabled(!draft.isEmpty || saving != nil)
                        }
                    }
                    if !draft.isEmpty {
                        Button("Discard Changes", role: .destructive) { draft = [:] }
                            .accessibilityIdentifier("admin.library.imageTypes.discard")
                            .disabled(saving != nil || issue != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle(Text(title))
        .toolbar {
            if original != nil, isCurrent(), issue != .permission {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("admin.library.imageTypes.save")
                        .disabled(saving != nil || issue != nil || draft.isEmpty)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    @ViewBuilder
    private func imageRow(_ type: ImageType, row: AdministrationLibraryImageTypeSettings.Row) -> some View {
        let identifier = "admin.library.imageTypes.\(type.rawValue)"
        switch row {
        case .configured(let enabled):
            Toggle(isOn: Binding(get: { draft[type] ?? enabled }, set: {
                draft[type] = $0 == enabled ? nil : $0
                saved = false
            })) { Text(title(type)) }
            .accessibilityIdentifier(identifier)
        case .inherited(let enabled):
            Toggle(isOn: .constant(enabled)) { Text(title(type)) }
                .disabled(true)
                .accessibilityIdentifier(identifier)
        case .unavailable:
            LabeledContent { Text("Unavailable") } label: { Text(title(type)) }
                .accessibilityIdentifier(identifier)
        }
    }

    private func title(_ type: ImageType) -> LocalizedStringResource {
        switch type {
        case .primary: LocalizedStringResource("Primary")
        case .art: LocalizedStringResource("Clearart")
        case .banner: LocalizedStringResource("Banner")
        case .disc: LocalizedStringResource("Disc")
        case .logo: LocalizedStringResource("Logo")
        case .thumb: LocalizedStringResource("Thumb")
        }
    }

    private func load() async {
        guard isCurrent() else { return }
        issue = nil
        original = nil
        draft = [:]
        saved = false
        do {
            let loaded = try await client.libraryImageTypeSettings(for: library, scope: scope, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            original = loaded
            updated(loaded.library)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        guard let original, isCurrent(), saving == nil, issue == nil, !draft.isEmpty else { return }
        let changes = draft
        saving = Task {
            defer { saving = nil }
            do {
                let confirmed = try await client.saveLibraryImageTypeSettings(changes, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                self.original = confirmed
                draft = [:]
                updated(confirmed.library)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
        }
    }
}

private struct AdministrationLibraryBackdropSettingsView: View {
    private typealias Field = AdministrationLibraryImageOptionField

    private enum Issue {
        case permission, changed, unconfirmed, unavailable, failed

        init(_ error: any Error) {
            if administrationLiveTVAccessDenied(error) { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else if case AdministrationLibraryError.libraryChanged = error { self = .changed }
            else if case AdministrationLibraryError.backdropSettingsUnconfirmed = error { self = .unconfirmed }
            else if case AdministrationConfigurationError.unsupported = error { self = .unavailable }
            else { self = .failed }
        }

        var title: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "Backdrop Settings Changed on the Server"
            case .unconfirmed: "The server did not confirm the backdrop settings."
            case .unavailable: "Backdrop Settings Are Unavailable"
            case .failed: "Couldn’t Load Backdrop Settings"
            }
        }
    }

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let scope: AdministrationLibraryDownloaderScope
    let isCurrent: ServerAdministrationClient.CurrentScope
    let updated: (AdministrationLibrary) -> Void

    @State private var original: AdministrationLibraryBackdropSettings?
    @State private var draft: [Field: String] = [:]
    @State private var saved = false
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?
    @FocusState private var focused: Field?

    private func number(_ field: Field) -> Int32? {
        Int32(draft[field, default: ""].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var invalid: Bool {
        original?.canEdit == true && Field.allCases.contains { number($0) == nil }
    }

    private var edits: [Field: Int32] {
        guard let original, original.canEdit else { return [:] }
        var changes: [Field: Int32] = [:]
        for field in Field.allCases {
            if let value = number(field), value != original.value(field) { changes[field] = value }
        }
        return changes
    }

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label(issue.title, systemImage: issue == .permission ? "lock" : "exclamationmark.triangle")
                        if issue != .permission {
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                }
                if saved && edits.isEmpty && !invalid { Label("Backdrop Settings Saved", systemImage: "checkmark.circle") }
                if let original, issue != .permission {
                    if !original.canEdit, issue == nil {
                        Section {
                            Text("This library uses the server’s default backdrop settings.").foregroundStyle(.secondary)
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                    Section {
                        input(.limit, title: LocalizedStringResource("Maximum number of backdrops per item"), id: "admin.library.backdrops.limit")
                        input(.minWidth, title: LocalizedStringResource("Minimum backdrop download width"), id: "admin.library.backdrops.minWidth")
                    }
                    .disabled(!original.canEdit || saving != nil || issue != nil)

                    if invalid {
                        Label("Enter a whole number from -2147483648 to 2147483647.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    if invalid || !edits.isEmpty {
                        Button("Discard Changes", role: .destructive) { present(original) }
                            .accessibilityIdentifier("admin.library.backdrops.discard")
                            .disabled(saving != nil || issue != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle("Backdrop Settings")
        .toolbar {
            if original != nil, isCurrent(), issue != .permission {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("admin.library.backdrops.save")
                        .disabled(original?.canEdit != true || saving != nil || issue != nil || invalid || edits.isEmpty)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    private func input(_ field: Field, title: LocalizedStringResource, id: String) -> some View {
        LabeledContent {
            TextField(text: Binding(get: { draft[field, default: ""] }, set: { draft[field] = $0 })) {
                Text(title)
            }
            .multilineTextAlignment(.trailing)
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation)
            #endif
            .focused($focused, equals: field)
            .submitLabel(.done)
            .onSubmit { focused = nil }
            .accessibilityIdentifier(id)
        } label: {
            Text(title)
        }
    }

    private func present(_ settings: AdministrationLibraryBackdropSettings) {
        original = settings
        draft = Dictionary(uniqueKeysWithValues: Field.allCases.map { ($0, String(settings.value($0))) })
        focused = nil
        saved = false
    }

    private func load() async {
        guard isCurrent() else { return }
        issue = nil
        original = nil
        focused = nil
        saved = false
        do {
            let loaded = try await client.libraryBackdropSettings(for: library, scope: scope, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            present(loaded)
            updated(loaded.library)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        let changes = edits
        guard let original, original.canEdit, isCurrent(), saving == nil, issue == nil, !invalid, !changes.isEmpty else { return }
        focused = nil
        saved = false
        saving = Task {
            defer { saving = nil }
            do {
                let confirmed = try await client.saveLibraryBackdropSettings(changes, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(confirmed)
                updated(confirmed.library)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
        }
    }
}

private extension AdministrationLibraryDownloaderKind {
    var linkTitle: LocalizedStringResource {
        switch self {
        case .metadata: LocalizedStringResource("Metadata Downloaders")
        case .artwork: LocalizedStringResource("Artwork Downloaders")
        }
    }

    var linkIcon: String {
        switch self {
        case .metadata: "arrow.down.circle"
        case .artwork: "photo.stack"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .metadata: "admin.library.metadataFetchers"
        case .artwork: "admin.library.artworkFetchers"
        }
    }
}

private struct AdministrationLibraryDownloadersView: View {
    private enum Issue {
        case permission, changed, unconfirmed, unavailable, failed

        init(_ error: any Error) {
            if administrationLiveTVAccessDenied(error) { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else if case AdministrationLibraryError.libraryChanged = error { self = .changed }
            else if case AdministrationLibraryError.libraryDownloadersUnconfirmed = error { self = .unconfirmed }
            else if case AdministrationConfigurationError.unsupported = error { self = .unavailable }
            else { self = .failed }
        }

        func title(for scope: AdministrationLibraryDownloaderScope, kind: AdministrationLibraryDownloaderKind) -> LocalizedStringResource {
            if kind == .artwork {
                return switch (self, scope) {
                case (.permission, _): "Administrator Access Required"
                case (.changed, .movie): "Movie Artwork Downloaders Changed on the Server"
                case (.changed, .series): "Series Artwork Downloaders Changed on the Server"
                case (.changed, .season): "Season Artwork Downloaders Changed on the Server"
                case (.changed, .episode): "Episode Artwork Downloaders Changed on the Server"
                case (.unconfirmed, .movie): "The server did not confirm the movie artwork downloaders."
                case (.unconfirmed, .series): "The server did not confirm the series artwork downloaders."
                case (.unconfirmed, .season): "The server did not confirm the season artwork downloaders."
                case (.unconfirmed, .episode): "The server did not confirm the episode artwork downloaders."
                case (.unavailable, _): "This server exposes no artwork downloaders for this library type."
                case (.failed, .movie): "Couldn’t Load Movie Artwork Downloaders"
                case (.failed, .series): "Couldn’t Load Series Artwork Downloaders"
                case (.failed, .season): "Couldn’t Load Season Artwork Downloaders"
                case (.failed, .episode): "Couldn’t Load Episode Artwork Downloaders"
                }
            }
            return switch (self, scope) {
            case (.permission, _): "Administrator Access Required"
            case (.changed, .movie): "Movie Metadata Downloaders Changed on the Server"
            case (.changed, .series): "Series Metadata Downloaders Changed on the Server"
            case (.changed, .season): "Season Metadata Downloaders Changed on the Server"
            case (.changed, .episode): "Episode Metadata Downloaders Changed on the Server"
            case (.unconfirmed, .movie): "The server did not confirm the movie metadata downloaders."
            case (.unconfirmed, .series): "The server did not confirm the series metadata downloaders."
            case (.unconfirmed, .season): "The server did not confirm the season metadata downloaders."
            case (.unconfirmed, .episode): "The server did not confirm the episode metadata downloaders."
            case (.unavailable, _): LocalizedStringResource("This server exposes no downloaders for this library type.")
            case (.failed, .movie): "Couldn’t Load Movie Metadata Downloaders"
            case (.failed, .series): "Couldn’t Load Series Metadata Downloaders"
            case (.failed, .season): "Couldn’t Load Season Metadata Downloaders"
            case (.failed, .episode): "Couldn’t Load Episode Metadata Downloaders"
            }
        }
    }

    let client: ServerAdministrationClient
    let library: AdministrationLibrary
    let kind: AdministrationLibraryDownloaderKind
    let initialScope: AdministrationLibraryDownloaderScope
    let isCurrent: ServerAdministrationClient.CurrentScope
    let updated: (AdministrationLibrary) -> Void

    @State private var original: AdministrationLibraryDownloaderSettings?
    @State private var chosenScope: AdministrationLibraryDownloaderScope?
    @State private var availableScopes: [AdministrationLibraryDownloaderScope] = []
    @State private var providers: [AdministrationLibraryDownloader] = []
    @State private var selection: [Data: Bool] = [:]
    @State private var saved = false
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?

    private var edits: [Data: Bool] {
        guard let original else { return [:] }
        return selection.filter { id, enabled in original.isEnabled(id) != enabled }
    }

    private var requestedOrder: [Data]? {
        guard let original else { return nil }
        let priority = providers.map(\.id)
        return priority == original.providers.map(\.id) ? nil : priority
    }

    private var hasEdits: Bool { !edits.isEmpty || requestedOrder != nil }

    private var scope: AdministrationLibraryDownloaderScope { chosenScope ?? initialScope }

    private var canChooseScope: Bool {
        !hasEdits && saving == nil && (original != nil || issue != nil) && issue != .permission
    }

    private var title: LocalizedStringResource {
        if kind == .artwork {
            return switch scope {
            case .movie: "Movie Artwork Downloaders"
            case .series: "Series Artwork Downloaders"
            case .season: "Season Artwork Downloaders"
            case .episode: "Episode Artwork Downloaders"
            }
        }
        return switch scope {
        case .movie: LocalizedStringResource("Movie Metadata Downloaders")
        case .series: LocalizedStringResource("Series Metadata Downloaders")
        case .season: LocalizedStringResource("Season Metadata Downloaders")
        case .episode: LocalizedStringResource("Episode Metadata Downloaders")
        }
    }

    private var savedTitle: LocalizedStringResource {
        if kind == .artwork {
            return switch scope {
            case .movie: "Movie Artwork Downloaders Saved"
            case .series: "Series Artwork Downloaders Saved"
            case .season: "Season Artwork Downloaders Saved"
            case .episode: "Episode Artwork Downloaders Saved"
            }
        }
        return switch scope {
        case .movie: LocalizedStringResource("Movie Metadata Downloaders Saved")
        case .series: LocalizedStringResource("Series Metadata Downloaders Saved")
        case .season: LocalizedStringResource("Season Metadata Downloaders Saved")
        case .episode: LocalizedStringResource("Episode Metadata Downloaders Saved")
        }
    }

    private var inheritedTitle: LocalizedStringResource {
        switch kind {
        case .metadata: LocalizedStringResource("This library uses the server’s default metadata downloaders.")
        case .artwork: LocalizedStringResource("This library uses the server’s default artwork downloaders.")
        }
    }

    var body: some View {
        Form {
            if !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label(issue.title(for: scope, kind: kind), systemImage: issue == .permission ? "lock" : "exclamationmark.triangle")
                        if issue != .permission {
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                }
                if availableScopes.count > 1, issue != .permission {
                    Picker("Content Type", selection: Binding(get: { scope }, set: chooseScope)) {
                        ForEach(availableScopes, id: \.self) { option in
                            Text(scopeLabel(option)).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("\(kind.accessibilityIdentifier).scope")
                    .disabled(!canChooseScope)
                }
                if saved && !hasEdits {
                    Label(savedTitle, systemImage: "checkmark.circle")
                }
                if let original, issue != .permission {
                    if !original.canEdit, issue == nil {
                        Section {
                            Text(inheritedTitle).foregroundStyle(.secondary)
                            Button("Reload Settings") { revision += 1 }
                        }
                    }
                    Section {
                        ForEach(providers) { provider in
                            providerRow(provider, in: original)
                        }
                    }
                    .disabled(!original.canEdit || saving != nil || issue != nil)

                    if kind == .artwork && (scope == .movie || scope == .series
                        || (original.offersBackdrop && client.supportsImageOptionsScope(scope, for: original.library))) {
                        NavigationLink {
                            AdministrationLibraryBackdropSettingsView(client: client, library: original.library, scope: scope,
                                                                       isCurrent: { [isCurrent] in isCurrent() }, updated: updated)
                        } label: {
                            Label("Backdrop Settings", systemImage: "photo.on.rectangle.angled")
                        }
                        .disabled(hasEdits || saving != nil || issue != nil)
                        .accessibilityIdentifier("admin.library.backdrops")
                    }
                    if kind == .artwork && (scope == .movie || scope == .series
                        || (original.offersImageTypes && client.supportsImageOptionsScope(scope, for: original.library))) {
                        NavigationLink {
                            AdministrationLibraryImageTypesView(client: client, library: original.library, scope: scope,
                                                                 isCurrent: { [isCurrent] in isCurrent() }, updated: updated)
                        } label: {
                            Label("Image Types", systemImage: "photo.stack")
                        }
                        .disabled(hasEdits || saving != nil || issue != nil)
                        .accessibilityIdentifier("admin.library.imageTypes")
                    }

                    if hasEdits {
                        Button("Discard Changes", role: .destructive) { present(original) }
                            .accessibilityIdentifier("\(kind.accessibilityIdentifier).discard")
                            .disabled(saving != nil || issue != nil)
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        .navigationTitle(Text(title))
        .toolbar {
            if original != nil, isCurrent(), issue != .permission {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("\(kind.accessibilityIdentifier).save")
                        .disabled(original?.canEdit != true || saving != nil || issue != nil || !hasEdits)
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    private func scopeLabel(_ scope: AdministrationLibraryDownloaderScope) -> LocalizedStringResource {
        switch scope {
        case .movie: "Movie"
        case .series: LocalizedStringResource("Series")
        case .season: LocalizedStringResource("Season")
        case .episode: LocalizedStringResource("Episode")
        }
    }

    private func chooseScope(_ scope: AdministrationLibraryDownloaderScope) {
        guard isCurrent(), canChooseScope, availableScopes.contains(scope), scope != self.scope else { return }
        chosenScope = scope
        original = nil
        saved = false
        revision += 1
    }

    private func providerRow(_ provider: AdministrationLibraryDownloader, in settings: AdministrationLibraryDownloaderSettings) -> some View {
        let identifier = "\(kind.accessibilityIdentifier).\(provider.name)"
        return HStack {
            Toggle(provider.name, isOn: Binding(
                get: { selection[provider.id] ?? settings.isEnabled(provider.id) },
                set: { selection[provider.id] = $0 }
            ))
            .accessibilityIdentifier(identifier)

            if settings.canReorder {
                Button("Move Up", systemImage: "arrow.up") { move(provider.id, by: -1) }
                    .disabled(providers.first?.id == provider.id)
                    .accessibilityHint(Text(verbatim: provider.name))
                    .accessibilityIdentifier("\(identifier).moveUp")
                Button("Move Down", systemImage: "arrow.down") { move(provider.id, by: 1) }
                    .disabled(providers.last?.id == provider.id)
                    .accessibilityHint(Text(verbatim: provider.name))
                    .accessibilityIdentifier("\(identifier).moveDown")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private func move(_ id: Data, by offset: Int) {
        guard let index = providers.firstIndex(where: { $0.id == id }),
              providers.indices.contains(index + offset) else { return }
        providers.swapAt(index, index + offset)
        saved = false
    }

    private func present(_ settings: AdministrationLibraryDownloaderSettings) {
        original = settings
        chosenScope = settings.scope
        availableScopes = settings.availableScopes
        providers = settings.providers
        selection = [:]
        saved = false
    }

    private func load() async {
        guard isCurrent() else { return }
        issue = nil
        original = nil
        saved = false
        do {
            let loaded = try await client.libraryDownloaders(for: library, kind: kind, scope: chosenScope, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            present(loaded)
            updated(loaded.library)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error)
        }
    }

    private func save() {
        let changes = edits
        let priority = requestedOrder
        guard let original, original.kind == kind, original.scope == scope, isCurrent(), saving == nil, issue == nil,
              !changes.isEmpty || priority != nil else { return }
        saved = false
        saving = Task {
            defer { saving = nil }
            do {
                let confirmed = try await client.saveLibraryDownloaders(changes, order: priority, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(confirmed)
                updated(confirmed.library)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = Issue(error)
            }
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
