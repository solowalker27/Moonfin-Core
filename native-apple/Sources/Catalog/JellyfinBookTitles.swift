#if os(iOS)
import SwiftUI

struct JellyfinBookTitles {
    struct Route: Hashable {
        let scope: JellyfinBookSeries.Scope
    }

    enum Format: String, CaseIterable, Identifiable {
        case all, books, audiobooks, comics

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .all: "All"
            case .books: "Books"
            case .audiobooks: "Audiobooks"
            case .comics: "Comics"
            }
        }
    }

    struct Page: Decodable {
        let media: MediaPage
        let formatByID: [String: Format]

        private enum CodingKeys: String, CodingKey { case items = "Items" }

        init(from decoder: Decoder) throws {
            media = try MediaPage(from: decoder)
            let records = try decoder.container(keyedBy: CodingKeys.self).decode([FormatMetadata].self, forKey: .items)
            formatByID = Dictionary(records.map { ($0.id, $0.format) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private struct FormatMetadata: Decodable {
        private static let archiveSuffixes: Set<String> = ["cbz", "cbr", "cb7", "cbt"]

        struct Source: Decodable {
            let container: String?
            let path: String?
            let name: String?

            enum CodingKeys: String, CodingKey { case container = "Container", path = "Path", name = "Name" }
        }

        let id: String
        let type: String
        let name: String
        let container: String?
        let path: String?
        let fileName: String?
        let filePath: String?
        let mediaSources: [Source]?

        enum CodingKeys: String, CodingKey {
            case id = "Id", type = "Type", name = "Name", container = "Container", path = "Path"
            case fileName = "FileName", filePath = "FilePath", mediaSources = "MediaSources"
        }

        var format: Format {
            if type.caseInsensitiveCompare("Comic") == .orderedSame || Self.isArchiveContainer(container) { return .comics }
            if (mediaSources ?? []).contains(where: { Self.isArchiveContainer($0.container) || Self.hasArchiveSuffix($0.path ?? $0.name) }) {
                return .comics
            }
            if [path, fileName, filePath, name].contains(where: Self.hasArchiveSuffix) { return .comics }
            return ["AudioBook", "Audio"].contains(type) ? .audiobooks : .books
        }

        private static func isArchiveContainer(_ value: String?) -> Bool {
            value.map { archiveSuffixes.contains($0.lowercased()) } ?? false
        }

        private static func hasArchiveSuffix(_ value: String?) -> Bool {
            guard let name = value?.split(separator: "?", maxSplits: 1).first else { return false }
            let path = String(name).replacingOccurrences(of: "\\", with: "/")
            return archiveSuffixes.contains((path as NSString).pathExtension.lowercased())
        }
    }

    struct Snapshot {
        let titles: [MediaItem]
        let formats: [String: Format]

        var choices: [Format] {
            let available = Set(titles.compactMap { formats[$0.id] })
            return available.count > 1 ? [.all] + Format.allCases.dropFirst().filter(available.contains) : [.all]
        }

        func titles(for format: Format) -> [MediaItem] {
            format == .all ? titles : titles.filter { formats[$0.id] == format }
        }
    }

    static func snapshot(in scope: JellyfinBookSeries.Scope, whileCurrent isCurrent: @MainActor () -> Bool) async throws -> Snapshot {
        var formats: [String: Format] = [:]
        let titles = try await JellyfinBookSeries.books(in: scope, fields: "Path,MediaSources", whileCurrent: isCurrent) { data in
            let page = try JSONDecoder().decode(Page.self, from: data)
            formats.merge(page.formatByID, uniquingKeysWith: { first, _ in first })
            return page.media
        }
        return Snapshot(titles: titles, formats: formats)
    }
}

struct JellyfinBookTitlesView: View {
    let scope: JellyfinBookSeries.Scope
    let isCurrent: @MainActor () -> Bool
    let open: (MediaItem) -> Void
    @State private var snapshot: JellyfinBookTitles.Snapshot?
    @State private var selection: JellyfinBookTitles.Format = .all
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        List {
            if !isCurrent() || failed {
                ContentUnavailableView("Book Titles Unavailable", systemImage: "books.vertical")
                if isCurrent() {
                    Button("Try Again") {
                        failed = false
                        retry += 1
                    }
                }
            } else if let snapshot {
                if snapshot.choices.count > 1 {
                    Picker("Format", selection: $selection) {
                        ForEach(snapshot.choices) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("books.titles.format")
                }
                let titles = snapshot.titles(for: selection)
                if titles.isEmpty {
                    ContentUnavailableView("No Titles", systemImage: "books.vertical")
                }
                ForEach(titles) { book in
                    Button {
                        guard isCurrent() else { return }
                        open(book)
                    } label: {
                        Label(book.name, systemImage: snapshot.formats[book.id] == .audiobooks ? "headphones" : "book")
                    }
                    .accessibilityIdentifier("books.titles.item.\(book.id)")
                }
            } else {
                ProgressView("Loading Titles")
            }
        }
        .navigationTitle("Titles")
        .task(id: retry) { await load() }
    }

    private func load() async {
        guard snapshot == nil, isCurrent() else { return }
        do {
            let result = try await JellyfinBookTitles.snapshot(in: scope, whileCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            snapshot = result
        } catch where !Task.isCancelled && isCurrent() {
            failed = true
        } catch {}
    }
}
#endif
