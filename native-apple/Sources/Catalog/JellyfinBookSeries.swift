#if os(iOS) || os(tvOS)
import SwiftUI

struct JellyfinBookSeries {
    struct Scope: Hashable {
        let viewer: ServerSession
        let revision: UUID
        let libraryID: String

        func hash(into hasher: inout Hasher) {
            hasher.combine(viewer.accountID)
            hasher.combine(revision)
            hasher.combine(libraryID)
        }
    }

    struct Preferences {
        static let storageKey = "jellyfinBookSeriesFolderPreferences"
        private var values: [String: Bool]

        init(data: Data = Data()) {
            values = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
        }

        var data: Data { (try? JSONEncoder().encode(values)) ?? Data() }

        func usesFolders(accountID: String) -> Bool { values[accountID] == true }

        mutating func setUsesFolders(_ enabled: Bool, accountID: String) {
            values[accountID] = enabled ? true : nil
        }
    }

    struct Group: Identifiable {
        enum ID: Hashable {
            case folder(String)
            case metadata(String)
        }

        let id: ID
        let name: String
        let books: [MediaItem]
    }

    struct Pages {
        let kinds: Set<String>
        private(set) var items: [MediaItem] = []
        private var expectedTotal: Int?
        private var ids: Set<String> = []

        init(kinds: Set<String>) { self.kinds = kinds }

        var offset: Int { items.count }
        var isComplete: Bool { expectedTotal == offset }

        mutating func append(_ page: MediaPage) throws {
            guard let total = page.total, expectedTotal == nil || expectedTotal == total,
                  total >= offset, page.items.count <= min(MediaServer.pageSize, total - offset),
                  !page.items.isEmpty || offset == total,
                  page.items.allSatisfy({ !$0.id.isEmpty && kinds.contains($0.type) }) else {
                throw MediaServerError.invalidResponse
            }
            let pageIDs = Set(page.items.map(\.id))
            guard pageIDs.count == page.items.count, ids.isDisjoint(with: pageIDs) else {
                throw MediaServerError.invalidResponse
            }
            expectedTotal = total
            ids.formUnion(pageIDs)
            items.append(contentsOf: page.items)
        }
    }

    private static let bookKinds = ["Book", "AudioBook"]

    static func groups(books: [MediaItem], folders: [MediaItem]?) -> [Group] {
        let eligible = books.filter { bookKinds.contains($0.type) && !$0.id.isEmpty }
        let foldersByID = Dictionary((folders ?? []).filter { $0.type == "Folder" && !$0.id.isEmpty }
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nestedFolders = foldersByID.filter { id, folder in
            guard let parentID = folder.parentID, parentID != id else { return false }
            return foldersByID[parentID] != nil
        }
        let booksByFolder = Dictionary(grouping: eligible) { $0.parentID ?? "" }
        let folderGroups = nestedFolders.compactMap { id, folder -> Group? in
            guard let members = booksByFolder[id], members.count >= 2 else { return nil }
            return Group(id: .folder(id), name: folder.name, books: members.sorted(by: readingOrder))
        }
        let groupedByFolder = Set(folderGroups.flatMap { $0.books.map(\.id) })
        let booksBySeries = Dictionary(grouping: eligible) { book in
            book.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let namedGroups = booksBySeries.compactMap { name, members -> Group? in
            guard !name.isEmpty, members.count >= 2, members.contains(where: { !groupedByFolder.contains($0.id) }) else { return nil }
            return Group(id: .metadata(name), name: name, books: members.sorted(by: readingOrder))
        }
        return (folderGroups + namedGroups).sorted { first, second in
            let nameOrder = first.name.localizedStandardCompare(second.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            switch (first.id, second.id) {
            case (.folder(let left), .folder(let right)), (.metadata(let left), .metadata(let right)):
                return left < right
            case (.folder, .metadata): return true
            case (.metadata, .folder): return false
            }
        }
    }

    private static func readingOrder(_ first: MediaItem, _ second: MediaItem) -> Bool {
        switch (first.indexNumber, second.indexNumber) {
        case (.some(let left), .some(let right)) where left != right: return left < right
        case (.some, .none): return true
        case (.none, .some): return false
        default:
            let title = first.name.localizedStandardCompare(second.name)
            return title == .orderedSame ? first.id < second.id : title == .orderedAscending
        }
    }

    static func books(in scope: Scope, fields: String = "SeriesName,ParentId", favoritesOnly: Bool = false,
                      whileCurrent isCurrent: @MainActor () -> Bool,
                      decodePage: (Data) throws -> MediaPage = { try JSONDecoder().decode(MediaPage.self, from: $0) }) async throws -> [MediaItem] {
        try await items(in: scope, kinds: bookKinds, fields: fields, favoritesOnly: favoritesOnly,
                        whileCurrent: isCurrent, decodePage: decodePage)
    }

    static func folders(in scope: Scope, whileCurrent isCurrent: @MainActor () -> Bool) async throws -> [MediaItem] {
        try await items(in: scope, kinds: ["Folder"], fields: "ParentId", whileCurrent: isCurrent)
    }

    private static func items(in scope: Scope, kinds: [String], fields: String, favoritesOnly: Bool = false,
                              whileCurrent isCurrent: @MainActor () -> Bool,
                              decodePage: (Data) throws -> MediaPage = { try JSONDecoder().decode(MediaPage.self, from: $0) }) async throws -> [MediaItem] {
        let viewer = scope.viewer
        guard viewer.kind == .jellyfin, !viewer.token.isEmpty, !scope.libraryID.isEmpty else { throw MediaServerError.invalidURL }
        let server = MediaServer(session: viewer)
        var query = [
            URLQueryItem(name: "ParentId", value: scope.libraryID),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: kinds.joined(separator: ",")),
            URLQueryItem(name: "Fields", value: fields),
            URLQueryItem(name: "EnableImageTypes", value: "Primary"),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "Limit", value: String(MediaServer.pageSize)),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
        ]
        if favoritesOnly {
            query += [URLQueryItem(name: "IsFavorite", value: "true"), URLQueryItem(name: "EnableUserData", value: "true")]
        }
        var pages = Pages(kinds: Set(kinds))
        repeat {
            try Task.checkCancellation()
            guard await isCurrent() else { throw CancellationError() }
            let request = try server.request(path: ["Users", viewer.userID, "Items"], query: query + [
                URLQueryItem(name: "StartIndex", value: String(pages.offset)),
            ])
            let response = try await server.send(request)
            try Task.checkCancellation()
            guard await isCurrent() else { throw CancellationError() }
            let page = try decodePage(response)
            guard !favoritesOnly || page.items.allSatisfy({ $0.userData?.isFavorite == true }) else {
                throw MediaServerError.invalidResponse
            }
            try pages.append(page)
        } while !pages.isComplete
        return pages.items
    }
}

struct JellyfinBookSeriesView: View {
    let scope: JellyfinBookSeries.Scope
    let isCurrent: @MainActor () -> Bool
    let open: (MediaItem) -> Void
    #if os(tvOS)
    let catalog: CatalogModel
    @Environment(\.locale) private var locale
    private struct Issue: Hashable {
        let group: JellyfinBookSeries.Group.ID
        let id: String
    }

