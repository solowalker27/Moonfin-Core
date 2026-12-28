import Foundation

struct CombinedHomeActivityPaging {
    private static let pageSize = 18

    enum Row: Hashable, Sendable {
        case combined, standaloneResume, standaloneNextUp

        var shelfID: String {
            switch self {
            case .combined, .standaloneResume: HomeLayout.resume
            case .standaloneNextUp: HomeLayout.nextUp
            }
        }

        var standaloneSource: Source? {
            switch self {
            case .combined: nil
            case .standaloneResume: .resume
            case .standaloneNextUp: .nextUp
            }
        }
    }

    struct Scope: Equatable, Sendable {
        let session: ServerSession
        let row: Row
        let homeRevision: Int
        let nextUpCutoff: Date?
        let nextUpWindowRevision: Int

        init(session: ServerSession, homeRevision: Int, nextUpCutoff: Date? = nil, nextUpWindowRevision: Int = 0,
             row: Row = .combined) {
            self.session = session
            self.row = row
            self.homeRevision = homeRevision
            self.nextUpCutoff = nextUpCutoff
            self.nextUpWindowRevision = nextUpWindowRevision
        }
    }

    enum Source: Hashable, Sendable {
        case resume, nextUp

        func endpoint(offset: Int, nextUpCutoff: Date? = nil) -> MediaServer.Endpoint {
            let startIndex = offset == 0 ? nil : offset
            switch self {
            case .resume: return .resume(startIndex: startIndex, limit: CombinedHomeActivityPaging.pageSize)
            case .nextUp: return .nextUp(startIndex: startIndex, limit: CombinedHomeActivityPaging.pageSize, cutoff: nextUpCutoff)
            }
        }
    }

    struct Request: Equatable, Sendable {
        let scope: Scope
        let offsets: [Source: Int]
        let id = UUID()
    }

    let scope: Scope
    private(set) var items: [MediaItem]
    private(set) var resumeIDs: Set<String>
    private(set) var request: Request?
    private(set) var hasFailure = false
    private var cursors: [Source: HomeShelfPageCursor]

    init(scope: Scope, resume: MediaPage?, nextUp: MediaPage?) {
        self.scope = scope
        let continuing = resume?.items ?? []
        resumeIDs = Set(continuing.map(\.id))
        if let source = scope.row.standaloneSource {
            let page = source == .resume ? resume : nextUp
            cursors = [source: HomeShelfPageCursor(pageSize: Self.pageSize, firstPage: page)]
            items = []
            appendStandaloneItems(page?.items ?? [])
        } else {
            cursors = [
                .resume: HomeShelfPageCursor(pageSize: Self.pageSize, firstPage: resume),
                .nextUp: HomeShelfPageCursor(pageSize: Self.pageSize, firstPage: nextUp)
            ]
            items = CombinedHomeActivity.titles(resume: continuing, nextUp: nextUp?.items ?? [])
        }
    }

    var canLoadMore: Bool { cursors.values.contains { $0.nextOffset != nil } }

    static func supports(_ kind: ServerKind) -> Bool { kind == .jellyfin || kind == .emby || kind == .plex }

    mutating func start() -> Request? {
        guard request == nil, canLoadMore else { return nil }
        let request = Request(scope: scope, offsets: cursors.compactMapValues(\.nextOffset))
        self.request = request
        return request
    }

    mutating func cancel() { request = nil }

    mutating func finish(_ request: Request, pages: [Source: MediaPage], currentScope: Scope?) {
        guard self.request == request, scope == currentScope else { return }
        self.request = nil
        let received = pages.filter { request.offsets[$0.key] != nil }
        hasFailure = received.count < request.offsets.count
        for (source, offset) in request.offsets {
            if let page = received[source] { cursors[source]?.consume(page, offset: offset) }
        }
        if let source = scope.row.standaloneSource {
            appendStandaloneItems(received[source]?.items ?? [])
        } else {
            let continuing = received[.resume]?.items ?? []
            resumeIDs.formUnion(continuing.map(\.id))
            items = CombinedHomeActivity.titles(resume: continuing, nextUp: received[.nextUp]?.items ?? [], appendingTo: items)
        }
    }

    private mutating func appendStandaloneItems(_ page: [MediaItem]) {
        var seen = Set(items.map(\.id))
        items.append(contentsOf: page.filter { seen.insert($0.id).inserted })
    }

    static func load(_ request: Request) async -> [Source: MediaPage] {
        let server = MediaServer(session: request.scope.session)
        async let resume = load(.resume, request: request, server: server)
        async let nextUp = load(.nextUp, request: request, server: server)
        let (resumePage, nextUpPage) = await (resume, nextUp)
        return [.resume: resumePage, .nextUp: nextUpPage].compactMapValues { $0 }
    }

    private static func load(_ source: Source, request: Request, server: MediaServer) async -> MediaPage? {
        guard !Task.isCancelled, let offset = request.offsets[source] else { return nil }
        return try? await server.page(source.endpoint(offset: offset, nextUpCutoff: request.scope.nextUpCutoff))
    }
}

struct HomeShelfPageCursor: Sendable {
    private let pageSize: Int
    private(set) var nextOffset: Int? = 0
    private var previousIDs: Set<String> = []

    init(pageSize: Int, firstPage: MediaPage?) {
        self.pageSize = pageSize
        if let firstPage { consume(firstPage, offset: 0) }
    }

    mutating func consume(_ page: MediaPage, offset: Int) {
        let rawIDs = Set(page.items.map(\.id))
        let (advanced, overflow) = offset.addingReportingOverflow(page.items.count)
        let reachesEnd = if let total = page.total, total >= 0 {
            advanced >= total
        } else {
            page.items.count < pageSize || rawIDs == previousIDs
        }
        nextOffset = page.items.isEmpty || reachesEnd || overflow ? nil : advanced
        previousIDs = rawIDs
    }

    mutating func removeConsumedItem(_ id: String) {
        previousIDs.remove(id)
        if let nextOffset { self.nextOffset = max(0, nextOffset - 1) }
    }
}
