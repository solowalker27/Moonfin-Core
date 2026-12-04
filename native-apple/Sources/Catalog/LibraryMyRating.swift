import Foundation

enum LibraryMyRating: String, CaseIterable, Codable, Identifiable, Sendable {
    case all = "All"
    case like = "Like"
    case dislike = "Dislike"

    var id: Self { self }

    static func available(for kinds: [ServerKind]) -> [Self] {
        !kinds.isEmpty && kinds.allSatisfy(\.supportsExtraLibraryFilters) ? allCases : []
    }

    func limited(to options: [Self]) -> Self {
        options.contains(self) ? self : .all
    }

    var mediaParameter: String? {
        switch self {
        case .all: nil
        case .like: "Likes"
        case .dislike: "Dislikes"
        }
    }

    func includes(_ likes: Bool?) -> Bool {
        switch self {
        case .all: true
        case .like: likes == true
        case .dislike: likes == false
        }
    }
}