    private enum Focus: Hashable {
        case grouping
        case issue(Issue)
    }

    @FocusState private var focus: Focus?
    @State private var returnIssue: (issue: Issue, query: Query)?
    #endif
    @AppStorage(JellyfinBookSeries.Preferences.storageKey) private var preferencesData = Data()
    @State private var projection: Projection?
    @State private var retry = 0

    private struct Query: Equatable {
        let usesFolders: Bool
        let retry: Int
    }

    private struct Projection {
        let query: Query
        let groups: [JellyfinBookSeries.Group]?
        let foldersUnavailable: Bool
    }

    private var query: Query {
        Query(usesFolders: JellyfinBookSeries.Preferences(data: preferencesData).usesFolders(accountID: scope.viewer.accountID),
              retry: retry)
    }

    var body: some View {
        #if os(tvOS)
        televisionSeries
            .navigationTitle("Series")
            .task(id: query) { [request = query] in await load(request) }
        #else
        List {
            if !isCurrent() {
                ContentUnavailableView("Book Series Unavailable", systemImage: "books.vertical")
            } else if let projection, projection.query == query {
                if projection.foldersUnavailable {
                    Section {
                        Text("Book Folders Unavailable").foregroundStyle(.secondary)
                        Button("Try Again") { retry += 1 }
                    }
                }
                if let groups = projection.groups {
                    if groups.isEmpty {
                        ContentUnavailableView("No Book Series", systemImage: "books.vertical")
                    }
                    ForEach(groups) { group in
                        Section(group.name) {
                            ForEach(group.books) { book in
                                Button {
                                    guard isCurrent(), projection.query == query else { return }
                                    open(book)
                                } label: {
                                    Label(book.name, systemImage: "book")
                                }
                                .accessibilityIdentifier("books.series.member.\(book.id)")
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("Book Series Unavailable", systemImage: "books.vertical")
                    Button("Try Again") { retry += 1 }
                }
            } else {
                ProgressView("Loading Book Series")
            }
        }
        .navigationTitle("Series")
        .task(id: query) { [request = query] in await load(request) }
        #endif
    }

    #if os(tvOS)
    private var televisionSeries: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if !isCurrent() {
                        ContentUnavailableView("Book Series Unavailable", systemImage: "books.vertical")
                    } else if let projection, projection.query == query {
                        if projection.foldersUnavailable {
                            VStack(alignment: .leading) {
                                Text("Book Folders Unavailable").foregroundStyle(.secondary)
                                Button("Try Again") { retry += 1 }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                        }
                        if let groups = projection.groups {
                            if groups.isEmpty {
                                ContentUnavailableView("No Book Series", systemImage: "books.vertical")
                            }
                            ForEach(groups) { group in
                                shelf(group).id(group.id)
                            }
                        } else {
                            ContentUnavailableView("Book Series Unavailable", systemImage: "books.vertical")
                            Button("Try Again") { retry += 1 }
                        }
                    } else {
                        ProgressView("Loading Book Series")
                    }
                }
                .padding(.horizontal, CatalogLayout.inset)
                .padding(.bottom, CatalogLayout.inset)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if isCurrent() {
                    Menu {
                        Toggle("Treat Book Folders as Series", isOn: usesFolderGrouping)
                    } label: {
                        Label("Group By", systemImage: "rectangle.3.group")
                    }
                    .accessibilityIdentifier("books.series.grouping")
                    .focused($focus, equals: .grouping)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CatalogLayout.inset)
                    .padding(.vertical, 8)
                    .focusSection()
                }
            }
            .task { await restoreIssue(using: proxy) }
        }
    }

