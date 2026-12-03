import Foundation

struct ExternalHomeRow: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Codable, Identifiable, Sendable {
        case tmdbList, tmdbCollection, letterboxdDiary, mdbListURL, mdbListUser

        var id: Self { self }

        var title: String {
            switch self {
            case .tmdbList: "TMDB List"
            case .tmdbCollection: "TMDB Collection"
            case .letterboxdDiary: "Letterboxd Diary"
            case .mdbListURL: "MDBList URL"
            case .mdbListUser: "MDBList Username and List"
            }
        }

        var referenceTitle: String {
            switch self {
            case .tmdbList: "List ID or URL"
            case .tmdbCollection: "Collection ID or URL"
            case .letterboxdDiary: "Username"
            case .mdbListURL: "List URL"
            case .mdbListUser: "List Name"
            }
        }

        var source: ExternalChart.Source {
            switch self {
            case .tmdbList, .tmdbCollection: .tmdbList
            case .letterboxdDiary: .letterboxd
            case .mdbListURL, .mdbListUser: .mdblist
            }
        }

        var requestType: String {
            switch self {
            case .tmdbList, .mdbListUser: "user_list"
            case .tmdbCollection: "movie_collection"
            case .letterboxdDiary: "user_diary"
            case .mdbListURL: "list_url"
            }
        }
    }

    enum Order: String, CaseIterable, Codable, Identifiable, Sendable {
        case ascending, descending

        var id: Self { self }
    }

    enum Sort: String, CaseIterable, Codable, Identifiable, Sendable {
        case original, title, year, popularity, rating, shuffle

        var id: Self { self }
        var needsOrder: Bool { self != .original && self != .shuffle }

        var title: String {
            switch self {
            case .original: "List Order"
            case .title: "Film Name"
            case .year: "Release Date"
            case .popularity: "Popularity"
            case .rating: "Average Rating"
            case .shuffle: "Shuffle"
            }
        }

        func apply(to titles: [ExternalChartTitle], order: Order) -> [ExternalChartTitle] {
            switch self {
            case .original: return titles
            case .shuffle: return titles.shuffled()
            default:
                return titles.enumerated().sorted { left, right in
                    let comparison = compare(left.element, right.element)
                    if comparison == .orderedSame { return left.offset < right.offset }
                    return comparison == (order == .ascending ? .orderedAscending : .orderedDescending)
                }.map(\.element)
            }
        }

        private func compare(_ lhs: ExternalChartTitle, _ rhs: ExternalChartTitle) -> ComparisonResult {
            switch self {
            case .title: lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            case .year: (lhs.year ?? 0).compare(rhs.year ?? 0)
            case .popularity: (lhs.popularity ?? 0).compare(rhs.popularity ?? 0)
            case .rating: (lhs.averageRating ?? 0).compare(rhs.averageRating ?? 0)
            case .original, .shuffle: .orderedSame
            }
        }
    }

    let id: UUID
    let title: String
    let kind: Kind
    let parameters: [String: String]
    let sort: Sort
    let order: Order
    let showsUserRatings: Bool
    var linkedMoonbaseSectionID: String?

    var moonbaseSectionID: String {
        linkedMoonbaseSectionID ?? "custom_row_" + id.uuidString.lowercased()
    }

    var chart: ExternalChart {
        ExternalChart(id: "custom:" + id.uuidString.lowercased(), title: title, source: kind.source,
                      type: kind.requestType, params: parameters, sorting: sort, order: order,
                      showsUserRatings: showsUserRatings)
    }

    struct Draft: Equatable {
        var title: String
        var kind: Kind
        var reference: String
        var username: String
        var sort: Sort
        var order: Order
        var showsUserRatings: Bool

        init(title: String = "", kind: Kind = .tmdbList, reference: String = "", username: String = "",
             sort: Sort = .original, order: Order = .descending, showsUserRatings: Bool = false) {
            self.title = title
            self.kind = kind
            self.reference = reference
            self.username = username
            self.sort = sort
            self.order = order
            self.showsUserRatings = showsUserRatings
        }

        init(_ row: ExternalHomeRow) {
            let params = row.parameters
            let username = params["username"] ?? ""
            let reference: String
            switch row.kind {
            case .tmdbList, .tmdbCollection: reference = params["id"] ?? ""
            case .letterboxdDiary: reference = params["user"] ?? ""
            case .mdbListUser: reference = params["listname"] ?? ""
            case .mdbListURL:
                let media = switch params["mediatype"] {
                case "movie": "movies/"
                case "show": "shows/"
                default: ""
                }
                reference = "https://mdblist.com/lists/\(username)/\(media)\(params["listname"] ?? "")"
            }
            self.init(title: row.title, kind: row.kind, reference: reference, username: username,
                      sort: row.sort, order: row.order, showsUserRatings: row.showsUserRatings)
        }

        func row(id: UUID = UUID()) throws -> ExternalHomeRow {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw ValidationError.title }
            return ExternalHomeRow(id: id, title: title, kind: kind, parameters: try parameters(), sort: sort, order: order,
                                   showsUserRatings: showsUserRatings)
        }

        private func parameters() throws -> [String: String] {
            let value = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            switch kind {
            case .tmdbList, .tmdbCollection:
                return ["id": try tmdbID(value)]
            case .letterboxdDiary:
                guard Self.validSlug(value) else { throw ValidationError.reference }
                return ["user": value.lowercased()]
            case .mdbListUser:
                let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.validSlug(user), Self.validSlug(value) else { throw ValidationError.reference }
                return ["username": user, "listname": value]
            case .mdbListURL:
                return try mdbListParameters(value)
            }
        }

        private func tmdbID(_ value: String) throws -> String {
            if let id = Self.positiveID(value) { return id }
            let segments = try Self.segments(value, host: "themoviedb.org")
            let expected = kind == .tmdbCollection ? "collection" : "list"
            guard segments.count == 2, segments[0].lowercased() == expected else { throw ValidationError.reference }
            let value = segments[1]
            let digits = kind == .tmdbCollection ? String(value.prefix { $0.isASCII && $0.isNumber }) : value
            guard let id = Self.positiveID(digits),
                  value == digits || value.dropFirst(digits.count).hasPrefix("-") else { throw ValidationError.reference }
            return id
        }

        private func mdbListParameters(_ value: String) throws -> [String: String] {
            let path = try Self.segments(value, host: "mdblist.com")
            guard path.first?.lowercased() == "lists" else { throw ValidationError.reference }
            if path.count == 4, path[1].lowercased() == "official", Self.validSlug(path[3]) {
                switch path[2].lowercased() {
                case "movies": return ["username": "official", "listname": path[3], "mediatype": "movie"]
                case "shows": return ["username": "official", "listname": path[3], "mediatype": "show"]
                default: throw ValidationError.reference
                }
            }
            guard path.count == 3, Self.validSlug(path[1]), Self.validSlug(path[2]) else { throw ValidationError.reference }
            return ["username": path[1], "listname": path[2]]
        }

        private static func segments(_ value: String, host: String) throws -> [String] {
            let address = value.contains("://") ? value : "https://" + value
            guard let url = URLComponents(string: address), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  [host, "www." + host].contains(url.host?.lowercased() ?? ""),
                  url.user == nil, url.password == nil, url.port == nil else { throw ValidationError.reference }
            return url.path.split(separator: "/").map(String.init)
        }

        private static func positiveID(_ value: String) -> String? {
            guard value.utf8.allSatisfy({ (48...57).contains($0) }), let id = Int(value), id > 0 else { return nil }
            return String(id)
        }

        private static func validSlug(_ value: String) -> Bool {
            value.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]{0,99}$"#, options: .regularExpression) != nil
        }
    }

    enum ValidationError: LocalizedError {
        case title, reference, empty, modified

        var errorDescription: String? {
            switch self {
            case .title: "Enter a name for this row."
            case .reference: "Enter a valid list, collection, or username for the selected source."
            case .empty: "Moonbase returned no titles for this list."
            case .modified: "This row was changed or removed while it was being edited."
            }
        }
    }
}

private extension Comparable {
    func compare(_ other: Self) -> ComparisonResult {
        if self < other { return .orderedAscending }
        if self > other { return .orderedDescending }
        return .orderedSame
    }
}
