import Foundation

struct PlaybackEpisodeTrackSelection: Equatable {
    enum Subtitle: Equatable {
        case off
        case track(PlaybackEpisodeTrackIdentity)
        case plexEmbedded(PlaybackEpisodeTrackIdentity)
    }

    var audio: PlaybackEpisodeTrackIdentity?
    var subtitle: Subtitle?

    var isEmpty: Bool { audio == nil && subtitle == nil }
}

struct PlaybackEpisodeTrackIdentity: Hashable, Sendable {
    let language: String
    let title: String?
    let isForced: Bool

    init?(language: String?, title: String?, isForced: Bool = false) {
        guard let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty else { return nil }
        let canonical = Locale.canonicalLanguageIdentifier(from: language)
        guard let code = Locale.Language(identifier: canonical).languageCode?.identifier.lowercased(),
              !["und", "mul", "mis", "zxx"].contains(code) else { return nil }
        self.language = code
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        self.isForced = isForced
    }

    static func namesForcedSubtitles(_ title: String?) -> Bool {
        title?.range(of: #"(?<!non[\s-])\bforced\b"#, options: [.caseInsensitive, .regularExpression]) != nil
    }

    func match<ID>(in candidates: [(id: ID, track: Self)]) -> ID? {
        let sameKind = candidates.filter { $0.track.language == language && $0.track.isForced == isForced }
        if let title, !title.isEmpty {
            let sameTitle = sameKind.filter { $0.track.title == title }
            if !sameTitle.isEmpty { return sameTitle.count == 1 ? sameTitle.first?.id : nil }
        }
        return sameKind.count == 1 ? sameKind.first?.id : nil
    }
}
