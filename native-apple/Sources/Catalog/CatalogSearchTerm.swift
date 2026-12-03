import Foundation

enum CatalogSearchTerm: Equatable, Sendable {
    case title(String)
    case studio(String)

    init?(_ raw: String) {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let prefix = "studio:"
        if query.lowercased().hasPrefix(prefix) {
            let name = query.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            self = .studio(name)
        } else {
            self = .title(query)
        }
    }

    var isTitleSearch: Bool {
        if case .title = self { return true }
        return false
    }

    func parameter(title: String, studio: String) -> (String, String?) {
        switch self {
        case .title(let name): (title, name)
        case .studio(let name): (studio, name)
        }
    }
}
