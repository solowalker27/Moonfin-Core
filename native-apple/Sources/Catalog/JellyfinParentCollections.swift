#if os(iOS)
import SwiftUI

struct JellyfinParentCollections: Sendable {
    struct Shelf: Sendable {
        let collection: MediaItem
        let members: [MediaItem]
    }

    struct Cursor {
        private var offset = 0
        private var total: Int?
        private var seen = Set<String>()

        mutating func consume(_ page: MediaPage) throws -> Int? {
            let identities = Set(page.items.map { $0.id.lowercased() })
            guard let count = page.total, total == nil || count == total, count >= offset,
                  page.items.count <= min(Self.pageSize, count - offset),
                  !page.items.isEmpty || offset == count,
                  identities.count == page.items.count, !identities.contains(""),
                  identities.isDisjoint(with: seen) else { throw MediaServerError.invalidResponse }
            total = count
            offset += page.items.count
            seen.formUnion(identities)
            return offset < count ? offset : nil
        }

        static let pageSize = 100
    }

    let server: MediaServer

    static func supports(_ style: NativeDetailStyle) -> Bool {
        switch style {
        case .classic, .modern, .spotlight, .nouveau, .stage, .premiere: true
        case .quickLook, .minimalist, .frost: false
        }
    }

    func request(parentID: String?, offset: Int, includesProviderIDs: Bool = false) throws -> URLRequest {
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty,
              offset >= 0 else { throw MediaServerError.invalidURL }
        var query = [
            URLQueryItem(name: "Recursive", value: parentID == nil ? "true" : "false"),
            URLQueryItem(name: "SortBy", value: parentID == nil ? "SortName" : "PremiereDate,SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "Fields", value: includesProviderIDs ? "ProviderIds" : "PrimaryImageAspectRatio"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "StartIndex", value: String(offset)),
            URLQueryItem(name: "Limit", value: String(Cursor.pageSize))
        ]
        if let parentID {
            guard !parentID.isEmpty else { throw MediaServerError.invalidURL }
            query.append(URLQueryItem(name: "ParentId", value: parentID))
        } else {
            query.append(URLQueryItem(name: "IncludeItemTypes", value: "BoxSet"))
        }
        var request = try server.request(path: ["Users", server.session.userID, "Items"], query: query)
        request.timeoutInterval = 10
        return request
    }

    @MainActor
    func shelves(for itemID: String, type: String, isCurrent: () -> Bool) async throws -> [Shelf] {
        guard ["Movie", "Series"].contains(type), !itemID.isEmpty else { return [] }
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let candidates = try await items(parentID: nil)
        guard candidates.allSatisfy({ $0.type == "BoxSet" }) else { throw MediaServerError.invalidResponse }
        var result: [Shelf] = []
        let maximumConcurrentCollections = 6
        for start in stride(from: 0, to: candidates.count, by: maximumConcurrentCollections) {
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            let end = min(start + maximumConcurrentCollections, candidates.count)
            let batch = try await withThrowingTaskGroup(of: (Int, Shelf?).self) { tasks in
                for index in start..<end {
                    let collection = candidates[index]
                    tasks.addTask {
                        do {
                            let members = try await items(parentID: collection.id)
                            let belongs = members.contains {
                                $0.id.caseInsensitiveCompare(itemID) == .orderedSame && $0.type == type
                            }
                            return (index, belongs ? Shelf(collection: collection, members: members) : nil)
                        } catch MediaServerError.http(let status) where [401, 403, 404].contains(status) {
                            return (index, nil)
                        }
                    }
                }
                var matches: [(Int, Shelf)] = []
                for try await (index, shelf) in tasks {
                    if let shelf { matches.append((index, shelf)) }
                }
                return matches.sorted { $0.0 < $1.0 }.map { $0.1 }
            }
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            result.append(contentsOf: batch)
        }
        return result
    }

    func completeMovieMembership(of boxSet: MediaItem,
                                 isCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> JellyfinBoxSetMovieMembership? {
        guard boxSet.type == "BoxSet" else { return nil }
        let members = try await items(parentID: boxSet.id, includesProviderIDs: true, isCurrent: isCurrent)
        return JellyfinBoxSetMovieMembership(boxSet: boxSet, members: members)
    }

    private func items(parentID: String?, includesProviderIDs: Bool = false,
                       isCurrent: (@MainActor @Sendable () -> Bool)? = nil) async throws -> [MediaItem] {
        var cursor = Cursor()
        var offset: Int? = 0
        var result: [MediaItem] = []
        while let start = offset {
            try Task.checkCancellation()
            if let isCurrent, !(await isCurrent()) { throw CancellationError() }
            let payload = try await server.send(request(parentID: parentID, offset: start,
                                                        includesProviderIDs: includesProviderIDs))
            try Task.checkCancellation()
            if let isCurrent, !(await isCurrent()) { throw CancellationError() }
            let page = try JSONDecoder().decode(MediaPage.self, from: payload)
            offset = try cursor.consume(page)
            result.append(contentsOf: page.items)
        }
        return result
    }
}

struct JellyfinBoxSetMovieMembership {
    let collectionID: Int?
    let probeIDs: [Int]
    private let movieIDs: Set<Int>
    private let minimumOverlap: Int

    init?(boxSet: MediaItem, members: [MediaItem]) {
        guard boxSet.type == "BoxSet" else { return nil }
        let movies = members.filter { $0.type == "Movie" }
        let identities = movies.compactMap(Self.tmdbID)
        guard !movies.isEmpty, identities.count == movies.count else { return nil }
        movieIDs = Set(identities)
        minimumOverlap = movies.count == 1 ? 1 : 2
        collectionID = Self.tmdbID(boxSet)
        var seen = Set<Int>()
        probeIDs = Array(identities.filter { seen.insert($0).inserted }.prefix(8))
    }

    func missingMovies(in collection: SeerrCollection, confirmedID: Int,
                       policy: SeerrDiscoverContentPolicy) -> [SeerrTitle] {
        guard collection.id == confirmedID, confirmedID > 0, collectionID == nil || collectionID == confirmedID else {
            return []
        }
        let parts = collection.visibleParts
        guard parts.count(where: { movieIDs.contains($0.tmdbID) }) >= minimumOverlap else { return [] }
        return policy.visible(parts).filter { !movieIDs.contains($0.tmdbID) }
    }

    private static func tmdbID(_ item: MediaItem) -> Int? {
        let matches = item.providerIDs?.filter { $0.key.caseInsensitiveCompare("Tmdb") == .orderedSame }
        guard let matches, matches.count == 1, let value = matches.first?.value,
              let id = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
        return id
    }
}

@MainActor
struct JellyfinBoxSetSeerrMovies {
    let access: SeerrDiscoverShelfAccess
    let boxSet: MediaItem
    let collectionID: Int
    let movies: [SeerrTitle]
    let policy: SeerrDiscoverContentPolicy

    static func load(server: MediaServer, boxSet: MediaItem, policy: SeerrDiscoverContentPolicy,
                     isCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> Self? {
        let client = SeerrClient(server: server)
        let revision = SeerrAccountState.shared.authorizationID(for: client.accountScope)
        let authorizes: @MainActor @Sendable () -> Bool = {
            !Task.isCancelled && isCurrent() && !SeerrAccountState.shared.blocks(client.accountScope)
                && SeerrAccountState.shared.authorizationID(for: client.accountScope) == revision
        }

        guard authorizes(),
              let user = try await confirmedUser(client, isCurrent: authorizes),
              let access = SeerrDiscoverShelfAccess(client: client, user: user, revision: revision),
              authorizes(), let membership = try await JellyfinParentCollections(server: server)
                .completeMovieMembership(of: boxSet, isCurrent: authorizes), authorizes(),
              let id = try await confirmedCollectionID(membership, client: client, isCurrent: authorizes)
        else { return nil }

        guard authorizes() else { return nil }
        let collection = try await client.send(.collection(id: id), as: SeerrCollection.self)
        guard authorizes() else { return nil }
        let missing = membership.missingMovies(in: collection, confirmedID: id, policy: policy)
        guard !missing.isEmpty else { return nil }
        return Self(access: access, boxSet: boxSet, collectionID: id, movies: missing, policy: policy)
    }

    private static func confirmedCollectionID(_ membership: JellyfinBoxSetMovieMembership, client: SeerrClient,
                                              isCurrent: @MainActor () -> Bool) async throws -> Int? {
        if let collectionID = membership.collectionID { return collectionID }
        for id in membership.probeIDs {
            guard isCurrent() else { throw CancellationError() }
            let response = try? await client.send(.detail(kind: .movie, id: id), as: SeerrTitleDetails.self)
            guard isCurrent() else { throw CancellationError() }
            if let response, response.title.kind == .movie, response.title.tmdbID == id,
               let collection = response.collection {
                return collection.id
            }
        }
        return nil
    }

    static func confirmedUser(_ client: SeerrClient, isCurrent: @MainActor () -> Bool) async throws -> SeerrIssueUser? {
        guard isCurrent() else { return nil }
        let status = try await client.establishAccount()
        guard isCurrent(), status.enabled == true, status.authenticated == true,
              let userID = status.seerrUserId, userID > 0 else { return nil }
        let user = try await client.send(.issueUser, as: SeerrIssueUser.self)
        guard isCurrent(), user.id == userID else { return nil }
        return user
    }

    func prepareRequest(movie: SeerrTitle, quality: SeerrRequestQuality,
                        isCurrent: @escaping @MainActor @Sendable () -> Bool) async throws {
        let client = access.client
        guard isCurrent(), let user = try await Self.confirmedUser(client, isCurrent: isCurrent),
              user.id == access.user.id else { throw SeerrRequestCreationError.permission }

        let currentBoxSet = try await client.server.item(boxSet.id)
        guard isCurrent(), currentBoxSet.id == boxSet.id, currentBoxSet.type == "BoxSet",
              let membership = try await JellyfinParentCollections(server: client.server)
                .completeMovieMembership(of: currentBoxSet, isCurrent: isCurrent), isCurrent()
        else { throw SeerrRequestCreationError.titleUnavailable }

        let collection = try await client.send(.collection(id: collectionID), as: SeerrCollection.self)
        guard isCurrent(), membership.missingMovies(in: collection, confirmedID: collectionID, policy: policy)
            .contains(where: { $0.tmdbID == movie.tmdbID }) else { throw SeerrRequestCreationError.titleUnavailable }

        let detail = try await client.send(.detail(kind: .movie, id: movie.tmdbID), as: SeerrTitleDetails.self)
        guard isCurrent(), detail.title.kind == .movie, detail.title.tmdbID == movie.tmdbID,
              !policy.visible([detail.title]).isEmpty else { throw SeerrRequestCreationError.titleUnavailable }
        let settings = try await client.send(.publicSettings, as: SeerrPublicSettings.self)
        guard isCurrent() else { throw SeerrRequestCreationError.permission }
        let quota = try await client.send(.quota(userID: user.id), as: SeerrRequestQuota.self)
        guard isCurrent() else { throw SeerrRequestCreationError.permission }
        let request = SeerrRequestPolicy(title: detail.title, user: user, settings: settings, quota: quota)
        _ = try request.selection(quality, seasonNumbers: nil)
    }
}

struct JellyfinBoxSetMissingMovieView: View {
    let source: JellyfinBoxSetSeerrMovies
    let movie: SeerrTitle
    let isCurrent: @MainActor @Sendable () -> Bool

    @State private var detail: SeerrTitle?
    @State private var settings: SeerrPublicSettings?
    @State private var requestQuality: SeerrRequestQuality?
    @State private var submitted = Set<SeerrRequestQuality>()

    private var requestPolicy: SeerrRequestPolicy? {
        guard isCurrent(), let detail else { return nil }
        return SeerrRequestPolicy(title: detail, user: source.access.user, settings: settings, submittedMovies: submitted)
    }

    var body: some View {
        Form {
            if isCurrent() {
                Section {
                    SeerrTitleRow(item: detail ?? movie)
                    if let overview = (detail ?? movie).overview, !overview.isEmpty { Text(overview) }
                }
                if let requestPolicy {
                    SeerrRequestControls(policy: requestPolicy, requestSent: !submitted.isEmpty, pendingCancellations: [],
                                         isCancelling: false, select: { requestQuality = $0 }, cancel: { _ in })
                }
            } else {
                ContentUnavailableView("Collection Unavailable", systemImage: "lock")
            }
        }
        .navigationTitle(movie.name)
        .task { await load() }
        .sheet(item: $requestQuality) { quality in
            if let requestPolicy, requestPolicy.canRequest(quality) {
                SeerrRequestForm(client: source.access.client, kind: .movie, quality: quality,
                                 initialPolicy: requestPolicy,
                                 scopedAuthority: .init(isCurrent: isCurrent, prepare: {
                                     try await source.prepareRequest(movie: movie, quality: quality, isCurrent: isCurrent)
                                 })) { _ in _ = submitted.insert(quality) }
            }
        }
    }

    private func load() async {
        guard isCurrent() else { return }
        let client = source.access.client
        async let response = try? client.send(.detail(kind: .movie, id: movie.tmdbID), as: SeerrTitleDetails.self)
        async let publicSettings = try? client.send(.publicSettings, as: SeerrPublicSettings.self)
        let (loaded, serverSettings) = await (response, publicSettings)
        guard !Task.isCancelled, isCurrent(), let loaded,
              loaded.title.kind == .movie, loaded.title.tmdbID == movie.tmdbID,
              !source.policy.visible([loaded.title]).isEmpty else { return }
        detail = loaded.title
        settings = serverSettings
    }
}
#endif
