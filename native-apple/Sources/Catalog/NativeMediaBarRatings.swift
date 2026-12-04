import SwiftUI

enum NativeMediaBarRatingSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case community = "stars"
    case critics = "tomatoes"
    case audience = "tomatoes_audience"
    case imdb, tmdb, metacritic
    case metacriticUser = "metacriticuser"
    case trakt, letterboxd
    case myAnimeList = "myanimelist"
    case rogerEbert = "rogerebert"

    static let defaultOrder: [Self] = [.community, .imdb, .tmdb, .critics, .metacritic]
    static let coreOrder: [Self] = [.community, .critics]

    var id: String { rawValue }

    var label: LocalizedStringResource {
        switch self {
        case .community: LocalizedStringResource("Community Rating")
        case .critics: LocalizedStringResource("Critic Rating")
        case .audience: LocalizedStringResource("Rotten Tomatoes (Audience)")
        case .imdb: LocalizedStringResource("IMDb")
        case .tmdb: LocalizedStringResource("TMDB")
        case .metacritic: LocalizedStringResource("Metacritic")
        case .metacriticUser: LocalizedStringResource("Metacritic User")
        case .trakt: LocalizedStringResource("Trakt")
        case .letterboxd: LocalizedStringResource("Letterboxd")
        case .myAnimeList: LocalizedStringResource("MyAnimeList")
        case .rogerEbert: LocalizedStringResource("Roger Ebert")
        }
    }

    var icon: String {
        switch self {
        case .community: "star.fill"
        case .critics: "checkmark.seal.fill"
        case .audience: "popcorn.fill"
        case .imdb: "film.fill"
        case .tmdb: "movieclapper.fill"
        case .metacritic: "m.square.fill"
        case .metacriticUser: "person.crop.square.fill"
        case .trakt: "play.rectangle.fill"
        case .letterboxd: "circle.hexagongrid.fill"
        case .myAnimeList: "list.bullet.rectangle.fill"
        case .rogerEbert: "hand.thumbsup.fill"
        }
    }

    var maximum: Int {
        switch self {
        case .critics, .audience, .tmdb, .metacritic, .metacriticUser, .trakt: 100
        case .letterboxd: 5
        case .rogerEbert: 4
        case .community, .imdb, .myAnimeList: 10
        }
    }

    func accepts(_ score: Double) -> Bool { score.isFinite && score > 0 && score <= Double(maximum) }
}

struct NativeMediaBarRatingPreferences: Codable, Equatable {
    var showsLabels: Bool
    var showsBadges: Bool
    var enablesAdditionalRatings: Bool
    private(set) var sources: [NativeMediaBarRatingSource]
    private(set) var sourceRevision: UUID?

    private enum CodingKeys: String, CodingKey { case showsLabels, showsBadges, enablesAdditionalRatings, sources, sourceRevision }

    init(showsLabels: Bool = true, showsBadges: Bool = true, enablesAdditionalRatings: Bool = false,
         sources: [NativeMediaBarRatingSource] = NativeMediaBarRatingSource.defaultOrder, sourceRevision: UUID? = nil) {
        self.showsLabels = showsLabels
        self.showsBadges = showsBadges
        self.enablesAdditionalRatings = enablesAdditionalRatings
        self.sources = []
        self.sourceRevision = sourceRevision
        replaceSources(sources)
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let sources = try? fields.decode([String].self, forKey: .sources)
        self.init(showsLabels: (try? fields.decode(Bool.self, forKey: .showsLabels)) ?? true,
                  showsBadges: (try? fields.decode(Bool.self, forKey: .showsBadges)) ?? true,
                  enablesAdditionalRatings: (try? fields.decode(Bool.self, forKey: .enablesAdditionalRatings)) ?? false,
                  sources: sources?.compactMap(NativeMediaBarRatingSource.init(rawValue:)) ?? NativeMediaBarRatingSource.defaultOrder,
                  sourceRevision: try? fields.decode(UUID.self, forKey: .sourceRevision))
    }

    var requestsAdditionalScores: Bool {
        enablesAdditionalRatings && sources.contains { $0 != .community }
    }

