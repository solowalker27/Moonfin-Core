import SwiftUI

struct LibriVoxDiscoveryLink: View {
    var body: some View {
        NavigationLink(value: LibriVoxRoute.discovery) {
            Label("Discover Audiobooks", systemImage: "headphones")
        }
        .accessibilityIdentifier("catalog.librivox")
    }
}

struct LibriVoxDiscoveryView: View {
    var client = LibriVoxClient()
    @AppStorage("librivox.discovery.genres") private var storedGenres = Data()
    @State private var query = ""
    @State private var shelves: [String: LibriVoxBookPage] = [:]
    @State private var loadingGenres: Set<String> = []
    @State private var genreErrors: [String: String] = [:]
    @State private var searchPage: LibriVoxBookPage?
    @State private var searching = false
    @State private var searchError: String?
    @State private var searchLoadID = UUID()
    @State private var showGenres = false

    var body: some View {
        List {
            if searchTerm.isEmpty {
                browseSections
            } else {
                searchSection
            }
        }
        .navigationTitle("LibriVox")
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Audiobooks")
        #else
        .searchable(text: $query, prompt: "Search Audiobooks")
        #endif
        .toolbar {
            ToolbarItem {
                Button("Choose Genres", systemImage: "line.3.horizontal.decrease") { showGenres = true }
                    .accessibilityIdentifier("librivox.choose-genres")
            }
        }
        .task(id: selectedGenres) {
            for genre in selectedGenres where shelves[genre] == nil && !Task.isCancelled {
                await loadGenre(genre)
            }
        }
        .task(id: searchTerm) {
            searchLoadID = UUID()
            searchPage = nil
            searchError = nil
            searching = !searchTerm.isEmpty
            guard !searchTerm.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                await loadSearch()
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
            }
        }
        #if os(iOS)
        .refreshable {
            if searchTerm.isEmpty {
                for genre in selectedGenres where !Task.isCancelled { await loadGenre(genre) }
            } else {
                await loadSearch()
            }
        }
        #endif
        .sheet(isPresented: $showGenres) {
            LibriVoxGenrePicker(selected: selectedGenres) { genres in
                if let data = try? JSONEncoder().encode(genres) { storedGenres = data }
                showGenres = false
            }
        }
    }

    private var selectedGenres: [String] {
        let genres = (try? JSONDecoder().decode([String].self, from: storedGenres)) ?? []
        let selected = LibriVoxClient.genres.filter(genres.contains)
        return selected.isEmpty ? LibriVoxClient.defaultGenres : selected
    }

    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var discoveredBooks: [LibriVoxBook] {
        LibriVoxBook.unique(selectedGenres.flatMap { shelves[$0]?.books ?? [] })
    }

    @ViewBuilder private var browseSections: some View {
        let authors = LibriVoxAuthorGroup.groups(in: discoveredBooks)
        if !authors.isEmpty {
            Section {
                NavigationLink(value: LibriVoxRoute.authors(authors)) {
                    Label("Browse Authors", systemImage: "person.2")
                }
                .accessibilityIdentifier("librivox.authors")
            }
        }
        ForEach(selectedGenres, id: \.self) { genre in
            Section(genre) {
                if let books = shelves[genre]?.books {
                    ForEach(books.prefix(6)) { book in
                        LibriVoxBookLink(book: book, related: discoveredBooks)
                    }
                    if books.count > 6 || shelves[genre]?.nextOffset != nil {
                        NavigationLink("See All \(genre)", value: LibriVoxRoute.genre(genre, books, shelves[genre]?.nextOffset))
                    }
                    if books.isEmpty { Text("No audiobooks in this genre.").foregroundStyle(.secondary) }
                } else if let failure = genreErrors[genre] {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await loadGenre(genre) } }
                } else {
                    ProgressView("Loading Audiobooks")
                }
            }
        }
    }

    @ViewBuilder private var searchSection: some View {
        Section("Search Results") {
            if let searchPage {
                ForEach(searchPage.books) { book in
                    LibriVoxBookLink(book: book, related: searchPage.books + discoveredBooks)
                }
                if searchPage.books.isEmpty { Text("No audiobooks match your search.").foregroundStyle(.secondary) }
                if searchPage.nextOffset != nil {
                    Button("Load More") { Task { await loadSearch(more: true) } }.disabled(searching)
                }
            }
            if searching {
                ProgressView("Searching LibriVox")
            } else if let searchError {
                Text(searchError).foregroundStyle(.secondary)
                Button("Retry") { Task { await loadSearch(more: searchPage != nil) } }
            }
        }
    }

    private func loadGenre(_ genre: String) async {
        guard loadingGenres.insert(genre).inserted else { return }
        genreErrors[genre] = nil
        defer { loadingGenres.remove(genre) }
        do {
            let page = try await client.books(in: genre)
            if !Task.isCancelled { shelves[genre] = page }
        } catch {
            if !Task.isCancelled { genreErrors[genre] = error.localizedDescription }
        }
    }

    private func loadSearch(more: Bool = false) async {
        let term = searchTerm
        guard !term.isEmpty else { return }
        let offset = more ? searchPage?.nextOffset : 0
        guard let offset else { return }
        let id = UUID()
        searchLoadID = id
        searching = true
        searchError = nil
        defer { if !Task.isCancelled, searchLoadID == id, searchTerm == term { searching = false } }
        do {
            let page = try await client.search(term, offset: offset)
            guard !Task.isCancelled, searchLoadID == id, searchTerm == term else { return }
            let prior = more ? searchPage?.books ?? [] : []
            searchPage = LibriVoxBookPage(books: LibriVoxBook.unique(prior + page.books), nextOffset: page.nextOffset)
        } catch {
            if !Task.isCancelled, searchLoadID == id, searchTerm == term { searchError = error.localizedDescription }
        }
    }
}

