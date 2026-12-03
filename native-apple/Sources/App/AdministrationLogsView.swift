import SwiftUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif

struct AdministrationLogsView: View {
    let client: ServerAdministrationClient
    @State private var files: [AdministrationLogFile] = []
    @State private var newestFirst = true
    @State private var isLoading = true
    @State private var failure: String?
    @State private var loadID = UUID()

    var body: some View {
        let sortedFiles = AdministrationLogFile.sorted(files, newestFirst: newestFirst)
        List {
            if isLoading && files.isEmpty { ProgressView("Loading Logs") }
            if let failure {
                Section {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                }
            }
            if files.isEmpty && !isLoading && failure == nil {
                Text("No server logs.").foregroundStyle(.secondary)
            }
            ForEach(sortedFiles) { file in
                NavigationLink {
                    AdministrationLogViewer(client: client, name: file.name)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(file.name, systemImage: "doc.text")
                        HStack {
                            if newestFirst && file.id == sortedFiles.first?.id {
                                Text("Live").foregroundStyle(.tint)
                            }
                            if let size = file.size { Text(size.formatted(.byteCount(style: .file))) }
                            if let date = file.dateModified { Text(date, format: .dateTime.month().day().hour().minute()) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Server Logs")
        .toolbar {
            ToolbarItem {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Log Order", selection: $newestFirst) {
                        Text("Newest First").tag(true)
                        Text("Oldest First").tag(false)
                    }
                }
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
            }
        }
        .task { await load() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
    }

    private func load() async {
        let id = UUID()
        loadID = id
        isLoading = true
        failure = nil
        do {
            let fetched = try await client.logFiles()
            guard loadID == id, !Task.isCancelled else { return }
            files = fetched
            isLoading = false
        } catch {
            guard loadID == id, !Task.isCancelled else { return }
            failure = error.localizedDescription
            isLoading = false
        }
    }
}

private struct AdministrationLogViewer: View {
    let client: ServerAdministrationClient
    let name: String
    @State private var content: String?
    @State private var lines: [AdministrationLogLine] = []
    @State private var query = ""
    @State private var level: AdministrationLogLevel?
    @State private var watching = false
    @State private var atEnd = false
    @State private var followCount = 0
    @State private var reloadCount = 0
    @State private var failure: String?
    #if os(iOS)
    @State private var export: AdministrationLogDocument?
    @State private var exporting = false
    @State private var exportError: String?
    #endif

    var body: some View {
        Group {
            if let failure, content == nil {
                ContentUnavailableView {
                    Label("Log Unavailable", systemImage: "doc.text")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Retry") { reloadCount += 1 }
                }
            } else if content != nil {
                logLines
            } else {
                ProgressView("Loading Log")
            }
        }
        .navigationTitle(name)
        .searchable(text: $query, prompt: "Find in Log")
        .toolbar {
            ToolbarItem {
                Menu("Log Options", systemImage: "ellipsis.circle") {
                    Picker("Level", selection: $level) {
                        Text("All Lines").tag(Optional<AdministrationLogLevel>.none)
                        ForEach(AdministrationLogLevel.allCases) { level in Text(level.rawValue).tag(Optional(level)) }
                    }
                    Toggle("Watch Log", systemImage: "waveform.path", isOn: $watching)
                    Button("Refresh", systemImage: "arrow.clockwise") { reloadCount += 1 }
                    #if os(iOS)
                    if let content {
                        Button("Copy Log", systemImage: "doc.on.doc") { copyAdministrationText(content) }
                        Button("Save to Files", systemImage: "square.and.arrow.down") {
                            export = AdministrationLogDocument(content: content)
                            exporting = true
                        }
                        ShareLink(item: content) { Label("Share Log", systemImage: "square.and.arrow.up") }
                    }
                    #endif
                }
            }
        }
        .task(id: reloadCount) { await fetch() }
        .task(id: watching) {
            guard watching else { return }
            followCount += 1
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                    try Task.checkCancellation()
                    await fetch(isWatchRead: true)
                } catch {
                    break
                }
            }
        }
        .task(id: LineFilter(contents: content, query: query, level: level)) {
            let source = content ?? ""
            let term = query
            let selection = level
            let result = await Task.detached(priority: .userInitiated) {
                AdministrationLogLine.matching(source, query: term, level: selection)
            }.value
            if !Task.isCancelled { lines = result }
        }
        #if os(iOS)
        .fileExporter(isPresented: $exporting, document: export, contentType: .plainText, defaultFilename: exportName) { result in
            export = nil
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .alert("Couldn’t Save Log", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        #endif
    }

    @ViewBuilder private var logLines: some View {
        if lines.isEmpty, !watching {
            ContentUnavailableView("No Matching Lines", systemImage: "text.magnifyingglass")
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(lines) { line in
                            Text(line.text)
                                .font(.caption.monospaced())
                                .foregroundStyle(color(for: line.level))
                                #if os(iOS)
                                .textSelection(.enabled)
                                #endif
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("end-of-log")
                            .onScrollVisibilityChange { atEnd = $0 }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .onChange(of: followCount) { _, _ in reader.scrollTo("end-of-log", anchor: .bottom) }
                .onChange(of: lines.last?.id) { _, _ in
                    if watching && atEnd { reader.scrollTo("end-of-log", anchor: .bottom) }
                }
            }
        }
    }

    private func fetch(isWatchRead: Bool = false) async {
        if !isWatchRead { failure = nil }
        let currentReload = reloadCount
        do {
            let fetched = try await client.logContents(name: name)
            guard !Task.isCancelled, currentReload == reloadCount else { return }
            if fetched != content { content = fetched }
        } catch {
            guard !Task.isCancelled, !isWatchRead else { return }
            failure = error.localizedDescription
        }
    }

    private func color(for level: AdministrationLogLevel?) -> Color {
        switch level {
        case .error: .red
        case .warning: .orange
        case .debug: .secondary
        default: .primary
        }
    }

    private struct LineFilter: Equatable {
        let contents: String?
        let query: String
        let level: AdministrationLogLevel?
    }

    #if os(iOS)
    private var exportName: String {
        let name = (name as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "log" }
        let fileExtension = (name as NSString).pathExtension.lowercased()
        return ["log", "txt"].contains(fileExtension) ? (name as NSString).deletingPathExtension : name
    }
    #endif
}

#if os(iOS)
private struct AdministrationLogDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let content: String

    init(content: String) { self.content = content }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        content = String(decoding: data, as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(content.utf8))
    }
}

@MainActor func copyAdministrationText(_ text: String, expiration: Date? = nil) {
    var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
    options[.expirationDate] = expiration
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
}
#endif