    mutating func setEnabled(_ source: NativeMediaBarRatingSource, _ enabled: Bool) {
        if enabled, !sources.contains(source) {
            sources.append(source)
        } else if !enabled {
            sources.removeAll { $0 == source }
        }
    }

    mutating func replaceSources(_ updated: [NativeMediaBarRatingSource]) {
        var seen = Set<NativeMediaBarRatingSource>()
        sources = updated.filter { seen.insert($0).inserted }
    }

    mutating func recordCompanionSave() { sourceRevision = UUID() }

    mutating func move(_ source: NativeMediaBarRatingSource, by offset: Int) {
        guard let position = sources.firstIndex(of: source), sources.indices.contains(position + offset) else { return }
        sources.swapAt(position, position + offset)
    }
}

struct NativeMediaBarRatingPresentation {
    struct Score: Identifiable {
        let source: NativeMediaBarRatingSource
        let value: Double
        var id: NativeMediaBarRatingSource { source }

        func text(locale: Locale) -> String {
            if source.maximum == 100 {
                return (Double(Int(value)) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
            }
            return value.formatted(.number.precision(.fractionLength(1)).locale(locale))
        }

        func accessibilityDescription(locale: Locale) -> String {
            var label = source.label
            label.locale = locale
            let name = String(localized: label)
            let score = text(locale: locale)
            if source.maximum == 100 {
                return String(localized: "\(name), \(score)", locale: locale)
            }
            return String(localized: "\(name), \(score) out of \(source.maximum)", locale: locale)
        }
    }

    let scores: [Score]
    let showsLabels: Bool
    let showsBadges: Bool

    init?(slide: NativeMediaBarSlide, mode: NativeMediaBarMode, options: NativeMediaBarRatingPreferences,
          additional: MediaBarMDBListClient.Scores = [:]) {
        guard mode.supportsRatings else { return nil }
        let core = slide.localItem.flatMap(NativeTitleRatings.init(item:))
        let order = options.enablesAdditionalRatings ? options.sources : NativeMediaBarRatingSource.coreOrder
        let chosen = order.compactMap { source -> Score? in
            let companion = options.enablesAdditionalRatings ? additional[source] : nil
            let value: Double? = switch source {
            case .community: core?.community
            case .critics: core?.critic ?? companion
            default: companion
            }
            guard let value, source.accepts(value) else { return nil }
            return Score(source: source, value: value)
        }
        guard !chosen.isEmpty else { return nil }
        scores = chosen
        showsLabels = mode.supportsRatingLabels && options.showsLabels
        showsBadges = mode.supportsRatingBadges && options.showsBadges
    }

    func accessibilityDescription(locale: Locale) -> String {
        scores.map { $0.accessibilityDescription(locale: locale) }.joined(separator: ", ")
    }
}

struct NativeMediaBarRatingsRow: View {
    let presentation: NativeMediaBarRatingPresentation
    @Environment(\.locale) private var locale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { chips }
            if presentation.scores.count <= 2 {
                VStack(alignment: .leading, spacing: 4) { chips }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: presentation.showsLabels ? 92 : 58), spacing: 6)], spacing: 4) {
                    chips
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityHidden(true)
    }

    private var chips: some View {
        ForEach(presentation.scores) { score in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: score.source.icon)
                    Text(score.text(locale: locale)).monospacedDigit()
                }
                .nativeThemeFont(.caption, weight: .semibold)
                if presentation.showsLabels {
                    Text(score.source.label).nativeThemeFont(.caption2, weight: .medium).lineLimit(1)
                }
            }
            .padding(.horizontal, presentation.showsBadges ? 8 : 0)
            .padding(.vertical, presentation.showsBadges ? 4 : 0)
            .background {
                if presentation.showsBadges {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.thinMaterial)
                        .environment(\.colorScheme, .dark)
                }
            }
        }
    }
}

func nativeMediaBarAccessibilityValue(release: NativeMediaBarReleaseBadge?, ratings: NativeMediaBarRatingPresentation?,
                                      playingTrailer: Bool, locale: Locale) -> String {
    [release?.accessibilityDescription, ratings?.accessibilityDescription(locale: locale),
     playingTrailer ? String(localized: "Trailer playing", locale: locale) : nil]
        .compactMap { $0 }.joined(separator: ", ")
}
