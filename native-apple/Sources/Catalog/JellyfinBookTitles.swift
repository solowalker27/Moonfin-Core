#if os(iOS) || os(tvOS)
import SwiftUI

struct JellyfinBookTitles {
    enum Kind: String, Hashable {
        case titles, favorites

        var title: LocalizedStringKey { self == .favorites ? LocalizedStringKey("Favorites") : LocalizedStringKey("Titles") }
        var empty: LocalizedStringKey { self == .favorites ? LocalizedStringKey("No favorites yet") : LocalizedStringKey("No Titles") }
        var unavailable: LocalizedStringKey { self == .favorites ? LocalizedStringKey("Book Favorites Unavailable") : LocalizedStringKey("Book Titles Unavailable") }
        var loading: LocalizedStringKey { self == .favorites ? LocalizedStringKey("Loading Book Favorites") : LocalizedStringKey("Loading Titles") }
    }

    struct Route: Hashable {
        let scope: JellyfinBookSeries.Scope
        var kind: Kind = .titles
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

    static func snapshot(in scope: JellyfinBookSeries.Scope, kind: Kind = .titles,
                         whileCurrent isCurrent: @MainActor () -> Bool) async throws -> Snapshot {
        var formats: [String: Format] = [:]
        let titles = try await JellyfinBookSeries.books(in: scope, fields: "Path,MediaSources", favoritesOnly: kind == .favorites,
                                                       whileCurrent: isCurrent) { data in
            let page = try JSONDecoder().decode(Page.self, from: data)
            formats.merge(page.formatByID, uniquingKeysWith: { first, _ in first })
            return page.media
        }
        return Snapshot(titles: titles, formats: formats)
    }
}

struct JellyfinBookTitlesView: View {
    let scope: JellyfinBookSeries.Scope
    let kind: JellyfinBookTitles.Kind
    let isCurrent: @MainActor () -> Bool
    let open: (MediaItem) -> Void
    @State private var snapshot: JellyfinBookTitles.Snapshot?
    @State private var selection: JellyfinBookTitles.Format = .all
    @State private var failed = false
    @State private var retry = 0
    #if os(tvOS)
    private enum Focus: Hashable {
        case format
        case title(String)
    }
    @FocusState private var focus: Focus?
    @State private var returningTitle: (id: String, format: JellyfinBookTitles.Format)?
    #endif

    var body: some View {
        #if os(tvOS)
        ScrollViewReader { proxy in
            titlesList
                .safeAreaInset(edge: .top, spacing: 0) {
                    if isCurrent(), let snapshot, snapshot.choices.count > 1 {
                        formatPicker(snapshot)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, CatalogLayout.inset)
                            .padding(.vertical, 8)
                            .focusSection()
                    }
                }
                .task { await restoreTitleFocus(using: proxy) }
        }
        #else
        if kind == .favorites {
            titlesList
                .safeAreaInset(edge: .top, spacing: 0) {
                    if isCurrent(), let snapshot, snapshot.choices.count > 1 {
                        formatPicker(snapshot)
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                            .background(.bar)
                    }
                }
        } else {
            titlesList
        }
        #endif
    }

    private var titlesList: some View {
        List {
            if !isCurrent() || failed {
                ContentUnavailableView(kind.unavailable, systemImage: "books.vertical")
                if isCurrent() {
                    Button("Try Again") {
                        failed = false
                        retry += 1
                    }
                }
            } else if let snapshot {
                #if os(iOS)
                if kind == .titles, snapshot.choices.count > 1 {
                    formatPicker(snapshot)
                }
                #endif
                let titles = snapshot.titles(for: selection)
                if titles.isEmpty {
                    ContentUnavailableView(kind.empty, systemImage: "books.vertical")
                }
                ForEach(titles) { book in
                    Button {
                        guard isCurrent() else { return }
                        #if os(tvOS)
                        returningTitle = (book.id, selection)
                        #endif
                        open(book)
                    } label: {
                        Label(book.name, systemImage: snapshot.formats[book.id] == .audiobooks ? "headphones" : "book")
                    }
                    .accessibilityIdentifier("books.\(kind.rawValue).item.\(book.id)")
                    #if os(tvOS)
                    .id(book.id)
                    .focused($focus, equals: .title(book.id))
                    #endif
                }
            } else {
                ProgressView(kind.loading)
            }
        }
        .navigationTitle(kind.title)
        .task(id: retry) { await load() }
    }

    @ViewBuilder private func formatPicker(_ snapshot: JellyfinBookTitles.Snapshot) -> some View {
        #if os(tvOS)
        Menu {
            Picker("Format", selection: $selection) {
                ForEach(snapshot.choices) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Format", systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityValue(Text(selection.title))
        .accessibilityIdentifier("books.\(kind.rawValue).format")
        .focused($focus, equals: .format)
        #else
        Picker("Format", selection: $selection) {
            ForEach(snapshot.choices) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("books.\(kind.rawValue).format")
        #endif
    }

    #if os(tvOS)
    private func restoreTitleFocus(using proxy: ScrollViewProxy) async {
        guard let returningTitle, returningTitle.format == selection, isCurrent(),
              snapshot?.titles(for: selection).contains(where: { $0.id == returningTitle.id }) == true else { return }
        await Task.yield()
        guard !Task.isCancelled, isCurrent(), returningTitle.format == selection else { return }
        proxy.scrollTo(returningTitle.id, anchor: .center)
        await Task.yield()
        guard !Task.isCancelled, isCurrent(), returningTitle.format == selection else { return }
        self.returningTitle = nil
        focus = .title(returningTitle.id)
    }
    #endif

    private func load() async {
        guard snapshot == nil, isCurrent() else { return }
        do {
            let result = try await JellyfinBookTitles.snapshot(in: scope, kind: kind, whileCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            snapshot = result
            #if os(tvOS)
            if result.choices.count > 1 {
                await Task.yield()
                if !Task.isCancelled, isCurrent() { focus = .format }
            }
            #endif
        } catch where !Task.isCancelled && isCurrent() {
            failed = true
        } catch {}
    }
}
#endif