enum LibriVoxRoute: Hashable {
    case discovery
    case authors([LibriVoxAuthorGroup])
    case author(LibriVoxAuthor, [LibriVoxBook])
    case book(LibriVoxBook, [LibriVoxBook])
    case genre(String, [LibriVoxBook], Int?)

    private var key: String {
        switch self {
        case .discovery: "discovery"
        case .authors: "authors"
        case .author(let author, _): "author:\(author.id)"
        case .book(let book, _): "book:\(book.id)"
        case .genre(let name, _, _): "genre:\(name)"
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

struct LibriVoxDestinationView: View {
    let route: LibriVoxRoute
    var client = LibriVoxClient()

    var body: some View {
        switch route {
        case .discovery:
            LibriVoxDiscoveryView(client: client)
        case .authors(let groups):
            LibriVoxAuthorIndex(groups: groups)
        case .author(let author, let books):
            LibriVoxBookList(title: author.name, initial: books.filter { $0.authors.contains { $0.id == author.id } }, fetchFirst: true) {
                try await client.books(by: author, offset: $0)
            }
        case .book(let book, let related):
            LibriVoxDetailView(client: client, book: book, related: related)
        case .genre(let name, let books, let offset):
            LibriVoxBookList(title: name, initial: books, nextOffset: offset) { try await client.books(in: name, offset: $0) }
        }
    }
}

private struct LibriVoxGenrePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State var selected: Set<String>
    let apply: ([String]) -> Void

    init(selected: [String], apply: @escaping ([String]) -> Void) {
        _selected = State(initialValue: Set(selected))
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            List(LibriVoxClient.genres, id: \.self) { genre in
                Toggle(genre, isOn: Binding(get: { selected.contains(genre) }, set: { on in
                    if on { selected.insert(genre) } else { selected.remove(genre) }
                }))
            }
            .navigationTitle("Audiobook Genres")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { apply(LibriVoxClient.genres.filter(selected.contains)) }
                        .disabled(selected.isEmpty)
                }
            }
        }
    }
}

private struct LibriVoxAuthorIndex: View {
    let groups: [LibriVoxAuthorGroup]

    var body: some View {
        List(groups) { group in
            LibriVoxAuthorLink(author: group.author, related: group.books)
        }
        .navigationTitle("Authors")
    }
}

struct LibriVoxAuthorLink: View {
    let author: LibriVoxAuthor
    let related: [LibriVoxBook]

    var body: some View {
        NavigationLink(value: LibriVoxRoute.author(author, related)) {
            Label(author.name, systemImage: "person.crop.circle")
        }
        .accessibilityIdentifier("librivox.author.\(author.id)")
    }
}

private struct LibriVoxBookList: View {
    let title: String
    let fetch: (Int) async throws -> LibriVoxBookPage
    @State private var books: [LibriVoxBook]
    @State private var nextOffset: Int?
    @State private var loading = false
    @State private var failure: String?
    @State private var firstLoad: Bool

    init(title: String, initial: [LibriVoxBook], nextOffset: Int? = nil, fetchFirst: Bool = false,
         fetch: @escaping (Int) async throws -> LibriVoxBookPage) {
        self.title = title
        self.fetch = fetch
        _books = State(initialValue: initial)
        _nextOffset = State(initialValue: fetchFirst ? 0 : nextOffset)
        _firstLoad = State(initialValue: fetchFirst)
    }

    var body: some View {
        List {
            ForEach(books) { book in LibriVoxBookLink(book: book, related: books) }
            if loading { ProgressView("Loading Audiobooks") }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("Retry") { Task { await loadNext() } }
            } else if nextOffset != nil && !loading {
                Button("Load More") { Task { await loadNext() } }
            } else if books.isEmpty && !loading {
                Text("No audiobooks.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .task {
            guard firstLoad else { return }
            firstLoad = false
            await loadNext()
        }
    }

    private func loadNext() async {
        guard !loading, let nextOffset else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page = try await fetch(nextOffset)
            guard !Task.isCancelled else { return }
            books = LibriVoxBook.unique(books + page.books)
            self.nextOffset = page.nextOffset
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct LibriVoxBookLink: View {
    let book: LibriVoxBook
    let related: [LibriVoxBook]

    var body: some View {
        NavigationLink(value: LibriVoxRoute.book(book, related)) {
            HStack {
                LibriVoxArtwork(url: book.coverURL).frame(width: 50, height: 50)
                VStack(alignment: .leading) {
                    Text(book.title).font(.headline)
                    Text(book.authorName).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("librivox.book.\(book.id)")
    }
}

struct LibriVoxArtwork: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay { Image(systemName: "headphones").foregroundStyle(.secondary).font(.title2) }
            }
        }
        .clipShape(.rect(cornerRadius: 9))
        .accessibilityHidden(true)
    }
}
