import SwiftUI

struct NativeMediaBarRatingPreferences: Codable, Equatable {
    var showsLabels = true
    var showsBadges = true
}

struct NativeMediaBarRatingPresentation {
    let ratings: NativeTitleRatings
    let showsLabels: Bool
    let showsBadges: Bool

    init?(slide: NativeMediaBarSlide, mode: NativeMediaBarMode, options: NativeMediaBarRatingPreferences) {
        guard mode.supportsRatings, let item = slide.localItem, let ratings = NativeTitleRatings(item: item) else { return nil }
        self.ratings = ratings
        showsLabels = mode.supportsRatingLabels && options.showsLabels
        showsBadges = mode.supportsRatingBadges && options.showsBadges
    }

    func communityText(locale: Locale) -> String? {
        ratings.community?.formatted(.number.precision(.fractionLength(1)).locale(locale))
    }

    func criticText(locale: Locale) -> String? {
        ratings.critic.map { (Double(Int($0)) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)) }
    }

    func accessibilityDescription(locale: Locale) -> String {
        var items: [String] = []
        if let score = communityText(locale: locale) {
            items.append(String(localized: "Community Rating, \(score) out of 10", locale: locale))
        }
        if let score = criticText(locale: locale) {
            items.append(String(localized: "Critic Rating, \(score)", locale: locale))
        }
        return items.joined(separator: ", ")
    }
}

struct NativeMediaBarRatingsRow: View {
    let presentation: NativeMediaBarRatingPresentation
    @Environment(\.locale) private var locale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { scores }
            VStack(alignment: .leading, spacing: 4) { scores }
        }
        .foregroundStyle(.white)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var scores: some View {
        if let score = presentation.communityText(locale: locale) {
            chip("Community Rating", score: score, icon: "star.fill")
        }
        if let score = presentation.criticText(locale: locale) {
            chip("Critic Rating", score: score, icon: "checkmark.seal.fill")
        }
    }

    private func chip(_ label: LocalizedStringKey, score: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(score).monospacedDigit()
            }
            .nativeThemeFont(.caption, weight: .semibold)
            if presentation.showsLabels {
                Text(label).nativeThemeFont(.caption2, weight: .medium)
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

func nativeMediaBarAccessibilityValue(release: NativeMediaBarReleaseBadge?, ratings: NativeMediaBarRatingPresentation?,
                                      playingTrailer: Bool, locale: Locale) -> String {
    [release?.accessibilityDescription, ratings?.accessibilityDescription(locale: locale),
     playingTrailer ? String(localized: "Trailer playing", locale: locale) : nil]
        .compactMap { $0 }.joined(separator: ", ")
}
