import Foundation

struct SeerrCollectionReference: Decodable, Sendable {
    let id: Int
    let name: String?
    let posterPath: String?

    var title: String { name ?? "Collection" }
    var posterURL: URL? { seerrArtworkURL(posterPath, size: "w342") }
}

struct SeerrCollection: Decodable, Sendable {
    let id: Int
    let name: String?
    let overview: String?
    let posterPath: String?
    private let parts: [SeerrTitle]?

    var posterURL: URL? { seerrArtworkURL(posterPath, size: "w342") }
    var visibleParts: [SeerrTitle] {
        var identifiers = Set<Int>()
        return (parts ?? []).filter {
            $0.kind == .movie && $0.tmdbID > 0 && $0.mediaInfo?.status != 6 && identifiers.insert($0.tmdbID).inserted
        }
    }

    var availableCount: Int {
        visibleParts.count { $0.mediaInfo?.status == 4 || $0.mediaInfo?.status == 5 }
    }
}

struct SeerrCollectionRequestPolicy {
    let collection: SeerrCollection
    let user: SeerrIssueUser?
    let settings: SeerrPublicSettings?
    let quota: SeerrRequestQuota?
    var submitted: [SeerrRequestQuality: Set<Int>] = [:]

    var remainingQuota: Int? { quota?.movie?.remainingRequests }

    func permits(_ quality: SeerrRequestQuality) -> Bool {
        SeerrRequestPolicy.permits(.movie, quality: quality, user: user, settings: settings)
    }

    func eligibleParts(for quality: SeerrRequestQuality) -> [SeerrTitle] {
        guard permits(quality) else { return [] }
        return collection.visibleParts.filter { part in
            let status = (quality.is4K ? part.mediaInfo?.status4k : part.mediaInfo?.status) ?? 1
            guard status == 1 || status == 7, submitted[quality]?.contains(part.tmdbID) != true else { return false }
            return SeerrRequestPolicy(title: part, user: user, settings: settings).canRequest(quality)
        }
    }

    var availableQualities: [SeerrRequestQuality] {
        SeerrRequestQuality.allCases.filter { !eligibleParts(for: $0).isEmpty }
    }

    func defaultSelection(for quality: SeerrRequestQuality) -> Set<Int> {
        let parts = eligibleParts(for: quality)
        return Set(parts.prefix(remainingQuota ?? parts.count).map(\.tmdbID))
    }

    func selection(_ quality: SeerrRequestQuality, selected: Set<Int>) throws -> [Int] {
        guard permits(quality) else { throw SeerrRequestCreationError.permission }
        let eligible = eligibleParts(for: quality).map(\.tmdbID)
        guard !selected.isEmpty, selected.isSubset(of: Set(eligible)) else {
            throw SeerrRequestCreationError.titleUnavailable
        }
        if let remainingQuota, selected.count > remainingQuota { throw SeerrRequestCreationError.quotaExceeded }
        return eligible.filter { selected.contains($0) }
    }
}

struct SeerrCollectionSubmission {
    let accepted: [Int]
    let total: Int
    let firstFailure: String?

    var allAccepted: Bool { accepted.count == total }

    @MainActor
    static func run(_ ids: [Int], progress: (Int) -> Void,
                    submit: (Int) async throws -> Void) async -> Self {
        var accepted: [Int] = []
        var firstFailure: String?
        for (index, id) in ids.enumerated() {
            guard !Task.isCancelled else { break }
            progress(index + 1)
            do {
                try await submit(id)
                accepted.append(id)
            } catch SeerrRequestCreationError.duplicate {
                accepted.append(id)
            } catch {
                if firstFailure == nil { firstFailure = error.localizedDescription }
                if error as? SeerrRequestCreationError == .quotaExceeded { break }
            }
        }
        return Self(accepted: accepted, total: ids.count, firstFailure: firstFailure)
    }
}
