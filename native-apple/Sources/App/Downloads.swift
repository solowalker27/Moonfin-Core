#if os(iOS)
import Foundation
import SwiftUI

struct DownloadedMedia: Codable, Identifiable {
    let id: String
    let title: String
    let fileName: String
    var accountID: String? = nil
    var itemID: String? = nil
    var positionTicks: Int64? = nil
    var runtimeTicks: Int64? = nil
    var mediaType: String? = nil

    var resumeTicks: Int64 {
        let position = max(0, positionTicks ?? 0)
        if let runtimeTicks, runtimeTicks > 0, Double(position) / Double(runtimeTicks) >= 0.95 { return 0 }
        return position
    }

    static func available(_ records: [Self], in folder: URL) -> [Self] {
        records.filter { record in
            guard record.fileName == URL(fileURLWithPath: record.fileName).lastPathComponent else { return false }
            let url = folder.appendingPathComponent(record.fileName)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true && (values?.fileSize ?? 0) > 0
        }
    }
}

@MainActor @Observable
final class DownloadLibrary {
    private(set) var items: [DownloadedMedia] = []
    private(set) var transfers: [String: String] = [:]
    var error: String?
    let folder: URL

    private var tasks: [String: Task<Void, Never>] = [:]
    private var index: URL { folder.appendingPathComponent("index.json") }

    init(demo: Bool) {
        let fileManager = FileManager.default
        let parent = demo
            ? fileManager.temporaryDirectory
            : fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = parent.appendingPathComponent(demo ? "MoonfinDemo-\(UUID())" : "MoonfinDownloads", isDirectory: true)
        folder = directory
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            var excluded = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try excluded.setResourceValues(values)
            if fileManager.fileExists(atPath: index.path) {
                let records = try JSONDecoder().decode([DownloadedMedia].self, from: Data(contentsOf: index))
                items = DownloadedMedia.available(records, in: folder)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func items(for accountID: String) -> [DownloadedMedia] {
        items.filter { $0.accountID == accountID }
    }

    func file(for item: DownloadedMedia) -> URL {
        folder.appendingPathComponent(item.fileName)
    }

    func download(
        itemID: String, title: String, accountID: String, request: URLRequest,
        runtimeTicks: Int64?, mediaType: String
    ) {
        let id = "\(accountID)|\(itemID)"
        guard tasks[id] == nil, !items.contains(where: { $0.id == id }) else { return }
        transfers[id] = title
        tasks[id] = Task {
            defer {
                transfers[id] = nil
                tasks[id] = nil
            }
            do {
                let source: URL
                let suggestedName: String?
                let isLocal = request.url?.isFileURL == true
                if isLocal, let url = request.url {
                    source = url
                    suggestedName = url.lastPathComponent
                } else {
                    let (temporary, response) = try await MediaServer.download(request)
                    source = temporary
                    guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                        throw URLError(.badServerResponse)
                    }
                    suggestedName = response.suggestedFilename
                }
                try Task.checkCancellation()
                let suffix = suggestedName.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
                let fileName = suffix.isEmpty ? UUID().uuidString : UUID().uuidString + "." + suffix
                let item = DownloadedMedia(
                    id: id, title: title, fileName: fileName, accountID: accountID, itemID: itemID,
                    runtimeTicks: runtimeTicks, mediaType: mediaType
                )
                let destination = file(for: item)
                if isLocal {
                    try FileManager.default.copyItem(at: source, to: destination)
                } else {
                    try FileManager.default.moveItem(at: source, to: destination)
                }
                do {
                    guard !DownloadedMedia.available([item], in: folder).isEmpty else {
                        throw URLError(.cannotDecodeContentData)
                    }
                    try setItems(items + [item])
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    throw error
                }
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func savePosition(_ ticks: Int64, for item: DownloadedMedia) {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              items[index].positionTicks != ticks else { return }
        var updated = items
        updated[index].positionTicks = ticks
        do {
            try setItems(updated)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
    }

    func remove(_ item: DownloadedMedia) {
        do {
            try FileManager.default.removeItem(at: file(for: item))
            try setItems(items.filter { $0.id != item.id })
        } catch {
            items = DownloadedMedia.available(items, in: folder)
            self.error = error.localizedDescription
        }
    }

    private func setItems(_ records: [DownloadedMedia]) throws {
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
        items = records
    }
}

struct DownloadsView: View {
    let library: DownloadLibrary
    let accountID: String
    let play: (DownloadedMedia) -> Void

    private var transfers: [String] {
        library.transfers.keys.filter { $0.hasPrefix(accountID + "|") }.sorted()
    }

    var body: some View {
        List {
            if !transfers.isEmpty {
                Section("In Progress") {
                    ForEach(transfers, id: \.self) { id in
                        HStack {
                            ProgressView()
                            Text(library.transfers[id, default: "Downloading"])
                            Spacer()
                            Button("Cancel", systemImage: "xmark.circle") { library.cancel(id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            ForEach(library.items(for: accountID)) { item in
                Button { play(item) } label: {
                    Label(item.title, systemImage: "play.circle")
                }
                .accessibilityIdentifier("downloads.item.\(item.itemID ?? item.id)")
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        library.remove(item)
                    }
                }
            }
        }
        .overlay {
            if transfers.isEmpty && library.items(for: accountID).isEmpty {
                ContentUnavailableView(
                    "No Downloads", systemImage: "arrow.down.circle",
                    description: Text("Download a title to watch without an internet connection.")
                )
                .accessibilityIdentifier("downloads.empty")
            }
        }
        .navigationTitle("Downloads")
    }
}
#endif
