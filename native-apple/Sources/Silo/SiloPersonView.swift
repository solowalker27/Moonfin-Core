import SwiftUI

struct SiloPersonView: View {
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    private struct PageRequest: Equatable {
        let id = UUID()
        let cursor: String?
    }

    let client: SiloClient
    let name: String
    let photo: String?
    let personID: String
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool

    #if os(iOS)
    private struct RequestsScope: Equatable {
        let profile: SiloClient.ProfileIdentity
        let personID: String
        let query: String
    }

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var authorizedRequests: RequestsScope?
    #endif
    @State private var person: SiloPerson?
    @State private var titles: [SiloTitle] = []
    @State private var consumedCursors = Set<String>()
    @State private var nextCursor: String?
    @State private var request = PageRequest(cursor: nil)
    @State private var loading: PageRequest?
    @State private var errorMessage: String?

    private let dateFormat = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)

    #if os(iOS)
    private var requestsScope: RequestsScope? {
        guard kidsModePolicy.allows(.requests), let person, person.id == personID else { return nil }
        return RequestsScope(profile: profile, personID: person.id, query: person.name)
    }
    #endif

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                SiloArtwork(url: client.artworkURL(person?.photo ?? photo), symbol: "person.crop.rectangle", aspect: 2 / 3)
                    .frame(width: 120)
                if let person {
                    #if os(iOS)
                    if kidsModePolicy.allows(.externalLinks), !person.profileLinks.isEmpty {
                        personLinks(person.profileLinks)
                    }
                    if let authorizedRequests, requestsScope == authorizedRequests {
                        SiloRequestsLink(client: client, profile: authorizedRequests.profile, onSessionError: onSessionError,
                                         initialQuery: authorizedRequests.query, accessibilityID: "silo.person.requests.open")
                            .buttonStyle(.bordered)
                    }
                    #endif
                    personDetails(person)
                }
                Text("Filmography").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(titles) { title in
                    NavigationLink {
                        SiloTitleView(client: client, summary: title, onSessionError: onSessionError)
                            .environment(\.siloWatchTogetherLobby, watchTogether)
                    } label: {
                        Label(title.title, systemImage: title.kind.symbol)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityIdentifier("silo.person.title.\(title.id)")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("Try Again") { request = PageRequest(cursor: request.cursor) }
                } else if loading != nil {
                    ProgressView("Loading Filmography…")
                } else if let nextCursor {
                    Button("Load More") { request = PageRequest(cursor: nextCursor) }
                        .accessibilityIdentifier("silo.person.more")
                } else if person != nil, titles.isEmpty {
                    Text("No Titles Available").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 840, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(person?.name ?? name)
        .task(id: request) { await load(request) }
        #if os(iOS)
        .task(id: requestsScope) { [scope = requestsScope] in await authorizeRequests(scope) }
        #endif
    }

    #if os(iOS)
    private func authorizeRequests(_ scope: RequestsScope?) async {
        guard !Task.isCancelled, requestsScope == scope else { return }
        authorizedRequests = nil
        guard let scope, await client.activeProfile == scope.profile else { return }
        do {
            let allowed = try await client.requestsAvailable(forProfile: scope.profile)
            guard !Task.isCancelled, requestsScope == scope, await client.activeProfile == scope.profile else { return }
            authorizedRequests = allowed ? scope : nil
        } catch is CancellationError {
            return
        } catch {
            let active = await client.activeProfile
            guard !Task.isCancelled, requestsScope == scope, active == nil || active == scope.profile else { return }
            _ = onSessionError(error)
        }
    }

    private func personLinks(_ links: [SiloPerson.ProfileLink]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { profileLinks(links) }
            VStack(alignment: .leading) { profileLinks(links) }
        }
        .buttonStyle(.bordered)
    }

    private func profileLinks(_ links: [SiloPerson.ProfileLink]) -> some View {
        ForEach(links) { link in
            Link(destination: link.url) {
                Label {
                    Text(verbatim: link.site.title)
                } icon: {
                    Image(systemName: "arrow.up.right")
                }
            }
            .accessibilityIdentifier("silo.person.link.\(link.site.rawValue)")
        }
    }
    #endif

    @ViewBuilder
    private func personDetails(_ person: SiloPerson) -> some View {
        if let birthDate = person.birthDate {
            LabeledContent("Born", value: birthDate.formatted(dateFormat)).foregroundStyle(.secondary)
        }
        if let deathDate = person.deathDate {
            LabeledContent("Died", value: deathDate.formatted(dateFormat)).foregroundStyle(.secondary)
        }
        if let birthplace = person.birthplace {
            LabeledContent("Birthplace", value: birthplace)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("silo.person.birthplace")
        }
        if let biography = person.biography {
            Text(biography)
                #if os(iOS)
                .textSelection(.enabled)
                #endif
        }
    }

    private func load(_ pageRequest: PageRequest) async {
        guard loading != pageRequest, pageRequest == request else { return }
        loading = pageRequest
        errorMessage = nil
        defer { if loading == pageRequest { loading = nil } }
        do {
            if person == nil {
                let details = try await client.person(personID, forProfile: profile)
                guard await isCurrent(pageRequest) else { return }
                person = details
            }
            let page = try await client.personFilmography(personID, cursor: pageRequest.cursor, forProfile: profile)
            guard await isCurrent(pageRequest) else { return }
            var seen = Set(titles.map(\.id))
            titles += page.items.filter { [.movie, .series, .episode].contains($0.kind) && seen.insert($0.id).inserted }
            if let cursor = pageRequest.cursor { consumedCursors.insert(cursor) }
            nextCursor = page.nextCursor.flatMap { consumedCursors.contains($0) ? nil : $0 }
        } catch is CancellationError {
            return
        } catch {
            guard await isCurrent(pageRequest), !onSessionError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func isCurrent(_ pageRequest: PageRequest) async -> Bool {
        let active = await client.activeProfile
        return !Task.isCancelled && profile == active && pageRequest == request
    }
}