    private var usesFolderGrouping: Binding<Bool> {
        Binding(get: { query.usesFolders }, set: { enabled in
            guard isCurrent() else { return }
            var choices = JellyfinBookSeries.Preferences(data: preferencesData)
            choices.setUsesFolders(enabled, accountID: scope.viewer.accountID)
            preferencesData = choices.data
        })
    }

    private func shelf(_ group: JellyfinBookSeries.Group) -> some View {
        let next = group.books.first { $0.userData?.played != true && ($0.userData?.positionTicks ?? 0) > 0 }
            ?? group.books.first { $0.userData?.played != true }
        return VStack(alignment: .leading, spacing: 8) {
            Text(group.name).font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(Array(group.books.enumerated()), id: \.element.id) { index, book in
                        let issue = Issue(group: group.id, id: book.id)
                        let caption = issueCaption(number: book.indexNumber ?? index + 1,
                                                   completed: book.userData?.played == true, next: book.id == next?.id)
                        MediaTile(catalog: catalog, item: book, boundsArtworkInteraction: true,
                                  accessibilityID: issueIdentifier(issue), subtitle: caption) { _ in
                            guard isCurrent(), projection?.query == query,
                                  projection?.groups?.contains(where: { $0.id == group.id && $0.books.contains(book) }) == true
                            else { return }
                            returnIssue = (issue, query)
                            open(book)
                        }
                        .frame(width: CatalogLayout.posterWidth(nil))
                        .accessibilityValue(Text(caption))
                        .id(issue)
                        .focused($focus, equals: .issue(issue))
                    }
                }
                .padding(.vertical, 14)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func issueCaption(number: Int, completed: Bool, next: Bool) -> String {
        let position = number.formatted(.number.locale(locale))
        if completed { return position + ", " + String(localized: LocalizedStringResource("Completed", locale: locale)) }
        if next { return position + ", " + String(localized: LocalizedStringResource("Up Next", locale: locale)) }
        return position
    }

    private func issueIdentifier(_ issue: Issue) -> String {
        let group: String
        switch issue.group {
        case .folder(let id): group = "folder.\(id)"
        case .metadata(let name): group = "metadata.\(name)"
        }
        return "books.series.\(group).member.\(issue.id)"
    }

    private func restoreIssue(using proxy: ScrollViewProxy) async {
        guard let returning = returnIssue, returning.query == query, isCurrent(),
              projection?.groups?.contains(where: {
                  $0.id == returning.issue.group && $0.books.contains(where: { $0.id == returning.issue.id })
              }) == true else { return }
        await Task.yield()
        guard !Task.isCancelled, isCurrent(), returning.query == query else { return }
        proxy.scrollTo(returning.issue.group, anchor: .center)
        await Task.yield()
        guard !Task.isCancelled, isCurrent(), returning.query == query else { return }
        returnIssue = nil
        focus = .issue(returning.issue)
    }
    #endif

    private func load(_ request: Query) async {
        let activeQuery: @MainActor () -> Bool = { isCurrent() && query == request }
        guard activeQuery() else { return }
        async let books = JellyfinBookSeries.books(in: scope, whileCurrent: activeQuery)
        async let folders = request.usesFolders ? try? JellyfinBookSeries.folders(in: scope, whileCurrent: activeQuery) : nil
        do {
            let snapshot = try await books
            let authorizedFolders = await folders
            guard !Task.isCancelled, isCurrent(), query == request else { return }
            projection = Projection(query: request, groups: JellyfinBookSeries.groups(books: snapshot, folders: authorizedFolders),
                                    foldersUnavailable: request.usesFolders && authorizedFolders == nil)
        } catch where !Task.isCancelled && isCurrent() && query == request {
            projection = Projection(query: request, groups: nil, foldersUnavailable: false)
        } catch {}
    }
}
#endif
