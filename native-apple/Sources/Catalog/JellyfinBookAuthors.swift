#if os(tvOS)
import SwiftUI

struct JellyfinBookAuthors {
    enum ID: Hashable {
        case person(String)
        case artist(String)
        case name(String)

        var key: String {
            switch self {
            case .person(let id): "person." + id
            case .artist(let id): "artist." + id
            case .name(let name): "name." + name
            }
        }
    }

    struct Route: Hashable {
        let scope: JellyfinBookSeries.Scope
    }

    struct Group: Identifiable {
        let id: ID
        let name: String
        var titles: [MediaItem]
    }

    struct TitleCredits: Decodable {
        fileprivate struct Credit: Decodable {
            let id: String?
            let name: String
            let type: String?
            let role: String?

            enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", type = "Type", role = "Role" }

            var isAuthor: Bool {
                type?.caseInsensitiveCompare("Author") == .orderedSame || role?.caseInsensitiveCompare("Author") == .orderedSame
            }
        }

        let id: String
        private let people: [Credit]?
        private let artistItems: [Credit]?
        private let albumArtists: [Credit]?
        private let artists: [String]?
        private let albumArtist: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id", people = "People", artistItems = "ArtistItems", albumArtists = "AlbumArtists"
            case artists = "Artists", albumArtist = "AlbumArtist"
        }

        fileprivate var authors: [(ID, String)] {
            let peopleAuthors = (people ?? []).filter(\.isAuthor)
            let namesWithExplicitRole = Set((people ?? []).map { Self.normalizedName($0.name) })
            // Jellyfin can mirror an Author person with a different MusicArtist ID on the same audiobook.
            let fallbackArtists = ((artistItems ?? []) + (albumArtists ?? [])).filter {
                !namesWithExplicitRole.contains(Self.normalizedName($0.name))
            }
            var authors: [(ID, String)] = []
            var ids: Set<ID> = []
            func add(_ name: String, id: ID) {
                let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !display.isEmpty, ids.insert(id).inserted else { return }
                authors.append((id, display))
            }
            for person in peopleAuthors {
                let identity = person.id.flatMap(Self.normalizedID).map(ID.person)
                add(person.name, id: identity ?? .name(Self.normalizedName(person.name)))
            }
            for artist in fallbackArtists {
                let identity = artist.id.flatMap(Self.normalizedID).map(ID.artist)
                add(artist.name, id: identity ?? .name(Self.normalizedName(artist.name)))
            }
            let namesWithCredit = Set(authors.map { Self.normalizedName($0.1) }).union(namesWithExplicitRole)
            for artist in (artists ?? []) + [albumArtist].compactMap({ $0 }) {
                let normalized = Self.normalizedName(artist)
                if !namesWithCredit.contains(normalized) { add(artist, id: .name(normalized)) }
            }
            return authors
        }

        private static func normalizedName(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        private static func normalizedID(_ value: String) -> String? {
            let id = normalizedName(value)
            return id.isEmpty ? nil : id
        }
    }

    struct Page: Decodable {
        let media: MediaPage
        let credits: [String: TitleCredits]

        private enum CodingKeys: String, CodingKey { case items = "Items" }

        init(from decoder: Decoder) throws {
            media = try MediaPage(from: decoder)
            let records = try decoder.container(keyedBy: CodingKeys.self).decode([TitleCredits].self, forKey: .items)
            credits = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    static func groups(titles: [MediaItem], credits: [String: TitleCredits]) -> [Group] {
        var groups: [ID: Group] = [:]
        for title in titles {
            for (id, name) in credits[title.id]?.authors ?? [] {
                groups[id, default: Group(id: id, name: name, titles: [])].titles.append(title)
            }
        }
        return groups.values.sorted { left, right in
            let order = left.name.localizedStandardCompare(right.name)
            return order == .orderedSame ? left.id.key < right.id.key : order == .orderedAscending
        }
    }

    static func snapshot(in scope: JellyfinBookSeries.Scope, whileCurrent isCurrent: @MainActor () -> Bool) async throws -> [Group] {
        var credits: [String: TitleCredits] = [:]
        let titles = try await JellyfinBookSeries.books(in: scope, fields: "People,Artists,AlbumArtist,ParentId",
                                                        whileCurrent: isCurrent) { data in
            let page = try JSONDecoder().decode(Page.self, from: data)
            credits.merge(page.credits, uniquingKeysWith: { first, _ in first })
            return page.media
        }
        return groups(titles: titles, credits: credits)
    }
}

struct JellyfinBookAuthorsView: View {
    typealias Group = JellyfinBookAuthors.Group
    typealias AuthorID = JellyfinBookAuthors.ID

