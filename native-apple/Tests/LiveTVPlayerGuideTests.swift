import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVPlayerGuideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 21_600)

    func testJellyfinGuideCategoriesScopeExactFlagsInGetAndPostWithoutChangingOrdinaryGuide() throws {
        let client = LiveTVClient(session: onNowSession(kind: .jellyfin, token: "fixture-token"))
        let window = LiveTVGuideWindow(start: now)
        let ids = (1...200).map { String(format: "movie-channel-%03d", $0) }
        let categories: [(LiveTVGuideFilter, String)] = [(.movies, "IsMovie"), (.series, "IsSeries"),
                                                        (.sports, "IsSports"), (.news, "IsNews"), (.kids, "IsKids")]
        let envelope = ["MinEndDate": window.start.ISO8601Format(), "MaxStartDate": window.end.ISO8601Format(),
                        "EnableImages": "false", "EnableUserData": "false", "UserId": "viewer", "Fields": "Overview"]
        let categoryKeys = Set(categories.map(\.1))
        for (filter, flag) in categories {
            let category = try XCTUnwrap(filter.serverCategory)
            let get = try client.guideRequest(channelIDs: ["alpha", "beta"], in: window, category: category)
            let items = try XCTUnwrap(URLComponents(url: XCTUnwrap(get.url), resolvingAgainstBaseURL: false)?.queryItems)
            let values = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
            XCTAssertEqual(get.httpMethod, "GET")
            XCTAssertTrue(get.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
            XCTAssertEqual(values, envelope.merging(["ChannelIds": "alpha,beta", flag: "true", "EnableTotalRecordCount": "false"]) { current, _ in current })

            let post = try client.guideRequest(channelIDs: ids, in: window, category: category)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(post.httpBody)) as? [String: Any])
            XCTAssertEqual(post.httpMethod, "POST")
            XCTAssertTrue(post.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
            XCTAssertEqual(Set(body.keys), Set(values.keys))
            XCTAssertEqual(body["ChannelIds"] as? [String], ids)
            XCTAssertEqual(body[flag] as? Bool, true)
            XCTAssertEqual(body["EnableTotalRecordCount"] as? Bool, false)
            XCTAssertEqual(body["EnableImages"] as? Bool, false)
            XCTAssertEqual(body["EnableUserData"] as? Bool, false)
            XCTAssertEqual(body["UserId"] as? String, "viewer")
            XCTAssertEqual(body["Fields"] as? [String], ["Overview"])
            XCTAssertEqual(body["MinEndDate"] as? String, window.start.ISO8601Format())
            XCTAssertEqual(body["MaxStartDate"] as? String, window.end.ISO8601Format())
        }

        let ordinary = try client.guideRequest(channelIDs: ["alpha", "beta"], in: window)
        let ordinaryItems = try XCTUnwrap(URLComponents(url: XCTUnwrap(ordinary.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertFalse(ordinaryItems.contains { categoryKeys.contains($0.name) || $0.name == "EnableTotalRecordCount" })
        XCTAssertNil(LiveTVGuideFilter.premiere.serverCategory)
        XCTAssertNil(LiveTVGuideFilter.all.serverCategory)
        XCTAssertNil(LiveTVGuideFilter.favorites.serverCategory)
        let plex = LiveTVClient(session: onNowSession(kind: .plex, token: "fixture-token"))
        XCTAssertThrowsError(try plex.guideRequest(channelIDs: ["alpha"], in: window, category: .series))
    }

    func testGuideCategoryFallbackIsLimitedToExplicitUnsupportedResponses() {
        for status in [400, 404, 405, 501] {
            XCTAssertTrue(LiveTVGuideCategoryPage.permitsOrdinaryFallback(for: MediaServerError.http(status)))
        }
        for status in [401, 403, 422, 429, 500] {
            XCTAssertFalse(LiveTVGuideCategoryPage.permitsOrdinaryFallback(for: MediaServerError.http(status)))
        }
        XCTAssertFalse(LiveTVGuideCategoryPage.permitsOrdinaryFallback(for: CancellationError()))
        XCTAssertFalse(LiveTVGuideCategoryPage.permitsOrdinaryFallback(for: URLError(.notConnectedToInternet)))
    }

    func testEmbyGuideCategoriesUseTheDocumentedBoundedQueryWithoutARequestBody() throws {
        let client = LiveTVClient(session: onNowSession(kind: .emby, token: "fixture-token"))
        let window = LiveTVGuideWindow(start: now)
        let categories: [(LiveTVGuideServerCategory, String)] = [(.movies, "IsMovie"), (.series, "IsSeries"),
                                                               (.sports, "IsSports"), (.news, "IsNews"), (.kids, "IsKids")]
        for (category, flag) in categories {
            let request = try client.guideRequest(channelIDs: ["alpha", "beta"], in: window, category: category)
            let fields = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
            let values = Dictionary(uniqueKeysWithValues: fields.compactMap { item in item.value.map { (item.name, $0) } })
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Emby ") == true)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
            XCTAssertEqual(values, ["ChannelIds": "alpha,beta", flag: "true", "EnableTotalRecordCount": "false",
                                    "MinEndDate": window.start.ISO8601Format(), "MaxStartDate": window.end.ISO8601Format(),
                                    "EnableImages": "false", "EnableUserData": "false", "UserId": "viewer", "Fields": "Overview"])
        }

        let ids = (1...101).map { String(format: "movie-channel-%03d", $0) }
        XCTAssertThrowsError(try client.guideRequest(channelIDs: ids, in: window, category: .movies))
        XCTAssertThrowsError(try client.guideRequest(channelIDs: ids, in: window))
    }

    func testMovieGuidePageCapsCandidatesAndRejectsNonmatchingForeignAndRetiredData() throws {
        let ids = (1...425).map { String(format: "movie-channel-%03d", $0) }
        let window = LiveTVGuideWindow(start: now)
        let identity = LiveTVGuideCategoryPage.Identity(
            guide: .init(accountID: "viewer", window: window, recordingRevision: 0, lineupRevision: 0), sort: .number, filter: .movies)
        var page = LiveTVGuideCategoryPage(identity: identity, orderedChannelIDs: ids)
        let first = try XCTUnwrap(page.nextBatch)
        XCTAssertEqual(first.channelIDs, Array(ids.prefix(200)))
        func airing(_ id: String, channel: String, movie: Bool, offset: TimeInterval = 0) throws -> LiveTVProgram {
            let data: [String: Any] = ["Id": id, "Name": "Movie Marathon", "ChannelId": channel,
                                       "IsMovie": movie, "StartDate": now.addingTimeInterval(offset + 10).ISO8601Format(),
                                       "EndDate": now.addingTimeInterval(offset + 60).ISO8601Format()]
            return try JSONDecoder().decode(LiveTVProgram.self, from: JSONSerialization.data(withJSONObject: data))
        }
        let visible = try airing("movie", channel: ids[74], movie: true)
        let excluded = try airing("decoy", channel: ids[75], movie: false)
        let foreign = try airing("foreign", channel: ids[200], movie: true)
        let expired = try airing("old", channel: ids[76], movie: true, offset: -3600)
        XCTAssertTrue(page.merge([visible, excluded, foreign, expired, visible], from: first))
        XCTAssertEqual(page.matchingChannelIDs, [ids[74]])
        XCTAssertFalse(page.merge([visible], from: first))
        let second = try XCTUnwrap(page.nextBatch)
        XCTAssertEqual(second.channelIDs, Array(ids[200..<400]))
        let replacementIdentity = LiveTVGuideCategoryPage.Identity(
            guide: .init(accountID: "viewer", window: window.shifted(by: 1), recordingRevision: 0, lineupRevision: 0), sort: .number, filter: .movies)
        var replacement = LiveTVGuideCategoryPage(identity: replacementIdentity, orderedChannelIDs: ids)
        XCTAssertFalse(replacement.merge([foreign], from: second))
        XCTAssertTrue(replacement.matchingChannelIDs.isEmpty)
    }

    func testGuideCategoryPagesRequireTheirOwnPositiveFlagAndBatchIdentity() throws {
        let guide = LiveTVGuideProgramPage.Identity(accountID: "viewer", window: .init(start: now),
                                                     recordingRevision: 0, lineupRevision: 0)
        let ids = ["series", "sports", "news", "kids"]
        let cases: [(LiveTVGuideServerCategory, String, String)] = [(.series, "series", "IsSeries"),
                                                                   (.sports, "sports", "IsSports"),
                                                                   (.news, "news", "IsNews"),
                                                                   (.kids, "kids", "IsKids")]
        let rows = try cases.map { _, id, flag -> LiveTVProgram in
            let data: [String: Any] = ["Id": id, "Name": "Shared Title", "ChannelId": id, flag: true,
                                       "StartDate": now.addingTimeInterval(10).ISO8601Format(),
                                       "EndDate": now.addingTimeInterval(60).ISO8601Format()]
            return try JSONDecoder().decode(LiveTVProgram.self, from: JSONSerialization.data(withJSONObject: data))
        }
        let retired = LiveTVGuideCategoryPage(identity: .init(guide: guide, sort: .number, filter: .movies),
                                             orderedChannelIDs: ids)
        let retiredBatch = try XCTUnwrap(retired.nextBatch)
        for (category, id, _) in cases {
            var page = LiveTVGuideCategoryPage(identity: .init(guide: guide, sort: .number, filter: category.filter),
                                              orderedChannelIDs: ids)
            XCTAssertFalse(page.merge(rows, from: retiredBatch))
            XCTAssertTrue(page.matchingChannelIDs.isEmpty)
            let current = try XCTUnwrap(page.nextBatch)
            XCTAssertTrue(page.merge(rows, from: current))
            XCTAssertEqual(page.matchingChannelIDs, [id])
        }
    }

    func testLocalPremierePageUsesOrdinaryFiftyChannelCandidatesAndConfirmedFlags() throws {
        let ids = (1...175).map { String(format: "guide-%03d", $0) }
        let guide = LiveTVGuideProgramPage.Identity(accountID: "viewer", window: .init(start: now),
                                                     recordingRevision: 0, lineupRevision: 0)
        let identity = LiveTVGuideCategoryPage.Identity(guide: guide, sort: .number, filter: .premiere)
        var page = LiveTVGuideCategoryPage(identity: identity, orderedChannelIDs: ids)
        let first = try XCTUnwrap(page.nextBatch)
        XCTAssertEqual(first.channelIDs, Array(ids.prefix(50)))
        XCTAssertTrue(page.merge([], from: first))
        let second = try XCTUnwrap(page.nextBatch)
        XCTAssertEqual(second.channelIDs, Array(ids[50..<100]))
        func airing(_ id: String, channel: String, premiere: Bool) throws -> LiveTVProgram {
            let data: [String: Any] = ["Id": id, "Name": "Premiere Marathon", "ChannelId": channel,
                                       "IsPremiere": premiere, "IsNew": true,
                                       "StartDate": now.addingTimeInterval(10).ISO8601Format(),
                                       "EndDate": now.addingTimeInterval(60).ISO8601Format()]
            return try JSONDecoder().decode(LiveTVProgram.self, from: JSONSerialization.data(withJSONObject: data))
        }
        let exact = try airing("exact", channel: ids[60], premiere: true)
        let featured = try airing("new-only", channel: ids[61], premiere: false)
        let foreign = try airing("foreign", channel: ids[100], premiere: true)
        XCTAssertTrue(page.merge([exact, featured, foreign], from: second))
        XCTAssertEqual(page.matchingChannelIDs, [ids[60]])
        XCTAssertFalse(page.merge([exact], from: second))
        XCTAssertEqual(page.nextBatch?.channelIDs, Array(ids[100..<150]))
        XCTAssertNil(identity.filter.serverCategory)
    }

    func testGuideFavoritesSelectsOnlyConfirmedMissingChannelIDsWithoutDiscardingTheFirstPage() throws {
        let ids = (1...105).map { String(format: "guide-%03d", $0) }
        let channels = try ids.map { id in
            var item = try onNowChannel(id)
            if id == "guide-007" || id == "guide-103" || id == "guide-104" {
                item.userData = .init()
                item.userData?.isFavorite = id != "guide-104"
            }
            return item
        }
        let identity = LiveTVGuideProgramPage.Identity(accountID: "profileA", window: .init(start: now),
                                                       recordingRevision: 0, lineupRevision: 0)
        var page = LiveTVGuideProgramPage(identity: identity, channels: channels)
        let first = try XCTUnwrap(page.nextBatch(in: ids, limit: 50))
        XCTAssertTrue(page.merge([], from: first))
        let favorites = page.favoriteChannelIDs(orderedBy: .number)
        XCTAssertEqual(favorites, ["guide-007", "guide-103"])
        let missing = try XCTUnwrap(page.nextBatch(in: favorites, limit: 50))
        XCTAssertEqual(missing.channelIDs, ["guide-103"])
        XCTAssertTrue(page.merge([], from: missing))
        XCTAssertNil(page.nextBatch(in: favorites, limit: 50))
        XCTAssertTrue(first.channelIDs.allSatisfy { page.cells[$0] != nil })
        XCTAssertNotNil(page.cells["guide-103"])
        XCTAssertNil(page.cells["guide-104"])
        let nextAll = try XCTUnwrap(page.nextBatch(in: ids, limit: 50))
        XCTAssertEqual(nextAll.channelIDs, Array(ids[50..<100]))
    }

    func testGuideFavoritesUseBoundedBatchesAndUnknownFlagsNeedNoProgramRead() throws {
        let ids = (1...51).map { String(format: "favorite-%03d", $0) }
        let identity = LiveTVGuideProgramPage.Identity(accountID: "profileA", window: .init(start: now),
                                                       recordingRevision: 0, lineupRevision: 0)
        let unknown = try ids.map { try onNowChannel($0) }
        let noFavorites = LiveTVGuideProgramPage(identity: identity, channels: unknown)
        XCTAssertNil(noFavorites.nextBatch(in: noFavorites.favoriteChannelIDs(orderedBy: .number), limit: 50))

        let confirmed = unknown.map { channel in
            var item = channel
            item.userData = .init()
            item.userData?.isFavorite = true
            return item
        }
        var page = LiveTVGuideProgramPage(identity: identity, channels: confirmed)
        let requested = page.favoriteChannelIDs(orderedBy: .number)
        let first = try XCTUnwrap(page.nextBatch(in: requested, limit: 50))
        XCTAssertEqual(first.channelIDs, Array(ids.prefix(50)))
        XCTAssertTrue(page.merge([], from: first))
        let last = try XCTUnwrap(page.nextBatch(in: requested, limit: 50))
        XCTAssertEqual(last.channelIDs, Array(ids.suffix(1)))
        XCTAssertTrue(page.merge([], from: last))
        XCTAssertNil(page.nextBatch(in: requested, limit: 50))
    }

    func testAllGuideProgramPagesUseFiftyAuthorizedIDsAndNeverReissueCommittedRows() throws {
        let ids = (1...105).map { String(format: "guide-%03d", $0) }
        let channels = try ids.map { try onNowChannel($0) }
        let identity = LiveTVGuideProgramPage.Identity(accountID: "profileA", window: .init(start: now),
                                                       recordingRevision: 0, lineupRevision: 0)
        var page = LiveTVGuideProgramPage(identity: identity, channels: channels)
        let first = try XCTUnwrap(page.nextBatch(in: ids, limit: LiveTVGuideProgramPage.batchSize))
        XCTAssertEqual(first.channelIDs, Array(ids.prefix(50)))
        XCTAssertEqual(page.nextBatch(in: ids, limit: 50), first, "A failed batch leaves its exact cursor pending.")
        let allowed = try program("one", channel: ids[0], from: 10, to: 30)
        let foreign = try program("outside", channel: ids[50], from: 10, to: 30)
        XCTAssertTrue(page.merge([foreign, allowed], from: first))
        XCTAssertFalse(page.merge([allowed], from: first))
        XCTAssertEqual(page.cells[ids[0]]?.compactMap(\.program).map(\.id), ["one"])
        XCTAssertTrue(page.cells[ids[1]]?.allSatisfy { $0.program == nil } == true)
        XCTAssertNil(page.cells[ids[50]])
        XCTAssertFalse(page.isComplete)

        let second = try XCTUnwrap(page.nextBatch(in: ids + ["not-authorized"], limit: 50))
        XCTAssertEqual(second.channelIDs, Array(ids[50..<100]))
        XCTAssertTrue(page.merge([], from: second))
        let last = try XCTUnwrap(page.nextBatch(in: [ids[100], ids[100]] + ids, limit: 50))
        XCTAssertEqual(last.channelIDs, Array(ids.suffix(5)))
        XCTAssertTrue(page.merge([], from: last))
        XCTAssertTrue(page.isComplete)
        XCTAssertNil(page.nextBatch(in: ids, limit: 50))
    }

    func testAllGuideProgramContinuationRejectsOtherWindowsLineupsProfilesAndReloads() throws {
        let channels = try [onNowChannel("alpha"), onNowChannel("beta")]
        let window = LiveTVGuideWindow(start: now)
        let identity = LiveTVGuideProgramPage.Identity(accountID: "profileA", window: window,
                                                       recordingRevision: 0, lineupRevision: 0)
        var page = LiveTVGuideProgramPage(identity: identity, channels: channels)
        let first = try XCTUnwrap(page.nextBatch(in: ["alpha"], limit: 50))
        XCTAssertTrue(page.merge([], from: first))
        let pending = try XCTUnwrap(page.nextBatch(in: ["alpha", "beta"], limit: 50))
        let airing = try program("old", channel: "beta", from: 50, to: 100)
        let replacements: [LiveTVGuideProgramPage.Identity] = [
            .init(accountID: "profileA", window: window.shifted(by: 1), recordingRevision: 0, lineupRevision: 0),
            .init(accountID: "profileA", window: window, recordingRevision: 0, lineupRevision: 1),
            .init(accountID: "profileA", window: window, recordingRevision: 1, lineupRevision: 0),
            .init(accountID: "profileB", window: window, recordingRevision: 0, lineupRevision: 0),
            identity,
        ]
        for replacement in replacements {
            var changed = LiveTVGuideProgramPage(identity: replacement, channels: channels)
            XCTAssertFalse(changed.merge([airing], from: pending))
            XCTAssertTrue(changed.cells.isEmpty)
        }
        XCTAssertTrue(page.merge([airing], from: pending))
        XCTAssertEqual(page.cells["beta"]?.compactMap(\.program).map(\.id), ["old"])
    }

    func testGuideCalendarIncludesSevenPastAndFourteenUpcomingDaysAndKeepsLocalHour() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 14, minute: 30)))
        let selection = LiveTVGuideDateSelection(window: .init(start: reference), now: reference, calendar: calendar)
        let today = calendar.startOfDay(for: reference)
        let sevenPast = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: today))
        let fourteenAhead = try XCTUnwrap(calendar.date(byAdding: .day, value: 14, to: today))
        XCTAssertEqual(selection.allowedDays, sevenPast...fourteenAhead)
        XCTAssertEqual(selection.days.count, 22)
        XCTAssertEqual(selection.days.first, sevenPast)
        XCTAssertEqual(selection.days.last, fourteenAhead)
        XCTAssertEqual(selection.initialDay, today)
        XCTAssertNil(selection.window(on: try XCTUnwrap(calendar.date(byAdding: .day, value: -8, to: today))))
        XCTAssertNil(selection.window(on: try XCTUnwrap(calendar.date(byAdding: .day, value: 15, to: today))))
        let future = try XCTUnwrap(selection.window(on: fourteenAhead.addingTimeInterval(660)))
        XCTAssertEqual(calendar.component(.hour, from: future.start), 14)
        XCTAssertEqual(calendar.component(.minute, from: future.start), 0)
        XCTAssertEqual(calendar.startOfDay(for: future.start), fourteenAhead)
        XCTAssertEqual(future.end.timeIntervalSince(future.start), 3 * 60 * 60)
        XCTAssertNotNil(selection.window(on: sevenPast))

        let beyond = LiveTVGuideDateSelection(window: .init(start: fourteenAhead.addingTimeInterval(86_400 + 720)),
                                             now: reference, calendar: calendar)
        XCTAssertEqual(beyond.initialDay, fourteenAhead, "Opening an out-of-range relative window clamps only the draft date.")
    }

    func testGuideCalendarDayChoicesStayWithinBoundsWhenMidnightWasSkipped() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 11, day: 4, hour: 12)))
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 10, day: 28)))
        let last = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 11, day: 18)))
        let selection = LiveTVGuideDateSelection(window: .init(start: reference), now: reference, calendar: calendar)

        XCTAssertEqual(selection.allowedDays, first...last)
        XCTAssertEqual(selection.days.count, 22)
        XCTAssertEqual(selection.days.first, first)
        XCTAssertEqual(selection.days.last, last)
        XCTAssertTrue(selection.days.allSatisfy { selection.window(on: $0) != nil })
    }

    func testGuideCalendarUsesLocalCalendarAcrossSpringForward() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let prior = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 2, minute: 30)))
        let springForward = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let selection = LiveTVGuideDateSelection(window: .init(start: prior), now: prior, calendar: calendar)
        let future = try XCTUnwrap(selection.window(on: springForward))
        XCTAssertEqual(calendar.startOfDay(for: future.start), springForward)
        XCTAssertEqual(calendar.component(.hour, from: future.start), 3)
        XCTAssertEqual(calendar.component(.minute, from: future.start), 0)
        XCTAssertEqual(future.end.timeIntervalSince(future.start), 3 * 60 * 60)
    }

    #if os(iOS)
    func testGuideMobileLayoutUsesThePinnedDefaultAndPersistsOnlyTheProfileChoice() {
        let saved = LiveTVGuideLayoutPreferences(data: Data(#"{"profileA":"grid","profileB":"unknown"}"#.utf8))
        XCTAssertEqual(LiveTVGuideLayout.defaultValue, .list)
        XCTAssertEqual(saved.layout(for: "profileA"), .grid)
        XCTAssertEqual(saved.layout(for: "profileB"), .list)
        XCTAssertEqual(saved.layout(for: "profileC"), .list)
        var edited = saved
        edited.set(.grid, for: "profileC")
        edited.set(.list, for: "profileA")
        let reloaded = LiveTVGuideLayoutPreferences(data: edited.data)
        XCTAssertEqual(reloaded.layout(for: "profileA"), .list)
        XCTAssertEqual(reloaded.layout(for: "profileC"), .grid)
        XCTAssertEqual(reloaded.layout(for: "profileB"), .list)
        XCTAssertEqual(LiveTVGuideLayoutPreferences(data: Data([0xff])).layout(for: "profileA"), .list)
        XCTAssertEqual(LiveTVGuideLayout.list.rawValue, "list")
        XCTAssertEqual(LiveTVGuideLayout.grid.rawValue, "grid")
    }

    func testGuideLayoutSwitchIsAvailableOnlyInTheStandalonePortraitGuide() {
        let portrait = CGSize(width: 390, height: 700)
        let landscape = CGSize(width: 800, height: 390)
        let square = CGSize(width: 500, height: 500)
        XCTAssertTrue(LiveTVGuideLayout.allowsChoice(in: portrait, playerGuide: false))
        XCTAssertFalse(LiveTVGuideLayout.allowsChoice(in: portrait, playerGuide: true))
        XCTAssertFalse(LiveTVGuideLayout.allowsChoice(in: landscape, playerGuide: false))
        XCTAssertFalse(LiveTVGuideLayout.allowsChoice(in: square, playerGuide: false))
        XCTAssertFalse(LiveTVGuideLayout.allowsChoice(in: .zero, playerGuide: false))
    }

    func testNowNextUsesExactFilteredProgramClocksAndKeepsEpisodeLabels() throws {
        let window = LiveTVGuideWindow(start: now)
        let start = now.addingTimeInterval(-60).ISO8601Format()
        let end = now.addingTimeInterval(120).ISO8601Format()
        let current = try JSONDecoder().decode(LiveTVProgram.self, from: Data("""
            {"Id":"current","Name":"College Football","ChannelId":"alpha","IsSports":true,
             "StartDate":"\(start)","EndDate":"\(end)",
             "EpisodeTitle":"South Alabama at Kentucky","ParentIndexNumber":1,"IndexNumber":5}
            """.utf8))
        let next = try program("upcoming", from: 180, to: 260)
        let rows = try [current, next,
                        program("foreign", channel: "beta", from: 0, to: 120),
                        program("expired", from: -600, to: 0)]
        let cells = LiveTVGuideCell.build(rows, channelID: "alpha", in: window)
        let active = LiveTVGuideNowNext(cells: cells, channelID: "alpha", filter: .all, at: now)
        XCTAssertEqual(active.current?.title, "College Football · South Alabama at Kentucky (S1:E5)")
        XCTAssertEqual(active.next?.id, "upcoming")
        XCTAssertEqual(try XCTUnwrap(active.progress), 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(active.remainingMinutes, 2)

        let sports = LiveTVGuideNowNext(cells: cells, channelID: "alpha", filter: .sports, at: now)
        XCTAssertEqual(sports.current?.id, "current")
        XCTAssertNil(sports.next)
        let gap = LiveTVGuideNowNext(cells: cells, channelID: "alpha", filter: .all, at: now.addingTimeInterval(120))
        XCTAssertNil(gap.current)
        XCTAssertNil(gap.progress)
        XCTAssertNil(gap.remainingMinutes)
        XCTAssertEqual(gap.next?.id, "upcoming")
        let boundary = LiveTVGuideNowNext(cells: cells, channelID: "alpha", filter: .all, at: now.addingTimeInterval(180))
        XCTAssertEqual(boundary.current?.id, "upcoming")
        XCTAssertEqual(boundary.progress, 0)
        XCTAssertEqual(boundary.remainingMinutes, 1)
        XCTAssertNil(boundary.next)
    }

    #endif

    func testGuideExtraCategoryAvailabilityMatchesProviderGuideCapability() {
        let complete: [LiveTVGuideFilter] = [.all, .movies, .series, .sports, .news, .kids, .premiere, .favorites]
        XCTAssertEqual(LiveTVGuideFilter.available(for: .jellyfin), complete)
        XCTAssertEqual(LiveTVGuideFilter.available(for: .emby), complete)
        XCTAssertEqual(LiveTVGuideFilter.available(for: .plex), [.all, .movies, .series, .premiere, .favorites])
    }

    func testGuideExtraCategoriesReadOnlyTheirExplicitProviderFlags() throws {
        let programs = try JSONDecoder().decode([LiveTVProgram].self, from: Data("""
            [
                {"Id":"premiere","Name":"Premiere","IsPremiere":true,"IsNew":false},
                {"Id":"sports","Name":"Sports","IsSports":true},
                {"Id":"news","Name":"News","IsNews":true},
                {"Id":"kids","Name":"Kids","IsKids":true},
                {"Id":"all-flags","Name":"All Flags","IsPremiere":true,"IsSports":true,"IsNews":true,"IsKids":true},
                {"Id":"new-only","Name":"Sports News Kids Premiere","IsNew":true,"PremiereDate":"2026-01-01T00:00:00Z"},
                {"Id":"none","Name":"None","IsPremiere":false,"IsSports":false,"IsNews":false,"IsKids":false}
            ]
            """.utf8))

        XCTAssertEqual(programs.filter(LiveTVGuideFilter.premiere.includes).map(\.id), ["premiere", "all-flags"])
        XCTAssertEqual(programs.filter(LiveTVGuideFilter.sports.includes).map(\.id), ["sports", "all-flags"])
        XCTAssertEqual(programs.filter(LiveTVGuideFilter.news.includes).map(\.id), ["news", "all-flags"])
        XCTAssertEqual(programs.filter(LiveTVGuideFilter.kids.includes).map(\.id), ["kids", "all-flags"])
    }

    func testGuideProgramCategoriesRequireAnExplicitMatchingProviderFlag() throws {
        let programs = try JSONDecoder().decode([LiveTVProgram].self, from: Data("""
            [
                {"Id":"movie","Name":"Movie","IsMovie":true,"IsSeries":false},
                {"Id":"series","Name":"Series","IsMovie":false,"IsSeries":true},
                {"Id":"both","Name":"Both","IsMovie":true,"IsSeries":true},
                {"Id":"unclassified","Name":"Movie Series Premiere","EpisodeTitle":"Episode","IndexNumber":1},
                {"Id":"neither","Name":"Neither","IsMovie":false,"IsSeries":false}
            ]
            """.utf8))

        XCTAssertEqual(programs.filter(LiveTVGuideFilter.movies.includes).map(\.id), ["movie", "both"])
        XCTAssertEqual(programs.filter(LiveTVGuideFilter.series.includes).map(\.id), ["series", "both"])
        XCTAssertEqual(programs.filter(LiveTVGuideFilter.all.includes).map(\.id), programs.map(\.id))
        XCTAssertEqual(programs.filter(LiveTVGuideFilter.favorites.includes).map(\.id), programs.map(\.id))
    }

    func testAuthenticatedNowAndNextRequestUsesThePlaybackGuideWindow() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                                        kind: kind, userID: "viewer", userName: "Viewer", token: "demo", deviceID: "device")
            let request = try LiveTVClient(session: session).playerGuideRequest(channelID: "alpha", at: now)
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) })
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
            XCTAssertEqual(url.path, "/prefix/LiveTv/Programs")
            XCTAssertEqual(fields["ChannelIds"] ?? nil, "alpha")
            XCTAssertEqual(fields["UserId"] ?? nil, "viewer")
            XCTAssertEqual(fields["Fields"] ?? nil, "Overview")
            XCTAssertEqual(fields["EnableTotalRecordCount"] ?? nil, "false")
            XCTAssertEqual(fields["MinEndDate"] ?? nil, now.addingTimeInterval(-1800).ISO8601Format())
            XCTAssertEqual(fields["MaxStartDate"] ?? nil, now.addingTimeInterval(10_800).ISO8601Format())
        }
    }

    func testHomeOnNowUsesTheBoundedAuthenticatedRecommendationRoute() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = onNowSession(kind: kind, token: "demo")
            let request = try LiveTVClient(session: session).onNowRequest()
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
            XCTAssertEqual(url.path, "/prefix/LiveTv/Programs/Recommended")
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) }),
                           ["Limit": "15", "IsAiring": "true"])
        }
        XCTAssertThrowsError(try LiveTVClient(session: onNowSession(kind: .plex, token: "demo")).onNowRequest())
        XCTAssertThrowsError(try LiveTVClient(session: onNowSession(kind: .jellyfin, token: "")).onNowRequest())
    }

    func testHomeOnNowDefaultsOffAndDoesNotChangeAnotherProfileOrShelf() {
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.onNow, accountID: "first"))
        layout.setEnabled(true, row: HomeLayout.onNow, accountID: "first")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.onNow, accountID: "first"))
        XCTAssertFalse(restored.isEnabled(row: HomeLayout.onNow, accountID: "second"))
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.resume, accountID: "first"))
    }

    func testHomeOnNowKeepsOnlyCurrentRecommendationsFromTheUniqueAuthorizedLineup() throws {
        let active = try program("alpha-now", from: -60, to: 60)
        let beta = try program("beta-now", channel: "beta", from: -30, to: 10)
        let stale = try program("gamma-recommendation", channel: "gamma", from: -10, to: 60)
        let gamma = try program("gamma-current", channel: "gamma", from: -10, to: 60)
        let duplicate = try program("delta-now", channel: "delta", from: -10, to: 60)
        let lineup = try [
            onNowChannel("alpha", current: active), onNowChannel("beta"), onNowChannel("gamma", current: gamma),
            onNowChannel("delta"), onNowChannel("delta")
        ]
        let recommendations = try [
            program("old", from: -200, to: 0), beta, active, active, stale, duplicate,
            program("unknown", channel: "unlisted", from: -5, to: 25), program("next", from: 1, to: 50)
        ]
        let cards = HomeOnNow.cards(channels: lineup, recommendations: recommendations, at: now)
        XCTAssertEqual(cards.map(\.program.id), [beta.id, active.id])
        XCTAssertEqual(cards.map(\.channel.id), ["beta", "alpha"])
    }

    @MainActor
    func testHomeOnNowRevalidatesExactAiringBeforeTuning() async throws {
        let selected = try program("alpha-now", from: -45, to: 60)
        let stable = try onNowChannel("alpha", current: selected)
        let card = HomeOnNow.Card(channel: stable, program: selected)
        let valid = try await HomeOnNow.validatedChannel(for: card, authorized: { true }, channels: { [stable] },
            programs: { channel, timestamp in
                XCTAssertEqual(channel, "alpha")
                XCTAssertEqual(timestamp, self.now)
                return [selected]
            }, now: { self.now })
        XCTAssertEqual(valid.id, "alpha")

        let responses = try [
            program("replacement", from: -45, to: 60), program("alpha-now", from: -40, to: 60),
            program("alpha-now", channel: "foreign", from: -45, to: 60),
            program("alpha-now", from: -45, to: 0),
        ]
        for response in responses {
            do {
                _ = try await HomeOnNow.validatedChannel(for: card, authorized: { true }, channels: { [stable] },
                    programs: { _, _ in [response] }, now: { self.now })
                XCTFail("A changed airing must not return a tuneable channel.")
            } catch let error as HomeOnNow.Unavailable {
                XCTAssertEqual(error, .airing)
            }
        }
    }

    @MainActor
    func testHomeOnNowStopsAtRevokedLineupAndAtAnAccountRetiredDuringGuideRead() async throws {
        let selected = try program("alpha-now", from: -45, to: 60)
        let stable = try onNowChannel("alpha", current: selected)
        let card = HomeOnNow.Card(channel: stable, program: selected)
        do {
            _ = try await HomeOnNow.validatedChannel(for: card, authorized: { true }, channels: { [] },
                programs: { _, _ in XCTFail("The removed channel must not receive a guide request."); return [] },
                now: { self.now })
            XCTFail("An unlisted channel must not tune.")
        } catch let error as HomeOnNow.Unavailable {
            XCTAssertEqual(error, .lineup)
        }

        var revision = UUID()
        let selectedRevision = revision
        do {
            _ = try await HomeOnNow.validatedChannel(for: card, authorized: { revision == selectedRevision }, channels: { [stable] },
                programs: { _, _ in
                    revision = UUID()
                    return [selected]
                }, now: { self.now })
            XCTFail("A retired activation must not return its channel.")
        } catch let error as HomeOnNow.Unavailable {
            XCTAssertEqual(error, .profile)
        }
    }

    private func onNowSession(kind: ServerKind, token: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                      kind: kind, userID: "viewer", userName: "Viewer", token: token, deviceID: "device")
    }

    private func onNowChannel(_ id: String, current: LiveTVProgram? = nil) throws -> LiveTVItem {
        var fields: [String: Any] = ["Id": id, "Name": id]
        if let current {
            fields["CurrentProgram"] = [
                "Id": current.id, "Name": current.name, "ChannelId": current.channelID ?? "",
                "StartDate": current.startDate ?? "", "EndDate": current.endDate ?? "",
            ]
        }
        return try JSONDecoder().decode(LiveTVItem.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    // Flutter test/ui/screens/settings/on_now_availability_test.dart.
    func testHomeLiveTVCapabilitiesUseTheExactBoundedAuthenticatedProbes() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = onNowSession(kind: kind, token: "demo")
            let client = LiveTVClient(session: session)
            let lineup = try client.homeLineupProbeRequest()
            let airing = try client.onNowRequest(probe: true)
            XCTAssertEqual(lineup.value(forHTTPHeaderField: "Authorization"), session.authorization)
            XCTAssertEqual(airing.value(forHTTPHeaderField: "Authorization"), session.authorization)
            XCTAssertEqual(lineup.url?.path, "/prefix/LiveTv/Channels")
            XCTAssertEqual(airing.url?.path, "/prefix/LiveTv/Programs/Recommended")
            XCTAssertEqual(try queryFields(lineup), ["Limit": "1", "UserId": "viewer"])
            XCTAssertEqual(try queryFields(airing), ["Limit": "1", "IsAiring": "true"])
        }
        XCTAssertThrowsError(try LiveTVClient(session: onNowSession(kind: .plex, token: "demo")).homeLineupProbeRequest())
        XCTAssertThrowsError(try LiveTVClient(session: onNowSession(kind: .jellyfin, token: "")).homeLineupProbeRequest())
    }

    @MainActor
    func testHomeLiveTVSettingsHideUnavailableLineupsAndDistinguishNoAiring() async {
        let missing = await HomeLiveTV.availability(authorized: { true }, hasLineup: { false }, hasAiring: {
            XCTFail("An unlisted profile must not fetch airing availability.")
            return true
        })
        XCTAssertEqual(missing, .unavailable)

        let lineupOnly = await HomeLiveTV.availability(authorized: { true }, hasLineup: { true }, hasAiring: { false })
        XCTAssertEqual(lineupOnly, .lineup)

        let active = await HomeLiveTV.availability(authorized: { true }, hasLineup: { true }, hasAiring: { true })
        XCTAssertEqual(active, .airing)

        var revision = UUID()
        let requestedRevision = revision
        let retired = await HomeLiveTV.availability(authorized: { revision == requestedRevision }, hasLineup: { true }, hasAiring: {
            revision = UUID()
            return true
        })
        XCTAssertEqual(retired, .unavailable)
    }

    // Flutter test/ui/screens/home/on_now_loading_test.dart.
    @MainActor
    func testHomeLiveTVKeepsStandaloneIndependentAndSharesOneAuthorizedListing() async throws {
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.liveTV, accountID: "first"))
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.onNow, accountID: "first"))
        layout.setEnabled(true, row: HomeLayout.liveTV, accountID: "first")
        XCTAssertFalse(HomeLayout(data: layout.data).isEnabled(row: HomeLayout.onNow, accountID: "first"))
        XCTAssertFalse(HomeLayout(data: layout.data).isEnabled(row: HomeLayout.liveTV, accountID: "second"))

        let off = HomeLiveTV.Options(showsHub: false, showsStandalone: false)
        let absent = await HomeLiveTV.snapshot(options: off, authorized: { true }, channels: {
            XCTFail("With both preferences off, the full lineup must remain unread.")
            return []
        }, programs: {
            XCTFail("With both preferences off, no recommendation shelf should load.")
            return []
        }, now: { self.now })
        XCTAssertNil(absent)

        let program = try program("alpha-current", from: -100, to: 500)
        let favorite = try homeChannel("alpha", number: "10.2", favorite: true)
        for (hub, standalone) in [(true, false), (false, true), (true, true)] {
            var lineups = 0
            var recommendations = 0
            let options = HomeLiveTV.Options(showsHub: hub, showsStandalone: standalone)
            let snapshot = await HomeLiveTV.snapshot(options: options, authorized: { true }, channels: {
                lineups += 1
                return [favorite]
            }, programs: {
                recommendations += 1
                return [program]
            }, now: { self.now })
            XCTAssertEqual(lineups, 1)
            XCTAssertEqual(recommendations, 1)
            XCTAssertEqual(options.showsBundledOnNow, hub && !standalone)
            XCTAssertEqual(snapshot?.cards.map(\.program.id), [program.id])
            XCTAssertEqual(snapshot?.favorites(order: .number).map(\.id), ["alpha"])
        }

        var fetchedRecommendations = false
        let options = HomeLiveTV.Options(showsHub: true, showsStandalone: true)
        let noLineup = await HomeLiveTV.snapshot(options: options, authorized: { true }, channels: { [] }, programs: {
            fetchedRecommendations = true
            return [program]
        }, now: { self.now })
        XCTAssertFalse(fetchedRecommendations)
        XCTAssertEqual(noLineup?.channels.count, 0)
    }

    // Flutter test/viewmodels/live_tv_guide_view_model_test.dart and guide comparator.
    func testLiveTVChannelOrderKeepsNumericSegmentsNameFallbackAndFavoritePriority() throws {
        let lineup = try [
            homeChannel("ten-point-ten", name: "Earlier", number: "10.10", favorite: true),
            homeChannel("ten-point-two", name: "Later", number: "10.2", favorite: true),
            homeChannel("one", name: "Regular", number: "1", favorite: false),
            homeChannel("unparseable", name: "Zulu Unsigned", number: "web", favorite: true),
            homeChannel("missing", name: "alpha unsigned", number: nil, favorite: true),
        ]
        XCTAssertEqual(LiveTVChannelSort.number.ordered(lineup).map(\.id),
                       ["one", "ten-point-two", "ten-point-ten", "missing", "unparseable"])
        XCTAssertEqual(LiveTVChannelSort.name.ordered(lineup).map(\.id),
                       ["missing", "ten-point-ten", "ten-point-two", "one", "unparseable"])
        XCTAssertEqual(LiveTVChannelSort.favoritesFirst.ordered(lineup).map(\.id),
                       ["ten-point-two", "ten-point-ten", "missing", "unparseable", "one"])

        var preferred = LiveTVChannelSortPreferences()
        preferred.set(.name, for: "first")
        let restored = LiveTVChannelSortPreferences(data: preferred.data)
        XCTAssertEqual(restored.order(for: "first"), .name)
        XCTAssertEqual(restored.order(for: "second"), .number)
        let snapshot = HomeLiveTV.Snapshot(channels: lineup, cards: [])
        XCTAssertEqual(snapshot.favorites(order: .name).map(\.id), ["missing", "ten-point-ten", "ten-point-two", "unparseable"])
    }

    @MainActor
    func testHomeLiveTVFavoriteRequiresExactUniqueCurrentChannelAndActiveProfile() async throws {
        let favorite = try homeChannel("alpha", number: "10.2", favorite: true)
        let other = try homeChannel("beta", number: "10.10", favorite: true)
        let chosen = try await HomeLiveTV.validatedFavorite("alpha", authorized: { true }, channels: { [other, favorite] })
        XCTAssertEqual(chosen.id, "alpha")

        let removedFavorite = try homeChannel("alpha", number: "10.2", favorite: false)
        for lineup in [[other], [favorite, favorite], [removedFavorite]] {
            do {
                _ = try await HomeLiveTV.validatedFavorite("alpha", authorized: { true }, channels: { lineup })
                XCTFail("A revoked, ambiguous or removed favorite must not tune.")
            } catch let error as HomeLiveTV.WatchUnavailable {
                XCTAssertEqual(error, .lineup)
            }
        }

        var active = true
        do {
            _ = try await HomeLiveTV.validatedFavorite("alpha", authorized: { active }, channels: {
                active = false
                return [favorite]
            })
            XCTFail("A retired activation must not tune a returned channel.")
        } catch let error as HomeLiveTV.WatchUnavailable {
            XCTAssertEqual(error, .profile)
        }
    }

    private func queryFields(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: fields.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private func homeChannel(_ id: String, name: String? = nil, number: String?, favorite: Bool) throws -> LiveTVItem {
        var raw: [String: Any] = ["Id": id, "Name": name ?? id, "UserData": ["IsFavorite": favorite]]
        raw["ChannelNumber"] = number
        return try JSONDecoder().decode(LiveTVItem.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    func testExpiredAndOtherChannelsNeverAppearAsCurrentOrNext() throws {
        let rows = try [
            program("late", from: 1400, to: 2400),
            program("foreign", channel: "beta", from: -20, to: 10),
            program("invalid", from: -20, to: -40),
            program("current", from: -45, to: 12),
            program("expired", from: -300, to: 0),
            program("next", from: 25, to: 600),
        ]
        let listing = LiveTVOnNowSchedule(programs: rows, channelID: "alpha", at: now)
        XCTAssertEqual(listing.current?.id, "current")
        XCTAssertEqual(listing.next?.id, "next")
        XCTAssertEqual(listing.refreshDate, now.addingTimeInterval(12))
    }

    func testAiringEndImmediatelyClearsCurrentAndNextStartsAtItsBoundary() throws {
        let rows = try [program("current", from: -100, to: 5), program("next", from: 12, to: 80)]
        let gap = LiveTVOnNowSchedule(programs: rows, channelID: "alpha", at: now.addingTimeInterval(5))
        XCTAssertNil(gap.current)
        XCTAssertEqual(gap.next?.id, "next")
        XCTAssertEqual(gap.refreshDate, now.addingTimeInterval(12))

        let boundary = LiveTVOnNowSchedule(programs: rows, channelID: "alpha", at: now.addingTimeInterval(12))
        XCTAssertEqual(boundary.current?.id, "next")
        XCTAssertNil(boundary.next)
        XCTAssertEqual(boundary.refreshDate, now.addingTimeInterval(72))
    }

    func testGuideRecordingRequiresTheSameAiringAndRejectsExpiredOrAlreadyRecordedPrograms() throws {
        let selected = try program("title", from: 10, to: 30)
        let shifted = try program("title", from: 15, to: 35)
        let replacement = try program("replacement", from: 10, to: 30)
        let recorded = try program("title", from: 10, to: 30, timer: "existing-timer")
        XCTAssertNoThrow(try LiveTVGuideRecording.validate(selected, against: [selected], at: now, series: false))
        for changed in [shifted, replacement, recorded] {
            XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [changed], at: now, series: false))
        }
        XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [], at: now, series: false))
        XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [selected], at: now.addingTimeInterval(10), series: false))
        XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [selected], at: now.addingTimeInterval(30), series: false))
    }

    @MainActor
    func testLiveGuidePreviewFollowsOnlyTheAlreadyPlayingItemAndLeavesRenderingAttached() throws {
        let player = AVPlayer()
        let mirror = LiveTVGuideVideoMirror(player: player)
        let movie = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let first = AVPlayerItem(url: movie)
        let second = AVPlayerItem(url: movie)
        let retainedOutput = AVPlayerItemVideoOutput()
        first.add(retainedOutput)
        XCTAssertFalse(mirror.followCurrentItem())

        player.replaceCurrentItem(with: first)
        XCTAssertTrue(mirror.followCurrentItem())
        let observer = first.outputs.first { $0 !== retainedOutput }
        XCTAssertNotNil(observer)
        XCTAssertEqual(observer?.suppressesPlayerRendering, false)
        XCTAssertFalse(mirror.followCurrentItem())
        XCTAssertEqual(first.outputs.count, 2)
        XCTAssertTrue(player.currentItem === first)

        player.replaceCurrentItem(with: second)
        XCTAssertTrue(mirror.followCurrentItem())
        XCTAssertTrue(first.outputs.first === retainedOutput)
        XCTAssertEqual(first.outputs.count, 1)
        XCTAssertEqual(second.outputs.count, 1)
        XCTAssertTrue(player.currentItem === second)
        mirror.stop()
        mirror.stop()
        XCTAssertTrue(second.outputs.isEmpty)
        XCTAssertTrue(player.currentItem === second)
        XCTAssertEqual(player.rate, 0)
    }

    @MainActor
    func testGuideWatchDistinguishesCurrentFromFutureAndEndedAirings() async throws {
        let current = try program("current", channel: "beta", from: 0, to: 60)
        let future = try program("future", channel: "beta", from: 120, to: 180)
        let ended = try program("ended", channel: "beta", from: -60, to: 0)
        let invalid = try program("invalid", channel: "beta", from: 10, to: 10)
        let alpha = try onNowChannel("alpha")
        let beta = try onNowChannel("beta")
        var tunes: [String] = []
        let watch = LiveTVGuideProgramWatch(channelID: "beta", authorized: { true }, tune: { tunes.append($0.id) })

        XCTAssertEqual(watch.action(for: current, at: now), .watchLive)
        XCTAssertEqual(watch.action(for: future, at: now), .watchChannelLive)
        XCTAssertEqual(watch.action(for: ended, at: now), .watchChannelLive)
        XCTAssertNil(watch.action(for: invalid, at: now))
        try await watch.watch(future) { [alpha, beta] }
        try await watch.watch(ended) { [beta, alpha] }
        XCTAssertEqual(tunes, ["beta", "beta"])
    }

    @MainActor
    func testGuideWatchRejectsWrongOrAmbiguousChannelBeforeTuning() async throws {
        let upcoming = try program("upcoming", channel: "beta", from: 120, to: 180)
        let foreign = try program("other", channel: "alpha", from: 120, to: 180)
        let alpha = try onNowChannel("alpha")
        let beta = try onNowChannel("beta")
        let watch = LiveTVGuideProgramWatch(channelID: "beta", authorized: { true }, tune: { _ in
            XCTFail("A missing, duplicate or foreign channel must not tune.")
        })

        XCTAssertNil(watch.action(for: foreign, at: now))
        do {
            try await watch.watch(foreign) {
                XCTFail("A mismatched airing must not read the lineup.")
                return [alpha, beta]
            }
            XCTFail("An airing on another channel must be refused.")
        } catch let error as LiveTVGuideProgramWatch.Unavailable {
            XCTAssertEqual(error, .channel)
        }
        for lineup in [[alpha], [alpha, beta, beta]] {
            do {
                try await watch.watch(upcoming) { lineup }
                XCTFail("Watch requires exactly one matching authorized channel.")
            } catch let error as LiveTVGuideProgramWatch.Unavailable {
                XCTAssertEqual(error, .channel)
            }
        }
    }

    @MainActor
    func testGuideWatchDoesNotReadOrTuneAfterItsProfileRetires() async throws {
        let upcoming = try program("upcoming", channel: "beta", from: 120, to: 180)
        let beta = try onNowChannel("beta")
        var authorized = true
        let watch = LiveTVGuideProgramWatch(channelID: "beta", authorized: { authorized }, tune: { _ in
            XCTFail("A retired profile must never tune.")
        })

        do {
            try await watch.watch(upcoming) {
                authorized = false
                await Task.yield()
                return [beta]
            }
            XCTFail("The authorization must still match at lineup completion.")
        } catch let error as LiveTVGuideProgramWatch.Unavailable {
            XCTAssertEqual(error, .profile)
        }
        do {
            try await watch.watch(upcoming) {
                XCTFail("A retired profile must not read the lineup again.")
                return [beta]
            }
            XCTFail("The authorization must still match at selection.")
        } catch let error as LiveTVGuideProgramWatch.Unavailable {
            XCTAssertEqual(error, .profile)
        }
    }

    func testFutureGuideCancellationRequiresTheSameUpcomingAiringAndItsExactNewTimer() throws {
        let upcoming = try program("future", channel: "beta", from: 120, to: 240, timer: "once")
        let current = try program("current", channel: "beta", from: -30, to: 60, timer: "once")
        let absent = try program("untimed", channel: "beta", from: 120, to: 240)
        XCTAssertNil(LiveTVGuideFutureCancellation(program: current, channelID: "beta", now: now))
        XCTAssertNil(LiveTVGuideFutureCancellation(program: absent, channelID: "beta", now: now))
        XCTAssertNil(LiveTVGuideFutureCancellation(program: upcoming, channelID: "alpha", now: now))

        let target = try XCTUnwrap(LiveTVGuideFutureCancellation(program: upcoming, channelID: "beta", now: now))
        let exact = try guideTimer("once", programID: "future")
        let other = try guideTimer("other", programID: "other")
        XCTAssertNoThrow(try target.validate(programs: [upcoming], timers: [other, exact], now: now))
        XCTAssertThrowsError(try target.validate(programs: [upcoming], timers: [exact], now: now.addingTimeInterval(120)))
        XCTAssertThrowsError(try target.validate(programs: [upcoming, upcoming], timers: [exact], now: now))
        XCTAssertThrowsError(try target.validate(programs: [upcoming], timers: [exact, exact], now: now))
        XCTAssertThrowsError(try target.validate(programs: [upcoming], timers: [other], now: now))
        let replacement = try program("future", channel: "beta", from: 120, to: 240, timer: "new-once")
        let moved = try program("future", channel: "beta", from: 180, to: 300, timer: "once")
        let ended = try program("future", channel: "beta", from: 120, to: 60, timer: "once")
        for changed in [replacement, moved, ended] {
            XCTAssertThrowsError(try target.validate(programs: [changed], timers: [exact], now: now))
        }
        let wrongBooking = try guideTimer("once", programID: "foreign")
        let wrongStart = try guideTimer("once", programID: "future", startOffset: 180)
        let started = try guideTimer("once", programID: "future", status: "InProgress")
        for changed in [wrongBooking, wrongStart, started] {
            XCTAssertThrowsError(try target.validate(programs: [upcoming], timers: [changed], now: now))
        }
    }

    func testFutureGuideCancellationReadbackKeepsAStillScheduledTimerUnconfirmed() throws {
        let program = try program("future", channel: "beta", from: 120, to: 240, timer: "once")
        let target = try XCTUnwrap(LiveTVGuideFutureCancellation(program: program, channelID: "beta", now: now))
        let exact = try guideTimer("once", programID: "future")
        let other = try guideTimer("other", programID: "untouched")
        XCTAssertThrowsError(try target.confirmCancellation(in: [exact, other]))
        let cancelled = try guideTimer("once", programID: "future", status: "Cancelled")
        let mismatched = try guideTimer("once", programID: "foreign", status: "Cancelled")
        XCTAssertNoThrow(try target.confirmCancellation(in: [cancelled, other]))
        XCTAssertThrowsError(try target.confirmCancellation(in: [mismatched, other]))
        XCTAssertNoThrow(try target.confirmCancellation(in: [other]))
        XCTAssertThrowsError(try target.validate(programs: [program], timers: [other], now: now))
    }

    private func guideTimer(_ id: String, programID: String, startOffset: TimeInterval = 120,
                            status: String = "New") throws -> LiveTVRecordingTimer {
        let fields = [
            "Id": id, "ProgramId": programID, "SeriesTimerId": "existing-series",
            "Status": status, "StartDate": now.addingTimeInterval(startOffset).ISO8601Format(),
        ]
        return try JSONDecoder().decode(LiveTVRecordingTimer.self, from: JSONEncoder().encode(fields))
    }

    func testGuideFavoriteWaitsForMatchingReadbackAndDoesNotReplayAnUncertainChange() {
        var favorite = LiveTVGuideFavoriteState.unknown
        XCTAssertFalse(favorite.beginChange(to: true, current: false))
        XCTAssertTrue(favorite.acceptReadback(false))
        XCTAssertEqual(favorite, .confirmed(false))

        XCTAssertTrue(favorite.beginChange(to: true, current: false))
        XCTAssertEqual(favorite, .awaitingReadback(true))
        XCTAssertFalse(favorite.beginChange(to: true, current: false))
        XCTAssertFalse(favorite.beginChange(to: false, current: true))
        XCTAssertFalse(favorite.acceptReadback(false))
        XCTAssertEqual(favorite, .awaitingReadback(true))
        XCTAssertTrue(favorite.acceptReadback(true))
        XCTAssertEqual(favorite, .confirmed(true))
    }

    func testGuideFavoriteUsesAuthoritativeCurrentValueBeforeAddingOrRemoving() {
        var favorite = LiveTVGuideFavoriteState.confirmed(false)
        XCTAssertFalse(favorite.beginChange(to: true, current: true))
        XCTAssertEqual(favorite, .confirmed(true))
        XCTAssertTrue(favorite.beginChange(to: false, current: true))
        XCTAssertFalse(favorite.acceptReadback(true))
        XCTAssertFalse(favorite.beginChange(to: false, current: true))
        XCTAssertTrue(favorite.acceptReadback(false))
        XCTAssertEqual(favorite, .confirmed(false))
    }

    @MainActor
    func testEmptyGuideSlotCanTuneItsExactChannelWithoutAProgram() async throws {
        let window = LiveTVGuideWindow(start: now)
        let alpha = try onNowChannel("alpha")
        let beta = try onNowChannel("beta")
        let future = try program("beta-upcoming", channel: "beta", from: 3600, to: 7200)
        let slots = LiveTVGuideCell.build([future], channelID: "beta", in: window)
        let empty = try XCTUnwrap(slots.first)
        XCTAssertNil(empty.program)
        XCTAssertEqual(empty.start, now)
        XCTAssertEqual(empty.end, future.start)
        XCTAssertEqual(slots.dropFirst().first?.program?.id, future.id)

        var tuned: [String] = []
        let scope = LiveTVGuideProgramWatch(channelID: "beta", authorized: { true }, tune: { tuned.append($0.id) })
        try await scope.watchChannel(in: { [alpha, beta] })
        XCTAssertEqual(tuned, ["beta"])
    }

    @MainActor
    func testEmptyGuideSlotRejectsAReplacementChannelEvenWhenItsNameMatches() async throws {
        let original = try onNowChannel("beta")
        let replacement = try JSONDecoder().decode(LiveTVItem.self, from: JSONEncoder().encode(
            ["Id": "new-beta", "Name": original.name]
        ))
        var tuned: [String] = []
        let scope = LiveTVGuideProgramWatch(channelID: original.id, authorized: { true }, tune: { tuned.append($0.id) })
        do {
            try await scope.watchChannel(in: { [replacement] })
            XCTFail("A different channel ID cannot satisfy a selection from a gap.")
        } catch let error as LiveTVGuideProgramWatch.Unavailable {
            XCTAssertEqual(error, .channel)
        }
        XCTAssertTrue(tuned.isEmpty)
    }

    func testFocusedGuideChannelUsesItsVisibleCurrentAiringAndUpdatesAtItsBoundary() throws {
        let playing = try homeChannel("alpha", name: "Playing", number: "1", favorite: false)
        let focused = try homeChannel("beta", name: "Focused", number: "2.1", favorite: false)
        let current = try program("current", channel: "beta", from: -60, to: 120, timer: "timer-current")
        let upcoming = try program("upcoming", channel: "beta", from: 120, to: 360)
        let window = LiveTVGuideWindow(start: now.addingTimeInterval(-30))
        let cells = LiveTVGuideCell.build([current, upcoming], channelID: "beta", in: window)

        let initial = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .channel("beta"), channels: [playing, focused], cells: cells, at: now
        ))
        XCTAssertEqual(initial.title, "current")
        XCTAssertEqual(initial.channel, focused.label)
        XCTAssertEqual(initial.time, try XCTUnwrap(current.start)..<XCTUnwrap(current.end))
        XCTAssertEqual(initial.recording, .single)

        let afterBoundary = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .channel("beta"), channels: [playing, focused], cells: cells, at: now.addingTimeInterval(120)
        ))
        XCTAssertEqual(afterBoundary.title, "upcoming")
        XCTAssertNil(afterBoundary.recording)

        let afterAirings = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .channel("beta"), channels: [playing, focused], cells: cells, at: now.addingTimeInterval(360)
        ))
        XCTAssertEqual(afterAirings.title, "Focused")
        XCTAssertNil(afterAirings.time)
    }

    func testFocusedGuideCellUsesThatAiringAndNeverSubstitutesOneIntoAGap() throws {
        let channel = try homeChannel("beta", name: "Beta", number: nil, favorite: false)
        let current = try program("current", channel: "beta", from: -60, to: 120)
        let upcoming = try program("upcoming", channel: "beta", from: 180, to: 360)
        let window = LiveTVGuideWindow(start: now.addingTimeInterval(-30))
        let cells = LiveTVGuideCell.build([current, upcoming], channelID: channel.id, in: window)
        let future = try XCTUnwrap(cells.first { $0.program?.id == upcoming.id })
        let gap = try XCTUnwrap(cells.first { $0.program == nil })

        let airing = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .cell(channelID: channel.id, start: future.start, programID: upcoming.id),
            channels: [channel], cells: cells, at: now
        ))
        XCTAssertEqual(airing.title, "upcoming")
        XCTAssertEqual(airing.channel, "Beta")
        let empty = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .cell(channelID: channel.id, start: gap.start, programID: nil),
            channels: [channel], cells: cells, at: now
        ))
        XCTAssertEqual(empty.title, "Beta")
        XCTAssertNil(empty.time)
        XCTAssertNil(empty.overview)
    }

    func testFocusedGuideRejectsRetiredRowsAndDifferentAiringsAtTheSamePosition() throws {
        let channel = try homeChannel("beta", name: "Beta", number: nil, favorite: false)
        let replacement = try homeChannel("new-beta", name: "Beta", number: nil, favorite: false)
        let current = try program("replacement-airing", channel: "beta", from: -60, to: 120)
        let window = LiveTVGuideWindow(start: now.addingTimeInterval(-30))
        let cells = LiveTVGuideCell.build([current], channelID: channel.id, in: window)
        let start = try XCTUnwrap(cells.first?.start)

        XCTAssertNil(LiveTVGuideFocusDetails(
            target: .cell(channelID: channel.id, start: start, programID: "retired-airing"),
            channels: [channel], cells: cells, at: now
        ))
        XCTAssertNil(LiveTVGuideFocusDetails(
            target: .channel(channel.id), channels: [replacement], cells: cells, at: now
        ))
        XCTAssertNil(LiveTVGuideFocusDetails(
            target: .channel(channel.id), channels: [channel, channel], cells: cells, at: now
        ))
    }

    func testFocusedGuideCategoryHidesExcludedAiringDetailsFromChannelAndCellFocus() throws {
        let channel = try homeChannel("beta", name: "Beta", number: nil, favorite: false)
        let excluded = try program("ordinary", channel: channel.id, from: -60, to: 120)
        let upcoming = try program("movie", channel: channel.id, from: 120, to: 360, isMovie: true)
        let window = LiveTVGuideWindow(start: now.addingTimeInterval(-30))
        let cells = LiveTVGuideCell.build([excluded, upcoming], channelID: channel.id, in: window)
        let excludedStart = try XCTUnwrap(cells.first { $0.program?.id == excluded.id }).start
        let upcomingStart = try XCTUnwrap(cells.first { $0.program?.id == upcoming.id }).start

        let channelDetails = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .channel(channel.id), channels: [channel], cells: cells, filter: .movies, at: now
        ))
        XCTAssertEqual(channelDetails.title, "Beta")
        XCTAssertNil(channelDetails.time)
        XCTAssertNil(channelDetails.overview)
        XCTAssertNil(channelDetails.airing)
        let filteredCell = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .cell(channelID: channel.id, start: excludedStart, programID: nil),
            channels: [channel], cells: cells, filter: .movies, at: now
        ))
        XCTAssertEqual(filteredCell, channelDetails)
        XCTAssertNil(filteredCell.airing)
        XCTAssertNil(LiveTVGuideFocusDetails(
            target: .cell(channelID: channel.id, start: excludedStart, programID: excluded.id),
            channels: [channel], cells: cells, filter: .movies, at: now
        ))
        let movie = try XCTUnwrap(LiveTVGuideFocusDetails(
            target: .cell(channelID: channel.id, start: upcomingStart, programID: upcoming.id),
            channels: [channel], cells: cells, filter: .movies, at: now
        ))
        XCTAssertEqual(movie.title, "movie")
        XCTAssertEqual(movie.time, try XCTUnwrap(upcoming.start)..<XCTUnwrap(upcoming.end))
        let airing = try XCTUnwrap(movie.airing)
        XCTAssertTrue(airing.matches(upcoming))
        XCTAssertFalse(airing.matches(try program("movie", channel: "other", from: 120, to: 360, isMovie: true)))
        XCTAssertFalse(airing.matches(try program("movie", channel: channel.id, from: 120, to: 420, isMovie: true)))
        XCTAssertFalse(airing.matches(try program("other", channel: channel.id, from: 120, to: 360, isMovie: true)))
    }

    private func program(_ id: String, channel: String = "alpha", from: TimeInterval, to: TimeInterval,
                         timer: String? = nil, isMovie: Bool? = nil) throws -> LiveTVProgram {
        var fields: [String: Any] = [
            "Id": id, "Name": id, "ChannelId": channel,
            "StartDate": now.addingTimeInterval(from).ISO8601Format(),
            "EndDate": now.addingTimeInterval(to).ISO8601Format(),
        ]
        if let timer { fields["TimerId"] = timer }
        if let isMovie { fields["IsMovie"] = isMovie }
        return try JSONDecoder().decode(LiveTVProgram.self, from: JSONSerialization.data(withJSONObject: fields))
    }
}
