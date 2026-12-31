import Foundation

enum SettingsSearchIndex {
    enum Route: String {
        case account, profilePIN, quickConnect, serverPassword, serverMessages, certificate, remoteControl, moonbaseAddress
        case administration, family, calendar, libraryCollectionGrouping, libraryPosterPresentation
        case appearance, personalRating, appTheme, themeStore, homeRows, mediaBar, mediaBarSources, detailStyle, detailSections, screensaver, topShelf
        case downloads, playback, videoTimeline, musicPlaybackTime, cinemaMode, skipBack, skipSegments, subtitles, edl, nextUpTimeout, nextAirDate, watchParties, syncPlay, about
        case secondarySubtitles, subtitleDownloadLanguages, replaceCreditsWithNextUp, skipAutoHide, playerZoomMode, clickpadSeeking, playerButtons

        var symbol: String {
            switch self {
            case .account, .profilePIN, .serverPassword: "person.crop.circle"
            case .quickConnect: "number"
            case .serverMessages: "envelope"
            case .certificate: "checkmark.shield"
            case .remoteControl: "appletvremote.gen4"
            case .moonbaseAddress: "network"
            case .administration: "server.rack"
            case .family: "person.2.fill"
            case .libraryCollectionGrouping, .libraryPosterPresentation: "rectangle.stack"
            case .calendar: "calendar"
            case .appearance, .personalRating, .appTheme, .themeStore, .detailStyle: "paintpalette"
            case .homeRows, .mediaBar, .mediaBarSources, .detailSections: "rectangle.grid.1x2"
            case .screensaver: "rectangle.on.rectangle"
            case .topShelf: "tv"
            case .downloads: "arrow.down.circle"
            case .subtitles, .secondarySubtitles: "captions.bubble"
            case .subtitleDownloadLanguages: "captions.bubble.fill"
            case .skipBack: "gobackward"
            case .skipSegments, .skipAutoHide, .edl: "forward.end"
            case .videoTimeline, .playerButtons: "slider.horizontal.3"
            case .playerZoomMode: "aspectratio"
            case .clickpadSeeking: "appletvremote.gen4"
            case .musicPlaybackTime: "music.note"
            case .playback, .cinemaMode, .nextUpTimeout, .replaceCreditsWithNextUp, .nextAirDate: "play.circle"
            case .watchParties, .syncPlay: "person.2.wave.2"
            case .about: "info.circle"
            }
        }
    }

    struct Scope {
        enum Platform { case mobile, tv }
        enum Feature: Hashable {
            case administration, serverMessages, certificate, moonbaseAddress, calendar, screensaver, libraryCollectionGrouping, detailSections
            case watchParties, syncPlay, nextUp, nextAirDate, replaceCreditsWithNextUp, skipAutoHide, libraryPosterPresentation
        }

        let profileRevision: UUID
        var kind: ServerKind? = nil
        var demo = false
        var kidsMode = false
        let platform: Platform
        var phoneSecondarySubtitles = false
        var phoneSubtitleDownloadLanguages = false
        var phonePlayerButtons = false
        var phoneCreditsNextUp = false
        var phoneSkipAutoHide = false
        var verified: Set<Feature> = []

