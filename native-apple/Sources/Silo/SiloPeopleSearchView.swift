import SwiftUI

struct SiloPeopleSearchView: View {
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    private enum Phase {
        case loading
        case matches([SiloPerson], SiloClient.ProfileIdentity)
        case unavailable
        case failed(String)
    }

    private struct Request: Equatable {
        let term: String
        let retry: Int
    }

    let client: SiloClient
    let term: String
    let onSessionError: (any Error) -> Bool

    @State private var phase = Phase.loading
    @State private var retry = 0

    private var request: Request { Request(term: term, retry: retry) }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView("Searching People…")
            case .matches(let people, let profile):
                if people.isEmpty {
                    ContentUnavailableView("No People Found", systemImage: "person.crop.circle.badge.magnifyingglass")
                } else {
                    personList(people, profile: profile)
                }
            case .unavailable:
                ContentUnavailableView("People Search Unavailable", systemImage: "person.crop.circle.badge.exclamationmark")
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn’t Search People", systemImage: "magnifyingglass")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { retry += 1 }
                }
            }
        }
        .task(id: request) { await search(request) }
    }

    private func personList(_ people: [SiloPerson], profile: SiloClient.ProfileIdentity) -> some View {
        List(people) { person in
            NavigationLink {
                SiloPersonView(client: client, name: person.name, photo: person.photo, personID: person.id,
                               profile: profile, onSessionError: onSessionError)
                    .environment(\.siloWatchTogetherLobby, watchTogether)
            } label: {
                HStack(spacing: 12) {
                    SiloArtwork(url: client.artworkURL(person.photo), symbol: "person.fill", aspect: 2 / 3)
                        .frame(width: 36)
                    Text(person.name)
                }
            }
            .accessibilityLabel(person.name)
            .accessibilityIdentifier("silo.search.person.\(person.id)")
        }
    }

    private func search(_ expected: Request) async {
        guard let profile = await client.activeProfile, !Task.isCancelled else { return }
        phase = .loading
        do {
            try await Task.sleep(for: .milliseconds(300))
            let people = try await client.searchPeople(expected.term, limit: 24, forProfile: profile)
            guard await isCurrent(expected, profile: profile) else { return }
            phase = .matches(people, profile)
        } catch is CancellationError {
            return
        } catch SiloClientError.searchUnavailable {
            guard await isCurrent(expected, profile: profile) else { return }
            phase = .unavailable
        } catch {
            guard await isCurrent(expected, profile: profile), !onSessionError(error) else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func isCurrent(_ expected: Request, profile: SiloClient.ProfileIdentity) async -> Bool {
        let active = await client.activeProfile
        return !Task.isCancelled && active == profile && expected == request
    }
}
