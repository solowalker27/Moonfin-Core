import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class PlaybackUpcomingEpisodeTests: XCTestCase {
    func testUsesTheAuthorizedParentAndSonarrOnlyWithA90DayLocalWindow() async throws {
        let lookup = try XCTUnwrap(makeLookup(kind: .emby))
        var requests: [URLRequest] = []
        var displayCalendar = Calendar(identifier: .buddhist)
        displayCalendar.timeZone = calendar.timeZone
        let answer = try await lookup.load(now: instant("2026-12-07T03:00:00Z"), calendar: displayCalendar,
                                           isCurrent: { true }) { request in
            requests.append(request)
            switch request.url?.path {
            case "/scope/Moonfin/Ping": return self.enabled
            case "/scope/Users/viewer/Items/series": return self.parent
            case "/scope/Moonfin/Seerr/Sonarr/Calendar":
                return self.rows([
                    self.row(tvdb: 972, utc: "2026-12-07T06:00:00Z", name: "Wrong Episode TVDB"),
                    self.row(utc: "2026-12-06T05:59:59Z", name: "Yesterday Local"),
                    self.row(utc: "2026-12-06T06:01:00Z", name: "Today Local"),
                    self.row(utc: "2026-12-07T06:01:00Z", name: "Tomorrow Local"),
                ])
            default: return Data()
            }
        }
        XCTAssertEqual(answer?.title, "Today Local")
        XCTAssertEqual(answer?.season, 1)
        XCTAssertEqual(answer?.episode, 2)
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET"])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization")?.components(separatedBy: " ").first },
                       ["MediaBrowser", "Emby", "MediaBrowser"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"viewer-token\"") == true })
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(requests[1].url), resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "Fields", value: "ProviderIds")])
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(requests.last?.url), resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "start", value: "2026-12-06"), URLQueryItem(name: "end", value: "2027-03-06")])
    }

    func testAcceptsImmediateNextSeasonAndFallsBackToSeriesNameForTBAButRejectsNumberGaps() async throws {
        let lookup = try XCTUnwrap(makeLookup())
        let now = instant("2026-12-07T03:00:00Z")
        let invalid = rows([row(utc: "2026-12-07T08:00:00Z", season: 1, episode: 3),
                            row(utc: "2026-12-08T08:00:00Z", season: 2, episode: 1)])
        let distant = try await lookup.load(now: now, calendar: calendar, isCurrent: { true }) { request in
            self.fixture(request, calendar: invalid)
        }
        XCTAssertNil(distant, "Flutter uses the earliest matching series airing and rejects it if it does not follow.")
        let exact = rows([["airDateUtc": false], row(utc: "invalid", date: "2026-12-07"),
                          row(utc: "2026-12-08T08:00:00Z", season: 2, episode: 1, name: "TBA")])
        let result = try await lookup.load(now: now, calendar: calendar, isCurrent: { true }) { request in
            self.fixture(request, calendar: exact)
        }
        XCTAssertEqual(result?.title, "Local Show")
        XCTAssertEqual(result?.season, 2)
        XCTAssertEqual(result?.episode, 1)
    }

    func testRejectsUnavailableSeerrMissingOrMismatchedParentAndPlex() async throws {
        XCTAssertNil(makeLookup(kind: .plex))
        let lookup = try XCTUnwrap(makeLookup())
        for (ping, detail, expectedReads) in [
            (Data(#"{"seerrEnabled":true,"settingsSyncEnabled":false,"tmdbAvailable":false}"#.utf8), parent, 1),
            (Data(#"{"seerrEnabled":true,"installed":false}"#.utf8), parent, 1),
            (Data(#"{"calendarAvailable":true,"tmdbAvailable":false}"#.utf8), parent, 1),
            (enabled, Data(#"{"Id":"foreign-series","Name":"Wrong Parent","Type":"Series","ProviderIds":{"Tvdb":"574"}}"#.utf8), 2),
            (enabled, Data(#"{"Id":"series","Name":"Wrong Type","Type":"Movie","ProviderIds":{"Tvdb":"574"}}"#.utf8), 2),
            (enabled, Data(#"{"Id":"series","Name":"No TVDB","Type":"Series","ProviderIds":{"Tvdb":"0"}}"#.utf8), 2),
        ] {
            var requests = 0
            let result = try await lookup.load(isCurrent: { true }) { _ in
                requests += 1
                return requests == 1 ? ping : detail
            }
            XCTAssertNil(result)
            XCTAssertEqual(requests, expectedReads)
        }
    }

    func testScopeAndQueueChangesPreventLaterRequestsOrStaleResults() async throws {
        let lookup = try XCTUnwrap(makeLookup())
        for changedAfter in 0...3 {
            var requests = 0
            var selectionRevision = UUID()
            let startingRevision = selectionRevision
            if changedAfter == 0 { selectionRevision = UUID() }
            let result = try await lookup.load(now: instant("2026-12-07T03:00:00Z"), calendar: calendar,
                                               isCurrent: { selectionRevision == startingRevision }) { request in
                requests += 1
                if requests == changedAfter { selectionRevision = UUID() }
                return self.fixture(request, calendar: self.rows([self.row(utc: "2026-12-08T08:00:00Z")]))
            }
            XCTAssertNil(result)
            XCTAssertEqual(requests, changedAfter, "No further requests or committed result are allowed after profile or queue invalidation.")
        }
    }

    func testReminderRequiresCapabilityAndTheAuthorizedParentTVDB() async throws {
        let lookup = try XCTUnwrap(makeLookup(kind: .emby))
        let parsed = instant("2026-12-09T06:00:00Z")
        for (calendarAvailable, reminderEnabled, hasTVDB) in [(true, true, true), (true, false, true), (true, true, false), (false, true, true)] {
            let ping = try JSONSerialization.data(withJSONObject: [
                "CalendarAvailable": calendarAvailable, "CalendarReminders": reminderEnabled,
                "SeerrEnabled": false, "TmdbAvailable": true,
            ])
            var providerIDs = ["Tmdb": "734", "Imdb": "tt0000734"]
            if hasTVDB { providerIDs["TVDB"] = "574" }
            let detail = try JSONSerialization.data(withJSONObject: [
                "Id": "series", "Type": "Series", "Name": "Authorized Series", "ProviderIds": providerIDs,
            ])
            var reads: [String] = []
            let result = try await lookup.load(now: instant("2026-12-07T03:00:00Z"), calendar: calendar,
                                               isCurrent: { true }) { request in
                let path = try XCTUnwrap(request.url?.path)
                reads.append(path)
                switch path {
                case "/scope/Moonfin/Ping": return ping
                case "/scope/Users/viewer/Items/series": return detail
                case "/scope/Moonfin/Tmdb/NextEpisode":
                    return Data(#"{"success":true,"airDate":"2026-12-09","seasonNumber":1,"episodeNumber":2,"name":"TBA"}"#.utf8)
                default:
                    XCTFail("The lookup must never read or write reminders before presenting the card.")
                    return Data()
                }
            }
            let upcoming = try XCTUnwrap(result)
            XCTAssertEqual(upcoming.title, "Local Show")
            XCTAssertEqual(reads.count, 3)
            if calendarAvailable && reminderEnabled && hasTVDB {
                let reminder = try XCTUnwrap(upcoming.reminder)
                XCTAssertEqual(reminder.date, parsed)
                XCTAssertNil(reminder.subtitle)
                XCTAssertEqual(reminder.title, "Authorized Series")
                XCTAssertEqual(reminder.reminderKey, "episode:574:1:2")
                let client = ReleaseCalendarClient(server: MediaServer(session: lookup.episode.profile))
                let create = try client.request(.createReminder(entry: reminder))
                let list = try client.request(.reminders)
                let remove = try client.request(.removeReminder(key: try XCTUnwrap(reminder.reminderKey)))
                XCTAssertEqual([list, create, remove].map(\.httpMethod), ["GET", "POST", "DELETE"])
                XCTAssertEqual(create.url?.path, "/scope/Moonfin/Calendar/Reminders")
                XCTAssertEqual(remove.url?.path, "/scope/Moonfin/Calendar/Reminders/episode:574:1:2")
                XCTAssertTrue([list, create, remove].allSatisfy {
                    let authorization = $0.value(forHTTPHeaderField: "Authorization")
                    return authorization?.hasPrefix("MediaBrowser ") == true
                        && authorization?.contains("Token=\"viewer-token\"") == true
                })
                let payload = try JSONSerialization.jsonObject(with: XCTUnwrap(create.httpBody)) as? [String: Any]
                XCTAssertEqual(payload?["tmdbId"] as? Int, 734)
                XCTAssertEqual(payload?["imdbId"] as? String, "tt0000734")
            } else {
                XCTAssertNil(upcoming.reminder)
            }
        }
    }

    func testReleaseReminderPreferenceDefaultsOnAndPersistsOnlyForTheSelectedAccount() {
        var preferences = ReleaseCalendarPreferences(data: Data(#"{"viewer":{"showsNavigation":false}}"#.utf8))
        var viewer = preferences.options(accountID: "viewer")
        XCTAssertTrue(viewer.offersReminders)
        XCTAssertFalse(viewer.showsNavigation)
        viewer.offersReminders = false
        preferences.save(viewer, accountID: "viewer")
        let reopened = ReleaseCalendarPreferences(data: preferences.data)
        XCTAssertFalse(reopened.options(accountID: "viewer").offersReminders)
        XCTAssertTrue(reopened.options(accountID: "other-viewer").offersReminders)
    }

    func testProfilePlaybackIdentityCannotBeSubstituted() throws {
        let source = session(kind: .jellyfin)
        let current = playback(source)
        let other = session(kind: .jellyfin, userID: "different-viewer")
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: current, session: other))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: current, session: session(kind: .jellyfin, token: "other-token")))
        let authorized = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: current, session: source))
        XCTAssertNotNil(PlaybackUpcomingEpisodeLookup(episode: authorized))
    }

    func testTMDbFallbackUsesTheParentProviderIdentityAndParsesADateOnTheLocalDay() async throws {
        let lookup = try XCTUnwrap(makeLookup(kind: .emby))
        let now = instant("2026-12-07T03:00:00Z")
        for mode in ["empty", "denied", "disabled", "noTVDB"] {
            var requests: [URLRequest] = []
            let result = try await lookup.load(now: now, calendar: calendar, isCurrent: { true }) { request in
                requests.append(request)
                switch request.url?.path {
                case "/scope/Moonfin/Ping" where mode == "disabled":
                    return Data(#"{"Installed":true,"SeerrEnabled":false}"#.utf8)
                case "/scope/Users/viewer/Items/series" where mode == "noTVDB":
                    return Data(#"{"Id":"series","Type":"Series","Name":"Local Show","ProviderIds":{"Tmdb":"734"}}"#.utf8)
                case "/scope/Moonfin/Seerr/Sonarr/Calendar" where mode == "denied":
                    throw MediaServerError.http(403)
                default:
                    return self.fallbackFixture(request)
                }
            }
            let airing = try XCTUnwrap(result, "Expected the authorized fallback when Sonarr was \(mode).")
            XCTAssertEqual(airing.title, "The Harbor Returns")
            XCTAssertEqual(airing.date, instant("2026-12-07T06:00:00Z"))
            let proxy = try XCTUnwrap(requests.last)
            XCTAssertEqual(proxy.url?.path, "/scope/Moonfin/Tmdb/NextEpisode")
            XCTAssertEqual(URLComponents(url: try XCTUnwrap(proxy.url), resolvingAgainstBaseURL: false)?.queryItems,
                           [URLQueryItem(name: "tmdbId", value: "734")])
            XCTAssertTrue(proxy.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
            XCTAssertTrue(proxy.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"viewer-token\"") == true)
            XCTAssertEqual(requests.filter { $0.url?.path.contains("Sonarr") == true }.count, ["disabled", "noTVDB"].contains(mode) ? 0 : 1)
        }
    }

    func testSonarrKeepsPrecedenceForBothAdjacentAndNonAdjacentEarliestAirings() async throws {
        let lookup = try XCTUnwrap(makeLookup())
        for nextNumber in [2, 3] {
            var calls: [String] = []
            let date = try await lookup.load(now: instant("2026-12-07T03:00:00Z"), calendar: calendar, isCurrent: { true }) { request in
                calls.append(request.url?.path ?? "")
                return self.fallbackFixture(request, sonarr: self.rows([
                    self.row(utc: "2026-12-07T08:00:00Z", episode: nextNumber, name: "Sonarr First"),
                    self.row(utc: "2026-12-08T08:00:00Z", episode: 2, name: "Sonarr Later"),
                ]))
            }
            XCTAssertEqual(date?.title, nextNumber == 2 ? "Sonarr First" : nil)
            XCTAssertEqual(calls, ["/scope/Moonfin/Ping", "/scope/Users/viewer/Items/series", "/scope/Moonfin/Seerr/Sonarr/Calendar"])
        }
    }

    func testTMDbRejectsWrongNumbersPastMalformedAndNegativeResults() async throws {
        let lookup = try XCTUnwrap(makeLookup())
        let now = instant("2026-12-07T03:00:00Z")
        for bad in [
            #"{"success":false,"airDate":"2026-12-07","seasonNumber":1,"episodeNumber":2}"#,
            #"{"success":true,"airDate":"2026-12-05","seasonNumber":1,"episodeNumber":2}"#,
            #"{"success":true,"airDate":"2026-12-07","seasonNumber":1,"episodeNumber":3}"#,
            #"{"success":true,"airDate":"2026-12-07","seasonNumber":3,"episodeNumber":1}"#,
            #"{"success":true,"airDate":"2026-13-07","seasonNumber":1,"episodeNumber":2}"#,
            #"{"success":true,"airDate":"2026-12-07","episodeNumber":2}"#,
            #"{"success":true,"airDate":"2026-12-07","seasonNumber":1,"episodeNumber":"two"}"#,
        ] {
            var requestedProxy = false
            let result = try await lookup.load(now: now, calendar: calendar, isCurrent: { true }) { request in
                requestedProxy = requestedProxy || request.url?.path == "/scope/Moonfin/Tmdb/NextEpisode"
                return self.fallbackFixture(request, tmdb: Data(bad.utf8))
            }
            XCTAssertTrue(requestedProxy)
            XCTAssertNil(result)
        }
    }

    func testInvalidationBeforeOrDuringTMDbNeverPublishesItsResult() async throws {
        let lookup = try XCTUnwrap(makeLookup())
        for invalidatedAt in ["/scope/Moonfin/Seerr/Sonarr/Calendar", "/scope/Moonfin/Tmdb/NextEpisode"] {
            var authorized = true
            var paths: [String] = []
            let result = try await lookup.load(now: instant("2026-12-07T03:00:00Z"), calendar: calendar,
                                               isCurrent: { authorized }) { request in
                let path = request.url?.path ?? ""
                paths.append(path)
                if path == invalidatedAt { authorized = false }
                return self.fallbackFixture(request)
            }
            XCTAssertEqual(paths.last, invalidatedAt)
            XCTAssertNil(result)
        }
    }

    func testExplicitSonarrSignOutLeavesOnlyTheSeparatelyAuthorizedTMDbProxy() async throws {
        let lookup = try XCTUnwrap(makeLookup())
        var paths: [String] = []
        let airing = try await lookup.load(now: instant("2026-12-07T03:00:00Z"), calendar: calendar,
                                           allowsSonarr: false, isCurrent: { true }) { request in
            paths.append(request.url?.path ?? "")
            return self.fallbackFixture(request)
        }
        XCTAssertEqual(airing?.title, "The Harbor Returns")
        XCTAssertEqual(paths, ["/scope/Moonfin/Ping", "/scope/Users/viewer/Items/series", "/scope/Moonfin/Tmdb/NextEpisode"])
    }

    private func fallbackFixture(_ request: URLRequest, sonarr: Data = Data("[]".utf8),
                                 tmdb: Data = Data(#"{"success":true,"airDate":"2026-12-07","seasonNumber":1,"episodeNumber":2,"name":"The Harbor Returns"}"#.utf8)) -> Data {
        switch request.url?.path {
        case "/scope/Moonfin/Ping":
            Data(#"{"Installed":true,"SettingsSyncEnabled":true,"SeerrEnabled":true,"TmdbAvailable":true}"#.utf8)
        case "/scope/Users/viewer/Items/series":
            Data(#"{"Id":"series","Name":"Local Show","Type":"Series","ProviderIds":{"TVDB":"574","TMDB":"734"}}"#.utf8)
        case "/scope/Moonfin/Seerr/Sonarr/Calendar": sonarr
        case "/scope/Moonfin/Tmdb/NextEpisode": tmdb
        default: Data()
        }
    }

    func testUpcomingVisibilityPreferenceIsIndependentBetweenPlaybackProfiles() throws {
        var saved = PlaybackAutomationPreferences(data: nil)
        XCTAssertTrue(saved.options(for: "viewer").showsUpcomingEpisode)
        saved.set(.showUpcomingEpisode(false), for: "viewer")
        let reopened = PlaybackAutomationPreferences(data: try XCTUnwrap(saved.data))
        XCTAssertFalse(reopened.options(for: "viewer").showsUpcomingEpisode)
        XCTAssertTrue(reopened.options(for: "other-viewer").showsUpcomingEpisode)
        XCTAssertEqual(reopened.options(for: "viewer").display, .extended)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    private let enabled = Data(#"{"Installed":true,"SettingsSyncEnabled":true,"SeerrEnabled":true,"CalendarAvailable":false}"#.utf8)
    private let parent = Data(#"{"Id":"series","Name":"Local Show","Type":"Series","ProviderIds":{"TVDB":"574"}}"#.utf8)

    private func rows(_ values: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: values) }

    private func row(tvdb: Int = 574, utc: String, date: String = "", season: Int = 1, episode: Int = 2,
                     name: String = "Next Episode") -> [String: Any] {
        ["series": ["tvdbId": tvdb, "title": "Directory Show"], "airDateUtc": utc, "airDate": date,
         "seasonNumber": season, "episodeNumber": episode, "title": name]
    }

    private func fixture(_ request: URLRequest, calendar: Data) -> Data {
        switch request.url?.path {
        case "/scope/Moonfin/Ping": enabled
        case "/scope/Users/viewer/Items/series": parent
        case "/scope/Moonfin/Seerr/Sonarr/Calendar": calendar
        default: Data()
        }
    }

    private func instant(_ value: String) -> Date { try! Date.ISO8601FormatStyle().parse(value) }

    private func makeLookup(kind: ServerKind = .jellyfin) -> PlaybackUpcomingEpisodeLookup? {
        let active = session(kind: kind)
        return PlaybackEpisodeBrowserRequest(playback: playback(active), session: active).flatMap {
            PlaybackUpcomingEpisodeLookup(episode: $0)
        }
    }

    private func session(kind: ServerKind, userID: String = "viewer", token: String = "viewer-token") -> ServerSession {
        ServerSession(baseURL: URL(string: "http://127.0.0.1:8123/scope")!, serverName: "Fixture", kind: kind,
                      userID: userID, userName: userID, token: token, deviceID: "device")
    }

    private func playback(_ session: ServerSession) -> PlaybackRequest {
        var episode = MediaItem(id: "old-episode", name: "Old Episode", type: "Episode")
        episode.seriesID = "series"
        episode.seriesName = "Local Show"
        episode.indexNumber = 1
        episode.parentIndexNumber = 1
        episode.providerIDs = ["Tvdb": "972", "Tmdb": "951"]
        return PlaybackRequest(title: episode.name, itemID: episode.id, serverURL: session.baseURL, userID: session.userID,
                               authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: true,
                               isEpisode: true, deviceID: session.deviceID, serverKind: session.kind,
                               accountID: session.accountID, episodeContext: PlaybackEpisodeContext(item: episode))
    }
}