        func permits(_ route: Route) -> Bool {
            guard !kidsMode else { return false }
            switch route {
            case .account, .profilePIN, .mediaBarSources: return kind != nil
            case .quickConnect, .edl: return demo || kind == .jellyfin
            case .serverPassword, .remoteControl, .personalRating: return kind != nil && kind != .plex
            case .serverMessages: return kind != nil && verified.contains(.serverMessages)
            case .certificate: return kind != nil && platform == .mobile && verified.contains(.certificate)
            case .moonbaseAddress: return kind == .plex && verified.contains(.moonbaseAddress)
            case .administration: return kind != nil && kind != .plex && verified.contains(.administration)
            case .family: return demo || kind != nil
            case .libraryCollectionGrouping:
                return kind == .jellyfin && !demo && verified.contains(.libraryCollectionGrouping)
            case .libraryPosterPresentation:
                return platform == .mobile && kind == .jellyfin && !demo && verified.contains(.libraryPosterPresentation)
            case .detailSections: return kind == .jellyfin && !demo && verified.contains(.detailSections)
            case .calendar: return kind != nil && verified.contains(.calendar)
            case .screensaver: return verified.contains(.screensaver)
            case .topShelf, .playerZoomMode, .clickpadSeeking: return platform == .tv && kind == .jellyfin && !demo
            case .playerButtons: return (platform == .tv || phonePlayerButtons) && kind == .jellyfin && !demo
            case .secondarySubtitles: return (platform == .tv || phoneSecondarySubtitles) && kind == .jellyfin && !demo
            case .subtitleDownloadLanguages: return (platform == .tv || phoneSubtitleDownloadLanguages) && kind == .jellyfin && !demo
            case .skipAutoHide:
                return (platform == .tv || phoneSkipAutoHide) && kind == .jellyfin && !demo && verified.contains(.skipAutoHide)
            case .downloads: return platform == .mobile
            case .videoTimeline, .musicPlaybackTime: return platform == .mobile && (demo || kind != nil)
            case .cinemaMode: return demo || CinemaModePlan.supports(kind)
            case .nextUpTimeout: return verified.contains(.nextUp)
            case .replaceCreditsWithNextUp:
                return (platform == .tv || phoneCreditsNextUp) && kind == .jellyfin && !demo && verified.contains(.nextUp)
                    && verified.contains(.replaceCreditsWithNextUp)
            case .nextAirDate: return verified.contains(.nextUp) && verified.contains(.nextAirDate)
            case .watchParties: return verified.contains(.watchParties)
            case .syncPlay: return verified.contains(.syncPlay)
            default: return true
            }
        }

        func allows(_ selection: Selection) -> Bool {
            selection.profileRevision == profileRevision && permits(selection.result.route)
        }
    }

    struct Entry: Identifiable {
        let id: String
        let title: LocalizedStringResource
        let route: Route
        let breadcrumbs: [LocalizedStringResource]
        let keywords: String
        let anchor: String?

        init(_ id: String, _ title: LocalizedStringResource, _ route: Route, _ breadcrumbs: [LocalizedStringResource] = [],
             keywords: String = "", anchor: String? = nil) {
            self.id = id
            self.title = title
            self.route = route
            self.breadcrumbs = breadcrumbs
            self.keywords = keywords
            self.anchor = anchor
        }

        func breadcrumb(locale: Locale) -> String {
            breadcrumbs.map { SettingsSearchIndex.localized($0, locale: locale) }.joined(separator: " › ")
        }
    }