    let scope: JellyfinBookSeries.Scope
    let isCurrent: @MainActor () -> Bool
    let open: (MediaItem) -> Void

    private struct TitleFocus: Hashable {
        let author: AuthorID
        let item: String
    }

    private enum Focus: Hashable {
        case author(AuthorID)
        case title(TitleFocus)
    }

    @FocusState private var focus: Focus?
    @State private var selected: AuthorID?
    @State private var returningTitle: TitleFocus?
    @State private var groups: [Group]?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        SwiftUI.Group {
            if !isCurrent() || failed {
                VStack(spacing: 28) {
                    ContentUnavailableView("Book Authors Unavailable", systemImage: "person.2")
                    if isCurrent() {
                        Button("Try Again") {
                            failed = false
                            retry += 1
                        }
                    }
                }
            } else if let groups {
                if groups.isEmpty {
                    ContentUnavailableView("No Authors", systemImage: "person.2")
                } else {
                    HStack(alignment: .top, spacing: 60) {
                        authorRail(groups)
                        if let group = groups.first(where: { $0.id == selected }) {
                            titleRail(group)
                        }
                    }
                    .padding(.horizontal, CatalogLayout.inset)
                    .defaultFocus($focus, selected.map { .author($0) })
                }
            } else {
                ProgressView("Loading Book Authors")
            }
        }
        .navigationTitle("Authors")
        .task(id: retry) { await load() }
        .onChange(of: focus) { _, focused in
            if case .author(let id) = focused, isCurrent() { selected = id }
        }
    }

    private func authorRail(_ groups: [Group]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(groups) { group in
                    Button {
                        guard isCurrent(), let first = group.titles.first else { return }
                        selected = group.id
                        Task { @MainActor in
                            await Task.yield()
                            guard isCurrent(), selected == group.id, focus == .author(group.id) else { return }
                            focus = .title(TitleFocus(author: group.id, item: first.id))
                        }
                    } label: {
                        Label(group.name, systemImage: "person")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityAddTraits(selected == group.id ? .isSelected : [])
                    .accessibilityIdentifier("books.authors.credit." + group.id.key)
                    .focused($focus, equals: .author(group.id))
                }
            }
            .padding(.vertical, 20)
        }
        .frame(width: 420)
        .focusSection()
    }

    private func titleRail(_ group: Group) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text(group.name)
                        .font(.title2)
                    ForEach(group.titles) { item in
                        let exact = TitleFocus(author: group.id, item: item.id)
                        Button {
                            guard isCurrent(), selected == group.id else { return }
                            returningTitle = exact
                            open(item)
                        } label: {
                            Label(item.name, systemImage: item.isAudiobook ? "headphones" : "book")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("books.authors.item." + item.id)
                        .id(item.id)
                        .focused($focus, equals: .title(exact))
                    }
                }
                .padding(.vertical, 20)
            }
            .focusSection()
            .task { await restoreTitle(group, using: proxy) }
        }
    }

    private func restoreTitle(_ group: Group, using proxy: ScrollViewProxy) async {
        guard let returningTitle, isCurrent(), selected == group.id, returningTitle.author == group.id,
              group.titles.contains(where: { $0.id == returningTitle.item }) else { return }
        await Task.yield()
        guard !Task.isCancelled, isCurrent(), selected == returningTitle.author else { return }
        proxy.scrollTo(returningTitle.item)
        await Task.yield()
        guard !Task.isCancelled, isCurrent(), selected == returningTitle.author else { return }
        self.returningTitle = nil
        focus = .title(returningTitle)
    }

    private func load() async {
        guard groups == nil, isCurrent() else { return }
        do {
            let loaded = try await JellyfinBookAuthors.snapshot(in: scope, whileCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            groups = loaded
            selected = loaded.first?.id
        } catch where !Task.isCancelled && isCurrent() {
            failed = true
        } catch {}
    }
}
#endif
