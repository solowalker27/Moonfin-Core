#if os(iOS)
import Foundation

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

    func request(parentID: String?, offset: Int) throws -> URLRequest {
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty,
              offset >= 0 else { throw MediaServerError.invalidURL }
        var query = [
            URLQueryItem(name: "Recursive", value: parentID == nil ? "true" : "false"),
            URLQueryItem(name: "SortBy", value: parentID == nil ? "SortName" : "PremiereDate,SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "Fields", value: "PrimaryImageAspectRatio"),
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

    private func items(parentID: String?) async throws -> [MediaItem] {
        var cursor = Cursor()
        var offset: Int? = 0
        var result: [MediaItem] = []
        while let start = offset {
            try Task.checkCancellation()
            let payload = try await server.send(request(parentID: parentID, offset: start))
            try Task.checkCancellation()
            let page = try JSONDecoder().decode(MediaPage.self, from: payload)
            offset = try cursor.consume(page)
            result.append(contentsOf: page.items)
        }
        return result
    }
}
#endif