    struct Selection: Identifiable, Hashable {
        let result: Entry
        let profileRevision: UUID
        var id: String { result.id }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.profileRevision == rhs.profileRevision }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(profileRevision)
        }
    }

    private static let entries: [Entry] = [
        .init("accounts", "Account", .account, keywords: "profiles sign in switch add server login"),
        .init("switch-account", "Switch or Add Account", .account, ["Account"], keywords: "sign in login", anchor: "switch-account"),
        .init("startup", "On Launch", .account, ["Account"], keywords: "startup default automatic choose profile", anchor: "startup"),
        .init("profile-pin", "Profile PIN", .profilePIN, ["Account"], keywords: "lock passcode authentication"),
        .init("quick-connect", "Quick Connect", .quickConnect, ["Account"], keywords: "jellyfin login code sign in"),
        .init("server-password", "Require Server Password", .serverPassword, ["Account"], keywords: "reauthenticate sign in", anchor: "server-password"),
        .init("server-messages", "Show Server Messages on Home", .serverMessages, ["Account"], keywords: "notifications inbox", anchor: "server-messages"),
        .init("certificate", "Client Certificate", .certificate, ["Account"], keywords: "TLS identity HTTPS authentication"),
        .init("remote-control", "Remote Control", .remoteControl, ["Account"], keywords: "controller sessions"),
        .init("moonbase-address", "Moonbase Address", .moonbaseAddress, ["Account"], keywords: "plex companion host server address"),
        .init("administration", "Server Administration", .administration, ["Server"], keywords: "admin server dashboard users plugins backups scheduled tasks"),
        .init("kids-mode", "Kids Mode", .family, ["Family"], keywords: "parental controls child restrictions"),
        .init("calendar", "Calendar Settings", .calendar, keywords: "release schedule sonarr radarr reminders"),
        .init("library-group-collections", "Group Items into Collections", .libraryCollectionGrouping, ["Libraries"],
              keywords: "movie series box set collapse grouping default"),
        .init("library-watch-progress", "Hide Watch Progress", .libraryPosterPresentation, ["Libraries"],
              keywords: "movie series viewing playback progress poster overlay", anchor: "library-watch-progress"),
        .init("library-unwatched-count", "Hide Unwatched Count", .libraryPosterPresentation, ["Libraries"],
              keywords: "show series episode unwatched badge poster overlay", anchor: "library-unwatched-count"),
        .init("appearance", "Appearance", .appearance, keywords: "dark mode light mode display system colors", anchor: "appearance"),
        .init("app-theme", "App Theme", .appTheme, ["Appearance"], keywords: "built-in themes colors background"),
        .init("theme-store", "Theme Store", .themeStore, ["Appearance"], keywords: "community browser themes import saved install"),
        .init("home-rows", "Home Rows", .homeRows, ["Appearance"], keywords: "cover flow carousel classic modern shelves layout"),
        .init("media-bar", "Media Bar", .mediaBar, ["Appearance"], keywords: "home featured banner hero auto advance trailer preview ratings"),
        .init("media-bar-sources", "Media Bar Sources", .mediaBarSources, ["Appearance", "Media Bar"], keywords: "home featured libraries lists"),
        .init("top-shelf", "Top Shelf", .topShelf, ["Apple TV Home Screen"], keywords: "latest media app banner launcher"),
        .init("detail-style", "Detail Style", .detailStyle, ["Appearance"], keywords: "title layout quick look"),
        .init("detail-sections", "Details Sections", .detailSections, ["Appearance"],
              keywords: "title detail sections visibility cast directors writers studios extras similar reviews"),
        .init("personal-rating", "Personal Rating Style", .personalRating, ["Appearance"], keywords: "stars thumbs", anchor: "personal-rating"),
        .init("screensaver", "Screensaver", .screensaver, ["Appearance"], keywords: "idle background reduce motion stationary accessibility"),
        .init("downloads", "Download Settings", .downloads, ["Downloads"], keywords: "offline data files smart episodes"),
        .init("wifi-downloads", "Wi-Fi Only Downloads", .downloads, ["Downloads", "Network"], keywords: "wifi network cellular mobile data"),
        .init("download-quality", "Default Download Quality", .downloads, ["Downloads"], keywords: "offline bitrate original"),
        .init("download-storage", "Storage Limit", .downloads, ["Downloads", "Storage"], keywords: "offline capacity space"),
        .init("download-concurrency", "Concurrent Downloads", .downloads, ["Downloads", "Transfers"], keywords: "queue parallel simultaneous transfers"),
        .init("playback", "Playback", .playback, keywords: "player video streaming"),
        .init("player-buttons", "Player Buttons", .playerButtons, ["Playback"],
              keywords: "show hide playback speed information zoom quality favorite controls"),
        .init("clickpad-seeking", "Allow Clickpad Seeking", .clickpadSeeking, ["Playback"],
              keywords: "Apple TV Siri Remote arrows controls visible paused"),
        .init("player-zoom-mode", "Player Zoom Mode", .playerZoomMode, ["Playback"],
              keywords: "video fit framing zoom crop aspect ratio stretch"),
        .init("video-timeline", "Video Timeline", .videoTimeline, ["Playback"],
              keywords: "playback time display layout video clock elapsed remaining ends at scrubber progress bar"),
        .init("music-playback-time", "Music Playback Time", .musicPlaybackTime, ["Playback"],
              keywords: "track duration remaining ends at seek bar", anchor: "music-playback-time"),
        .init("cinema-mode", "Cinema Mode", .cinemaMode, ["Playback"], keywords: "pre-roll preroll trailers", anchor: "cinema-mode"),
        .init("resume", "Resume from Last Position", .playback, ["Playback"], keywords: "continue watching bookmark seek", anchor: "resume"),
        .init("resume-rewind", "Resume Rewind", .playback, ["Playback"], keywords: "continue watching backward", anchor: "resume-rewind"),
        .init("unpause-rewind", "Unpause Rewind", .playback, ["Playback"], keywords: "pause backward", anchor: "unpause-rewind"),
        .init("skip-back", "Skip Back Length", .skipBack, ["Playback"], keywords: "seek seconds rewind backward", anchor: "skip-back"),
        .init("skip-forward", "Skip Forward Length", .playback, ["Playback"], keywords: "seek seconds fast-forward", anchor: "skip-forward"),
        .init("skip-segments", "Skip Segments", .skipSegments, ["Playback"], keywords: "intro credits markers opening ending"),
        .init("skip-auto-hide", "Auto Hide Skip Button", .skipAutoHide, ["Playback", "Skip Segments"],
              keywords: "auto dismiss skip intro skip button credits"),
        .init("subtitles", "Subtitle Appearance", .subtitles, ["Playback"], keywords: "accessibility closed captions font size color contrast HDR"),
        .init("subtitle-download-languages", "Subtitle Download Languages", .subtitleDownloadLanguages, ["Playback"],
              keywords: "captions remote search automatic preferred languages"),
        .init("secondary-subtitles", "Secondary Subtitles", .secondarySubtitles, ["Playback"],
              keywords: "dual subtitles two captions external preferred language"),
        .init("autoplay", "Autoplay Next Episode", .playback, ["Playback"], keywords: "automation continue next up", anchor: "autoplay"),
        .init("next-up-display", "Next Up Display", .playback, ["Playback"], keywords: "preview minimal extended card", anchor: "next-up-display"),
        .init("next-up-timeout", "Next Up Timeout", .nextUpTimeout, ["Playback"], keywords: "countdown timer seconds", anchor: "next-up-timeout"),
        .init("replace-credits-with-next-up", "Replace Skip Credits with Next Up", .replaceCreditsWithNextUp, ["Playback"],
              keywords: "outro ending automation episode", anchor: "replace-credits-with-next-up"),
        .init("next-air-date", "Next Air Date at End", .nextAirDate, ["Playback"], keywords: "upcoming episode schedule reminders", anchor: "next-air-date"),
        .init("still-watching", "Still Watching Prompt", .playback, ["Playback"], keywords: "autoplay pause inactivity", anchor: "still-watching"),
        .init("edl", "Apply Jellyfin Edit Decision Lists", .edl, ["Playback"], keywords: "edl cuts commercial edits", anchor: "edl"),
        .init("streaming-quality", "Maximum Streaming Quality", .playback, ["Playback"], keywords: "bitrate bandwidth transcode mbps", anchor: "streaming-quality"),
        .init("watch-parties", "Watch Parties", .watchParties, ["Playback"], keywords: "shared watch together group"),
        .init("syncplay", "SyncPlay", .syncPlay, ["Playback"], keywords: "watch together synchronized groups"),
        .init("about", "About", .about, keywords: "version moonfin github source")
    ]

    static func results(matching input: String, scope: Scope, locale: Locale) -> [Entry] {
        let tokens = normalized(input, locale: locale).split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return [] }
        let query = tokens.joined(separator: " ")
        return entries.enumerated().compactMap { order, entry -> (entry: Entry, score: Int, order: Int)? in
            guard scope.permits(entry.route) else { return nil }
            let title = normalized(localized(entry.title, locale: locale), locale: locale)
            let breadcrumb = entry.breadcrumb(locale: locale)
            let keywords = entry.route == .playerButtons && scope.platform == .mobile
                ? "show hide playback speed information info quality bitrate controls" : entry.keywords
            let haystack = title + " " + normalized(breadcrumb + " " + keywords, locale: locale)
            guard tokens.allSatisfy({ haystack.contains($0) }) else { return nil }
            let score = title.hasPrefix(query) ? 3 : title.contains(query) ? 2 : 1
            return (entry, score, order)
        }.sorted { left, right in
            left.score == right.score ? left.order < right.order : left.score > right.score
        }.prefix(30).map(\.entry)
    }

    private static func localized(_ title: LocalizedStringResource, locale: Locale) -> String {
        var title = title
        title.locale = locale
        return String(localized: title)
    }

    private static func normalized(_ text: String, locale: Locale) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }
}
