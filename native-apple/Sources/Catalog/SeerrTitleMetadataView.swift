import SwiftUI

struct SeerrStreamingSection: View {
    let availability: SeerrStreamingAvailability

    @Environment(\.kidsModePolicy) private var kidsModePolicy

    var body: some View {
        Section("Streaming On") {
            ForEach(availability.providers) { provider in
                Label {
                    Text(provider.name)
                } icon: {
                    SeerrMetadataImage(url: provider.logoURL, symbol: "tv", size: 28)
                }
                .accessibilityIdentifier("seerr.provider.\(provider.id)")
            }
            if kidsModePolicy.allows(.externalLinks), let source = availability.sourceURL {
                Link(destination: source) {
                    Label("Where to Watch", systemImage: "arrow.up.right.square")
                }
                .accessibilityIdentifier("seerr.provider.source")
            }
        }
    }
}

struct SeerrTitleCreditsSections: View {
    let details: SeerrTitleDetails
    let navigation: SeerrTitleNavigation

    var body: some View {
        if !details.cast.isEmpty { credits(details.cast, title: "Cast") }
        if !details.crew.isEmpty { credits(details.crew, title: "Crew") }
    }

    private func credits(_ people: [SeerrPersonCredit], title: String) -> some View {
        Section(title) {
            ForEach(people.prefix(4)) { person in SeerrPersonLink(person: person, navigation: navigation) }
            if people.count > 4 {
                NavigationLink("All \(title)") {
                    List(people) { person in SeerrPersonLink(person: person, navigation: navigation) }
                        .navigationTitle(title)
                }
            }
        }
    }
}

@MainActor
struct SeerrTitleNavigation {
    let client: SeerrClient
    let user: SeerrIssueUser?
    let watchlist: SeerrWatchlistState

    func titleLink(_ title: SeerrTitle, identifier: String? = nil,
                   isCurrent: @escaping @MainActor () -> Bool = { true }) -> some View {
        NavigationLink {
            if isCurrent() {
                SeerrTitleView(client: client, initial: title, issueUser: user, sharedWatchlist: watchlist)
            } else {
                ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
            }
        } label: {
            SeerrTitleRow(item: title)
        }
        .accessibilityIdentifier(identifier ?? "seerr.related.item.\(title.id)")
    }
}

struct SeerrTitleRelatedSection: View {
    let origin: SeerrTitle
    let kind: SeerrKind
    let group: SeerrRelatedGroup
    let page: SeerrPage
    let navigation: SeerrTitleNavigation

    var body: some View {
        let items = group.displayTitles(page.media, excluding: origin.id)
        let hasNext = (page.page ?? 1) < (page.totalPages ?? 1)
        if !items.isEmpty || hasNext {
            Section(group.title) {
                ForEach(items.prefix(4)) { navigation.titleLink($0) }
                if items.count > 4 || hasNext {
                    NavigationLink("All \(group.title)") {
                        SeerrRelatedTitlesView(origin: origin, kind: kind, group: group, navigation: navigation, firstPage: page)
                    }
                }
            }
        }
    }
}

private struct SeerrPersonLink: View {
    let person: SeerrPersonCredit
    let navigation: SeerrTitleNavigation

    var body: some View {
        NavigationLink {
            SeerrPersonDetailsView(initial: person, navigation: navigation)
        } label: {
            Label {
                VStack(alignment: .leading) {
                    Text(person.name)
                    if let role = person.role { Text(role).font(.caption).foregroundStyle(.secondary) }
                }
            } icon: {
                SeerrMetadataImage(url: person.profileURL, symbol: "person.crop.circle", size: 34)
            }
        }
        .accessibilityIdentifier("seerr.credit.\(person.id)")
    }
}

private struct SeerrPersonDetailsView: View {
    let initial: SeerrPersonCredit
    let navigation: SeerrTitleNavigation

    @State private var person: SeerrPerson?
    @State private var credits: SeerrPersonCredits?
    @State private var loading = true
    @State private var retry = 0
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(person?.name ?? initial.name).font(.headline)
                        if let department = person?.knownForDepartment, !department.isEmpty {
                            Text(department).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    SeerrMetadataImage(url: person?.profileURL ?? initial.profileURL, symbol: "person.crop.circle", size: 60)
                }
                if let birthday = person?.birthday, !birthday.isEmpty { LabeledContent("Born", value: birthday) }
                if let birthplace = person?.placeOfBirth, !birthplace.isEmpty { LabeledContent("Birthplace", value: birthplace) }
                if let deathday = person?.deathday, !deathday.isEmpty { LabeledContent("Died", value: deathday) }
            }
            if let biography = person?.biography, !biography.isEmpty {
                Section("Biography") { Text(biography) }
            }
            if let credits {
                filmography(credits.acting, title: "Acting")
                filmography(credits.crew, title: "Crew")
            }
            if loading { ProgressView("Loading Person") }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Try Again") { retry += 1 }
            }
        }
        .navigationTitle(person?.name ?? initial.name)
        .task(id: retry) { await load() }
    }

    @ViewBuilder
    private func filmography(_ titles: [SeerrTitle], title: String) -> some View {
        if !titles.isEmpty {
            Section(title) {
                ForEach(titles) { navigation.titleLink($0) }
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        async let personDetails = navigation.client.send(.person(id: initial.id), as: SeerrPerson.self)
        async let combinedCredits = navigation.client.send(.personCredits(id: initial.id), as: SeerrPersonCredits.self)

        do {
            let result = try await personDetails
            if !Task.isCancelled { person = result }
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
        do {
            let result = try await combinedCredits
            if !Task.isCancelled { credits = result }
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }
}

private struct SeerrRelatedTitlesView: View {
    let origin: SeerrTitle
    let kind: SeerrKind
    let group: SeerrRelatedGroup
    let navigation: SeerrTitleNavigation

    @State private var items: [SeerrTitle]
    @State private var nextPage: Int?
    @State private var loading = false
    @State private var error: String?

    init(origin: SeerrTitle, kind: SeerrKind, group: SeerrRelatedGroup, navigation: SeerrTitleNavigation, firstPage: SeerrPage) {
        self.origin = origin
        self.kind = kind
        self.group = group
        self.navigation = navigation
        _items = State(initialValue: group.displayTitles(firstPage.media, excluding: origin.id))
        let page = firstPage.page ?? 1
        _nextPage = State(initialValue: page < (firstPage.totalPages ?? page) ? page + 1 : nil)
    }

    var body: some View {
        List {
            ForEach(items) { navigation.titleLink($0) }
            if loading {
                ProgressView("Loading Titles")
            } else if let error, let nextPage {
                Text(error).foregroundStyle(.secondary)
                Button("Try Again") { Task { await load(page: nextPage) } }
            } else if let nextPage {
                Button("Load More") { Task { await load(page: nextPage) } }
                    .accessibilityIdentifier("seerr.related.more")
            } else if items.isEmpty {
                ContentUnavailableView("No Titles", systemImage: "film")
            }
        }
        .navigationTitle(group.title)
    }

    private func load(page: Int) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result = try await navigation.client.send(.related(kind: kind, id: origin.tmdbID, group: group, page: page),
                                                          as: SeerrPage.self)
            try Task.checkCancellation()
            items = group.displayTitles(items + result.media, excluding: origin.id)
            nextPage = page < (result.totalPages ?? page) ? page + 1 : nil
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }
}

private struct SeerrMetadataImage: View {
    let url: URL?
    let symbol: String
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.65))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: size * 0.2))
        .clipShape(.rect(cornerRadius: size * 0.2))
        .accessibilityHidden(true)
    }
}
