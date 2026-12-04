import Foundation

enum SiloLibraryFacet: CaseIterable, Identifiable, Sendable {
    case genres, contentRatings, audioLanguages, subtitleLanguages

    var id: Self { self }

    var title: String {
        switch self {
        case .genres: "Genres"
        case .contentRatings: "Content Ratings"
        case .audioLanguages: "Audio Language"
        case .subtitleLanguages: "Subtitle Language"
        }
    }

    var ruleField: String {
        switch self {
        case .genres: "genre"
        case .contentRatings: "content_rating"
        case .audioLanguages: "audio_language"
        case .subtitleLanguages: "subtitle_language"
        }
    }

    private var isLanguage: Bool { self == .audioLanguages || self == .subtitleLanguages }

    func label(for value: String, locale: Locale) -> String? {
        guard isLanguage else { return value }
        guard let code = value.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first,
              !["und", "zxx", "mis"].contains(code) else { return nil }
        return locale.localizedString(forLanguageCode: String(code)) ?? value.uppercased()
    }
}

struct SiloLibraryFacetSelection: Codable, Equatable, Sendable {
    var genres: Set<String> = []
    var contentRatings: Set<String> = []
    var audioLanguages: Set<String> = []
    var subtitleLanguages: Set<String> = []

    var isEmpty: Bool { genres.isEmpty && contentRatings.isEmpty && audioLanguages.isEmpty && subtitleLanguages.isEmpty }

    subscript(_ facet: SiloLibraryFacet) -> Set<String> {
        get {
            switch facet {
            case .genres: genres
            case .contentRatings: contentRatings
            case .audioLanguages: audioLanguages
            case .subtitleLanguages: subtitleLanguages
            }
        }
        set {
            switch facet {
            case .genres: genres = newValue
            case .contentRatings: contentRatings = newValue
            case .audioLanguages: audioLanguages = newValue
            case .subtitleLanguages: subtitleLanguages = newValue
            }
        }
    }
}

struct SiloLibraryFacets: Decodable, Sendable {
    struct Choice: Identifiable, Sendable {
        let value: String
        let label: String
        var id: String { value }
    }

    private struct Technical: Decodable, Sendable {
        let audioLanguages: [String]
        let subtitleLanguages: [String]

        enum CodingKeys: String, CodingKey {
            case audioLanguages = "audio_languages"
            case subtitleLanguages = "subtitle_languages"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            audioLanguages = values.facetStrings(forKey: .audioLanguages)
            subtitleLanguages = values.facetStrings(forKey: .subtitleLanguages)
        }
    }

    private let genres: [String]
    private let contentRatings: [String]
    private let technical: Technical?

    enum CodingKeys: String, CodingKey {
        case genres, technical
        case contentRatings = "content_ratings"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        genres = values.facetStrings(forKey: .genres)
        contentRatings = values.facetStrings(forKey: .contentRatings)
        technical = try? values.decode(Technical.self, forKey: .technical)
    }

    func choices(for facet: SiloLibraryFacet, locale: Locale = .current) -> [Choice] {
        let values = switch facet {
        case .genres: genres
        case .contentRatings: contentRatings
        case .audioLanguages: technical?.audioLanguages ?? []
        case .subtitleLanguages: technical?.subtitleLanguages ?? []
        }
        let choices = Set(values).compactMap { value in
            facet.label(for: value, locale: locale).map { Choice(value: value, label: $0) }
        }
        let labels = Dictionary(grouping: choices, by: \.label)
        return choices.map { choice in
            guard (labels[choice.label]?.count ?? 0) > 1 else { return choice }
            return Choice(value: choice.value, label: "\(choice.label) (\(choice.value.uppercased()))")
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
}

private extension KeyedDecodingContainer {
    func facetStrings(forKey key: Key) -> [String] {
        let values = (try? decode([String?].self, forKey: key)) ?? []
        return values.compactMap { value in
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
    }
}
