import Foundation
import XCTest
@testable import MoonfinNative

final class ServerAdministrationTests: XCTestCase {
    func testMissingAdministratorPolicyDoesNotAuthorizeDashboardRequests() async throws {
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertEqual(request.url?.path, "/media/Users/Me")
            return Data(#"{"Id":"current","Policy":{"IsDisabled":false}}"#.utf8)
        }

        let hasAccess = await client.hasAccess()
        XCTAssertFalse(hasAccess)

        do {
            _ = try await client.load()
            XCTFail("The server must explicitly grant administrator access")
        } catch MediaServerError.http(403) {}
    }

    func testRevokedAndUnavailablePoliciesFailClosed() async {
        let disabled = makeClient(kind: .emby) { request in
            XCTAssertEqual(request.url?.path, "/media/Users/current")
            return Data(#"{"Id":"current","Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
        }
        let expired = makeClient(kind: .emby) { _ in throw MediaServerError.http(401) }

        let disabledAccess = await disabled.hasAccess()
        let expiredAccess = await expired.hasAccess()
        XCTAssertFalse(disabledAccess)
        XCTAssertFalse(expiredAccess)
    }

    // Translates the read paths from emby_admin_users_api_test.dart,
    // emby_admin_library_api_test.dart, and emby_admin_tasks_api_test.dart.
    func testEmbyDashboardReadsSystemUsersVirtualFoldersSessionsAndTasks() async throws {
        let client = makeClient(kind: .emby) { request in
            try Self.assertReadRequest(request)
            switch request.url?.path {
            case "/media/Users/current":
                return Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
            case "/media/System/Info":
                return Data(#"{"ServerName":"My Emby","Version":"4.9.3.0","OperatingSystem":"Linux"}"#.utf8)
            case "/media/Users/Query":
                return Data(#"{"TotalRecordCount":1,"Items":[{"Id":"u1","Name":"Chris","Policy":{"IsAdministrator":true}}]}"#.utf8)
            case "/media/Library/VirtualFolders/Query":
                return Data(#"{"Items":[{"ItemId":"l1","Name":"Movies","CollectionType":"movies"}]}"#.utf8)
            case "/media/Sessions":
                XCTAssertEqual(request.url?.query, "ActiveWithinSeconds=960")
                return Data(#"[{"Id":"s1","UserName":"Chris","DeviceName":"Living Room TV","Client":"Moonfin","NowPlayingItem":{"Name":"Example Title"},"PlayState":{"PlayMethod":"DirectPlay"}}]"#.utf8)
            case "/media/ScheduledTasks":
                XCTAssertEqual(request.url?.query, "IsHidden=false")
                return Data(#"[{"Id":"t1","Name":"Scan Media Library","State":"Running","CurrentProgressPercentage":42.5}]"#.utf8)
            default:
                XCTFail("Unexpected admin path: \(request.url?.path ?? "")")
                throw MediaServerError.http(404)
            }
        }

        let dashboard = try await client.load()
        XCTAssertEqual(dashboard.system.serverName, "My Emby")
        XCTAssertEqual(dashboard.users.values.first?.name, "Chris")
        XCTAssertEqual(dashboard.users.values.first?.isAdministrator, true)
        XCTAssertEqual(dashboard.libraries.values.first?.name, "Movies")
        XCTAssertEqual(dashboard.sessions.values.first?.title, "Example Title")
        XCTAssertEqual(dashboard.scheduledTasks.values.first?.progress, 42.5)
    }

    func testJellyfinUsesUnwrappedListsAndRetainsOtherSectionsWhenOneIsUnavailable() async throws {
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            switch request.url?.path {
            case "/media/Users/Me":
                return Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
            case "/media/System/Info":
                return Data(#"{"ServerName":"My Jellyfin","Version":"12.0.0"}"#.utf8)
            case "/media/Users":
                return Data(#"[{"Id":"u1","Name":"Chris"}]"#.utf8)
            case "/media/Library/VirtualFolders":
                return Data(#"[{"Name":"Movies","CollectionType":"movies"}]"#.utf8)
            case "/media/Sessions":
                XCTAssertEqual(request.url?.query, "activeWithinSeconds=960")
                throw MediaServerError.http(404)
            case "/media/ScheduledTasks":
                XCTAssertEqual(request.url?.query, "isHidden=false")
                return Data("[]".utf8)
            default:
                XCTFail("Unexpected admin path: \(request.url?.path ?? "")")
                throw MediaServerError.http(404)
            }
        }

        let dashboard = try await client.load()
        XCTAssertEqual(dashboard.system.serverName, "My Jellyfin")
        XCTAssertEqual(dashboard.users.values.first?.name, "Chris")
        XCTAssertEqual(dashboard.libraries.values.first?.name, "Movies")
        XCTAssertNotNil(dashboard.sessions.error)
        XCTAssertTrue(dashboard.scheduledTasks.values.isEmpty)
        XCTAssertNil(dashboard.scheduledTasks.error)
    }

    // Translates test/ui/screens/admin/admin_dashboard_screen_test.dart.
    func testSessionPlayMethodUsesSourcePlaybackAndTranscodingInformation() throws {
        let cases: [(String, String?)] = [
            (#"{"Id":"s"}"#, nil),
            (#"{"Id":"s","NowPlayingItem":{},"TranscodingInfo":{"IsVideoDirect":true,"IsAudioDirect":true}}"#, "Remux"),
            (#"{"Id":"s","NowPlayingItem":{},"TranscodingInfo":{"IsVideoDirect":true,"IsAudioDirect":false}}"#, "Direct Stream"),
            (#"{"Id":"s","NowPlayingItem":{},"TranscodingInfo":{"IsVideoDirect":false,"IsAudioDirect":false,"VideoCodec":"h264"},"PlayState":{"PlayMethod":"Transcode"}}"#, "Transcode"),
            (#"{"Id":"s","NowPlayingItem":{},"PlayState":{"PlayMethod":"DirectStream"}}"#, "Direct Play")
        ]

        for (response, expected) in cases {
            let session = try JSONDecoder().decode(AdministrationSession.self, from: Data(response.utf8))
            XCTAssertEqual(session.playMethod, expected)
        }
    }

    private func makeClient(
        kind: ServerKind,
        send: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> ServerAdministrationClient {
        let session = ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: kind.name, kind: kind,
            userID: "current", userName: "Chris", token: "authenticated-token", deviceID: "test-device"
        )
        return ServerAdministrationClient(session: session, send: send)
    }

    private static func assertReadRequest(_ request: URLRequest) throws {
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization")).contains("authenticated-token"))
    }

    func testMediaSummaryUsesExactFreshReadsAndOnlyRefillsTheMissingMetric() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/Items/Counts":
                return Data(#"{"MovieCount":12,"SeriesCount":3,"EpisodeCount":24,"AlbumCount":0,"SongCount":16,"MusicVideoCount":4,"BoxSetCount":6}"#.utf8)
            case "/media/Items":
                return Data(#"{"TotalRecordCount":7,"Items":[]}"#.utf8)
            default: throw MediaServerError.http(404)
            }
        }
        let summary = try await client.mediaSummary()
        XCTAssertEqual(summary[.movies], 12)
        XCTAssertEqual(summary[.albums], 0)
        XCTAssertEqual(summary[.books], 7)
        XCTAssertEqual(summary.count, 8)
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/media/Users/Me", "/media/Items/Counts", "/media/Users/Me", "/media/Items"])
        XCTAssertEqual(requests.map(\.query), [[:], [:], [:], Self.bookCountQuery])
    }

    func testEmbyMediaSummaryLeavesAnUnavailableFallbackAbsentAndKeepsOtherValues() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .emby) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case "/media/Items/Counts":
                return Data(#"{"MovieCount":12,"SeriesCount":3,"EpisodeCount":24,"AlbumCount":0,"SongCount":16,"MusicVideoCount":4,"BoxSetCount":6}"#.utf8)
            case "/media/Items": throw MediaServerError.http(503)
            default: throw MediaServerError.http(404)
            }
        }
        let summary = try await client.mediaSummary()
        XCTAssertEqual(summary[.collections], 6)
        XCTAssertEqual(summary[.albums], 0)
        XCTAssertNil(summary[.books])
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/media/Users/current", "/media/Items/Counts", "/media/Users/current", "/media/Items"])
        XCTAssertEqual(requests.last?.query, Self.bookCountQuery)
    }

    func testMediaSummaryRechecksCurrentNonDisabledAdministratorBeforeAnyFallback() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let count = await trace.record(request)
            switch (request.url?.path, count) {
            case ("/media/Users/Me", 1): return Self.adminPolicy
            case ("/media/Items/Counts", 2): return Data(#"{"MovieCount":1}"#.utf8)
            case ("/media/Users/Me", 3):
                return Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
            default:
                XCTFail("A disabled administrator must make no fallback read.")
                throw MediaServerError.http(404)
            }
        }
        do {
            _ = try await client.mediaSummary()
            XCTFail("A revoked administrator must not receive the old summary.")
        } catch MediaServerError.http(403) {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/media/Users/Me", "/media/Items/Counts", "/media/Users/Me"])
    }

    func testMediaSummaryNeverSendsCountsForAnOrdinaryOrDisabledProfile() async throws {
        for policy in [#"{"IsAdministrator":false,"IsDisabled":false}"#, #"{"IsAdministrator":true,"IsDisabled":true}"#] {
            let trace = MediaSummaryTrace()
            let client = makeClient(kind: .jellyfin) { request in
                await trace.record(request)
                return Data("{\"Policy\":\(policy)}".utf8)
            }
            do {
                _ = try await client.mediaSummary()
                XCTFail("This account must not read server media counts.")
            } catch MediaServerError.http(403) {}
            let requests = await trace.requests
            XCTAssertEqual(requests.map(\.path), ["/media/Users/Me"])
        }
    }

    func testMediaSummaryDoesNotTreatADeniedCountsRouteAsMissingMetrics() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            if request.url?.path == "/media/Users/Me" { return Self.adminPolicy }
            throw MediaServerError.http(403)
        }
        do {
            _ = try await client.mediaSummary()
            XCTFail("The counts route denied access.")
        } catch MediaServerError.http(403) {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/media/Users/Me", "/media/Items/Counts"])
    }

    @MainActor
    func testMediaSummaryStopsBetweenHeldPermissionAndAChangedLocalScope() async throws {
        let trace = MediaSummaryTrace()
        let scope = MediaSummaryScope()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            await scope.retire()
            return Self.adminPolicy
        }
        do {
            _ = try await client.mediaSummary(isCurrent: { scope.current })
            XCTFail("Replacing the active media profile must cancel the load.")
        } catch is CancellationError {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/media/Users/Me"])
    }

    // Translates the scoped counts and exact insight fields in admin_content_analytics_screen_test.dart.
    func testContentAnalyticsUsesAuthorizedFoldersAndOnlyPerLibraryCounts() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let folders = kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders"
            let inventory = #"[{"ItemId":"h1","Name":"Camera Roll","CollectionType":"HomeVideos"},{"ItemId":"m1","Name":"Films","CollectionType":"movies"},{"ItemId":"c1","Name":"Collections","CollectionType":"boxsets"},{"ItemId":"v1","Name":"Broadcasts","CollectionType":"Live TV"},{"ItemId":"p1","Name":"Playlists","CollectionType":"playlists"},{"Name":"Missing ID","CollectionType":"movies"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case folders: return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    switch query?.first(where: { $0.name == "IncludeItemTypes" })?.value {
                    case "Movie": return Data(#"{"TotalRecordCount":17,"Items":[{"Id":"one"}]}"#.utf8)
                    case "Video": return Data(#"{"TotalRecordCount":0,"Items":[]}"#.utf8)
                    case "Photo": return Data(#"{"TotalRecordCount":"unknown","Items":[{"Id":"only-one-page"}]}"#.utf8)
                    default: throw MediaServerError.invalidResponse
                    }
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            XCTAssertEqual(libraries.map(\.id), ["m1", "h1"])
            XCTAssertEqual(libraries.first?.counts, [.movies: 17])
            XCTAssertEqual(libraries.last?.counts, [.videos: 0], "A single partial item is not a total count.")
            let requests = await trace.requests.filter { $0.path?.hasPrefix("/media/Users/") != true }
            XCTAssertEqual(requests.first?.path, folders)
            XCTAssertEqual(requests.dropFirst().compactMap(\.path), Array(repeating: "/media/Items", count: 3))
            let expected: [(String, String)] = [("m1", "Movie"), ("h1", "Video"), ("h1", "Photo")]
            let actual = requests.dropFirst().map(\.query)
            for (parent, type) in expected {
                XCTAssertTrue(actual.contains(Self.analyticsQuery(parent: parent, types: type)))
            }
        }
    }

    func testContentAnalyticsUsesOnlyTheProviderSpecificInsightFields() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    if request.url?.query()?.contains("Fields=") != true { return Data(#"{"TotalRecordCount":1}"#.utf8) }
                    return Data(#"{"TotalRecordCount":1,"Items":[{"Id":"film1","Name":"Night Film","Type":"Movie","ProductionYear":2024,"OfficialRating":"pg","Genres":["Drama"],"MediaSources":[{"Container":"mkv","MediaStreams":[{"Type":"Video","Codec":"Hevc"},{"Type":"Audio","Codec":"AAC"},{"Type":"Subtitle","Codec":"srt"}]},{"Container":"mkv","MediaStreams":[{"Type":"Video","Codec":"HEVC"}]}]}]}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
            XCTAssertEqual(insights.details[.genres], ["Drama": 1])
            XCTAssertEqual(insights.details[.years], ["2024": 1])
            XCTAssertEqual(insights.details[.ratings], ["PG": 1])
            XCTAssertEqual(insights.details[.containers], ["MKV": 2])
            XCTAssertEqual(insights.details[.videoCodecs], ["HEVC": 2])
            XCTAssertEqual(insights.details[.audioCodecs], ["AAC": 1])
            let requests = await trace.requests
            XCTAssertEqual(requests.last?.query, Self.analyticsQuery(parent: "m1", types: "Movie", start: 0, emby: kind == .emby))
        }
    }

    func testContentAnalyticsDoesNotTreatAMalformedEmbyInventoryAsAnEmptyServer() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .emby) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case "/media/Library/VirtualFolders/Query": return Data(#"{"Unexpected":[]}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        do {
            _ = try await client.libraryAnalyticsCounts()
            XCTFail("Emby must explicitly return its library inventory.")
        } catch is DecodingError {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/media/Users/current", "/media/Library/VirtualFolders/Query"])
    }

    @MainActor
    func testContentAnalyticsDoesNotContinueAPartialOrRetiredInsightRead() async throws {
        for retire in [false, true] {
            let trace = MediaSummaryTrace()
            let scope = MediaSummaryScope()
            let client = makeClient(kind: .jellyfin) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case "/media/Users/Me": return Self.adminPolicy
                case "/media/Library/VirtualFolders": return Data(#"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#.utf8)
                case "/media/Items":
                    if request.url?.query()?.contains("StartIndex=") != true { return Data(#"{"TotalRecordCount":800}"#.utf8) }
                    if retire { await scope.retire() }
                    return Data(#"{"TotalRecordCount":800,"Items":[{"Id":"film1","Type":"Movie"}]}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let library = try XCTUnwrap(libraries.first)
            do {
                _ = try await client.libraryAnalyticsInsights(for: library, isCurrent: { scope.current })
                XCTFail("Malformed and retired data must not be published as library-wide insights.")
            } catch is CancellationError {
                XCTAssertTrue(retire)
            } catch MediaServerError.invalidResponse {
                XCTAssertFalse(retire)
            }
            let pages = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertEqual(pages, ["0"])
        }
    }

    private static func analyticsQuery(parent: String, types: String, start: Int? = nil,
                                       emby: Bool = false) -> [String: String] {
        var query = ["ParentId": parent, "IncludeItemTypes": types, "Recursive": "true", "EnableTotalRecordCount": "true",
                     "Limit": "1"]
        if let start {
            query["Fields"] = emby ? "Genres,MediaSources,ProductionYear,OfficialRating" : "Genres,MediaSources"
            query["StartIndex"] = String(start)
            query["Limit"] = "300"
            query["SortBy"] = "SortName"
            query["SortOrder"] = "Ascending"
            query["EnableImageTypes"] = "Primary"
            query["ImageTypeLimit"] = "1"
        }
        return query
    }

    func testContentAnalyticsCodecUsesItsExactLibraryPagesAndUniqueVideoMatches() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let pages = await trace.requests.compactMap { $0.query["StartIndex"] }
                    guard let start = pages.last else { return Data(#"{"TotalRecordCount":301}"#.utf8) }
                    return try Self.codecFixturePage(start: start, changeFirst: pages.filter { $0 == "0" }.count > 1)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let library = try XCTUnwrap(libraries.first)
            let insights = try await client.libraryAnalyticsInsights(for: library)
            XCTAssertEqual(insights.details[.videoCodecs]?["HEVC"], 3)
            XCTAssertNil(insights.category(.videoCodecs, key: "unlisted"))
            let category = try XCTUnwrap(insights.category(.videoCodecs, key: "HEVC"))
            XCTAssertEqual(category.dimension, .videoCodecs)
            try await client.authorizeAnalyticsCategory(category)
            let items = category.items
            XCTAssertEqual(items.map(\.id), ["film-0", "film-300"])
            XCTAssertEqual(items.map(\.name), ["Night Film", "Late HEVC Film"])
            let originalPages = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertEqual(originalPages, ["0", "300"], "Opening a codec reuses the library’s existing pages.")

            do {
                try await client.verifyAnalyticsEditorItem(items[0], in: category)
                XCTFail("An item that only has audio HEVC no longer belongs to the video codec results.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            try await client.verifyAnalyticsEditorItem(items[1], in: category)
            let readbackPages = await trace.requests.filter { $0.query["StartIndex"] != nil }
            XCTAssertEqual(readbackPages.map(\.query), [0, 300, 0, 300].map {
                Self.analyticsQuery(parent: "m1", types: "Movie", start: $0, emby: kind == .emby)
            })
            let paths = await trace.requests.map(\.path)
            XCTAssertFalse(paths.contains { $0?.contains("/film-") == true })
        }
    }

    @MainActor
    func testContentAnalyticsCodecPreventsRetiredOrMismatchedHandoffs() async throws {
        let trace = MediaSummaryTrace()
        let scope = MediaSummaryScope()
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/Library/VirtualFolders":
                let inventories = await trace.requests.filter { $0.path == "/media/Library/VirtualFolders" }
                if inventories.count == 4 {
                    return Data(#"[{"ItemId":"m1","Name":"Films","CollectionType":"tvshows"}]"#.utf8)
                }
                return Data(#"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#.utf8)
            case "/media/Items":
                let pages = await trace.requests.compactMap { $0.query["StartIndex"] }
                guard let start = pages.last else { return Data(#"{"TotalRecordCount":301}"#.utf8) }
                if pages.count > 2 { await scope.retire() }
                return try Self.codecFixturePage(start: start, changeFirst: false)
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.libraryAnalyticsCounts()
        let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
        let category = try XCTUnwrap(insights.category(.videoCodecs, key: "HEVC"))
        try await client.authorizeAnalyticsCategory(category, isCurrent: { scope.current })
        let items = category.items
        do {
            try await client.verifyAnalyticsEditorItem(items[1], in: category, isCurrent: { scope.current })
            XCTFail("A library that changed its identity cannot hand off a cached row.")
        } catch AdministrationAnalyticsCategoryError.changed {}
        do {
            try await client.verifyAnalyticsEditorItem(items[1], in: category, isCurrent: { scope.current })
            XCTFail("A page received after the current profile changes must not open an editor.")
        } catch is CancellationError {}
        let requests = await trace.requests
        XCTAssertEqual(requests.compactMap { $0.query["StartIndex"] }, ["0", "300", "300"])
        XCTAssertFalse(requests.map(\.path).contains { $0?.contains("/film-") == true })
    }

    private static func codecFixturePage(start: String, changeFirst: Bool) throws -> Data {
        let position = Int(start) ?? 0
        let rows: [[String: Any]] = (position..<min(position + 300, 301)).map { index in
            let first = index == 0 && !changeFirst
            let codec = first || index == 300 ? "hEvC" : "h264"
            let name = index == 0 ? "Night Film" : index == 300 ? "Late HEVC Film" : "Film \(index)"
            var streams = [["Type": "Video", "Codec": codec]]
            if first { streams.append(["Type": "Video", "Codec": "HEVC"]) }
            if index == 1 || (index == 0 && changeFirst) { streams.append(["Type": "Audio", "Codec": "hevc"]) }
            return ["Id": "film-\(index)", "Name": name, "Type": "Movie", "MediaSources": [["MediaStreams": streams]]]
        }
        return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": 301])
    }

    func testContentAnalyticsSeparatesEqualTechnicalKeysAndRechecksEachDimension() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let fields = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
                    guard let offset = fields.first(where: { $0.name == "StartIndex" })?.value else {
                        return Data(#"{"TotalRecordCount":301}"#.utf8)
                    }
                    let reads = await trace.requests.filter { $0.query["StartIndex"] == offset }.count
                    return try Self.technicalPage(start: Int(offset) ?? 0, changed: reads == 2)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
            XCTAssertEqual(insights.details[.audioCodecs]?["AAC"], 2)
            XCTAssertEqual(insights.details[.containers]?["AAC"], 1)
            XCTAssertNil(insights.category(.genres, key: "AAC"))
            let audio = try XCTUnwrap(insights.category(.audioCodecs, key: "AAC"))
            let container = try XCTUnwrap(insights.category(.containers, key: "AAC"))
            let video = try XCTUnwrap(insights.category(.videoCodecs, key: "AAC"))
            XCTAssertEqual([audio.dimension, container.dimension, video.dimension], [.audioCodecs, .containers, .videoCodecs])
            XCTAssertEqual([audio.key, container.key, video.key], ["AAC", "AAC", "AAC"])
            XCTAssertEqual(audio.items.map(\.id), ["film-0"])
            XCTAssertEqual(container.items.map(\.id), ["film-300"])
            XCTAssertEqual(video.items.map(\.id), ["film-1"])
            try await client.authorizeAnalyticsCategory(audio)
            try await client.authorizeAnalyticsCategory(container)
            let original = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertEqual(original, ["0", "300"], "Opening each category reuses the completed library pages.")

            do {
                try await client.verifyAnalyticsEditorItem(container.items[0], in: audio)
                XCTFail("Equal labels cannot authorize a row in another dimension.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            let crossDimension = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertEqual(crossDimension, original)
            for category in [audio, container] {
                let chosen = try XCTUnwrap(category.items.first)
                do {
                    try await client.verifyAnalyticsEditorItem(chosen, in: category)
                    XCTFail("The fresh row only matches the other dimension.")
                } catch AdministrationAnalyticsCategoryError.changed {}
                try await client.verifyAnalyticsEditorItem(chosen, in: category)
            }
            let final = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
            XCTAssertEqual(final, [0, 300, 0, 0, 300, 300].map {
                Self.analyticsQuery(parent: "m1", types: "Movie", start: $0, emby: kind == .emby)
            })
        }
    }

    func testContentAnalyticsContainerKeepsBookPathFormatForExactEditorProof() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/Library/VirtualFolders":
                return Data(#"[{"ItemId":"b1","Name":"Books","CollectionType":"books"}]"#.utf8)
            case "/media/Items":
                return Data(#"{"TotalRecordCount":1,"Items":[{"Id":"book-1","Name":"Novel","Type":"Book","Container":"mp3","MediaSources":[{"Path":"C:\\Books\\Novel.EPUB","Container":"m4b"}]}]}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.libraryAnalyticsCounts()
        let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
        XCTAssertEqual(insights.details[.containers], ["EPUB": 1])
        XCTAssertNil(insights.category(.containers, key: "M4B"))
        let category = try XCTUnwrap(insights.category(.containers, key: "EPUB"))
        let book = try XCTUnwrap(category.items.first)
        XCTAssertEqual(book.id, "book-1")
        try await client.verifyAnalyticsEditorItem(book, in: category)
        let queries = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
        XCTAssertEqual(queries.map { $0["Fields"] }, ["Genres,People,Path,MediaSources", "Genres,People,Path,MediaSources"])
        XCTAssertTrue(queries.allSatisfy { $0["ParentId"] == "b1" && $0["IncludeItemTypes"] == "Book,AudioBook" })
    }

    private static func technicalPage(start: Int, changed: Bool) throws -> Data {
        let rows: [[String: Any]] = (start..<min(start + 300, 301)).map { index in
            let audio = index == (changed ? 300 : 0)
            let container = index == (changed ? 0 : 300)
            let streams = [["Type": "Video", "Codec": index == 1 ? "AAC" : "hevc"],
                           ["Type": "Audio", "Codec": audio ? "aac" : "ac3"],
                           ["Type": audio ? "Audio" : "Subtitle", "Codec": "AaC"]]
            var source: [String: Any] = ["MediaStreams": streams]
            if !container { source["Container"] = "mkv" }
            return ["Id": "film-\(index)", "Name": "Film \(index)", "Type": "Movie", "MediaSources": [source],
                    "Container": "aAc,adts"]
        }
        return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": 301])
    }

    func testContentAnalyticsAllLibrariesAggregatesUniqueTechnicalSamplesAcrossBothProviders() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Self.aggregateInventory(kind: kind)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    let parent = try XCTUnwrap(query["ParentId"])
                    let start = query["StartIndex"].flatMap(Int.init)
                    return try Self.aggregatePage(parent: parent, start: start)
                default: throw MediaServerError.invalidResponse
                }
            }
            let surfaced = try await client.libraryAnalyticsCounts()
            XCTAssertEqual(surfaced.map(\.id), ["m1", "h1", "m2"])
            let before = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertTrue(before.isEmpty)
            let profile = try await client.allLibraryTechnicalProfile(for: surfaced)
            XCTAssertEqual(profile.counts[.containers], ["MKV": 2, "MP4": 1])
            XCTAssertEqual(profile.counts[.videoCodecs], ["H264": 1, "HEVC": 2])
            XCTAssertEqual(profile.counts[.audioCodecs], ["AAC": 3, "AC3": 1])
            let requests = await trace.requests
            XCTAssertEqual(requests.filter { $0.query["StartIndex"] != nil }.map(\.query), [("m1", 0), ("m1", 300), ("m2", 0)].map {
                Self.analyticsQuery(parent: $0.0, types: "Movie", start: $0.1, emby: kind == .emby)
            })
            XCTAssertEqual(Set(requests.compactMap { $0.query["ParentId"] }), ["m1", "m2", "h1"])
            XCTAssertEqual(requests.filter { $0.path?.contains("/Library/VirtualFolders") == true }.count, 3,
                           "The surfaced inventory must still be authorized after all pages complete.")
        }
    }

    @MainActor
    func testContentAnalyticsAllLibrariesWithholdsIncompleteRetiredAndChangedData() async throws {
        enum Failure: CaseIterable, Equatable, Sendable { case partial, retired, revoked, changedInventory, inconsistentItem }
        for failure in Failure.allCases {
            let trace = MediaSummaryTrace()
            let scope = MediaSummaryScope()
            let client = makeClient(kind: .jellyfin) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case "/media/Users/Me":
                    let finished = await trace.requests.contains { $0.query["ParentId"] == "m2" && $0.query["StartIndex"] == "0" }
                    if finished && failure == .revoked { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case "/media/Library/VirtualFolders":
                    let attempts = await trace.requests.filter { $0.path == "/media/Library/VirtualFolders" }.count
                    return Self.aggregateInventory(kind: .jellyfin, includeNewLibrary: attempts == 2 && failure == .changedInventory)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    let parent = try XCTUnwrap(query["ParentId"])
                    let start = query["StartIndex"].flatMap(Int.init)
                    if parent == "m1", start == 300, failure == .retired { await scope.retire() }
                    return try Self.aggregatePage(parent: parent, start: start,
                                                  partial: failure == .partial, inconsistent: failure == .inconsistentItem)
                default: throw MediaServerError.invalidResponse
                }
            }
            let surfaced = try await client.libraryAnalyticsCounts()
            do {
                _ = try await client.allLibraryTechnicalProfile(for: surfaced, isCurrent: { scope.current })
                XCTFail("Incomplete or no longer authorized reports must not produce totals: \(failure)")
            } catch is CancellationError {
                XCTAssertEqual(failure, .retired)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(failure, .revoked)
            } catch MediaServerError.invalidResponse {
                XCTAssertTrue([Failure.inconsistentItem, .partial].contains(failure))
            } catch AdministrationAnalyticsCategoryError.changed {
                XCTAssertEqual(failure, .changedInventory)
            }
            let started = await trace.requests.compactMap { $0.query["StartIndex"] }
            switch failure {
            case .changedInventory: XCTAssertTrue(started.isEmpty)
            case .partial, .retired: XCTAssertEqual(started, ["0", "300"])
            case .revoked, .inconsistentItem: XCTAssertEqual(started, ["0", "300", "0"])
            }
        }
    }

    private static func aggregateInventory(kind: ServerKind, includeNewLibrary: Bool = false) -> Data {
        let existing = #"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"},{"ItemId":"m2","Name":"Archive","CollectionType":"movies"},{"ItemId":"h1","Name":"Camera Roll","CollectionType":"homevideos"},{"ItemId":"c1","Name":"Collections","CollectionType":"boxsets"}]"#
        let extra = #",{"ItemId":"m3","Name":"Recently Added","CollectionType":"movies"}]"#
        let inventory = includeNewLibrary ? String(existing.dropLast()) + extra : existing
        return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
    }

    private static func aggregatePage(parent: String, start: Int?, partial: Bool = false,
                                      inconsistent: Bool = false) throws -> Data {
        let counts = ["m1": 301, "m2": 2, "h1": 4]
        let total = try XCTUnwrap(counts[parent])
        func item(_ id: String, _ container: String, _ video: String, _ audio: [String]) -> [String: Any] {
            let streams = [["Type": "Video", "Codec": video]] + audio.map { ["Type": "Audio", "Codec": $0] }
            return ["Id": id, "Type": "Movie", "MediaSources": [["Container": container, "MediaStreams": streams]]]
        }
        let shared = item("shared-film", "mkv", "h264", [inconsistent && parent == "m2" ? "Opus" : "AAC"])
        let items: [[String: Any]]
        switch (parent, start) {
        case ("m1", 0): items = [shared] + (0..<299).map { ["Id": "untagged-\($0)", "Type": "Movie"] }
        case ("m1", 300): items = partial ? [] : [item("film-tail", "mp4", "hevc", ["aac", "AAC"])]
        case ("m2", 0): items = [shared, item("archive-only", "MKV", "HEVC", ["ac3"])]
        default: items = []
        }
        return try JSONSerialization.data(withJSONObject: ["Items": items, "TotalRecordCount": total])
    }

    func testContentAnalyticsAggregateCategoriesUseOnlyVerifiedOriginsAndTypedMatches() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me":
                    let archivePages = await trace.requests.filter { $0.query["ParentId"] == "m2" && $0.query["StartIndex"] == "0" }.count
                    if archivePages == 4 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Self.aggregateInventory(kind: kind)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    let parent = try XCTUnwrap(query["ParentId"])
                    let offset = query["StartIndex"]
                    let reads = await trace.requests.filter { $0.query["ParentId"] == parent && $0.query["StartIndex"] == offset }.count
                    return try Self.aggregateCategoryPage(parent: parent, offset: offset, reads: reads)
                default: throw MediaServerError.invalidResponse
                }
            }
            let surfaced = try await client.libraryAnalyticsCounts()
            let profile = try await client.allLibraryTechnicalProfile(for: surfaced)
            XCTAssertEqual(profile.counts[.audioCodecs]?["AAC"], 4)
            XCTAssertEqual(profile.counts[.containers]?["AAC"], 1)
            let audio = try XCTUnwrap(profile.category(.audioCodecs, key: "AAC"))
            let containers = try XCTUnwrap(profile.category(.containers, key: "AAC"))
            XCTAssertEqual(audio.dimension, .audioCodecs)
            XCTAssertEqual(containers.dimension, .containers)
            XCTAssertEqual(audio.items.map(\.id), ["film-shared", "film-tail", "film-archive"])
            XCTAssertEqual(containers.items.map(\.id), ["film-container"])
            try await client.authorizeAnalyticsCategory(audio)
            do {
                try await client.verifyAnalyticsEditorItem(containers.items[0], in: audio)
                XCTFail("A container with the same name cannot authorize a different title in audio results.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            let initial = await Self.aggregateCategoryTrace(trace)
            XCTAssertEqual(initial, ["m1:0", "m1:300", "m2:0"])

            try await client.verifyAnalyticsEditorItem(audio.items[0], in: audio)
            let fallback = await Self.aggregateCategoryTrace(trace)
            XCTAssertEqual(fallback, initial + ["m1:0", "m2:0"], "A missing item may use another already recorded origin.")
            do {
                try await client.verifyAnalyticsEditorItem(audio.items[1], in: audio)
                XCTFail("The old origin has AAC only in its container and cannot open the audio result.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            let stale = await Self.aggregateCategoryTrace(trace)
            XCTAssertEqual(stale, fallback + ["m1:300"], "An unknown origin must wait for an explicit refresh.")

            let refreshed = try await client.refreshAnalyticsCategory(audio)
            let current = try XCTUnwrap(refreshed)
            XCTAssertEqual(current.dimension, .audioCodecs)
            XCTAssertEqual(current.key, "AAC")
            let moved = try XCTUnwrap(current.items.first { $0.id == "film-tail" })
            try await client.verifyAnalyticsEditorItem(moved, in: current)
            let final = await Self.aggregateCategoryTrace(trace)
            XCTAssertEqual(final, stale + ["m1:0", "m1:300", "m2:0", "m2:0"])
            do {
                try await client.verifyAnalyticsEditorItem(moved, in: current)
                XCTFail("A retired administrator cannot read even a known originating page.")
            } catch MediaServerError.http(403) {}
            let revoked = await Self.aggregateCategoryTrace(trace)
            XCTAssertEqual(revoked, final)
        }
    }

    private static func aggregateCategoryTrace(_ trace: MediaSummaryTrace) async -> [String] {
        await trace.requests.compactMap { entry in
            guard let parent = entry.query["ParentId"], let offset = entry.query["StartIndex"] else { return nil }
            return "\(parent):\(offset)"
        }
    }

    private static func aggregateCategoryPage(parent: String, offset: String?, reads: Int) throws -> Data {
        func item(_ id: String, container: String = "mkv", audio: [String] = ["aac"]) -> [String: Any] {
            return ["Id": id, "Name": id, "Type": "Movie", "MediaSources": [["Container": container,
                     "MediaStreams": audio.map { ["Type": "Audio", "Codec": $0] }]]]
        }
        let shared = item("film-shared")
        let tail = item("film-tail", container: "mp4", audio: ["AAC", "aac"])
        var total = ["m1": 301, "m2": 3, "h1": 4][parent] ?? 0
        let items: [[String: Any]]
        switch (parent, offset) {
        case ("m1", "0"):
            let first = reads == 1 ? shared : ["Id": "removed-from-films", "Type": "Movie"]
            items = [first] + (0..<299).map { ["Id": "untagged-\($0)", "Type": "Movie"] }
        case ("m1", "300"):
            if reads == 1 { items = [tail] }
            else if reads == 2 { items = [item("film-tail", container: "AAC", audio: ["ac3"])] }
            else { items = [["Id": "replacement", "Type": "Movie"]] }
        case ("m2", "0"):
            let archive = [shared, item("film-archive"), item("film-container", container: "AAC", audio: ["ac3"])]
            items = reads >= 3 ? archive + [tail] : archive
            total = items.count
        default:
            items = []
        }
        return try JSONSerialization.data(withJSONObject: ["Items": items, "TotalRecordCount": total])
    }

    func testContentAnalyticsGenreAndRatingUsePerTitleTypedNormalization() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    guard let start = query["StartIndex"].flatMap(Int.init) else { return Data(#"{"TotalRecordCount":301}"#.utf8) }
                    let times = await trace.requests.filter { $0.query["StartIndex"] == String(start) }.count
                    return try Self.genreRatingFixturePage(start: start, changed: times == 2)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
            XCTAssertEqual(insights.details[.genres], ["PG": 1, "PG-13": 1, "Drama": 1])
            XCTAssertEqual(insights.details[.ratings], ["PG": 1, "PG-13": 1, "R": 1])
            XCTAssertNil(insights.category(.genres, key: ""))
            XCTAssertNil(insights.category(.ratings, key: "TV-MA"), "CustomRating must not populate OfficialRating groups.")
            let genre = try XCTUnwrap(insights.category(.genres, key: "PG"))
            let rating = try XCTUnwrap(insights.category(.ratings, key: "PG"))
            XCTAssertEqual(genre.dimension, .genres)
            XCTAssertEqual(rating.dimension, .ratings)
            XCTAssertEqual(genre.items.map(\.id), ["film-0"])
            XCTAssertEqual(rating.items.map(\.id), ["film-300"])
            XCTAssertEqual(insights.category(.genres, key: " pG ")?.items.map(\.id), ["film-0"])
            XCTAssertEqual(insights.category(.genres, key: " pG ")?.key, "PG")
            XCTAssertEqual(insights.category(.ratings, key: " pg ")?.items.map(\.id), ["film-300"])
            try await client.authorizeAnalyticsCategory(genre)
            try await client.authorizeAnalyticsCategory(rating)
            do {
                try await client.verifyAnalyticsEditorItem(rating.items[0], in: genre)
                XCTFail("Equal labels in different dimensions cannot authorize an unrelated row.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            let original = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertEqual(original, ["0", "300"])
            for category in [genre, rating] {
                let item = try XCTUnwrap(category.items.first)
                do {
                    try await client.verifyAnalyticsEditorItem(item, in: category)
                    XCTFail("A fresh copy that matches only the other dimension must be rejected.")
                } catch AdministrationAnalyticsCategoryError.changed {}
                try await client.verifyAnalyticsEditorItem(item, in: category)
            }
            let final = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
            XCTAssertEqual(final, [0, 300, 0, 0, 300, 300].map {
                Self.analyticsQuery(parent: "m1", types: "Movie", start: $0, emby: kind == .emby)
            })
        }
    }

    func testContentAnalyticsKeepsMusicalGenresWithoutAContentRatingCategory() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/Library/VirtualFolders":
                return Data(#"[{"ItemId":"music1","Name":"Music","CollectionType":"music"}]"#.utf8)
            case "/media/Items":
                return Data(#"{"TotalRecordCount":1,"Items":[{"Id":"album-1","Type":"MusicAlbum","Name":"Album","Genres":[" Jazz ","jazz"],"OfficialRating":" PG "}]}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.libraryAnalyticsCounts()
        let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
        XCTAssertEqual(insights.details[.genres], ["Jazz": 1])
        XCTAssertNil(insights.details[.ratings])
        XCTAssertNil(insights.category(.ratings, key: "PG"))
        let jazz = try XCTUnwrap(insights.category(.genres, key: "Jazz"))
        try await client.verifyAnalyticsEditorItem(try XCTUnwrap(jazz.items.first), in: jazz)
        let pages = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
        XCTAssertEqual(pages, [Self.analyticsQuery(parent: "music1", types: "Audio,MusicAlbum", start: 0),
                               Self.analyticsQuery(parent: "music1", types: "Audio,MusicAlbum", start: 0)])
    }

    private static func genreRatingFixturePage(start: Int, changed: Bool) throws -> Data {
        let rows: [[String: Any]] = (start..<min(start + 300, 301)).map { index in
            var item: [String: Any] = ["Id": "film-\(index)", "Type": "Movie", "Name": "Film \(index)"]
            switch index {
            case 0:
                item["Genres"] = changed ? ["Other"] : ["  PG ", "Pg", "pg", " "]
                item["OfficialRating"] = changed ? "PG" : "R"
            case 1:
                item["Genres"] = ["PG-13"]
                item["OfficialRating"] = "PG-13"
            case 2:
                item["Genres"] = ["  "]
                item["OfficialRating"] = "  "
                item["CustomRating"] = "TV-MA"
            case 300:
                item["Genres"] = changed ? ["pG"] : ["Drama"]
                item["OfficialRating"] = changed ? "R" : "  pG "
            default:
                break
            }
            return item
        }
        return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": 301])
    }

    func testContentAnalyticsFoldsObservedYearsAndKeepsTypedRuntimeGroups() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"m1","Name":"Films","CollectionType":"movies"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    guard let start = query["StartIndex"].flatMap(Int.init) else { return Data(#"{"TotalRecordCount":301}"#.utf8) }
                    let reads = await trace.requests.filter { $0.query["StartIndex"] == String(start) }.count
                    return try Self.yearRuntimeFixturePage(start: start, changed: reads == 2 || reads >= 4)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
            XCTAssertEqual(insights.releaseYearGroups.map(\.label),
                           ["1901-2025", "1901-1939", "1940s", "1960s", "1980s", "1990s", "2020s"])
            XCTAssertEqual(insights.releaseYearGroups.map(\.count), [9, 2, 1, 1, 1, 1, 3])
            let allDated = try XCTUnwrap(insights.releaseYearGroups.first?.category)
            XCTAssertEqual(allDated.items.map(\.id), ["film-5", "film-6", "film-7", "film-4", "film-3", "film-2", "film-1", "film-300", "film-0"])
            let oldest = try XCTUnwrap(insights.releaseYearGroups[1].category)
            XCTAssertEqual(oldest.dimension, .years)
            XCTAssertEqual(oldest.items.map(\.id), ["film-300", "film-0"])
            let shortGroup = try XCTUnwrap(insights.runtimeGroups.first)
            XCTAssertEqual(shortGroup.label, "<60m")
            XCTAssertEqual(shortGroup.count, 5)
            let short = try XCTUnwrap(shortGroup.category)
            XCTAssertEqual(short.dimension, .runtimes)
            XCTAssertEqual(short.items.map(\.id), ["film-0", "film-2", "film-3", "film-4", "film-300"])
            XCTAssertEqual(insights.category(.runtimes, key: "60–89m")?.items.map(\.id), ["film-1"])
            try await client.authorizeAnalyticsCategory(oldest)
            try await client.authorizeAnalyticsCategory(short)
            let initial = await trace.requests.compactMap { $0.query["StartIndex"] }
            XCTAssertEqual(initial, ["0", "300"])

            for (group, target) in [(oldest, "film-300"), (short, "film-0")] {
                let item = try XCTUnwrap(group.items.first { $0.id == target })
                do {
                    try await client.verifyAnalyticsEditorItem(item, in: group)
                    XCTFail("A title that changed to a different typed value cannot open the editor.")
                } catch AdministrationAnalyticsCategoryError.changed {}
                try await client.verifyAnalyticsEditorItem(item, in: group)
            }
            let pages = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
            XCTAssertEqual(pages, [0, 300, 300, 300, 0, 0].map {
                Self.analyticsQuery(parent: "m1", types: "Movie", start: $0, emby: kind == .emby)
            })
            let refreshed = try await client.refreshAnalyticsCategory(oldest)
            XCTAssertEqual(refreshed?.key, "1901-1939")
            XCTAssertEqual(refreshed?.items.map(\.id), ["film-0"], "Refresh retains the selected observed years.")
            let datedItem = try XCTUnwrap(allDated.items.first { $0.id == "film-300" })
            try await client.verifyAnalyticsEditorItem(datedItem, in: allDated)
        }
    }

    func testContentAnalyticsRuntimeUsesExactTicksAtEveryCutoff() async throws {
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/Library/VirtualFolders":
                return Data(#"[{"ItemId":"tv1","Name":"Shows","CollectionType":"tvshows"}]"#.utf8)
            case "/media/Items":
                let minute: Int64 = 600_000_000
                let ticks: [Int64] = [-1, 0, 1, 15 * minute - 1, 15 * minute, 30 * minute - 1, 30 * minute,
                                      45 * minute - 1, 45 * minute, 60 * minute - 1, 60 * minute,
                                      90 * minute - 1, 90 * minute, 120 * minute - 1, 120 * minute]
                let rows: [[String: Any]] = ticks.enumerated().map { index, tick in
                    ["Id": "episode-\(index)", "Type": "Episode", "Name": "Episode \(index)", "RunTimeTicks": tick]
                }
                return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": rows.count])
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.libraryAnalyticsCounts()
        let insights = try await client.libraryAnalyticsInsights(for: try XCTUnwrap(libraries.first))
        let exact = ["<15m", "15–29m", "30–44m", "45–59m", "60–89m", "90–119m", "120m+"]
        XCTAssertEqual(insights.runtimeGroups.map(\.label), ["<60m"] + exact)
        XCTAssertEqual(insights.runtimeGroups.map(\.count), [8, 2, 2, 2, 2, 2, 2, 1])
        for (key, indices) in zip(exact, [[2, 3], [4, 5], [6, 7], [8, 9], [10, 11], [12, 13], [14]]) {
            let category = try XCTUnwrap(insights.category(.runtimes, key: key))
            XCTAssertEqual(category.items.map(\.id), indices.map { "episode-\($0)" })
        }
    }

    private static func yearRuntimeFixturePage(start: Int, changed: Bool) throws -> Data {
        let minute: Int64 = 600_000_000
        let years = [0: 1901, 1: 1943, 2: 1960, 3: 1981, 4: 1992, 5: 2025, 6: 2025, 7: 2020, 8: 0,
                     300: changed ? 1913 : 1912]
        let runtimes = [0: changed ? 60 * minute : 15 * minute - 1, 1: 60 * minute, 2: 15 * minute, 3: 30 * minute,
                        4: 45 * minute, 5: 90 * minute, 6: 120 * minute, 7: 0, 8: -1, 300: 60 * minute - 1]
        let rows: [[String: Any]] = (start..<min(start + 300, 301)).map { index in
            var item: [String: Any] = ["Id": "film-\(index)", "Name": "Film \(index)", "Type": "Movie"]
            item["ProductionYear"] = years[index]
            item["RunTimeTicks"] = runtimes[index]
            return item
        }
        return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": 301])
    }

    func testContentAnalyticsUsesArtistAndAuthorNamesAndExactProviderFields() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"music1","Name":"Music","CollectionType":"music"},{"ItemId":"books1","Name":"Books","CollectionType":"books"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    guard let libraryID = query["ParentId"] else { throw MediaServerError.invalidResponse }
                    guard query["StartIndex"] == "0" else { return Data(#"{"TotalRecordCount":3}"#.utf8) }
                    let reads = await trace.requests.filter { $0.query["ParentId"] == libraryID && $0.query["StartIndex"] == "0" }.count
                    return try Self.contributorPage(libraryID: libraryID, changed: reads == 2)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let music = try XCTUnwrap(libraries.first { $0.id == "music1" })
            let books = try XCTUnwrap(libraries.first { $0.id == "books1" })
            let songInsights = try await client.libraryAnalyticsInsights(for: music)
            let bookInsights = try await client.libraryAnalyticsInsights(for: books)
            XCTAssertEqual(songInsights.details[.contributors], ["Alex": 2, "Other": 1])
            XCTAssertEqual(bookInsights.details[.contributors], ["Alex": 2, "Someone Else": 1])
            let artist = try XCTUnwrap(songInsights.category(.contributors, key: " aLeX "))
            let author = try XCTUnwrap(bookInsights.category(.contributors, key: "Alex"))
            XCTAssertEqual(artist.key, "Alex")
            XCTAssertEqual(author.key, "Alex")
            XCTAssertEqual(artist.items.map(\.id), ["music-album", "music-track"])
            XCTAssertEqual(author.items.map(\.id), ["book-writer", "book-author"])
            try await client.authorizeAnalyticsCategory(artist)
            try await client.authorizeAnalyticsCategory(author)
            do {
                try await client.verifyAnalyticsEditorItem(author.items[0], in: artist)
                XCTFail("A contributor with the same name in Books cannot authorize a Music title.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            let original = await trace.requests.filter { $0.query["StartIndex"] != nil }
            XCTAssertEqual(original.count, 2)

            for (category, id) in [(artist, "music-track"), (author, "book-writer")] {
                let title = try XCTUnwrap(category.items.first { $0.id == id })
                do {
                    try await client.verifyAnalyticsEditorItem(title, in: category)
                    XCTFail("The same credit ID or an unrelated role does not match the selected name.")
                } catch AdministrationAnalyticsCategoryError.changed {}
                try await client.verifyAnalyticsEditorItem(title, in: category)
            }
            let pages = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
            let musicQuery = Self.analyticsQuery(parent: "music1", types: "Audio,MusicAlbum", start: 0, emby: kind == .emby)
            var booksQuery = Self.analyticsQuery(parent: "books1", types: "Book,AudioBook", start: 0, emby: kind == .emby)
            booksQuery["Fields"] = kind == .emby ? "Genres,People,Path,MediaSources,ProductionYear,OfficialRating" : "Genres,People,Path,MediaSources"
            XCTAssertEqual(pages, [musicQuery, booksQuery, musicQuery, musicQuery, booksQuery, booksQuery])
        }
    }

    private static func contributorPage(libraryID: String, changed: Bool) throws -> Data {
        let rows: [[String: Any]]
        if libraryID == "music1" {
            rows = [
                ["Id": "music-track", "Type": "Audio", "Name": "Track", "AlbumArtist": "Z Group",
                 "Artists": changed ? ["Other Name"] : [" Alex ", "alex"],
                 "AlbumArtists": [["Id": "original-credit", "Name": changed ? "Other Name" : "Alex"]],
                 "People": [["Type": "Writer", "Name": "Alex"]]],
                ["Id": "music-album", "Type": "MusicAlbum", "Name": "Album", "AlbumArtist": "A Group",
                 "AlbumArtists": [["Id": "different-credit", "Name": "Alex"]]],
                ["Id": "unrelated-track", "Type": "Audio", "Name": "Other", "Artists": ["Other"], "AlbumArtist": "Alex",
                 "People": [["Type": "Author", "Name": "Alex"]]],
            ]
        } else {
            rows = [
                ["Id": "book-writer", "Type": "Book", "Name": "Written", "People": [
                    ["Id": "original-credit", "Name": " Alex ", "Type": changed ? "Actor" : "Writer", "Role": "Author"],
                    ["Id": "different-credit", "Name": "aLeX", "Type": changed ? "Narrator" : "Author"],
                ]],
                ["Id": "book-author", "Type": "Book", "Name": "Authored", "People": [["Type": "AUTHOR", "Name": "Alex"]]],
                ["Id": "unrelated-book", "Type": "Book", "Name": "Other", "Artists": ["Alex"], "People": [
                    ["Type": "Narrator", "Role": "Writer", "Name": "Alex"], ["Type": "Author", "Name": "Someone Else"],
                ]],
            ]
        }
        return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": rows.count])
    }

    func testContentAnalyticsMediaTypeUsesCachedExactTypesAndScopedProviderPaging() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let inventory = #"[{"ItemId":"films","Name":"Films","CollectionType":"movies"},{"ItemId":"tv","Name":"TV","CollectionType":"tvshows"},{"ItemId":"music","Name":"Music","CollectionType":"music"},{"ItemId":"books","Name":"Books","CollectionType":"books"},{"ItemId":"home","Name":"Camera Roll","CollectionType":"homevideos"}]"#
            let rows = ["films": ["Movie"], "tv": ["Series", "Episode"], "music": ["Audio", "MusicAlbum"],
                        "books": ["Book", "AudioBook"], "home": ["Video"]]
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    let parent = try XCTUnwrap(query["ParentId"])
                    let types = try XCTUnwrap(query["IncludeItemTypes"]).split(separator: ",").map(String.init)
                    let allowed = try XCTUnwrap(rows[parent]).filter(types.contains)
                    let items = allowed.map { ["Id": "\(parent)-\($0)", "Name": "Same Title", "Type": $0] }
                    return try JSONSerialization.data(withJSONObject: ["TotalRecordCount": items.count, "Items": items])
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let choices: [(String, String, AdministrationMediaMetric)] = [("films", "Movie", .movies), ("tv", "Episode", .episodes),
                                                                           ("music", "Audio", .songs), ("books", "Book", .books)]
            var expectedPages: [[String: String]] = []
            for (id, selected, metric) in choices {
                let library = try XCTUnwrap(libraries.first { $0.id == id })
                let insights = try await client.libraryAnalyticsInsights(for: library)
                let category = try XCTUnwrap(insights.mediaTypeCategory(metric))
                XCTAssertEqual(category.items.map(\.id), ["\(id)-\(selected)"])
                XCTAssertEqual(category.items.map(\.name), ["Same Title"])
                try await client.authorizeAnalyticsCategory(category)
                try await client.verifyAnalyticsEditorItem(try XCTUnwrap(category.items.first), in: category)
                let include = try XCTUnwrap(rows[id]).joined(separator: ",")
                var expected = Self.analyticsQuery(parent: id, types: include, start: 0, emby: kind == .emby)
                if id == "books" {
                    expected["Fields"] = kind == .emby ? "Genres,People,Path,MediaSources,ProductionYear,OfficialRating" : "Genres,People,Path,MediaSources"
                }
                expectedPages += [expected, expected]
            }
            let home = try XCTUnwrap(libraries.first { $0.id == "home" })
            let photo = try await client.refreshAnalyticsCategory(client.mediaTypeSelection(.photos, in: home))
            XCTAssertEqual(photo?.items.count, 0, "An authorized zero is an empty list.")
            let video = try await client.refreshAnalyticsCategory(client.mediaTypeSelection(.videos, in: home))
            let recorded = try XCTUnwrap(video)
            XCTAssertEqual(recorded.items.map(\.id), ["home-Video"])
            try await client.verifyAnalyticsEditorItem(try XCTUnwrap(recorded.items.first), in: recorded)
            expectedPages += ["Photo", "Video", "Video"].map { type in
                var query = Self.analyticsQuery(parent: "home", types: type, start: 0)
                query["Fields"] = nil
                return query
            }
            let actual = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
            XCTAssertEqual(actual, expectedPages)
        }
    }

    func testContentAnalyticsMediaTypeRejectsWrongServerTypeAndRevokedZero() async throws {
        for revoked in [false, true] {
            let trace = MediaSummaryTrace()
            let client = makeClient(kind: .jellyfin) { request in
                try Self.assertReadRequest(request)
                let reads = await trace.record(request)
                switch request.url?.path {
                case "/media/Users/Me":
                    if revoked, reads > 6 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case "/media/Library/VirtualFolders":
                    return Data(#"[{"ItemId":"home","Name":"Camera Roll","CollectionType":"homevideos"}]"#.utf8)
                case "/media/Items":
                    let isPage = await trace.requests.last?.query["StartIndex"] != nil
                    if isPage { return Data(#"{"TotalRecordCount":1,"Items":[{"Id":"injected","Name":"Same Title","Type":"Video"}]}"#.utf8) }
                    return Data(#"{"TotalRecordCount":0,"Items":[]}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let home = try XCTUnwrap(libraries.first)
            XCTAssertEqual(home.counts[.photos], 0)
            do {
                _ = try await client.refreshAnalyticsCategory(client.mediaTypeSelection(.photos, in: home))
                XCTFail("A recognized zero must still check permission and the exact type returned by the server.")
            } catch MediaServerError.http(403) {
                XCTAssertTrue(revoked)
            } catch MediaServerError.invalidResponse {
                XCTAssertFalse(revoked)
            }
            let pages = await trace.requests.filter { $0.query["StartIndex"] != nil }
            XCTAssertEqual(pages.count, revoked ? 0 : 1)
        }
    }

    func testContentAnalyticsMediaTypeRechecksTheExactLaterScopedPage() async throws {
        let trace = MediaSummaryTrace()
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/Library/VirtualFolders":
                return Data(#"[{"ItemId":"home","Name":"Camera Roll","CollectionType":"homevideos"}]"#.utf8)
            case "/media/Items":
                let query = await trace.requests.last?.query ?? [:]
                guard let start = query["StartIndex"].flatMap(Int.init) else { return Data(#"{"TotalRecordCount":301}"#.utf8) }
                let rows = (start..<min(start + 300, 301)).map { ["Id": "clip-\($0)", "Name": "Clip \($0)", "Type": "Video"] }
                return try JSONSerialization.data(withJSONObject: ["TotalRecordCount": 301, "Items": rows])
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.libraryAnalyticsCounts()
        let home = try XCTUnwrap(libraries.first)
        let loaded = try await client.refreshAnalyticsCategory(client.mediaTypeSelection(.videos, in: home))
        let category = try XCTUnwrap(loaded)
        XCTAssertEqual(category.items.count, 301)
        let late = try XCTUnwrap(category.items.first { $0.id == "clip-300" })
        try await client.verifyAnalyticsEditorItem(late, in: category)
        let queries = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
        XCTAssertEqual(queries, [0, 300, 300].map { offset in
            var expected = Self.analyticsQuery(parent: "home", types: "Video", start: offset)
            expected["Fields"] = nil
            return expected
        })
    }

    func testContentAnalyticsAggregateMediaTypesUseTypedRetainedAndDirectOrigins() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let role = await MainActor.run { MediaSummaryScope() }
            let inventory = #"[{"ItemId":"music","Name":"Music","CollectionType":"music"},{"ItemId":"archive","Name":"Archive","CollectionType":"mixed"},{"ItemId":"excluded","Name":"Collections","CollectionType":"boxsets"}]"#
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me":
                    if await role.current { return Self.adminPolicy }
                    return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    return Data((kind == .emby ? "{\"Items\":\(inventory)}" : inventory).utf8)
                case "/media/Items/Counts":
                    return Data(#"{"MovieCount":0,"SeriesCount":0,"EpisodeCount":0,"AlbumCount":0,"SongCount":16,"BookCount":7,"BoxSetCount":6,"MusicVideoCount":0}"#.utf8)
                case "/media/Items":
                    let requests = await trace.requests
                    let query = try XCTUnwrap(requests.last?.query)
                    let parent = try XCTUnwrap(query["ParentId"])
                    XCTAssertTrue(["music", "archive"].contains(parent))
                    let type = try XCTUnwrap(query["IncludeItemTypes"])
                    if query["StartIndex"] == nil {
                        let count = ["MusicAlbum": parent == "music" ? 1 : 0, "Audio": 2, "Book": -1][type] ?? 0
                        return Data("{\"TotalRecordCount\":\(count)}".utf8)
                    }
                    let reads = requests.filter { $0.query["ParentId"] == parent && $0.query["IncludeItemTypes"] == type &&
                        $0.query["StartIndex"] != nil }.count
                    var expected = Self.analyticsQuery(parent: parent, types: type, start: 0, emby: kind == .emby)
                    if parent == "archive" { expected["Fields"] = nil }
                    XCTAssertEqual(query, expected)
                    var rows: [[String: String]]
                    if parent == "music" {
                        XCTAssertEqual(type, "Audio,MusicAlbum")
                        rows = [["Id": "music-only", "Type": "Audio"], ["Id": "same-name-album", "Type": "MusicAlbum"]]
                        if reads == 1 { rows.insert(["Id": "shared-song", "Type": "Audio"], at: 0) }
                    } else if type == "Audio" {
                        rows = [["Id": "shared-song", "Type": "Audio"], ["Id": "archive-only", "Type": "Audio"]]
                        if reads == 3 { rows[0]["Type"] = "Folder" }
                    } else {
                        XCTAssertEqual(type, "MusicAlbum")
                        rows = []
                    }
                    return try JSONSerialization.data(withJSONObject: ["TotalRecordCount": rows.count, "Items": rows.map {
                        $0.merging(["Name": "Same Title"]) { name, _ in name }
                    }])
                default: throw MediaServerError.invalidResponse
                }
            }
            let global = try await client.mediaSummary()
            XCTAssertEqual(global[.songs], 16)
            XCTAssertEqual(global[.collections], 6)
            XCTAssertEqual(global[.albums], 0)
            let libraries = try await client.libraryAnalyticsCounts()
            XCTAssertEqual(libraries.map(\.id), ["music", "archive"])
            XCTAssertEqual(AdministrationLibraryAnalytics.allMediaTypeCounts(in: libraries), [.songs: 4, .albums: 1])
            let profile = try await client.allLibraryTechnicalProfile(for: libraries)
            let songs = client.allLibraryMediaTypeSelection(.songs, in: libraries, retaining: profile)
            let loadedSongs = try await client.refreshAnalyticsCategory(songs, retainingPages: true)
            let songList = try XCTUnwrap(loadedSongs)
            XCTAssertEqual(songList.items.map(\.id), ["shared-song", "music-only", "archive-only"])
            XCTAssertEqual(Set(songList.items.map(\.name)), ["Same Title"])
            let albums = client.allLibraryMediaTypeSelection(.albums, in: libraries, retaining: profile)
            let loadedAlbums = try await client.refreshAnalyticsCategory(albums, retainingPages: true)
            XCTAssertEqual(loadedAlbums?.items.map(\.id), ["same-name-album"])
            do {
                try await client.verifyAnalyticsEditorItem(try XCTUnwrap(loadedAlbums?.items.first), in: songList)
                XCTFail("An identically named album cannot authorize a song editor.")
            } catch AdministrationAnalyticsCategoryError.changed {}
            let matched = try XCTUnwrap(songList.items.first)
            try await client.verifyAnalyticsEditorItem(matched, in: songList)
            let beforeRevoke = await trace.requests.filter { $0.query["StartIndex"] != nil }.map(\.query)
            XCTAssertEqual(beforeRevoke.compactMap { $0["ParentId"] }, ["music", "archive", "archive", "music", "archive"])
            XCTAssertEqual(beforeRevoke.compactMap { $0["IncludeItemTypes"] },
                           ["Audio,MusicAlbum", "Audio", "MusicAlbum", "Audio,MusicAlbum", "Audio"])
            do {
                _ = try await client.refreshAnalyticsCategory(songs)
                XCTFail("An unexpected read-only folder cannot be presented as a song.")
            } catch MediaServerError.invalidResponse {}
            let beforeRetirement = await trace.requests.filter { $0.query["StartIndex"] != nil }.count
            await role.retire()
            do {
                try await client.verifyAnalyticsEditorItem(matched, in: songList)
                XCTFail("Retirement must prevent a scoped title read.")
            } catch MediaServerError.http(403) {}
            let afterRetirement = await trace.requests.filter { $0.query["StartIndex"] != nil }.count
            XCTAssertEqual(afterRetirement, beforeRetirement)
        }
    }

    func testBrandingSavesOnlyRequestedFieldsOnFreshMapsAcrossBothProviders() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let splash = kind == .jellyfin
            let trace = BrandingContractTrace()
            let client = makeClient(kind: kind) { request in
                let path = try XCTUnwrap(request.url?.path)
                XCTAssertNil(request.url?.query)
                if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
                await trace.record(request)
                switch path {
                case splash ? "/media/Users/Me" : "/media/Users/current": return Self.adminPolicy
                case "/media/System/Configuration/branding":
                    if request.httpMethod == "POST" { return Data() }
                    let reads = await trace.configurationReads
                    let disclaimer = reads >= (splash ? 4 : 3) ? "Exact web draft" : "Hello"
                    var object: [String: Any] = ["LoginDisclaimer": disclaimer,
                        "SplashscreenLocation": "/synthetic/config/splash.png",
                        "Future": ["generation": reads, "array": [NSNull(), true, 7, "untouched"]]]
                    if splash { object["SplashscreenEnabled"] = reads >= 3 }
                    if !splash { object["CustomCss"] = NSNull() }
                    return try JSONSerialization.data(withJSONObject: object)
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.brandingConfiguration()
            XCTAssertEqual(original.disclaimer, "Hello")
            XCTAssertEqual(original.customCSS, "")
            XCTAssertFalse(original.splashEnabled)
            let noChange = try await client.saveBranding(.website(disclaimer: nil, customCSS: nil), from: original)
            XCTAssertEqual(noChange.disclaimer, "Hello")
            let startCount = await trace.configurationReads
            XCTAssertEqual(startCount, 1)
            let textBaseline: AdministrationBrandingConfiguration
            if splash {
                textBaseline = try await client.saveBranding(.splash(enabled: true), from: original)
                XCTAssertTrue(textBaseline.splashEnabled)
                XCTAssertEqual(textBaseline.disclaimer, "Hello")
                let bodies = await trace.posts
                let firstBody = try XCTUnwrap(bodies.first)
                let firstPost = try XCTUnwrap(JSONSerialization.jsonObject(with: firstBody) as? [String: Any])
                XCTAssertEqual(firstPost["LoginDisclaimer"] as? String, "Hello")
                XCTAssertTrue(firstPost["SplashscreenEnabled"] as? Bool == true)
                XCTAssertNil(firstPost["CustomCss"])
            } else {
                do {
                    _ = try await client.saveBranding(.splash(enabled: true), from: original)
                    XCTFail("Emby must not request Jellyfin-specific splash changes.")
                } catch AdministrationBrandingError.unsupported {}
                let unsupportedReads = await trace.configurationReads
                XCTAssertEqual(unsupportedReads, startCount)
                textBaseline = original
            }
            let saved = try await client.saveBranding(.website(disclaimer: "Exact web draft", customCSS: nil), from: textBaseline)
            XCTAssertEqual(saved.disclaimer, "Exact web draft")
            XCTAssertEqual(saved.splashEnabled, splash)
            let posts = await trace.posts
            XCTAssertEqual(posts.count, splash ? 2 : 1)
            let textPost = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[posts.count - 1]) as? [String: Any])
            XCTAssertEqual(textPost["LoginDisclaimer"] as? String, "Exact web draft")
            XCTAssertEqual(textPost["SplashscreenEnabled"] as? Bool, splash ? true : nil)
            XCTAssertEqual(textPost["SplashscreenLocation"] as? String, "/synthetic/config/splash.png")
            let future = try XCTUnwrap(textPost["Future"] as? [String: Any])
            XCTAssertEqual(future["generation"] as? Int, splash ? 3 : 2)
            XCTAssertEqual((future["array"] as? [Any])?.count, 4)
            if splash { XCTAssertNil(textPost["CustomCss"]) }
            else { XCTAssertTrue(textPost["CustomCss"] is NSNull) }

            // A prior POST can succeed even if its response was lost. Confirmed state need not be posted again.
            _ = try await client.saveBranding(.website(disclaimer: "Exact web draft", customCSS: nil), from: textBaseline)
            let afterRetry = await trace.posts.count
            XCTAssertEqual(afterRetry, posts.count)
        }
    }

    func testBrandingRejectsSameFieldConflictsAndRetiredAuthorizationBeforePosting() async throws {
        for scenario in ["conflict", "role", "profile", "malformed"] {
            let trace = BrandingContractTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                await trace.record(request)
                let reads = await trace.configurationReads
                switch request.url?.path {
                case "/media/Users/Me":
                    if scenario == "role", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case "/media/System/Configuration/branding":
                    XCTAssertEqual(request.httpMethod, "GET")
                    if reads == 2 {
                        if scenario == "profile" { await scope.retire() }
                        if scenario == "conflict" { return Data(#"{"CustomCss":"concurrent"}"#.utf8) }
                        if scenario == "malformed" { return Data("[]".utf8) }
                    }
                    return Data(#"{"CustomCss":"original"}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let baseline = try await client.brandingConfiguration(isCurrent: { scope.current })
            do {
                _ = try await client.saveBranding(.website(disclaimer: nil, customCSS: "my draft"), from: baseline,
                                                  isCurrent: { scope.current })
                XCTFail("An unverified configuration must never be posted.")
            } catch AdministrationBrandingError.changed {
                XCTAssertEqual(scenario, "conflict")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            } catch MediaServerError.invalidResponse {
                XCTAssertEqual(scenario, "malformed")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }
    }

    private actor BrandingContractTrace {
        private(set) var configurationReads = 0
        private(set) var posts: [Data] = []

        func record(_ request: URLRequest) {
            guard request.url?.path == "/media/System/Configuration/branding" else { return }
            if request.httpMethod == "GET" {
                configurationReads += 1
            } else {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                if let body = request.httpBody { posts.append(body) }
            }
        }
    }

    func testJellyfinSplashValidatesImageDeclarationsAndPreservesExactUploadBytes() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAGAAAAA2CAIAAAC3LQuFAAAAbUlEQVR4nO3QMQ0AIADAMMQgDnGIxAEPBzuaTMDSMdfWpfH9IB4gQIAAAQoHCBAgQIDCAQIECBCgcIAAAQIEKBwgQIAAAQoHCBAgQIDCAQIECBCgcIAAAQIEKBwgQIAAAQoHCBAgQIDCAQL01gEqpa9puvo76gAAAABJRU5ErkJggg=="))
        let upload = try JellyfinSplashUpload.prepare(png, fileName: "Fixture.PNG")
        XCTAssertEqual(upload.bytes, png)
        XCTAssertEqual(upload.format, .png)
        XCTAssertEqual(upload.picture.width, 96)
        XCTAssertEqual(upload.picture.height, 54)
        XCTAssertEqual(upload.picture.image.width, 96)
        XCTAssertEqual(try JellyfinSplashPicture(png, declaredMIME: "image/png; charset=utf-8").identity, upload.picture.identity)
        for unsupported in [nil, "application/octet-stream", "image/jpeg", "image/svg+xml"] as [String?] {
            XCTAssertThrowsError(try JellyfinSplashPicture(png, declaredMIME: unsupported))
        }
        for fileName in ["Fixture", "Fixture.svg", "Fixture.jpg", "Fixture.bmp"] {
            XCTAssertThrowsError(try JellyfinSplashUpload.prepare(png, fileName: fileName))
        }
        let source = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif",
                      "webp": "image/webp", "bmp": "image/bmp"]
        for (extensionName, mime) in source {
            XCTAssertEqual(JellyfinSplashFormat(fileExtension: extensionName)?.rawValue, mime)
        }
        let oversize = Data(repeating: 0, count: JellyfinSplashPicture.maximumBytes + 1)
        XCTAssertThrowsError(try JellyfinSplashUpload.prepare(oversize, fileName: "Fixture.png"))
        XCTAssertThrowsError(try JellyfinSplashUpload.prepare(png.prefix(20), fileName: "Truncated.png"))
    }

    func testJellyfinSplashRequiresAnEnabledAuthorizedConfigurationBeforeAssetTraffic() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case "/media/Users/Me": return Self.adminPolicy
                case "/media/System/Configuration/branding":
                    return Data(#"{"SplashscreenEnabled":false,"SplashscreenLocation":"https://untrusted.test/image.png"}"#.utf8)
                default:
                    XCTFail("A disabled or non-Jellyfin provider must not request an asset.")
                    throw MediaServerError.invalidResponse
                }
            }
            do {
                _ = try await client.jellyfinSplashPreview(isCurrent: { true })
                XCTFail("An unsupported or disabled provider cannot read the asset.")
            } catch JellyfinSplashError.disabled {
                XCTAssertEqual(kind, .jellyfin)
            } catch AdministrationBrandingError.unsupported {
                XCTAssertEqual(kind, .emby)
            }
            let paths = await trace.requests.compactMap(\.path)
            XCTAssertEqual(paths, kind == .jellyfin ? ["/media/Users/Me", "/media/System/Configuration/branding"] : [])
        }
    }

    func testAnalyticsArtworkUsesTypedOwnSeriesAndAlbumReferencesWithinEachProvider() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = MediaSummaryTrace()
            let client = makeClient(kind: kind) { request in
                try Self.assertReadRequest(request)
                await trace.record(request)
                switch request.url?.path {
                case kind == .emby ? "/media/Users/current" : "/media/Users/Me":
                    return Self.adminPolicy
                case kind == .emby ? "/media/Library/VirtualFolders/Query" : "/media/Library/VirtualFolders":
                    let folders = #"[{"ItemId":"tv","Name":"TV","CollectionType":"tvshows"},{"ItemId":"music","Name":"Music","CollectionType":"music"}]"#
                    return Data((kind == .emby ? "{\"Items\":\(folders)}" : folders).utf8)
                case "/media/Items":
                    let query = await trace.requests.last?.query ?? [:]
                    guard query["StartIndex"] != nil else { return Data(#"{"TotalRecordCount":1}"#.utf8) }
                    if query["ParentId"] == "tv" {
                        XCTAssertEqual(query, Self.analyticsQuery(parent: "tv", types: "Series,Episode", start: 0, emby: kind == .emby))
                        return Data(#"""
                        {"TotalRecordCount":4,"Items":[
                          {"Id":"own","Type":"Episode","Name":"Own","ImageTags":{"Primary":"own + exact","Backdrop":99},"SeriesId":"ignored","SeriesPrimaryImageTag":"ignored"},
                          {"Id":"series-result","Type":"Episode","Name":"Series","ImageTags":{"Primary":41},"SeriesId":"series-owner","SeriesPrimaryImageTag":"series-key"},
                          {"Id":"unsafe","Type":"Episode","Name":"Unsafe","ImageTags":true,"SeriesId":"https://untrusted.invalid/media","SeriesPrimaryImageTag":"unsafe"},
                          {"Id":"poster","Type":"Series","Name":"Poster","ImageTags":{"Primary":"poster-key"}}
                        ]}
                        """#.utf8)
                    }
                    XCTAssertEqual(query, Self.analyticsQuery(parent: "music", types: "Audio,MusicAlbum", start: 0, emby: kind == .emby))
                    return Data(#"""
                    {"TotalRecordCount":2,"Items":[
                      {"Id":"song","Type":"Audio","Name":"Song","AlbumId":"album-owner","AlbumPrimaryImageTag":"album-key"},
                      {"Id":"unrelated","Type":"Audio","Name":"Unrelated","SeriesId":"wrong-media-type","SeriesPrimaryImageTag":"wrong"}
                    ]}
                    """#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.libraryAnalyticsCounts()
            let tv = try XCTUnwrap(libraries.first { $0.id == "tv" })
            let music = try XCTUnwrap(libraries.first { $0.id == "music" })
            let television = try await client.libraryAnalyticsInsights(for: tv)
            let audio = try await client.libraryAnalyticsInsights(for: music)
            let episodes = try XCTUnwrap(television.mediaTypeCategory(.episodes))
            let songs = try XCTUnwrap(audio.mediaTypeCategory(.songs))
            let poster = try XCTUnwrap(television.mediaTypeCategory(.series)?.items.first)
            XCTAssertEqual(poster.artworkLayout, .poster)
            let unsafe = try XCTUnwrap(episodes.items.first { $0.id == "unsafe" })
            XCTAssertNil(unsafe.artwork)
            XCTAssertNil(songs.items.first { $0.id == "unrelated" }?.artwork)
            let samples: [(AdministrationAnalyticsCategoryItem, String, String, AdministrationAnalyticsArtworkLayout, String)] = [
                (try XCTUnwrap(episodes.items.first { $0.id == "own" }), "own", "own + exact", .landscape, "135"),
                (try XCTUnwrap(episodes.items.first { $0.id == "series-result" }), "series-owner", "series-key", .landscape, "135"),
                (try XCTUnwrap(songs.items.first { $0.id == "song" }), "album-owner", "album-key", .square, "168"),
                (poster, "poster", "poster-key", .poster, "216"),
            ]
            for (item, owner, tag, layout, height) in samples {
                let artwork = try XCTUnwrap(item.artwork)
                XCTAssertEqual(item.artworkLayout, layout)
                let request = try await client.prepareAnalyticsArtworkRequest(artwork, layout: layout, isCurrent: { true })
                try Self.assertReadRequest(request)
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.host, "example.test")
                XCTAssertEqual(url.path, "/media/Items/\(owner)/Images/Primary")
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertFalse(request.httpShouldHandleCookies)
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } }),
                               ["tag": tag, "maxHeight": height, "quality": "90"])
                if owner == "own" { XCTAssertTrue(url.absoluteString.contains("%2B")) }
            }
            let requests = await trace.requests.count
            do {
                let artwork = try XCTUnwrap(poster.artwork)
                _ = try await client.prepareAnalyticsArtworkRequest(artwork, layout: .poster, isCurrent: { false })
                XCTFail("A retired profile must not prepare artwork.")
            } catch is CancellationError {}
            let afterRetired = await trace.requests.count
            XCTAssertEqual(afterRetired, requests)
        }
    }

    func testJellyfinTranscodingPathsValidateExactFolderTypesAndPreserveReadOnlyValues() async throws {
        let path = "/media/System/Configuration/encoding"
        let validation = "/media/Environment/ValidatePath"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            let requests = await trace.record(request)
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/Me", "GET"): return Self.adminPolicy
            case (path, "GET"):
                let reads = requests.filter { $0 == "GET \(path)" }.count
                return try JSONSerialization.data(withJSONObject: [
                    "EncoderAppPathDisplay": reads == 1 ? "/fixture/ffmpeg" : "/fixture/concurrent-ffmpeg",
                    "TranscodingTempPath": "/old/temp",
                    "FallbackFontPath": "/old/fonts",
                    "EnableFallbackFont": false,
                    "HlsAudioSeekStrategy": "TranscodeAudio",
                    "SegmentKeepSeconds": 180,
                    "Unknown": [NSNull(), "future", reads],
                ])
            case (validation, "POST"), (path, "POST"):
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let original = try await client.encodingConfiguration()
        XCTAssertEqual(original.text(.encoderAppPath), "/fixture/ffmpeg")
        XCTAssertEqual(original.text(.transcodingTempPath), "/old/temp")
        XCTAssertEqual(original.text(.fallbackFontPath), "/old/fonts")
        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.encoderAppPath: .string("/client/fake-ffmpeg")],
            [.transcodingTempPath: .bool(true)],
            [.fallbackFontPath: .integer(3)],
            [.enableFallbackFont: .string("true")],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original)
                XCTFail("An unrecognized or read-only encoding path must never be sent.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/Me", "GET \(path)"])

        let temp = "/absolute/Temp & Cache"
        let font = #"D:\Fonts & Scripts"#
        let saved = try await client.saveEncodingConfiguration([
            .transcodingTempPath: .string(temp), .fallbackFontPath: .string(font), .enableFallbackFont: .bool(true),
        ], from: original)
        XCTAssertEqual(saved.text(.encoderAppPath), "/fixture/concurrent-ffmpeg")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 3)
        let bodies = try posts.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        XCTAssertEqual(bodies[0]["Path"] as? String, temp)
        XCTAssertEqual(bodies[0]["ValidateWritable"] as? Bool, true)
        XCTAssertEqual(bodies[0]["IsFile"] as? Bool, false)
        XCTAssertEqual(bodies[1]["Path"] as? String, font)
        XCTAssertEqual(bodies[1]["ValidateWritable"] as? Bool, false)
        XCTAssertEqual(bodies[1]["IsFile"] as? Bool, false)
        XCTAssertEqual(bodies[2]["EncoderAppPathDisplay"] as? String, "/fixture/concurrent-ffmpeg")
        XCTAssertEqual(bodies[2]["TranscodingTempPath"] as? String, temp)
        XCTAssertEqual(bodies[2]["FallbackFontPath"] as? String, font)
        XCTAssertEqual(bodies[2]["EnableFallbackFont"] as? Bool, true)
        XCTAssertEqual(bodies[2]["HlsAudioSeekStrategy"] as? String, "TranscodeAudio")
        XCTAssertEqual(bodies[2]["SegmentKeepSeconds"] as? Int, 180)
        XCTAssertEqual((bodies[2]["Unknown"] as? [Any])?.last as? Int, 2)
        let requests = await trace.paths
        XCTAssertEqual(requests, [
            "GET /media/Users/Me", "GET \(path)",
            "GET /media/Users/Me", "POST \(validation)",
            "GET /media/Users/Me", "POST \(validation)",
            "GET /media/Users/Me", "GET \(path)",
            "GET /media/Users/Me", "POST \(path)",
        ])
    }

    func testJellyfinTranscodingPathsRejectInvalidAndRetiredSavesAndAllowClearing() async throws {
        let path = "/media/System/Configuration/encoding"
        let validation = "/media/Environment/ValidatePath"
        for scenario in ["invalid", "retired", "role", "clear"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let requests = await trace.record(request)
                switch (request.url?.path, request.httpMethod) {
                case ("/media/Users/Me", "GET"):
                    if scenario == "role", requests.contains("GET \(path)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case (path, "GET"):
                    return Data(#"{"TranscodingTempPath":"/old/temp","FallbackFontPath":null,"Unknown":"keep"}"#.utf8)
                case (validation, "POST"):
                    if scenario == "retired" { await scope.retire(); return Data() }
                    throw MediaServerError.http(400)
                case (path, "POST"):
                    XCTAssertEqual(scenario, "clear")
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.encodingConfiguration(isCurrent: { scope.current })
            do {
                _ = try await client.saveEncodingConfiguration([.transcodingTempPath: .string(scenario == "clear" ? "" : "/candidate")],
                                                                from: original, isCurrent: { scope.current })
                XCTAssertEqual(scenario, "clear")
            } catch MediaServerError.http(400) {
                XCTAssertEqual(scenario, "invalid")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let requests = await trace.paths
            let posts = await trace.posts
            if scenario == "clear" {
                XCTAssertFalse(requests.contains("POST \(validation)"))
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
                XCTAssertEqual(payload["TranscodingTempPath"] as? String, "")
                XCTAssertTrue(payload["FallbackFontPath"] is NSNull)
                XCTAssertEqual(payload["Unknown"] as? String, "keep")
            } else {
                XCTAssertFalse(requests.contains("POST \(path)"))
                XCTAssertEqual(requests.filter { $0 == "GET \(path)" }.count, 1)
                XCTAssertEqual(requests.contains("POST \(validation)"), scenario != "role")
            }
        }
    }

    func testLibraryMetadataChoicesPersistExactCodesAndAnAbsentPeerFieldAcrossScopedSaves() async throws {
        for kind in [ServerKind.emby, .jellyfin] {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let cultures = "/media/Localization/Cultures"
            let countries = "/media/Localization/Countries"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let writes = calls.filter { $0 == "POST \(write)" }.count
                let paths: [[String: Any]] = reads > 2
                    ? [["Path": "/srv/films", "NetworkPath": "/latest"], ["Path": "/srv/new, folder", "Future": ["a": 1]]]
                    : [["Path": "/srv/films", "NetworkPath": "/initial"]]
                let locations = paths.compactMap { $0["Path"] as? String }
                var options: [String: Any] = ["PathInfos": paths, "Future": ["raw": [NSNull(), true, "value"]],
                                              "AutomaticRefreshIntervalDays": 17]
                if writes > 0 { options["MetadataCountryCode"] = "CA" }
                if writes > 1 { options["PreferredMetadataLanguage"] = "jpn" }
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", cultures), ("GET", countries):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertNil(request.url?.query)
                    if request.url?.path == cultures {
                        // The preferred short code wins. A missing short code uses Flutter's three-letter fallback.
                        return Data(#"[{"TwoLetterISOLanguageName":"fr","ThreeLetterISOLanguageName":"fre","DisplayName":"French","Name":"Other"},{"TwoLetterISOLanguageName":"fr","Name":"Duplicate"},{"ThreeLetterISOLanguageName":"jpn","Name":"Japanese"},{"TwoLetterISOLanguageName":"","ThreeLetterISOLanguageName":"zzq","Name":"Ignore"},false]"#.utf8)
                    }
                    return Data(#"[{"TwoLetterISORegionName":"CA","DisplayName":"Canada","Name":"Canada name"},{"Name":"AU","DisplayName":"Australia"},{"Name":"CA","DisplayName":"Duplicate"}]"#.utf8)
                case ("GET", inventory):
                    let selected: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                                  "Locations": locations, "LibraryOptions": options]
                    let peer: [String: Any] = ["ItemId": "archive", "Name": "Films Archive", "CollectionType": "movies",
                                              "Locations": ["/srv/other"], "LibraryOptions": ["MetadataCountryCode": "AU"]]
                    let rows = [selected, peer]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": 2] as Any : rows)
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    XCTAssertNil(request.url?.query)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "library+exact", "LibraryOptions": options] as NSDictionary)
                    if writes == 1 { throw URLError(.timedOut) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let original = try await client.libraryMetadataSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
            XCTAssertEqual(original.text(.language), "")
            XCTAssertEqual(original.text(.country), "")
            XCTAssertEqual(original.choices[.language], [
                .init(code: "fr", title: "French"), .init(code: "jpn", title: "Japanese"),
            ])
            XCTAssertEqual(original.choices[.country], [
                .init(code: "CA", title: "Canada"), .init(code: "AU", title: "Australia"),
            ])

            let unchanged = try await client.saveLibraryMetadataSettings([.language: .string("")], from: original, isCurrent: { true })
            XCTAssertEqual(unchanged.text(.language), "")
            let countrySaved = try await client.saveLibraryMetadataSettings([.country: .string("CA")], from: original, isCurrent: { true })
            XCTAssertEqual(countrySaved.text(.language), "")
            XCTAssertEqual(countrySaved.text(.country), "CA")
            XCTAssertEqual(countrySaved.library.locations, ["/srv/films", "/srv/new, folder"])
            let languageSaved = try await client.saveLibraryMetadataSettings([.language: .string("jpn")], from: countrySaved, isCurrent: { true })
            XCTAssertEqual(languageSaved.text(.language), "jpn")
            XCTAssertEqual(languageSaved.text(.country), "CA")
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(Array(calls.prefix(2)), ["GET \(inventory)", "GET \(inventory)"])
            XCTAssertEqual(Set(calls.dropFirst(2).prefix(2)), ["GET \(cultures)", "GET \(countries)"])
            XCTAssertEqual(Array(calls.dropFirst(4)), [
                "GET \(countries)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
                "GET \(cultures)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            ])
        }
    }

    func testLibraryMetadataChoicesDeclineChangedAuthorityLegacyMalformedAndRetiredEdits() async throws {
        let user = "/media/Users/current"
        let inventory = "/media/Library/VirtualFolders/Query"
        let cultures = "/media/Localization/Cultures"
        let countries = "/media/Localization/Countries"
        for scenario in ["stale", "case-changed ID", "catalog retired", "catalog unavailable", "wrong code",
                         "malformed stored", "already desired", "revoked", "retired scope", "wrong account"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let languageReads = calls.filter { $0 == "GET \(cultures)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case user:
                    if scenario == "revoked" && calls.filter({ $0 == "GET \(user)" }).count > 4 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case cultures:
                    if scenario == "catalog unavailable" { throw MediaServerError.http(404) }
                    if scenario == "catalog retired" && languageReads > 1 { return Data("[]".utf8) }
                    return Data(#"[{"TwoLetterISOLanguageName":"fr","Name":"French"}]"#.utf8)
                case countries: return Data("[]".utf8)
                case inventory:
                    let language: Any = switch scenario {
                    case "malformed stored": ["unrelated": true]
                    case "stale" where reads > 2: "de"
                    case "already desired" where reads > 2: "fr"
                    default: "qaa"
                    }
                    let id = scenario == "case-changed ID" && reads > 2 ? "EXACT" : "exact"
                    let row: [String: Any] = ["ItemId": id, "Name": "Films", "CollectionType": "movies", "Locations": ["/srv/main"],
                        "LibraryOptions": ["PreferredMetadataLanguage": language, "PathInfos": [["Path": "/srv/main"]]]]
                    return try JSONSerialization.data(withJSONObject: ["Items": [row], "TotalRecordCount": 1])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let original = try await client.libraryMetadataSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            XCTAssertEqual(original.text(.language), scenario == "malformed stored" ? nil : "qaa")
            if scenario == "catalog unavailable" { XCTAssertEqual(original.choices[.language], []) }
            let proposed = scenario == "wrong code" ? "French" : "fr"
            let sender = scenario == "wrong account" ? ServerAdministrationClient(session: ServerSession(
                baseURL: URL(string: "https://example.test/media")!, serverName: "Other", kind: .emby,
                userID: "other", userName: "Other", token: "other-token", deviceID: "test-device"
            )) { _ in
                XCTFail("A different profile must never transmit an existing draft.")
                throw MediaServerError.invalidResponse
            } : client
            do {
                let verified = try await sender.saveLibraryMetadataSettings([.language: .string(proposed)], from: original,
                                                                         isCurrent: { scenario != "retired scope" })
                XCTAssertEqual(scenario, "already desired")
                XCTAssertEqual(verified.text(.language), "fr")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["catalog unavailable", "wrong code", "malformed stored"].contains(scenario), scenario)
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["stale", "catalog retired"].contains(scenario), scenario)
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertEqual(scenario, "case-changed ID")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertTrue(["retired scope", "wrong account"].contains(scenario), scenario)
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testLibraryMetadataSettingsRequireAnExactReadbackAfterUncertainSave() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let write = inventory + "/LibraryOptions"
        for scenario in ["retained", "readback unavailable", "readback permission revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let posted = calls.contains("POST \(write)")
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if posted && scenario == "readback permission revoked" {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", "/media/Localization/Cultures"), ("GET", "/media/Localization/Countries"): return Data("[]".utf8)
                case ("GET", inventory):
                    if posted && scenario == "readback unavailable" { throw MediaServerError.http(503) }
                    return Data(#"[{"ItemId":"exact","Name":"Films","Locations":["/srv/main"],"LibraryOptions":{"PathInfos":[{"Path":"/srv/main"}],"PreferredMetadataLanguage":"qaa","MetadataCountryCode":null}}]"#.utf8)
                case ("POST", write):
                    let data = try XCTUnwrap(request.httpBody)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                    let options = try XCTUnwrap(body["LibraryOptions"] as? [String: Any])
                    XCTAssertEqual(options["PreferredMetadataLanguage"] as? String, "")
                    XCTAssertTrue(options["MetadataCountryCode"] is NSNull)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let original = try await client.libraryMetadataSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            XCTAssertEqual(original.text(.country), "")
            do {
                _ = try await client.saveLibraryMetadataSettings([.language: .string("")], from: original, isCurrent: { true })
                XCTFail("The retired or unchanged readback must not report success: \(scenario).")
            } catch AdministrationLibraryError.metadataOptionsUnconfirmed {
                XCTAssertNotEqual(scenario, "readback permission revoked")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "readback permission revoked")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(write)" }.count, 1, scenario)
            XCTAssertEqual(calls.filter { $0 == "GET \(inventory)" }.count, scenario == "readback permission revoked" ? 3 : 4, scenario)
        }
    }

    func testLibraryMetadataSaversDistinguishDefaultsAndPreserveFreshOrderedLists() async throws {
        let catalog = "/media/Libraries/AvailableOptions"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        let nfoID = Data("Nfo".utf8)
        for kind in [ServerKind.jellyfin, .emby] {
            for collection in ["movies", "tvshows", "music"] {
                let emby = kind == .emby
                let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
                let user = emby ? "/media/Users/current" : "/media/Users/Me"
                let trace = EncodingConfigurationTrace()
                let enabledInitially = collection == "movies" ? !emby : collection == "tvshows"
                let legacy = collection == "tvshows" ? ["Older", "Unknown", "Older"] : collection == "music" ? ["Unknown music saver"] : []
                let fresh = collection == "music" ? legacy + ["Added concurrently"] : legacy
                let client = makeClient(kind: kind) { request in
                    let calls = await trace.record(request)
                    let writes = calls.filter { $0 == "POST \(write)" }.count
                    let reads = calls.filter { $0 == "GET \(inventory)" }.count
                    let current = reads > 2
                    let paths = [["Path": "/srv/content", "NetworkPath": current ? "/fresh" : "/previous"]]
                    var options: [String: Any] = ["PathInfos": paths, "Future": [NSNull(), current ? 8 : 3],
                        "TypeOptions": [["Type": "Movie", "MetadataFetcherOrder": [NSNull(), "Metadata provider"]]]]
                    if collection != "movies" {
                        options["LocalMetadataReaderOrder"] = ["Nfo", "Legacy reader"]
                    }
                    switch writes {
                    case 0:
                        if collection != "movies" || emby { options["MetadataSavers"] = (current ? fresh : legacy) + (enabledInitially ? ["Nfo"] : []) }
                    case 1:
                        options["MetadataSavers"] = fresh + (enabledInitially ? [] : ["Nfo"])
                    default:
                        options["MetadataSavers"] = fresh + (enabledInitially ? ["Nfo"] : [])
                    }
                    switch (request.httpMethod, request.url?.path) {
                    case ("GET", user): return Self.adminPolicy
                    case ("GET", catalog):
                        let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                        XCTAssertEqual(items, [
                            URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                            URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: collection),
                        ])
                        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                        return try JSONSerialization.data(withJSONObject: [
                            "MetadataSavers": [["Name": "Nfo", "DefaultEnabled": !emby]],
                            "MetadataReaders": [["Name": "Nfo", "DefaultEnabled": true]],
                        ])
                    case ("GET", inventory):
                        let row: [String: Any] = ["ItemId": "exact+library", "Name": "Content", "CollectionType": collection,
                                                  "Locations": ["/srv/content"], "LibraryOptions": options]
                        let peer: [String: Any] = ["ItemId": "peer", "Name": "Peer", "CollectionType": "books",
                                                   "Locations": ["/srv/peer"], "LibraryOptions": ["MetadataSavers": ["Peer saver"]]]
                        let rows = [row, peer]
                        return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": 2] as Any : rows)
                    case ("POST", write):
                        XCTAssertNil(request.url?.query)
                        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                        XCTAssertEqual(body, ["Id": "exact+library", "LibraryOptions": options] as NSDictionary)
                        throw URLError(.timedOut)
                    default: throw MediaServerError.invalidResponse
                    }
                }
                let rows = try await client.managedLibraries()
                let previous = try await client.libraryMetadataSavers(for: XCTUnwrap(rows.first), isCurrent: { true })
                XCTAssertEqual(previous.providers.map(\.name), ["Nfo"])
                XCTAssertEqual(previous.isEnabled(nfoID), enabledInitially)
                let unchanged = try await client.saveLibraryMetadataSavers([nfoID: enabledInitially], from: previous, isCurrent: { true })
                XCTAssertEqual(unchanged.isEnabled(nfoID), enabledInitially)
                let changed = try await client.saveLibraryMetadataSavers([nfoID: !enabledInitially], from: previous, isCurrent: { true })
                XCTAssertEqual(changed.isEnabled(nfoID), !enabledInitially)
                let restored = try await client.saveLibraryMetadataSavers([nfoID: enabledInitially], from: changed, isCurrent: { true })
                XCTAssertEqual(restored.isEnabled(nfoID), enabledInitially)
                let calls = await trace.paths.filter { !$0.hasSuffix(user) }
                XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                                       "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
                                       "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
            }
        }
    }

    func testLibraryMetadataSaversRejectUnavailableAliasesAndRetiredScopes() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let nfoID = Data("Nfo".utf8)
        for scenario in ["books", "absent offer", "duplicate offer", "alias", "malformed", "fresh malformed",
                         "changed default", "retired offer", "role", "profile", "unknown selection", "already applied", "null defaults"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let retired = scenario == "retired offer" && catalogs > 1
                    let available: [[String: Any]] = if retired || scenario == "absent offer" {
                        []
                    } else if scenario == "duplicate offer" {
                        [["Name": "Nfo", "DefaultEnabled": true], ["Name": "NFO", "DefaultEnabled": false]]
                    } else {
                        [["Name": "Nfo", "DefaultEnabled": !(scenario == "changed default" && catalogs > 1)]]
                    }
                    return try JSONSerialization.data(withJSONObject: ["MetadataSavers": available,
                                                                       "MetadataReaders": [["Name": "Nfo", "DefaultEnabled": true]]])
                case ("GET", inventory):
                    var options: [String: Any] = ["PathInfos": [["Path": "/srv/content"]]]
                    if scenario == "malformed" || (scenario == "fresh malformed" && reads > 2) {
                        options["MetadataSavers"] = ["Nfo", NSNull()]
                    } else if scenario == "alias" {
                        options["MetadataSavers"] = ["nfo"]
                    } else if scenario == "already applied" && reads > 2 {
                        options["MetadataSavers"] = [] as [String]
                    } else if scenario == "null defaults" {
                        options["MetadataSavers"] = NSNull()
                    }
                    return try JSONSerialization.data(withJSONObject: [
                        ["ItemId": "id", "Name": "Content", "CollectionType": scenario == "books" ? "books" : "movies",
                         "Locations": ["/srv/content"], "LibraryOptions": options],
                    ])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            do {
                let settings = try await client.libraryMetadataSavers(for: XCTUnwrap(rows.first), isCurrent: { true })
                XCTAssertTrue(settings.isEnabled(nfoID))
                if scenario == "null defaults" { continue }
                let selection = scenario == "unknown selection" ? Data("Ghost saver".utf8) : nfoID
                let saved = try await client.saveLibraryMetadataSavers([selection: false], from: settings, isCurrent: { scenario != "profile" })
                XCTAssertEqual(scenario, "already applied")
                XCTAssertFalse(saved.isEnabled(nfoID))
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["books", "absent offer", "duplicate offer", "alias", "malformed", "unknown selection"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["fresh malformed", "changed default", "retired offer"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains(where: { $0.hasPrefix("POST ") }), scenario)
            if scenario == "books" {
                XCTAssertFalse(calls.contains("GET \(catalog)"))
            }
        }
    }

    func testLibraryEmbeddedInfoMergesOnlySupportedExplicitChanges() async throws {
        let cultures = "/media/Localization/Cultures"
        let countries = "/media/Localization/Countries"
        let catalogPayload = Data("[]".utf8)
        for (kind, collection) in [(ServerKind.jellyfin, "movies"), (.jellyfin, "tvshows"), (.emby, "movies"), (.emby, "tvshows")] {
            let emby = kind == .emby
            let episodes = !emby && collection == "tvshows"
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let writes = calls.filter { $0 == "POST \(write)" }.count
                let paths = [["Path": "/srv/example", "NetworkPath": reads > 2 ? "/fresh" : "/previous"]]
                let options: [String: Any] = [
                    "EnableEmbeddedTitles": !episodes && writes == 1,
                    "EnableEmbeddedExtrasTitles": emby || (!episodes && writes > 0),
                    "EnableEmbeddedEpisodeInfos": !episodes || writes > 0,
                    "Future": [NSNull(), reads > 2 ? 8 : 7], "PathInfos": paths,
                    "PreferredMetadataLanguage": "jpn", "MetadataCountryCode": "ZZ",
                    "MetadataSavers": ["Nfo", "Retired"], "TypeOptions": [["Type": "Movie", "MetadataFetcherOrder": [NSNull(), "Keep"]]],
                ]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", cultures), ("GET", countries): return catalogPayload
                case ("GET", inventory):
                    let selected: [String: Any] = ["ItemId": "exact+media", "Name": "Video Library", "CollectionType": collection,
                                                  "Locations": ["/srv/example"], "LibraryOptions": options]
                    let peer: [String: Any] = ["ItemId": "other", "Name": "Other Media", "CollectionType": "music",
                                              "Locations": ["/srv/peer"], "LibraryOptions": ["EnableEmbeddedTitles": true]]
                    let rows = [selected, peer]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": 2] as Any : rows)
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "exact+media", "LibraryOptions": options] as NSDictionary)
                    XCTAssertNil(request.url?.query)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventoryRows = try await client.managedLibraries()
            let previous = try await client.libraryMetadataSettings(for: XCTUnwrap(inventoryRows.first), isCurrent: { true })
            XCTAssertEqual(previous.embedded(.embeddedTitles), false)
            XCTAssertEqual(previous.embedded(.embeddedExtrasTitles), emby ? nil : false)
            XCTAssertEqual(previous.embedded(.embeddedEpisodeInfos), episodes ? false : nil)
            let edits: [AdministrationLibraryMetadataField: AdministrationConfigurationEdit] = if episodes {
                [.embeddedEpisodeInfos: .bool(true)]
            } else if emby {
                [.embeddedTitles: .bool(true)]
            } else {
                [.embeddedTitles: .bool(true), .embeddedExtrasTitles: .bool(true)]
            }
            let confirmed = try await client.saveLibraryMetadataSettings(edits, from: previous, isCurrent: { true })
            XCTAssertEqual(confirmed.embedded(.embeddedTitles), !episodes)
            XCTAssertEqual(confirmed.embedded(.embeddedExtrasTitles), emby ? nil : !episodes)
            XCTAssertEqual(confirmed.embedded(.embeddedEpisodeInfos), episodes ? true : nil)
            if !emby && !episodes {
                let disabled = try await client.saveLibraryMetadataSettings([.embeddedTitles: .bool(false)], from: confirmed, isCurrent: { true })
                XCTAssertEqual(disabled.embedded(.embeddedTitles), false)
                XCTAssertEqual(disabled.embedded(.embeddedExtrasTitles), true)
            }
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls.filter { $0 == "GET \(cultures)" }.count, 1)
            XCTAssertEqual(calls.filter { $0 == "GET \(countries)" }.count, 1)
            let mutationCalls = calls.filter { $0 != "GET \(cultures)" && $0 != "GET \(countries)" }
            let expected = ["GET \(inventory)", "GET \(inventory)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"]
            XCTAssertEqual(mutationCalls, !emby && !episodes ? expected + Array(expected.suffix(3)) : expected)
        }
    }

    func testLibraryEmbeddedInfoRejectsStaleTitlesAndUnavailableFields() async throws {
        let cultures = "/media/Localization/Cultures"
        let countries = "/media/Localization/Countries"
        for scenario in ["stale Titles", "dependent Extras", "Emby Extras", "Emby Episodes", "Movie Episodes", "Music Titles",
                         "malformed Titles", "absent Titles", "non-Boolean edit", "role", "profile"] {
            let emby = scenario.hasPrefix("Emby")
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user):
                    if scenario == "role" && calls.contains("GET \(cultures)") && calls.contains("GET \(countries)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", cultures), ("GET", countries): return Data("[]".utf8)
                case ("GET", inventory):
                    let collection = scenario == "Music Titles" ? "music" : scenario == "Emby Episodes" ? "tvshows" : "movies"
                    var options: [String: Any] = ["PathInfos": [["Path": "/srv/media"]], "EnableEmbeddedExtrasTitles": false,
                                                  "EnableEmbeddedEpisodeInfos": false, "MetadataCountryCode": "ZZ"]
                    if scenario == "malformed Titles" {
                        options["EnableEmbeddedTitles"] = "true"
                    } else if scenario != "absent Titles" {
                        options["EnableEmbeddedTitles"] = scenario != "dependent Extras" && !(scenario == "stale Titles" && reads > 2)
                    }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Library", "CollectionType": collection,
                                              "Locations": ["/srv/media"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let initial = try await client.libraryMetadataSettings(for: XCTUnwrap(rows.first), isCurrent: { true })
            let edits: [AdministrationLibraryMetadataField: AdministrationConfigurationEdit] = switch scenario {
            case "stale Titles", "dependent Extras", "Emby Extras": [.embeddedExtrasTitles: .bool(true)]
            case "Emby Episodes", "Movie Episodes": [.embeddedEpisodeInfos: .bool(true)]
            case "non-Boolean edit": [.embeddedTitles: .string("true")]
            default: [.embeddedTitles: .bool(false)]
            }
            do {
                _ = try await client.saveLibraryMetadataSettings(edits, from: initial, isCurrent: { scenario != "profile" })
                XCTFail("Invalid, stale or denied Embedded Info edits must never write.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "stale Titles")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["dependent Extras", "Emby Extras", "Emby Episodes", "Movie Episodes", "Music Titles",
                               "malformed Titles", "absent Titles", "non-Boolean edit"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains(where: { $0.hasPrefix("POST ") }), scenario)
            if scenario == "stale Titles" {
                XCTAssertEqual(calls.filter { $0 == "GET \(inventory)" }.count, 3)
            }
        }
    }

    func testMovieImageTypeToggleUsesOnlyTheChangedLimitAndPreservesFreshRawSettings() async throws {
        try await verifyLibraryImageTypeLimits(scope: .movie, collection: "movies")
    }

    func testSeriesImageTypeTogglesUseOnlyTheExactAuthorizedSeriesRow() async throws {
        try await verifyLibraryImageTypeLimits(scope: .series, collection: "tvshows")
    }

    func testEmbySeasonImageTypesWriteOnlyTheExactConfiguredSeasonOptions() async throws {
        try await verifyLibraryImageTypeLimits(scope: .season, collection: "tvshows", kinds: [.emby])
    }

    private func verifyLibraryImageTypeLimits(scope: AdministrationLibraryDownloaderScope, collection: String,
                                              kinds: [ServerKind] = [.jellyfin, .emby]) async throws {
        let isSeries = scope == .series
        let isSeason = scope == .season
        let television = isSeries || isSeason
        let type = scope.rawValue
        let siblingType = isSeason ? "Series" : isSeries ? "Season" : "Trailer"
        let secondary: AdministrationLibraryImageType = isSeason ? .banner : .logo
        let id = television ? "series+exact" : "movie+exact"
        for kind in kinds {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let writes = calls.filter { $0 == "POST \(write)" }.count
                let updated = reads > 2
                let paths = [["Path": "/srv/movie", "NetworkPath": updated ? "/fresh" : "/old"]]
                let limit = switch writes { case 0: 4; case 1: 0; default: 1 }
                let primary: [String: Any] = ["Type": "Primary", "Limit": limit, "MinWidth": updated ? 360 : 200,
                    "Future": ["opaque": [NSNull(), updated ? 7 : 2]]]
                let secondaryRow: [String: Any] = ["Type": secondary.rawValue, "Limit": writes > 1 ? 1 : -2, "MinWidth": 230]
                let backdrop: [String: Any] = ["Type": "Backdrop", "Limit": 3, "MinWidth": updated ? 960 : 720]
                let unknown: [String: Any] = ["Type": "BoxRear", "Limit": 2, "MinWidth": 375, "Future": [NSNull(), true]]
                let art: [String: Any] = ["Type": "Art", "Limit": writes > 1 && emby && !isSeason ? 1 : 0, "MinWidth": 310]
                let disc: [String: Any] = ["Type": "Disc", "Limit": 2, "MinWidth": 330]
                let images = [primary, backdrop, secondaryRow, unknown, art] + (television ? [disc] : [])
                let configured: [String: Any] = ["Type": type, "ImageOptions": images,
                    "ImageFetchers": updated ? ["Movie Art", "Fresh Art"] : ["Movie Art"],
                    "ImageFetcherOrder": ["", NSNull(), "Movie Art"], "MetadataFetchers": ["Movie Metadata"],
                    "MetadataFetcherOrder": [NSNull(), "Movie Metadata"]]
                let sibling: [String: Any] = ["Type": siblingType, "ImageOptions": [["Type": "Primary", "Limit": 2, "MinWidth": 177]],
                    "ImageFetchers": ["Trailer Art"], "Future": [NSNull(), 5]]
                let episode: [String: Any] = ["Type": "Episode", "ImageOptions": [[
                    "Type": "Primary", "Limit": 6, "MinWidth": updated ? 810 : 480,
                ]], "MetadataFetchers": ["Episode metadata"], "ArtworkOrder": [NSNull(), true], "FutureEpisode": [false, 3]]
                let rows = television ? [sibling, configured, episode] : [sibling, configured]
                let options: [String: Any] = ["TypeOptions": rows, "PathInfos": paths, "Future": [false, NSNull()]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, [
                        URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                        URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: collection),
                    ])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    let extra = isSeries ? ["Art", "Banner"] : ["Art", "Disc"]
                    let types = isSeason ? ["Primary", "Banner", "Thumb", "Backdrop"]
                        : ["Primary", "Logo", "Thumb", "Backdrop"] + (emby ? extra : [])
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": type, "ImageFetchers": [["Name": "Artwork"]], "SupportedImageTypes": types,
                         "DefaultImageOptions": [["Type": "Thumb", "Limit": isSeason ? 0 : 1, "MinWidth": 0]]],
                        ["Type": siblingType, "SupportedImageTypes": ["BoxRear", "Disc"],
                         "DefaultImageOptions": [["Type": "Thumb", "Limit": 0, "MinWidth": 0]]],
                    ]])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": id, "Name": "Media", "CollectionType": collection,
                        "Locations": ["/srv/movie"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": id, "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let initial = try await client.libraryImageTypeSettings(for: XCTUnwrap(libraries.first), scope: scope, isCurrent: { true })
            XCTAssertEqual(initial.rows[.primary], .configured(true))
            XCTAssertEqual(initial.rows[secondary], .configured(false))
            XCTAssertEqual(initial.rows[.thumb], .inherited(!isSeason))
            XCTAssertEqual(initial.rows[.art], emby && !isSeason ? .configured(false) : nil)
            XCTAssertEqual(initial.rows[.disc], emby && !television ? .inherited(false) : nil)
            let unchanged = try await client.saveLibraryImageTypeSettings([.primary: true, secondary: false], from: initial,
                                                                        isCurrent: { true })
            XCTAssertEqual(initial.rows, unchanged.rows)
            let disabled = try await client.saveLibraryImageTypeSettings([.primary: false], from: initial, isCurrent: { true })
            XCTAssertEqual(disabled.rows[.primary], .configured(false))
            var next: [AdministrationLibraryImageType: Bool] = [.primary: true, secondary: true]
            if emby && !isSeason { next[.art] = true }
            let enabled = try await client.saveLibraryImageTypeSettings(next, from: disabled, isCurrent: { true })
            XCTAssertEqual(enabled.rows[.primary], .configured(true))
            XCTAssertEqual(enabled.rows[secondary], .configured(true))
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
                "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testMovieImageTypeToggleKeepsInheritedMalformedUnavailableAndRevokedRowsReadOnly() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["inherited Movie", "absent images", "malformed row", "known alias", "not advertised", "wrong collection", "stale", "retired offer", "role revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role revoked" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let primary = scenario == "retired offer" && catalogs > 1 ? "Backdrop" : "Primary"
                    let types = scenario == "not advertised" ? ["Primary"] : [primary, "Logo"]
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Movie", "ImageFetchers": [["Name": "Movie Art"]], "SupportedImageTypes": types,
                         "DefaultImageOptions": [["Type": "Primary", "Limit": 1, "MinWidth": 0]]],
                    ]])
                case ("GET", inventory):
                    let collection = scenario == "wrong collection" ? "tvshows" : "movies"
                    let typeOptions = switch scenario {
                    case "inherited Movie": "[]"
                    case "absent images": #"[{"Type":"Movie","ImageOptions":null}]"#
                    case "malformed row": #"[{"Type":"Movie","ImageOptions":[{"Type":"Primary","Limit":null,"MinWidth":200}]}]"#
                    case "known alias": #"[{"Type":"Movie","ImageOptions":[{"Type":"Primary","Limit":4,"MinWidth":200},{"Type":"primary","Limit":1,"MinWidth":0}]}]"#
                    default: """
                        [{"Type":"Movie","ImageOptions":[{"Type":"Primary","Limit":\(scenario == "stale" && reads > 2 ? 6 : 4),
                        "MinWidth":200},{"Type":"Logo","Limit":0,"MinWidth":180}]}]
                        """
                    }
                    return Data("""
                        [{"ItemId":"exact","Name":"Films","CollectionType":"\(collection)","Locations":["/srv/movie"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/movie"}],"TypeOptions":\(typeOptions)}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            do {
                let settings = try await client.libraryImageTypeSettings(for: XCTUnwrap(rows.first), scope: .movie, isCurrent: { true })
                if ["inherited Movie", "absent images"].contains(scenario) {
                    XCTAssertEqual(settings.rows[.primary], .inherited(true))
                    XCTAssertEqual(settings.rows[.logo], .inherited(false))
                } else if ["malformed row", "known alias"].contains(scenario) {
                    XCTAssertEqual(settings.rows[.primary], .unavailable)
                    XCTAssertEqual(settings.rows[.logo], .inherited(false))
                } else if scenario == "not advertised" {
                    XCTAssertNil(settings.rows[.logo])
                }
                let edit: [AdministrationLibraryImageType: Bool] = scenario == "not advertised" ? [.logo: true] : [.primary: false]
                _ = try await client.saveLibraryImageTypeSettings(edit, from: settings, isCurrent: { true })
                XCTFail("This unavailable or stale image type edit should refuse Save.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["inherited Movie", "absent images", "malformed row", "known alias", "not advertised", "wrong collection"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["stale", "retired offer"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testSeriesImageTypesRejectChildOffersChangedScopesAndUnconfiguredRows() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["child", "other collection", "inherited", "malformed", "child-only offer", "retired offer", "role", "profile"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query?.first { $0.name == "libraryContentType" }?.value, "tvshows")
                    let absent = scenario == "child-only offer" || (scenario == "retired offer" && catalogs > 1)
                    let types = absent ? ["Primary", "Backdrop"] : ["Primary", "Logo", "Backdrop"]
                    let series: [String: Any] = ["Type": "Series", "ImageFetchers": [["Name": "Series Art"]], "SupportedImageTypes": types,
                        "DefaultImageOptions": [["Type": "Logo", "Limit": 1, "MinWidth": 0]]]
                    let season: [String: Any] = ["Type": "Season", "ImageFetchers": [["Name": "Season Art"]], "SupportedImageTypes": ["Logo", "Disc"],
                        "DefaultImageOptions": [["Type": "Logo", "Limit": 0, "MinWidth": 0]]]
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [season, series]])
                case ("GET", inventory):
                    let collection = scenario == "other collection" ? "movies" : "tvshows"
                    let primary: [String: Any] = ["Type": "Primary", "Limit": 1, "MinWidth": 0]
                    let logo: [String: Any] = ["Type": "Logo", "Limit": 4, "MinWidth": scenario == "malformed" ? NSNull() as Any : 200]
                    let series: [String: Any] = ["Type": "Series", "ImageOptions": [primary, logo]]
                    let season: [String: Any] = ["Type": "Season", "ImageOptions": [["Type": "Logo", "Limit": 0, "MinWidth": 0]]]
                    let options: [String: Any] = ["PathInfos": [["Path": "/srv/show"]],
                        "TypeOptions": scenario == "inherited" ? [season] : [season, series]]
                    return try JSONSerialization.data(withJSONObject: [["ItemId": "exact+series", "Name": "Shows",
                        "Locations": ["/srv/show"], "CollectionType": collection, "LibraryOptions": options]])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            do {
                let settings = try await client.libraryImageTypeSettings(for: XCTUnwrap(rows.first),
                    scope: scenario == "child" ? .season : .series, isCurrent: { true })
                switch scenario {
                case "inherited": XCTAssertEqual(settings.rows[.logo], .inherited(true))
                case "malformed": XCTAssertEqual(settings.rows[.logo], .unavailable)
                case "child-only offer":
                    XCTAssertNil(settings.rows[.logo])
                    XCTAssertNil(settings.rows[.disc])
                default: XCTAssertEqual(settings.rows[.logo], .configured(true))
                }
                _ = try await client.saveLibraryImageTypeSettings([.logo: false], from: settings, isCurrent: { scenario != "profile" })
                XCTFail("A child, inherited, stale or denied image type edit must never write.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["child", "other collection", "inherited", "malformed", "child-only offer"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "retired offer")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains(where: { $0.hasPrefix("POST ") }), scenario)
            if scenario == "child" || scenario == "other collection" {
                XCTAssertFalse(calls.contains("GET \(catalog)"), scenario)
            }
        }
    }

    func testSeasonImageTypesRequireEmbySeasonOffersBeyondPrimary() async throws {
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["jellyfin season", "jellyfin episode", "emby episode", "Primary only", "inherited Banner",
                         "malformed Banner", "configured", "retired offer", "changed Banner", "role", "profile"] {
            let emby = !scenario.hasPrefix("jellyfin")
            let scope: AdministrationLibraryDownloaderScope = scenario.hasSuffix("episode") ? .episode : .season
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user):
                    if scenario == "role" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query?.first { $0.name == (emby ? "LibraryContentType" : "libraryContentType") }?.value, "tvshows")
                    let retired = scenario == "retired offer" && catalogs > 1
                    let offersSeason = emby && scenario != "Primary only" && !retired
                    let season: [String: Any] = ["Type": "Season", "ImageFetchers": [["Name": "Season Art"]],
                        "SupportedImageTypes": offersSeason ? ["Primary", "Banner", "Backdrop", "Thumb"] : ["Primary"],
                        "DefaultImageOptions": [["Type": "Banner", "Limit": 0, "MinWidth": 0],
                                                ["Type": "Thumb", "Limit": 0, "MinWidth": 0],
                                                ["Type": "Backdrop", "Limit": 0, "MinWidth": 1280]]]
                    let series: [String: Any] = ["Type": "Series", "ImageFetchers": [["Name": "Series Art"]],
                        "SupportedImageTypes": ["Primary", "Logo", "Art", "Backdrop"],
                        "DefaultImageOptions": [["Type": "Banner", "Limit": 7, "MinWidth": 640]]]
                    let episode: [String: Any] = ["Type": "Episode", "ImageFetchers": [["Name": "Episode Art"]],
                        "SupportedImageTypes": ["Primary"],
                        "DefaultImageOptions": [["Type": "Banner", "Limit": 6, "MinWidth": 0]]]
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [series, season, episode]])
                case ("GET", inventory):
                    let banner: [String: Any] = ["Type": "Banner", "Limit": scenario == "changed Banner" && reads > 2 ? 6 : 3,
                        "MinWidth": scenario == "malformed Banner" ? NSNull() as Any : 720]
                    let primary: [String: Any] = ["Type": "Primary", "Limit": 3, "MinWidth": 200]
                    let season: [String: Any] = ["Type": "Season", "ImageFetchers": ["Season Art"],
                        "ImageOptions": scenario == "inherited Banner" ? [primary] : [primary, banner]]
                    let series: [String: Any] = ["Type": "Series", "ImageFetchers": ["Series Art"],
                        "ImageOptions": [["Type": "Banner", "Limit": 11, "MinWidth": 2600]]]
                    let episode: [String: Any] = ["Type": "Episode", "ImageFetchers": ["Episode Art"],
                        "ImageOptions": [["Type": "Banner", "Limit": 7, "MinWidth": 960]]]
                    let row: [String: Any] = ["ItemId": "show+exact", "Name": "Shows", "CollectionType": "tvshows",
                        "Locations": ["/srv/show"], "LibraryOptions": ["PathInfos": [["Path": "/srv/show"]], "TypeOptions": [series, season, episode]]]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            if ["jellyfin season", "jellyfin episode", "emby episode", "Primary only", "configured"].contains(scenario) {
                let downloaders = try await client.libraryDownloaders(for: library, kind: .artwork, scope: scope, isCurrent: { true })
                XCTAssertEqual(downloaders.offersImageTypes, scenario == "configured")
            }
            do {
                let settings = try await client.libraryImageTypeSettings(for: library, scope: scope, isCurrent: { true })
                switch scenario {
                case "configured":
                    XCTAssertEqual(settings.rows, [.primary: .configured(true), .banner: .configured(true), .thumb: .inherited(false)])
                    continue
                case "inherited Banner": XCTAssertEqual(settings.rows[.banner], .inherited(false))
                case "malformed Banner": XCTAssertEqual(settings.rows[.banner], .unavailable)
                default: break
                }
                _ = try await client.saveLibraryImageTypeSettings([.banner: false], from: settings, isCurrent: { scenario != "profile" })
                XCTFail("A denied or unconfigured Season image type must never write.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["jellyfin season", "jellyfin episode", "emby episode", "Primary only", "inherited Banner", "malformed Banner"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["retired offer", "changed Banner"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains(where: { $0.hasPrefix("POST ") }), scenario)
            if ["jellyfin season", "jellyfin episode", "emby episode"].contains(scenario) {
                XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count, 1, scenario)
            }
        }
    }

    func testMovieBackdropLimitSavesOnlyTheEditedSignedIntegerAndPreservesFreshOptions() async throws {
        try await verifyLibraryBackdropSave(scope: .movie, collection: "movies")
    }

    func testSeriesBackdropSaveUsesOnlyTheAuthorizedSeriesRow() async throws {
        try await verifyLibraryBackdropSave(scope: .series, collection: "tvshows")
    }

    func testEmbySeasonBackdropSavesOnlyTheExactSeasonRow() async throws {
        try await verifyLibraryBackdropSave(scope: .season, collection: "tvshows", kinds: [.emby])
    }

    private func verifyLibraryBackdropSave(scope: AdministrationLibraryDownloaderScope, collection: String,
                                           kinds: [ServerKind] = [.jellyfin, .emby]) async throws {
        let type = scope.rawValue
        let television = scope != .movie
        let siblingType = scope == .season ? "Series" : television ? "Season" : "Trailer"
        let id = television ? "series+exact" : "movie+exact"
        for kind in kinds {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                let current = reads > 2
                let paths = [["Path": "/srv/movie", "NetworkPath": current ? "/fresh" : "/previous"]]
                let backdrop: [String: Any] = ["Type": "Backdrop", "Limit": posted ? Int(Int32.min) : 3, "MinWidth": current ? 840 : 720,
                    "Future": [NSNull(), current ? 9 : 3]]
                let configured: [String: Any] = ["Type": type, "ImageOptions": [
                    ["Type": "Primary", "Limit": current ? 6 : 4, "MinWidth": 200], backdrop,
                    ["Type": "Logo", "Limit": 1, "MinWidth": 0, "Future": true],
                ], "ImageFetchers": ["Movie Art"], "ImageFetcherOrder": ["", NSNull(), "Movie Art"],
                    "MetadataFetchers": ["Movie Metadata"], "MetadataFetcherOrder": [NSNull(), "Movie Metadata"]]
                let sibling: [String: Any] = ["Type": siblingType, "ImageOptions": [["Type": "Backdrop", "Limit": 2, "MinWidth": 1280]],
                    "ImageFetchers": ["Trailer Art"], "Future": [true, NSNull()]]
                let episode: [String: Any] = ["Type": "Episode", "ImageOptions": [[
                    "Type": "Backdrop", "Limit": 8, "MinWidth": current ? 590 : 480,
                ]], "ImageFetchers": ["Episode Art"], "ImageFetcherOrder": [NSNull(), true], "Future": [false, 3]]
                let storedRows = television ? [sibling, configured, episode] : [sibling, configured]
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": storedRows, "Future": ["retain": [2, 1]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, [
                        URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                        URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: collection),
                    ])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    return Data("""
                        {"TypeOptions":[{"Type":"\(siblingType)","SupportedImageTypes":["Backdrop"],
                        "ImageFetchers":[{"Name":"Season Art"}],"DefaultImageOptions":[{"Type":"Backdrop","Limit":9,"MinWidth":640}]},
                        {"Type":"\(type)","ImageFetchers":[{"Name":"Artwork"}],"SupportedImageTypes":["Primary","Backdrop"],
                        "DefaultImageOptions":[{"Type":"Backdrop","Limit":\(scope == .season ? 0 : 1),"MinWidth":1280}]}]}
                        """.utf8)
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": id, "Name": "Media", "CollectionType": collection,
                        "Locations": ["/srv/movie"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": id, "LibraryOptions": options] as NSDictionary)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let initial = try await client.libraryBackdropSettings(for: XCTUnwrap(rows.first), scope: scope, isCurrent: { true })
            XCTAssertTrue(initial.canEdit)
            XCTAssertEqual(initial.value(.limit), 3)
            XCTAssertEqual(initial.value(.minWidth), 720)
            let unchanged = try await client.saveLibraryBackdropSettings([.limit: 3], from: initial, isCurrent: { true })
            XCTAssertEqual(unchanged.value(.limit), 3)
            let confirmed = try await client.saveLibraryBackdropSettings([.limit: .min], from: initial, isCurrent: { true })
            XCTAssertEqual(confirmed.value(.limit), Int32.min)
            XCTAssertEqual(confirmed.value(.minWidth), 840)
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                                   "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testMovieBackdropDefaultsAreReadOnlyAndMalformedRowsAreUnavailable() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let scenarios: [(String, String, String)] = [
            ("movies", "[]", "inherited"),
            ("movies", #"[{"Type":"Movie"}]"#, "inherited"),
            ("movies", #"[{"Type":"Movie","ImageOptions":null}]"#, "inherited"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[]}]"#, "inherited"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[{"Type":"Primary","Limit":2,"MinWidth":0}]}]"#, "inherited"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[{"Type":"Backdrop","Limit":0,"MinWidth":0}]}]"#, "stored zero"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[{"Type":"Backdrop","Limit":null,"MinWidth":720}]}]"#, "malformed"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[{"Type":"Backdrop","Limit":1}]}]"#, "malformed"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[{"Type":"Backdrop","Limit":2147483648,"MinWidth":720}]}]"#, "malformed"),
            ("movies", #"[{"Type":"Movie","ImageOptions":[{"Type":"Backdrop","Limit":1,"MinWidth":720},{"Type":"backdrop","Limit":0,"MinWidth":0}]}]"#, "ambiguous"),
            ("tvshows", #"[{"Type":"Series","ImageOptions":[{"Type":"Backdrop","Limit":1,"MinWidth":720}]}]"#, "wrong collection"),
        ]
        for (collection, options, scenario) in scenarios {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                _ = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    return Data(#"{"TypeOptions":[{"Type":"Movie","ImageFetchers":[{"Name":"Movie Art"}],"SupportedImageTypes":["Primary","Backdrop"],"DefaultImageOptions":[{"Type":"Backdrop","Limit":1,"MinWidth":1280}]},{"Type":"Trailer","DefaultImageOptions":[{"Type":"Backdrop","Limit":99,"MinWidth":99}]}]}"#.utf8)
                case ("GET", inventory):
                    return Data("""
                        [{"ItemId":"exact","Name":"Films","CollectionType":"\(collection)","Locations":["/srv/movie"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/movie"}],"TypeOptions":\(options)}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            do {
                let settings = try await client.libraryBackdropSettings(for: XCTUnwrap(rows.first), scope: .movie, isCurrent: { true })
                if scenario == "stored zero" {
                    XCTAssertTrue(settings.canEdit)
                    XCTAssertEqual(settings.value(.limit), 0)
                    XCTAssertEqual(settings.value(.minWidth), 0)
                } else {
                    XCTAssertEqual(scenario, "inherited")
                    XCTAssertFalse(settings.canEdit)
                    XCTAssertEqual(settings.value(.limit), 1)
                    XCTAssertEqual(settings.value(.minWidth), 1280)
                    _ = try await client.saveLibraryBackdropSettings([.limit: 2], from: settings, isCurrent: { true })
                    XCTFail("The inherited Backdrop row must remain read-only.")
                }
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["inherited", "malformed", "wrong collection"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "ambiguous")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testMovieBackdropWriteRechecksCurrentCapabilitySelectedValueAndAdmin() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["capability", "selected value", "missing row", "role", "scope"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role" && catalogs > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let supported = scenario == "capability" && catalogs > 1 ? "Logo" : "Backdrop"
                    return Data("""
                        {"TypeOptions":[{"Type":"Movie","ImageFetchers":[{"Name":"Movie Art"}],"SupportedImageTypes":["Primary","\(supported)"],
                        "DefaultImageOptions":[{"Type":"Backdrop","Limit":1,"MinWidth":1280}]}]}
                        """.utf8)
                case ("GET", inventory):
                    let limit = scenario == "selected value" && reads > 2 ? 6 : 3
                    let images = scenario == "missing row" && reads > 2 ? "[]" : """
                        [{"Type":"Backdrop","Limit":\(limit),"MinWidth":720}]
                        """
                    return Data("""
                        [{"ItemId":"exact","Name":"Films","CollectionType":"movies","Locations":["/srv/movie"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/movie"}],"TypeOptions":[{"Type":"Movie","ImageOptions":\(images)}]}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let initial = try await client.libraryBackdropSettings(for: XCTUnwrap(rows.first), scope: .movie, isCurrent: { true })
            do {
                _ = try await client.saveLibraryBackdropSettings([.limit: -1], from: initial, isCurrent: { scenario != "scope" })
                XCTFail("A stale or unauthorized backdrop edit should have been rejected.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["capability", "selected value", "missing row"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "scope")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testSeriesBackdropDoesNotBorrowChildOffersOrReplaceInheritedRows() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["child", "other collection", "inherited", "malformed", "Series alias", "no Series offer", "retired offer", "role"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query?.first { $0.name == "libraryContentType" }?.value, "tvshows")
                    let types = scenario == "no Series offer" || (scenario == "retired offer" && catalogs > 1)
                        ? ["Primary"] : ["Primary", "Backdrop"]
                    let primary: [String: Any] = ["Type": "Series", "ImageFetchers": [["Name": "Series Art"]], "SupportedImageTypes": types,
                        "DefaultImageOptions": [["Type": "Backdrop", "Limit": 1, "MinWidth": 1280]]]
                    let child: [String: Any] = ["Type": "Season", "ImageFetchers": [["Name": "Season Art"]], "SupportedImageTypes": ["Backdrop"],
                        "DefaultImageOptions": [["Type": "Backdrop", "Limit": 9, "MinWidth": 640]]]
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [child, primary]])
                case ("GET", inventory):
                    let edition = scenario == "Series alias" ? "series" : "Series"
                    let collection = scenario == "other collection" ? "movies" : "tvshows"
                    let series: [String: Any] = ["Type": edition, "ImageOptions": [
                        ["Type": "Backdrop", "Limit": 4, "MinWidth": scenario == "malformed" ? NSNull() as Any : 720],
                    ]]
                    let season: [String: Any] = ["Type": "Season", "ImageOptions": [["Type": "Backdrop", "Limit": 9, "MinWidth": 640]]]
                    let options: [String: Any] = ["PathInfos": [["Path": "/srv/show"]],
                        "TypeOptions": scenario == "inherited" ? [season] : [season, series]]
                    return try JSONSerialization.data(withJSONObject: [["ItemId": "exact+series", "Name": "Shows",
                        "Locations": ["/srv/show"], "CollectionType": collection, "LibraryOptions": options]])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            do {
                let settings = try await client.libraryBackdropSettings(for: XCTUnwrap(rows.first),
                    scope: scenario == "child" ? .season : .series, isCurrent: { true })
                if scenario == "inherited" {
                    XCTAssertFalse(settings.canEdit)
                    XCTAssertEqual(settings.value(.limit), 1)
                    XCTAssertEqual(settings.value(.minWidth), 1280)
                }
                _ = try await client.saveLibraryBackdropSettings([.limit: -1], from: settings, isCurrent: { true })
                XCTFail("A child, inherited, stale or denied backdrop edit must never write.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["child", "other collection", "inherited", "malformed", "no Series offer"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["Series alias", "retired offer"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains(where: { $0.hasPrefix("POST ") }), scenario)
            if scenario == "child" || scenario == "other collection" {
                XCTAssertFalse(calls.contains("GET \(catalog)"), scenario)
            }
        }
    }

    func testSeasonBackdropUsesTheAdvertisedEmbyCapabilityAndRejectsOtherChildScopes() async throws {
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["jellyfin season", "jellyfin episode", "emby episode", "unadvertised Season",
                         "inherited", "configured", "retired offer", "changed row", "role", "profile", "wrong collection"] {
            let emby = !scenario.hasPrefix("jellyfin")
            let scope: AdministrationLibraryDownloaderScope = scenario.hasSuffix("episode") ? .episode : .season
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user):
                    if scenario == "role" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query?.first { $0.name == (emby ? "LibraryContentType" : "libraryContentType") }?.value, "tvshows")
                    let retired = scenario == "retired offer" && catalogs > 1
                    let offersSeason = emby && scenario != "unadvertised Season" && !retired
                    let season: [String: Any] = ["Type": "Season", "ImageFetchers": [["Name": "Season Art"]],
                        "SupportedImageTypes": offersSeason ? ["Primary", "Backdrop", "Thumb"] : ["Primary"],
                        "DefaultImageOptions": [["Type": "Backdrop", "Limit": 0, "MinWidth": 1280]]]
                    let series: [String: Any] = ["Type": "Series", "ImageFetchers": [["Name": "Series Art"]],
                        "SupportedImageTypes": ["Primary", "Backdrop"],
                        "DefaultImageOptions": [["Type": "Backdrop", "Limit": 1, "MinWidth": 1280]]]
                    let episode: [String: Any] = ["Type": "Episode", "ImageFetchers": [["Name": "Episode Art"]],
                        "SupportedImageTypes": ["Primary"],
                        "DefaultImageOptions": [["Type": "Backdrop", "Limit": 7, "MinWidth": 960]]]
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [series, season, episode]])
                case ("GET", inventory):
                    let collection = scenario == "wrong collection" ? "movies" : "tvshows"
                    let backdrop = ["Type": "Backdrop", "Limit": scenario == "changed row" && reads > 2 ? 6 : 3, "MinWidth": 720] as [String: Any]
                    let season: [String: Any] = ["Type": "Season", "ImageFetchers": ["Season Art"],
                        "ImageOptions": scenario == "inherited" ? [] : [backdrop]]
                    let series: [String: Any] = ["Type": "Series", "ImageFetchers": ["Series Art"],
                        "ImageOptions": [["Type": "Backdrop", "Limit": 11, "MinWidth": 2600]]]
                    let episode: [String: Any] = ["Type": "Episode", "ImageFetchers": ["Episode Art"],
                        "ImageOptions": [["Type": "Backdrop", "Limit": 7, "MinWidth": 960]]]
                    let row: [String: Any] = ["ItemId": "show+exact", "Name": "Shows", "CollectionType": collection,
                        "Locations": ["/srv/show"], "LibraryOptions": ["PathInfos": [["Path": "/srv/show"]], "TypeOptions": [series, season, episode]]]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            if ["jellyfin season", "jellyfin episode", "emby episode", "unadvertised Season", "configured"].contains(scenario) {
                let downloaders = try await client.libraryDownloaders(for: library, kind: .artwork, scope: scope, isCurrent: { true })
                XCTAssertEqual(downloaders.offersBackdrop, scenario == "configured")
            }
            do {
                let settings = try await client.libraryBackdropSettings(for: library, scope: scope, isCurrent: { true })
                if scenario == "inherited" {
                    XCTAssertFalse(settings.canEdit)
                    XCTAssertEqual(settings.value(.limit), 0)
                    XCTAssertEqual(settings.value(.minWidth), 1280)
                }
                if scenario == "configured" {
                    XCTAssertTrue(settings.canEdit)
                    XCTAssertEqual(settings.value(.limit), 3)
                    XCTAssertEqual(settings.value(.minWidth), 720)
                    continue
                }
                _ = try await client.saveLibraryBackdropSettings([.limit: -1], from: settings, isCurrent: { scenario != "profile" })
                XCTFail("An inherited or unauthorized Season Backdrop must never write.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["jellyfin season", "jellyfin episode", "emby episode", "unadvertised Season", "inherited", "wrong collection"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["retired offer", "changed row"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains(where: { $0.hasPrefix("POST ") }), scenario)
            if ["jellyfin season", "jellyfin episode", "emby episode"].contains(scenario) {
                XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count, 1, scenario)
            }
        }
    }

    func testEpisodeArtworkMixedDraftWritesOnlyTheSelectedTier() async throws {
        let tmdb = "TheMovieDb"
        let tvdb = "TheTVDB"
        let omdb = "The Open Movie Database"
        let retired = "Retired Episode Artwork"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let first = emby ? tvdb : tmdb
            let moved = emby ? tmdb : omdb
            let extra = emby ? "Image Capture" : "Screen Grabber"
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                let paths = [["Path": "/srv/tv", "NetworkPath": reads > 2 ? "/fresh" : "/old"]]
                let series: [String: Any] = ["Type": "Series", "ImageFetchers": ["Series-only Artwork", first],
                    "ImageFetcherOrder": ["Series Priority"], "MetadataFetchers": ["Series Metadata"],
                    "ImageOptions": [["Type": "Primary", "Limit": reads > 2 ? 9 : 4]]]
                let season: [String: Any] = ["Type": "Season", "ImageFetchers": [first], "ImageFetcherOrder": [first],
                    "ImageOptions": [["Type": "Backdrop", "Limit": 3, "Unknown": [3, NSNull()]]],
                    "MetadataFetcherOrder": ["Season Metadata"]]
                let order: [Any] = posted ? ["", moved, NSNull(), retired, first, extra] : ["", first, NSNull(), retired]
                let episode: [String: Any] = ["Type": "Episode", "ImageFetchers": posted ? [retired, first, moved] : [retired, first],
                    "ImageFetcherOrder": order, "MetadataFetchers": ["Episode Metadata"],
                    "MetadataFetcherOrder": [NSNull(), "Episode Metadata Priority"],
                    "ImageOptions": [["Type": "Primary", "Limit": reads > 2 ? 8 : 2]]]
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": [season, series, episode],
                    "Future": ["Retain": [false, NSNull()]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, [
                        URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                        URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: "tvshows"),
                    ])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Series", "ImageFetchers": [["Name": "Series-only Artwork"], ["Name": first]]],
                        ["Type": "Season", "ImageFetchers": [["Name": first]]],
                        ["Type": "Episode", "ImageFetchers": [["Name": first], ["Name": moved], ["Name": extra]],
                         "MetadataFetchers": [["Name": "Episode Metadata"]]],
                    ]])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "tv+exact", "Name": "TV", "CollectionType": "tvshows",
                        "Locations": ["/srv/tv"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "tv+exact", "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let snapshot = try await client.libraryDownloaders(for: XCTUnwrap(rows.first), kind: .artwork, scope: .episode,
                                                               isCurrent: { true })
            XCTAssertEqual(snapshot.scope, .episode)
            XCTAssertEqual(snapshot.availableScopes, [.series, .season, .episode])
            XCTAssertEqual(snapshot.providers.map(\.name), [first, moved, extra])
            XCTAssertTrue(snapshot.canReorder && snapshot.isEnabled(Data(first.utf8)))
            XCTAssertFalse(snapshot.isEnabled(Data(moved.utf8)))
            do {
                _ = try await client.saveLibraryDownloaders([Data("Series-only Artwork".utf8): true], from: snapshot,
                                                            isCurrent: { true })
                XCTFail("A Series-only artwork name must not be accepted by an Episode draft.")
            } catch AdministrationConfigurationError.unsupported {}
            let confirmed = try await client.saveLibraryDownloaders([Data(moved.utf8): true],
                order: [moved, first, extra].map { Data($0.utf8) }, from: snapshot, isCurrent: { true })
            XCTAssertEqual(confirmed.providers.map(\.name), [moved, first, extra])
            XCTAssertTrue(confirmed.isEnabled(Data(moved.utf8)))
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)", "GET \(catalog)",
                                   "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testChildArtworkOffersAndMissingStoredRowsDoNotSubstituteSiblingProviders() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["child only", "inherited Season", "empty Episode offer"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                _ = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    var offered: [[String: Any]] = [
                        ["Type": "Episode", "ImageFetchers": scenario == "empty Episode offer"
                            ? [] : [["Name": "Screen Grabber", "DefaultEnabled": true]],
                         "MetadataFetchers": [["Name": "Metadata Only"]]],
                    ]
                    if scenario != "child only" {
                        offered.append(["Type": "Series", "ImageFetchers": [["Name": "Series Image"]]])
                        offered.append(["Type": "Season", "ImageFetchers": [["Name": "TheMovieDb", "DefaultEnabled": true]]])
                    }
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": offered])
                case ("GET", inventory):
                    return Data("""
                        [{"ItemId":"tv","Name":"TV","CollectionType":"tvshows","Locations":["/srv/tv"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/tv"}],"TypeOptions":[{"Type":"Episode","ImageFetchers":["Screen Grabber"],
                        "ImageFetcherOrder":[]},{"Type":"Series","ImageFetchers":["Series Image"],"ImageFetcherOrder":[]}]}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            if scenario == "child only" {
                let episode = try await client.libraryDownloaders(for: library, kind: .artwork, isCurrent: { true })
                XCTAssertEqual(episode.scope, .episode)
                XCTAssertEqual(episode.availableScopes, [.episode])
                XCTAssertEqual(episode.providers.map(\.name), ["Screen Grabber"])
                XCTAssertTrue(episode.canEdit)
                XCTAssertFalse(episode.canReorder)
            } else if scenario == "inherited Season" {
                let season = try await client.libraryDownloaders(for: library, kind: .artwork, scope: .season, isCurrent: { true })
                XCTAssertEqual(season.availableScopes, [.series, .season, .episode])
                XCTAssertTrue(season.isEnabled(Data("TheMovieDb".utf8)))
                XCTAssertFalse(season.canEdit || season.canReorder)
                do {
                    _ = try await client.saveLibraryDownloaders([Data("TheMovieDb".utf8): false], from: season, isCurrent: { true })
                    XCTFail("The inherited Season row must not be created by artwork enablement.")
                } catch AdministrationConfigurationError.unsupported {}
            } else {
                let defaults = try await client.libraryDownloaders(for: library, kind: .artwork, isCurrent: { true })
                XCTAssertEqual(defaults.availableScopes, [.series, .season])
                do {
                    _ = try await client.libraryDownloaders(for: library, kind: .artwork, scope: .episode, isCurrent: { true })
                    XCTFail("An Episode row without an artwork offer cannot use metadata or Season offers.")
                } catch AdministrationConfigurationError.unsupported {}
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testSeriesArtworkUsesOnlyExactSeriesOffersAndPreservesSiblingConfiguration() async throws {
        let tmdb = "TheMovieDb"
        let tvdb = "TheTVDB"
        let fanart = "FanArt"
        let omdb = "The Open Movie Database"
        let retired = "Retired Artwork Provider"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let first = emby ? tvdb : tmdb
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let posted = calls.contains("POST \(write)")
                let latest = calls.filter { $0 == "GET \(inventory)" }.count > 2
                let paths = [["Path": "/srv/series", "NetworkPath": latest ? "/fresh" : "/previous"]]
                let season: [String: Any] = ["Type": "Season", "ImageFetchers": ["Separate Season Images"],
                    "ImageFetcherOrder": ["Season Priority"], "ImageOptions": [["Type": "Primary", "Limit": latest ? 9 : 3]]]
                let episode: [String: Any] = ["Type": "Episode", "ImageFetchers": ["Separate Episode Images", tmdb],
                    "ImageFetcherOrder": ["Episode Priority"], "MetadataFetchers": ["Separate Episode Metadata"]]
                let order: [Any] = posted && emby ? ["", fanart, NSNull(), retired, tvdb, tmdb, omdb] : ["", first, NSNull(), retired]
                let series: [String: Any] = ["Type": "Series", "ImageFetchers": posted && !emby ? [retired] : [retired, first],
                    "ImageFetcherOrder": order, "ImageOptions": [["Type": "Primary", "Limit": latest ? 8 : 4]],
                    "MetadataFetchers": latest ? [tmdb, "Fresh Metadata"] : [tmdb],
                    "MetadataFetcherOrder": latest ? ["", NSNull(), "Fresh Metadata"] : [tmdb, NSNull()]]
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": [season, series, episode],
                    "Future": ["Any": [NSNull(), true]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, [
                        URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                        URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: "tvshows"),
                    ])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    let seriesNames = emby ? [tvdb, fanart, tmdb, omdb] : [tmdb]
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Season", "ImageFetchers": [["Name": "Season Only"], ["Name": tmdb]]],
                        ["Type": "Series", "ImageFetchers": seriesNames.map { ["Name": $0, "DefaultEnabled": $0 == first] },
                            "MetadataFetchers": [["Name": "Series Metadata Only"], ["Name": omdb]]],
                        ["Type": "Episode", "ImageFetchers": [["Name": "Episode Only"], ["Name": tmdb], ["Name": omdb]]],
                    ]])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "series+exact", "Name": "TV", "CollectionType": "tvshows",
                        "Locations": ["/srv/series"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "series+exact", "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            do {
                _ = try await client.libraryDownloaders(for: library, kind: .artwork, scope: .movie, isCurrent: { true })
                XCTFail("A TV Shows library must not reach a Movie artwork row.")
            } catch AdministrationConfigurationError.unsupported {}
            let snapshot = try await client.libraryDownloaders(for: library, kind: .artwork, isCurrent: { true })
            XCTAssertEqual(snapshot.scope, .series)
            XCTAssertEqual(snapshot.availableScopes, [.series, .season, .episode])
            XCTAssertTrue(snapshot.canEdit)
            XCTAssertEqual(snapshot.canReorder, emby)
            XCTAssertEqual(snapshot.providers.map(\.name), emby ? [tvdb, fanart, tmdb, omdb] : [tmdb])
            do {
                _ = try await client.saveLibraryDownloaders([Data("Episode Only".utf8): true], from: snapshot, isCurrent: { true })
                XCTFail("An Episode-only offer must not be accepted in the Series artwork editor.")
            } catch AdministrationConfigurationError.unsupported {}

            let saved = if emby {
                try await client.saveLibraryDownloaders([:], order: [fanart, tvdb, tmdb, omdb].map { Data($0.utf8) },
                                                        from: snapshot, isCurrent: { true })
            } else {
                try await client.saveLibraryDownloaders([Data(tmdb.utf8): false], from: snapshot, isCurrent: { true })
            }
            XCTAssertTrue(saved.isEnabled(Data(retired.utf8)))
            XCTAssertEqual(saved.isEnabled(Data(first.utf8)), emby)
            XCTAssertEqual(saved.providers.map(\.name), emby ? [fanart, tvdb, tmdb, omdb] : [tmdb])
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                                   "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testSeriesArtworkWithInheritedMalformedOrMissingOffersNeverConfiguresAChild() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["inherited", "unset enabled", "wrong collection", "children only"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                _ = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    let series = scenario == "children only" ? "" : #",{"Type":"Series","ImageFetchers":[{"Name":"TheMovieDb","DefaultEnabled":true}]}"#
                    return Data("""
                        {"TypeOptions":[{"Type":"Episode","ImageFetchers":[{"Name":"Screen Grabber","DefaultEnabled":true}]}\(series)]}
                        """.utf8)
                case ("GET", inventory):
                    let type = scenario == "wrong collection" ? "music" : "tvshows"
                    let series = if scenario == "inherited" {
                        ""
                    } else if scenario == "unset enabled" {
                        #",{"Type":"Series","ImageFetcherOrder":[]}"#
                    } else {
                        #",{"Type":"Series","ImageFetchers":[],"ImageFetcherOrder":[]}"#
                    }
                    return Data("""
                        [{"ItemId":"series","Name":"TV","CollectionType":"\(type)","Locations":["/srv/tv"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/tv"}],"TypeOptions":[{"Type":"Episode","ImageFetchers":["Screen Grabber"]}\(series)]}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            do {
                let settings = try await client.libraryDownloaders(for: XCTUnwrap(rows.first), kind: .artwork, scope: .series, isCurrent: { true })
                XCTAssertEqual(scenario, "inherited")
                XCTAssertEqual(settings.scope, .series)
                XCTAssertEqual(settings.availableScopes, [.series, .episode])
                XCTAssertEqual(settings.providers.map(\.name), ["TheMovieDb"])
                XCTAssertTrue(settings.isEnabled(Data("TheMovieDb".utf8)))
                XCTAssertFalse(settings.canEdit || settings.canReorder)
                _ = try await client.saveLibraryDownloaders([Data("TheMovieDb".utf8): false], from: settings, isCurrent: { true })
                XCTFail("An inherited Series row must remain read-only.")
            } catch AdministrationConfigurationError.unsupported {}
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count, scenario == "wrong collection" ? 0 : 1)
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testMovieArtworkOrderPreservesOpaqueSlotsAndOnlyWritesPriority() async throws {
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let tvdb = "TheTVDB"
        let retired = "Retired Artwork"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let names = emby ? [tmdb, tvdb, omdb] : [tmdb, omdb]
            let priorOrder: [String?] = emby ? [] : ["", retired, tmdb, nil, retired]
            let desired = emby ? [tvdb, tmdb, omdb] : [omdb, tmdb]
            let endOrder: [String?] = emby ? [tvdb, tmdb, omdb] : ["", retired, omdb, nil, retired, tmdb]
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                let latest = reads > 2
                let paths = [["Path": "/srv/movie", "NetworkPath": latest ? "/fresh" : "/original"]]
                let sibling: [String: Any] = ["Type": "Trailer", "ImageFetchers": ["Trailer Images"],
                    "ImageFetcherOrder": ["Trailer Order"], "Future": [NSNull(), true]]
                let rawOrder: [Any] = (posted ? endOrder : priorOrder).map { $0.map { $0 as Any } ?? NSNull() }
                let movie: [String: Any] = ["Type": "Movie", "ImageFetcherOrder": rawOrder,
                    "ImageFetchers": latest ? [retired, tmdb, "Fresh Artwork"] : [retired, tmdb],
                    "MetadataFetchers": latest ? [omdb, "Fresh Metadata"] : [omdb],
                    "MetadataFetcherOrder": latest ? [omdb, "Fresh Metadata", NSNull()] : [omdb, NSNull()],
                    "ImageOptions": [["Type": "Primary", "Limit": latest ? 8 : 2, "Future": [NSNull(), false]]]]
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": [sibling, movie],
                    "AutomaticRefreshIntervalDays": 17, "Future": ["Keep": [4, 2]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Trailer", "ImageFetchers": [["Name": "Trailer Images"]]],
                        ["Type": "Movie", "ImageFetchers": names.map { ["Name": $0] },
                            "MetadataFetchers": [["Name": "Metadata Only"]]],
                    ]])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "movie+exact", "Name": "Films", "CollectionType": "movies",
                        "Locations": ["/srv/movie"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "movie+exact", "LibraryOptions": options] as NSDictionary)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let snapshot = try await client.libraryDownloaders(for: XCTUnwrap(rows.first), kind: .artwork, isCurrent: { true })
            XCTAssertTrue(snapshot.canReorder)
            XCTAssertEqual(snapshot.providers.map(\.name), names)
            let unchanged = try await client.saveLibraryDownloaders([:], order: names.map { Data($0.utf8) },
                                                                    from: snapshot, isCurrent: { true })
            XCTAssertEqual(unchanged.providers.map(\.name), names)
            let confirmed = try await client.saveLibraryDownloaders([:], order: desired.map { Data($0.utf8) },
                                                                    from: snapshot, isCurrent: { true })
            XCTAssertEqual(confirmed.providers.map(\.name), desired)
            XCTAssertFalse(confirmed.isEnabled(Data(desired[0].utf8)))
            XCTAssertTrue(confirmed.isEnabled(Data("Fresh Artwork".utf8)))
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                                   "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testMovieArtworkOrderDistinguishesExplicitEmptyAndAmbiguousRows() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let cases: [(String, String, Bool, [String])] = [
            ("inherited", "[]", false, ["First", "Second", "Third"]),
            ("absent", #"[{"Type":"Movie","ImageFetchers":[]}]"#, false, ["First", "Second", "Third"]),
            ("null", #"[{"Type":"Movie","ImageFetchers":[],"ImageFetcherOrder":null}]"#, false, ["First", "Second", "Third"]),
            ("malformed", #"[{"Type":"Movie","ImageFetchers":[],"ImageFetcherOrder":[null,1]}]"#, false, ["First", "Second", "Third"]),
            ("explicit empty", #"[{"Type":"Movie","ImageFetchers":[],"ImageFetcherOrder":[]}]"#, true, ["First", "Second", "Third"]),
            ("partial opaque", #"[{"Type":"Movie","ImageFetchers":[],"ImageFetcherOrder":["Old","Second",null,"Old",""]}]"#, true, ["Second", "First", "Third"]),
            ("known duplicate", #"[{"Type":"Movie","ImageFetchers":[],"ImageFetcherOrder":["Second","Second","First"]}]"#, false, ["Second", "First", "Third"]),
            ("known alias", #"[{"Type":"Movie","ImageFetchers":[],"ImageFetcherOrder":["first","Second"]}]"#, false, ["Second", "First", "Third"]),
        ]
        for (scenario, stored, canReorder, names) in cases {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                _ = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    return Data(#"{"TypeOptions":[{"Type":"Movie","ImageFetchers":[{"Name":"First"},{"Name":"Second"},{"Name":"Third"}],"MetadataFetchers":[{"Name":"Metadata Only"}]}]}"#.utf8)
                case ("GET", inventory):
                    return Data("""
                        [{"ItemId":"movie","Name":"Films","CollectionType":"movies","Locations":["/srv/film"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/film"}],"TypeOptions":\(stored)}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let snapshot = try await client.libraryDownloaders(for: XCTUnwrap(rows.first), kind: .artwork, isCurrent: { true })
            XCTAssertEqual(snapshot.canEdit, scenario != "inherited", scenario)
            XCTAssertEqual(snapshot.canReorder, canReorder, scenario)
            XCTAssertEqual(snapshot.providers.map(\.name), names, scenario)
            let invalidPriority = canReorder ? ["First", "Second", "Metadata Only"] : Array(names.reversed())
            do {
                _ = try await client.saveLibraryDownloaders([:], order: invalidPriority.map { Data($0.utf8) },
                                                            from: snapshot, isCurrent: { true })
                XCTFail("An unavailable or unapproved artwork order should refuse Save: \(scenario)")
            } catch AdministrationConfigurationError.unsupported {}
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
            XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count, 1, scenario)
        }
    }

    func testMovieArtworkOrderRejectsStaleOffersRawPriorityAndRevokedAccess() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["catalog", "order", "role", "scope"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role" && catalogs > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let second = scenario == "catalog" && catalogs > 1 ? "Different Artwork" : "Second"
                    return Data("""
                        {"TypeOptions":[{"Type":"Movie","ImageFetchers":[{"Name":"First"},{"Name":"\(second)"}],
                        "MetadataFetchers":[{"Name":"Second"}]}]}
                        """.utf8)
                case ("GET", inventory):
                    let anchor = scenario == "order" && reads > 2 ? "New opaque slot" : "Old opaque slot"
                    return Data("""
                        [{"ItemId":"movie","Name":"Films","CollectionType":"movies","Locations":["/srv/film"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/film"}],"TypeOptions":[{"Type":"Movie",
                        "ImageFetchers":[],"ImageFetcherOrder":["First","\(anchor)","Second"]}]}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let settings = try await client.libraryDownloaders(for: XCTUnwrap(rows.first), kind: .artwork, isCurrent: { true })
            do {
                _ = try await client.saveLibraryDownloaders([:], order: [Data("Second".utf8), Data("First".utf8)],
                                                            from: settings, isCurrent: { scenario != "scope" })
                XCTFail("A stale or unauthorized artwork order should be rejected.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["order", "catalog"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "scope")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testMovieArtworkDownloadersUseExactImageOffersAndPreserveFreshMetadataAndImageSettings() async throws {
        let tmdb = "TheMovieDb"
        let retired = "Retired Artwork Provider"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let artwork = emby ? "FanArt" : "Screen Grabber"
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                let latest = reads > 2
                let paths = [["Path": "/srv/movie", "NetworkPath": latest ? "/fresh" : "/previous"]]
                let movie: [String: Any] = ["Type": "Movie", "ImageFetchers": posted ? [retired] : [retired, tmdb],
                    "ImageFetcherOrder": [NSNull(), artwork, latest ? "Fresh opaque art order" : "Legacy opaque art order", tmdb],
                    "ImageOptions": [["Type": "Primary", "Limit": latest ? 7 : 4, "Future": [true, NSNull()]]],
                    "MetadataFetchers": latest ? [tmdb, "Separate metadata source"] : [tmdb],
                    "MetadataFetcherOrder": ["", tmdb, NSNull(), latest ? "Fresh metadata order" : "Old metadata order"]]
                let sibling: [String: Any] = ["Type": "Trailer", "ImageFetchers": ["Separate Trailer source"],
                    "ImageFetcherOrder": ["Trailer priority"], "Future": ["more": [true, NSNull()]]]
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": [sibling, movie], "Legacy": ["preserve": [NSNull(), false]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, [
                        URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                        URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: "movies"),
                    ])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Movie", "ImageFetchers": [["Name": tmdb, "DefaultEnabled": true], ["Name": artwork, "DefaultEnabled": false]],
                         "MetadataFetchers": [["Name": "Metadata-only downloader"], ["Name": tmdb]]],
                        ["Type": "Trailer", "ImageFetchers": [["Name": "Trailer-only downloader"]]],
                    ]])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "movie+exact", "Name": "Movies", "CollectionType": "movies",
                        "Locations": ["/srv/movie"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "movie+exact", "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let snapshot = try await client.libraryDownloaders(for: XCTUnwrap(rows.first), kind: .artwork, isCurrent: { true })
            XCTAssertEqual(snapshot.scope, .movie)
            XCTAssertEqual(snapshot.providers.map(\.name), [artwork, tmdb])
            XCTAssertTrue(snapshot.canEdit)
            XCTAssertTrue(snapshot.canReorder)
            do {
                _ = try await client.saveLibraryDownloaders([:], order: [tmdb, "Metadata-only downloader"].map { Data($0.utf8) },
                                                            from: snapshot, isCurrent: { true })
                XCTFail("A metadata-only provider should not be accepted in an artwork order.")
            } catch AdministrationConfigurationError.unsupported {}
            let saved = try await client.saveLibraryDownloaders([Data(tmdb.utf8): false], from: snapshot, isCurrent: { true })
            XCTAssertFalse(saved.isEnabled(Data(tmdb.utf8)))
            XCTAssertTrue(saved.isEnabled(Data(retired.utf8)))
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                                   "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testMovieArtworkDownloadersDistinguishInheritedEmptyMalformedAndSeparateMetadataOffers() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let tmdb = Data("TheMovieDb".utf8)
        let cases: [(String, String, String)] = [
            ("movies", #"[{"Type":"Trailer","ImageFetchers":["Trailer artwork"]}]"#, "inherited"),
            ("movies", #"[{"Type":"Movie","ImageFetchers":[]}]"#, "explicit empty"),
            ("movies", #"[{"Type":"Movie","ImageFetchers":[1]}]"#, "malformed"),
            ("movies", #"[{"Type":"Movie","ImageFetchers":null}]"#, "malformed"),
            ("movies", #"[{"Type":"Movie","MetadataFetchers":["TheMovieDb"]}]"#, "malformed"),
            ("movies", #"[{"Type":"Movie","ImageFetchers":[]},{"Type":"movie","ImageFetchers":[]}]"#, "ambiguous"),
            ("tvshows", #"[{"Type":"Movie","ImageFetchers":[]}]"#, "wrong collection"),
        ]
        for (collection, stored, scenario) in cases {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(catalog)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    let image = reads > 1 ? "Another Artwork Downloader" : "TheMovieDb"
                    return Data("""
                        {"TypeOptions":[{"Type":"Movie","ImageFetchers":[{"Name":"\(image)","DefaultEnabled":true}],
                        "MetadataFetchers":[{"Name":"TheMovieDb"}]}]}
                        """.utf8)
                case ("GET", inventory):
                    return Data("""
                        [{"ItemId":"exact","Name":"Films","CollectionType":"\(collection)","Locations":["/srv/film"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/film"}],"TypeOptions":\(stored)}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            do {
                let settings = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), kind: .artwork, scope: .movie, isCurrent: { true })
                let inherits = scenario == "inherited"
                XCTAssertFalse(settings.canReorder)
                XCTAssertEqual(settings.canEdit, !inherits)
                XCTAssertEqual(settings.isEnabled(tmdb), inherits)
                _ = try await client.saveLibraryDownloaders([tmdb: !inherits], from: settings, isCurrent: { true })
                XCTFail("An inherited row or a provider absent from the fresh artwork catalog should refuse Save.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["ambiguous", "explicit empty"].contains(scenario))
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["inherited", "malformed", "wrong collection"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count,
                           scenario == "explicit empty" ? 2 : (scenario == "ambiguous" || scenario == "wrong collection" ? 0 : 1))
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testChildMetadataDownloadersUseExactPerTypeDefaultsAndOneChoiceLimits() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let tmdb = Data("TheMovieDb".utf8)
        let omdb = Data("The Open Movie Database".utf8)
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventoryRoute = inventory + (emby ? "/Query" : "")
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                _ = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    var season = [["Name": "TheMovieDb", "DefaultEnabled": !emby] as [String: Any]]
                    if emby { season.append(["Name": "TheTVDB", "DefaultEnabled": true]) }
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Series", "MetadataFetchers": [["Name": "TheMovieDb", "DefaultEnabled": true]]],
                        ["Type": "Season", "MetadataFetchers": season],
                        ["Type": "Episode", "MetadataFetchers": [["Name": "TheMovieDb", "DefaultEnabled": !emby],
                            ["Name": "The Open Movie Database", "DefaultEnabled": true]]],
                        ["Type": "Movie", "MetadataFetchers": [["Name": "Movie Only"]]],
                    ]])
                case ("GET", inventoryRoute):
                    let rows = try JSONSerialization.jsonObject(with: Data("""
                        [{"ItemId":"tv","Name":"TV","CollectionType":"tvshows","Locations":["/tv"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/tv"}],"TypeOptions":[
                        {"Type":"Season","MetadataFetchers":["TheMovieDb"],"MetadataFetcherOrder":[]}]}}]
                        """.utf8))
                    return emby ? try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": 1])
                        : try JSONSerialization.data(withJSONObject: rows)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            let season = try await client.libraryDownloaders(for: library, scope: .season, isCurrent: { true })
            XCTAssertEqual(season.scope, .season)
            XCTAssertEqual(season.availableScopes, [.series, .season, .episode])
            XCTAssertEqual(season.providers.first?.id, tmdb)
            XCTAssertTrue(season.canEdit && season.isEnabled(tmdb))
            XCTAssertEqual(season.canReorder, emby)
            do {
                _ = try await client.saveLibraryDownloaders([omdb: true], from: season, isCurrent: { true })
                XCTFail("An Episode-only name should be refused for Season.")
            } catch AdministrationConfigurationError.unsupported {}
            let episode = try await client.libraryDownloaders(for: library, scope: .episode, isCurrent: { true })
            XCTAssertEqual(episode.scope, .episode)
            XCTAssertEqual(episode.providers.map(\.id), [tmdb, omdb])
            XCTAssertEqual(episode.isEnabled(tmdb), !emby)
            XCTAssertTrue(episode.isEnabled(omdb))
            XCTAssertFalse(episode.canEdit || episode.canReorder)
            do {
                _ = try await client.saveLibraryDownloaders([omdb: false], from: episode, isCurrent: { true })
                XCTFail("The inherited Episode row should remain read-only.")
            } catch AdministrationConfigurationError.unsupported {}
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count, 2)
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testChildMetadataDownloadersRequireExactCatalogAndStoredRowBeforeSaving() async throws {
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["retired Season offer", "ambiguous Season row", "Episode only"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    var offers = [["Type": "Episode", "MetadataFetchers": [["Name": "TheMovieDb", "DefaultEnabled": true]]]]
                    if scenario != "Episode only" {
                        offers.append(["Type": "Series", "MetadataFetchers": [["Name": "TheMovieDb", "DefaultEnabled": true]]])
                        if catalogs == 1 {
                            offers.append(["Type": "Season", "MetadataFetchers": [["Name": "TheMovieDb", "DefaultEnabled": true]]])
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": offers])
                case ("GET", "/media/Library/VirtualFolders"):
                    let stored = scenario == "ambiguous Season row"
                        ? #"[{"Type":"Season","MetadataFetchers":[]},{"Type":"season","MetadataFetchers":[]}]"#
                        : #"[{"Type":"Season","MetadataFetchers":["TheMovieDb"],"MetadataFetcherOrder":[]}]"#
                    return Data("""
                        [{"ItemId":"tv","Name":"TV","CollectionType":"tvshows","Locations":["/tv"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/tv"}],"TypeOptions":\(stored)}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            do {
                let settings = try await client.libraryDownloaders(for: library,
                    scope: scenario == "Episode only" ? nil : .season, isCurrent: { true })
                if scenario == "Episode only" {
                    XCTAssertEqual(settings.availableScopes, [.episode])
                    XCTAssertEqual(settings.scope, .episode)
                    XCTAssertFalse(settings.canEdit)
                    continue
                }
                _ = try await client.saveLibraryDownloaders([Data("TheMovieDb".utf8): false], from: settings,
                                                                    isCurrent: { true })
                XCTFail("A retired Season catalog or ambiguous stored identity should refuse a write.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertNotEqual(scenario, "Episode only")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testSeriesMetadataDownloadersUseTheirOwnCatalogAndPreserveSiblingRows() async throws {
        let first = "TheMovieDb"
        let second = "TheTVDB"
        let retired = "Retired Series Provider"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                let season: [String: Any] = ["Type": "Season", "MetadataFetchers": ["Season Provider"],
                    "MetadataFetcherOrder": ["Season Provider"], "ImageOptions": [["Future": [NSNull(), 3]]]]
                let episode: [String: Any] = ["Type": "Episode", "MetadataFetchers": [first],
                    "MetadataFetcherOrder": ["Episode Provider"], "ImageFetcherOrder": ["Episode Artwork"]]
                let series: [String: Any] = ["Type": "Series", "MetadataFetchers": [retired, first],
                    "MetadataFetcherOrder": posted ? ["", second, NSNull(), retired, first] : ["", first, NSNull(), retired],
                    "ImageFetcherOrder": reads > 2 ? ["Fresh Series Artwork"] : ["Original Series Artwork"]]
                let options: [String: Any] = ["PathInfos": [["Path": "/srv/tv"]], "TypeOptions": [season, series, episode],
                    "Future": ["Value": [true, NSNull()]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, [
                        URLQueryItem(name: emby ? "IsNewLibrary" : "isNewLibrary", value: "false"),
                        URLQueryItem(name: emby ? "LibraryContentType" : "libraryContentType", value: "tvshows"),
                    ])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Season", "MetadataFetchers": [["Name": "Season Provider"]]],
                        ["Type": "Series", "MetadataFetchers": [["Name": second, "DefaultEnabled": emby],
                            ["Name": first, "DefaultEnabled": true]]],
                        ["Type": "Episode", "MetadataFetchers": [["Name": "Episode Provider"]]],
                    ]])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "series+exact", "Name": "TV", "CollectionType": "tvshows",
                        "Locations": ["/srv/tv"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "series+exact", "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let initial = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), isCurrent: { true })
            XCTAssertEqual(initial.providers.map(\.name), [first, second])
            XCTAssertTrue(initial.isEnabled(Data(first.utf8)))
            XCTAssertFalse(initial.isEnabled(Data(second.utf8)))
            let confirmed = try await client.saveLibraryDownloaders([:], order: [second, first].map { Data($0.utf8) },
                                                                            from: initial, isCurrent: { true })
            XCTAssertEqual(confirmed.providers.map(\.name), [second, first])
            XCTAssertFalse(confirmed.isEnabled(Data(second.utf8)))
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                                   "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)"])
        }
    }

    func testSeriesMetadataDownloadersRejectIneligibleCollectionsAndAmbiguousOrInheritedRows() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let cases: [(String, String, String)] = [
            ("tvshows", #"[{"Type":"Season","MetadataFetchers":["Season Provider"]}]"#, "inherited"),
            ("tvshows", #"[{"Type":"series","MetadataFetchers":[]}]"#, "changed"),
            ("tvshows", #"[{"Type":"Series","MetadataFetchers":[]},{"Type":"series","MetadataFetchers":[]}]"#, "changed"),
            ("tvshows", #"[{"Type":"Series","MetadataFetchers":1}]"#, "unsupported"),
            ("music", #"[{"Type":"Series","MetadataFetchers":[]}]"#, "unsupported"),
            ("mixed", #"[{"Type":"Series","MetadataFetchers":[]}]"#, "unsupported"),
        ]
        for (collection, rows, expected) in cases {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                _ = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", catalog):
                    return Data(#"{"TypeOptions":[{"Type":"Series","MetadataFetchers":[{"Name":"Series Provider","DefaultEnabled":true}]}]}"#.utf8)
                case ("GET", inventory):
                    return Data("""
                        [{"ItemId":"series","Name":"TV","CollectionType":"\(collection)","Locations":["/srv/tv"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/tv"}],"TypeOptions":\(rows)}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventoryRows = try await client.managedLibraries()
            do {
                let snapshot = try await client.libraryDownloaders(for: XCTUnwrap(inventoryRows.first), isCurrent: { true })
                XCTAssertEqual(expected, "inherited")
                XCTAssertFalse(snapshot.canEdit || snapshot.canReorder)
                XCTAssertTrue(snapshot.isEnabled(Data("Series Provider".utf8)))
                _ = try await client.saveLibraryDownloaders([Data("Series Provider".utf8): false], from: snapshot,
                                                                    isCurrent: { true })
                XCTFail("An inherited Series row must remain read-only.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(expected, "changed")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["inherited", "unsupported"].contains(expected))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
            XCTAssertEqual(calls.contains("GET \(catalog)"), collection == "tvshows" && expected != "changed")
        }
    }

    func testSeriesMetadataDownloadersRejectReplacedLibrariesAndRetiredProfilesWithoutWriting() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        for scenario in ["row removed", "collection changed", "catalog changed", "role revoked", "profile retired"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role revoked" && catalogs > 0 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let provider = scenario == "catalog changed" && catalogs > 1 ? "Replacement" : "Series Provider"
                    return Data("""
                        {"TypeOptions":[{"Type":"Series","MetadataFetchers":[{"Name":"\(provider)","DefaultEnabled":true}]}]}
                        """.utf8)
                case ("GET", inventory):
                    let collection = scenario == "collection changed" && reads > 2 ? "movies" : "tvshows"
                    let type = scenario == "row removed" && reads > 2 ? "Season" : "Series"
                    return Data("""
                        [{"ItemId":"series","Name":"TV","CollectionType":"\(collection)","Locations":["/srv/tv"],
                        "LibraryOptions":{"PathInfos":[{"Path":"/srv/tv"}],"TypeOptions":[{"Type":"\(type)",
                        "MetadataFetchers":["Series Provider"],"MetadataFetcherOrder":[]}]}}]
                        """.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let snapshot = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), isCurrent: { true })
            do {
                _ = try await client.saveLibraryDownloaders([Data("Series Provider".utf8): false], from: snapshot,
                                                                    isCurrent: { scenario != "profile retired" })
                XCTFail("A stale or retired Series edit should be refused.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["row removed", "catalog changed"].contains(scenario))
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertEqual(scenario, "collection changed")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile retired")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testMovieMetadataOrderPreservesOpaqueSlotsEnabledNamesAndFreshArtworkOptions() async throws {
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let tvdb = "TheTVDB"
        let retired = "Retired Movie Provider"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let names = emby ? [tmdb, tvdb, omdb] : [tmdb, omdb]
            let initialRawOrder: [String?] = emby ? [] : ["", retired, tmdb, nil, retired]
            let finalRawOrder: [String?] = emby ? [tvdb, tmdb, omdb] : ["", retired, omdb, nil, retired, tmdb]
            let finalNames = emby ? [tvdb, tmdb, omdb] : [omdb, tmdb]
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                let paths: [[String: Any]] = reads > 2
                    ? [["Path": "/srv/films", "NetworkPath": "/fresh"], ["Path": "/srv/extra", "Unknown": ["values": [2, 1]]]]
                    : [["Path": "/srv/films", "NetworkPath": "/original"]]
                let sibling: [String: Any] = ["Type": "Trailer", "MetadataFetcherOrder": ["Trailer Provider"], "Unknown": ["child": [NSNull(), 4]]]
                let rawOrder: [Any] = (posted ? finalRawOrder : initialRawOrder).map { $0.map { $0 as Any } ?? NSNull() }
                let enabled = reads > 2 ? [retired, tmdb, "New server-side enabled value"] : [retired, tmdb]
                let movie: [String: Any] = ["Type": "Movie", "MetadataFetchers": enabled, "MetadataFetcherOrder": rawOrder,
                                            "ImageFetcherOrder": reads > 2 ? ["Fresh image provider"] : ["Original image provider"],
                                            "ImageOptions": [["Type": "Primary", "Limit": 4, "Future": ["value": true]]]]
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": [sibling, movie], "AutomaticRefreshIntervalDays": 17,
                                              "Future": ["values": [NSNull(), true, "retained"]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    return try JSONSerialization.data(withJSONObject: [
                        "TypeOptions": [["Type": "Movie", "MetadataFetchers": names.map { ["Name": $0, "DefaultEnabled": true] }]],
                    ])
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": paths.compactMap { $0["Path"] as? String }, "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    XCTAssertNil(request.url?.query)
                    let data = try XCTUnwrap(request.httpBody)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "library+exact", "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let original = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), isCurrent: { true })
            XCTAssertEqual(original.providers.map(\.name), names)
            XCTAssertTrue(original.canReorder)
            XCTAssertFalse(original.isEnabled(Data(finalNames[0].utf8)))
            let unchanged = try await client.saveLibraryDownloaders([:], order: names.map { Data($0.utf8) }, from: original, isCurrent: { true })
            XCTAssertEqual(unchanged.providers.map(\.name), names)
            let confirmed = try await client.saveLibraryDownloaders([:], order: finalNames.map { Data($0.utf8) }, from: original, isCurrent: { true })
            XCTAssertEqual(confirmed.providers.map(\.name), finalNames)
            XCTAssertFalse(confirmed.isEnabled(Data(finalNames[0].utf8)))
            XCTAssertTrue(confirmed.isEnabled(Data("New server-side enabled value".utf8)))
            XCTAssertEqual(confirmed.library.locations, ["/srv/films", "/srv/extra"])
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, [
                "GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            ])
        }
    }

    func testMovieMetadataOrderRejectsAmbiguousInvalidAndUnapprovedRawOrders() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let cases: [(description: String, options: String, canReorder: Bool, order: [String])] = [
            ("inherited", #"{"TypeOptions":[]}"#, false, ["First", "Second", "Third"]),
            ("missing order", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[]}]}"#, false, ["First", "Second", "Third"]),
            ("null order", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[],"MetadataFetcherOrder":null}]}"#, false, ["First", "Second", "Third"]),
            ("malformed order", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[],"MetadataFetcherOrder":[null,1]}]}"#, false, ["First", "Second", "Third"]),
            ("known duplicates", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[],"MetadataFetcherOrder":["Second","Second","First"]}]}"#, false, ["Second", "First", "Third"]),
            ("known case alias", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[],"MetadataFetcherOrder":["first","Second"]}]}"#, false, ["Second", "First", "Third"]),
            ("foreign duplicates", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[],"MetadataFetcherOrder":["Old","Second","Old",null,""]}]}"#, true, ["Second", "First", "Third"]),
            ("explicit empty", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[],"MetadataFetcherOrder":[]}]}"#, true, ["First", "Second", "Third"]),
        ]
        for item in cases {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET", item.description)
                switch request.url?.path {
                case "/media/Users/Me": return Self.adminPolicy
                case catalog:
                    return Data(#"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"First"},{"Name":"Second"},{"Name":"Third"}]}]}"#.utf8)
                case inventory:
                    var options = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(item.options.utf8)) as? [String: Any])
                    options["PathInfos"] = [["Path": "/srv/films"]]
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Library", "CollectionType": "movies",
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let settings = try await client.libraryDownloaders(for: XCTUnwrap(list.first), isCurrent: { true })
            XCTAssertEqual(settings.canReorder, item.canReorder, item.description)
            XCTAssertEqual(settings.canEdit, item.description != "inherited", item.description)
            XCTAssertEqual(settings.providers.map(\.name), item.order, item.description)
            let attempts = item.canReorder ? [["First","Second"],["First","First","Third"],["First","Second","Foreign"]] :
                                             [Array(item.order.reversed())]
            for order in attempts {
                do {
                    _ = try await client.saveLibraryDownloaders([:], order: order.map { Data($0.utf8) }, from: settings, isCurrent: { true })
                    XCTFail("Invalid order must be rejected before the server receives a mutation: \(item.description).")
                } catch AdministrationConfigurationError.unsupported {}
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "GET \(catalog)" }.count, 1, item.description)
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, item.description)
        }
    }

    func testMovieMetadataOrderRejectsStaleScopeAndReconcilesWithoutReplay() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        for scenario in ["stale opaque slot", "stale catalog", "role revoked", "profile retired", "already desired", "unconfirmed"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role revoked" && catalogs > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let second = scenario == "stale catalog" && catalogs > 1 ? "Replacement" : "Second"
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Movie", "MetadataFetchers": [["Name": "First"], ["Name": second]]],
                    ]])
                case ("GET", inventory):
                    let prior: [Any] = [NSNull(), "First", "Old", "Second"]
                    let desired: [Any] = [NSNull(), "Second", "Old", "First"]
                    let order: [Any] = if scenario == "already desired" && reads > 2 { desired }
                        else if scenario == "stale opaque slot" && reads > 2 { [NSNull(), "First", "New opaque slot", "Second"] }
                        else { prior }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies", "Locations": ["/srv/films"],
                        "LibraryOptions": ["PathInfos": [["Path": "/srv/films"]], "TypeOptions": [
                            ["Type": "Movie", "MetadataFetchers": [], "MetadataFetcherOrder": order],
                        ]]]
                    return try JSONSerialization.data(withJSONObject: [row])
                case ("POST", write):
                    XCTAssertEqual(scenario, "unconfirmed")
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let original = try await client.libraryDownloaders(for: XCTUnwrap(list.first), isCurrent: { true })
            do {
                let confirmed = try await client.saveLibraryDownloaders([:], order: [Data("Second".utf8), Data("First".utf8)],
                                                                          from: original, isCurrent: { scenario != "profile retired" })
                XCTAssertEqual(scenario, "already desired")
                XCTAssertEqual(confirmed.providers.map(\.name), ["Second", "First"])
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["stale opaque slot", "stale catalog"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile retired")
            } catch AdministrationLibraryError.libraryDownloadersUnconfirmed {
                XCTAssertEqual(scenario, "unconfirmed")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(write)" }.count, scenario == "unconfirmed" ? 1 : 0, scenario)
            if scenario == "unconfirmed" { XCTAssertEqual(calls.filter { $0 == "GET \(inventory)" }.count, 4) }
        }
    }

    func testMovieMetadataFetchersUseExactProviderDefaultsAndPreserveFreshRawOptions() async throws {
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let retired = "Retired Movie Provider"
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let writes = calls.filter { $0 == "POST \(write)" }.count
                let paths: [[String: Any]] = reads > 2
                    ? [["Path": "/srv/films", "NetworkPath": "/fresh"], ["Path": "/srv/extra", "Unknown": ["values": [2, 1]]]]
                    : [["Path": "/srv/films", "NetworkPath": "/original"]]
                let sibling: [String: Any] = ["Type": "Trailer", "MetadataFetchers": ["Trailer Provider"],
                                              "MetadataFetcherOrder": ["Trailer Provider"], "Unknown": ["child": [NSNull(), 4]]]
                var rows: [[String: Any]] = [sibling]
                if emby {
                    let enabled = writes == 0 ? [retired] : writes == 1 ? [retired, tmdb] : [retired, tmdb, omdb]
                    rows.insert(["Type": "Movie", "MetadataFetchers": enabled, "MetadataFetcherOrder": [retired, omdb, tmdb],
                                 "ImageFetcherOrder": ["Working image provider"],
                                 "ImageOptions": [["Type": "Primary", "Limit": reads > 2 ? 4 : 2,
                                                   "Unknown": ["item": "keep"]]]], at: 0)
                } else {
                    let enabled = writes == 0 ? [tmdb, omdb] : writes == 1 ? [omdb] : []
                    rows.append(["Type": "Movie", "MetadataFetchers": enabled, "MetadataFetcherOrder": [tmdb, omdb],
                                 "ImageFetchers": ["Configured image provider"], "ImageFetcherOrder": ["Image priority"],
                                 "ImageOptions": [["Type": "Primary", "Limit": reads > 2 ? 4 : 2]]])
                }
                let options: [String: Any] = ["PathInfos": paths, "TypeOptions": rows, "AutomaticRefreshIntervalDays": 17,
                                              "Future": ["values": [NSNull(), true, "retained"]]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", catalog):
                    let expected = emby ? ["LibraryContentType": "movies", "IsNewLibrary": "false"] :
                                          ["libraryContentType": "movies", "isNewLibrary": "false"]
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                    XCTAssertEqual(query.count, 2)
                    XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), expected)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    var providers: [[String: Any]] = [["Name": tmdb, "DefaultEnabled": true]]
                    if emby { providers.append(["Name": "TheTVDB", "DefaultEnabled": true]) }
                    providers.append(["Name": omdb, "DefaultEnabled": !emby])
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [["Type": "Movie", "MetadataFetchers": providers]]])
                case ("GET", inventory):
                    let movie: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                               "Locations": paths.compactMap { $0["Path"] as? String }, "LibraryOptions": options]
                    let peer: [String: Any] = ["ItemId": "peer", "Name": "Films Archive", "CollectionType": "movies",
                                              "Locations": [], "LibraryOptions": ["PathInfos": [[String: Any]]()]]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [movie, peer], "TotalRecordCount": 2] as Any : [movie, peer])
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    XCTAssertNil(request.url?.query)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "library+exact", "LibraryOptions": options] as NSDictionary)
                    if writes == 1 { throw URLError(.timedOut) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let initial = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), isCurrent: { true })
            XCTAssertTrue(initial.canEdit)
            XCTAssertEqual(initial.providers.map(\.name), emby ? [omdb, tmdb, "TheTVDB"] : [tmdb, omdb])
            XCTAssertEqual(initial.isEnabled(Data(tmdb.utf8)), !emby)
            XCTAssertEqual(initial.isEnabled(Data(omdb.utf8)), !emby)
            XCTAssertFalse(initial.providers.contains { $0.name == retired })
            let first = try await client.saveLibraryDownloaders([Data(tmdb.utf8): emby], from: initial, isCurrent: { true })
            XCTAssertEqual(first.library.locations, ["/srv/films", "/srv/extra"])
            XCTAssertEqual(first.isEnabled(Data(tmdb.utf8)), emby)
            let second = try await client.saveLibraryDownloaders([Data(omdb.utf8): emby], from: first, isCurrent: { true })
            XCTAssertEqual(second.isEnabled(Data(omdb.utf8)), emby)
            XCTAssertFalse(second.isEnabled(Data("TheTVDB".utf8)))
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, [
                "GET \(inventory)", "GET \(inventory)", "GET \(catalog)",
                "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
                "GET \(catalog)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            ])
        }
    }

    func testMovieMetadataFetchersDistinguishExplicitEmptyMalformedAndUnrelatedCollections() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let cases = [
            ("absent", "movies", "{}", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true}]}]}"#, true),
            ("empty", "movies", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[]}]}"#, #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true}]}]}"#, false),
            ("missing enabled list", "movies", #"{"TypeOptions":[{"Type":"Movie","ImageFetchers":["Protected"]}]}"#, #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true}]}]}"#, false),
            ("malformed", "movies", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[true]}]}"#, #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true}]}]}"#, false),
            ("duplicate row", "movies", #"{"TypeOptions":[{"Type":"Movie"},{"Type":"movie"}]}"#, #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true}]}]}"#, false),
            ("ambiguous catalog", "movies", "{}", #"{"TypeOptions":[{"Type":"Movie","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true},{"Name":"fetcher","DefaultEnabled":true}]}]}"#, false),
            ("catalog missing", "movies", "{}", #"{"TypeOptions":[{"Type":"Trailer","MetadataFetchers":[{"Name":"Fetcher","DefaultEnabled":true}]}]}"#, false),
            ("music", "music", "{}", "{}", false),
        ]
        for (scenario, collection, raw, catalogRaw, expectedEnabled) in cases {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case "/media/Users/Me": return Self.adminPolicy
                case catalog: return Data(catalogRaw.utf8)
                case inventory:
                    var options = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
                    options["PathInfos"] = [["Path": "/srv/main"]]
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Library", "CollectionType": collection,
                                              "Locations": ["/srv/main"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            do {
                let settings = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), isCurrent: { true })
                XCTAssertTrue(["absent", "empty"].contains(scenario), scenario)
                XCTAssertEqual(settings.isEnabled(Data("Fetcher".utf8)), expectedEnabled)
                XCTAssertEqual(settings.canEdit, scenario == "empty")
                do {
                    let id = Data((scenario == "absent" ? "Fetcher" : "fetcher").utf8)
                    _ = try await client.saveLibraryDownloaders([id: !expectedEnabled], from: settings, isCurrent: { true })
                    XCTFail("Inherited options and provider IDs outside the exact catalog cannot be saved.")
                } catch AdministrationConfigurationError.unsupported {}
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["missing enabled list", "malformed", "ambiguous catalog", "catalog missing", "music"].contains(scenario), scenario)
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "duplicate row")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
            if scenario == "music" { XCTAssertFalse(calls.contains("GET \(catalog)")) }
        }
    }

    func testMovieMetadataFetchersRejectStaleCatalogChangesAndUnconfirmedReadback() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let catalog = "/media/Libraries/AvailableOptions"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        for scenario in ["retired provider", "changed enabled list", "removed movie row", "role revoked", "profile retired", "already desired", "lost readback", "old readback"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let catalogs = calls.filter { $0 == "GET \(catalog)" }.count
                let posted = calls.contains("POST \(write)")
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "role revoked" && catalogs > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", catalog):
                    let name = scenario == "retired provider" && catalogs > 1 ? "Replacement" : "Fetcher"
                    return try JSONSerialization.data(withJSONObject: ["TypeOptions": [
                        ["Type": "Movie", "MetadataFetchers": [["Name": name, "DefaultEnabled": true]]],
                    ]])
                case ("GET", inventory):
                    if scenario == "lost readback" && posted { throw MediaServerError.http(503) }
                    let enabled: [String] = if scenario == "already desired" && reads > 2 { [] }
                        else if scenario == "changed enabled list" && reads > 2 { ["Fetcher", "Unknown concurrent"] }
                        else { ["Fetcher"] }
                    let movie: [[String: Any]] = scenario == "removed movie row" && reads > 2
                        ? [] : [["Type": "Movie", "MetadataFetchers": enabled]]
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies", "Locations": ["/srv/films"],
                        "LibraryOptions": ["PathInfos": [["Path": "/srv/films"]], "TypeOptions": movie]]
                    return try JSONSerialization.data(withJSONObject: [row])
                case ("POST", write):
                    XCTAssertTrue(["lost readback", "old readback"].contains(scenario), scenario)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let original = try await client.libraryDownloaders(for: XCTUnwrap(libraries.first), isCurrent: { true })
            do {
                let latest = try await client.saveLibraryDownloaders([Data("Fetcher".utf8): false], from: original,
                                                                       isCurrent: { scenario != "profile retired" })
                XCTAssertEqual(scenario, "already desired")
                XCTAssertFalse(latest.isEnabled(Data("Fetcher".utf8)))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["retired provider", "changed enabled list", "removed movie row"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile retired")
            } catch AdministrationLibraryError.libraryDownloadersUnconfirmed {
                XCTAssertTrue(["lost readback", "old readback"].contains(scenario), scenario)
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(write)" }.count, ["lost readback", "old readback"].contains(scenario) ? 1 : 0, scenario)
        }
    }

    func testEmbyLibraryThumbnailsKeepTheLegacyIntervalUntilAnExactExplicitSave() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            let reads = calls.filter { $0 == "GET \(inventory)" }.count
            let writes = calls.filter { $0 == "POST \(write)" }.count
            let paths: [[String: Any]] = reads > 2
                ? [["Path": "/srv/films", "NetworkPath": "/fresh"], ["Path": "/srv/new", "Unknown": ["values": [2, 3]]]]
                : [["Path": "/srv/films", "NetworkPath": "/initial"]]
            let interval = writes >= 3 ? -1 : writes == 2 ? 10 : 17
            let options: [String: Any] = [
                "PathInfos": paths, "EnableRealtimeMonitor": false, "AutomaticRefreshIntervalDays": 19,
                "PreferredMetadataLanguage": reads > 2 ? "fr" : "en", "EnableChapterImageExtraction": reads > 2,
                "ExtractChapterImagesDuringLibraryScan": false, "ThumbnailImagesIntervalSeconds": interval,
                "SaveLocalThumbnailSets": writes > 0, "FutureOption": ["values": [NSNull(), true, "keep"]],
            ]
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", inventory):
                let selected: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": paths.compactMap { $0["Path"] as? String }, "LibraryOptions": options]
                let peer: [String: Any] = ["ItemId": "music", "Name": "Music", "CollectionType": "music", "Locations": ["/srv/music"],
                                          "LibraryOptions": ["PathInfos": [["Path": "/srv/music"]], "ThumbnailImagesIntervalSeconds": 17]]
                return try JSONSerialization.data(withJSONObject: ["Items": [selected, peer], "TotalRecordCount": 2])
            case ("POST", write):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertNil(request.url?.query)
                let data = try XCTUnwrap(request.httpBody)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
                XCTAssertEqual(body, ["Id": "library+exact", "LibraryOptions": options] as NSDictionary)
                struct Posted: Decodable {
                    struct Options: Decodable {
                        let interval: Int
                        let saveWithMedia: Bool
                        enum CodingKeys: String, CodingKey {
                            case interval = "ThumbnailImagesIntervalSeconds", saveWithMedia = "SaveLocalThumbnailSets"
                        }
                    }
                    let options: Options
                    enum CodingKeys: String, CodingKey { case options = "LibraryOptions" }
                }
                let preview = try JSONDecoder().decode(Posted.self, from: data).options
                XCTAssertEqual(preview.interval, interval)
                XCTAssertTrue(preview.saveWithMedia)
                if writes == 1 { throw URLError(.timedOut) }
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.managedLibraries()
        let loaded = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
        XCTAssertEqual(loaded.previewThumbnailInterval, 17)
        XCTAssertEqual(loaded.previewThumbnailIntervals, [10, -1, 17])
        XCTAssertEqual(loaded.savePreviewThumbnailsWithMedia, false)
        let first = try await client.saveLibraryScanningSettings([.savePreviewThumbnailsWithMedia: .bool(true)], from: loaded, isCurrent: { true })
        XCTAssertEqual(first.previewThumbnailInterval, 17)
        XCTAssertEqual(first.savePreviewThumbnailsWithMedia, true)
        XCTAssertEqual(first.extractChapterImages, true)
        XCTAssertEqual(first.library.locations, ["/srv/films", "/srv/new"])
        let cadence = try await client.saveLibraryScanningSettings([.previewThumbnailInterval: .integer(10)], from: first, isCurrent: { true })
        XCTAssertEqual(cadence.previewThumbnailInterval, 10)
        XCTAssertEqual(cadence.previewThumbnailIntervals, [10, -1])
        let chapters = try await client.saveLibraryScanningSettings([.previewThumbnailInterval: .integer(-1)], from: cadence, isCurrent: { true })
        XCTAssertEqual(chapters.previewThumbnailInterval, -1)
        XCTAssertEqual(chapters.previewThumbnailIntervals, [10, -1])
        XCTAssertEqual(chapters.savePreviewThumbnailsWithMedia, true)
        XCTAssertEqual(chapters.refreshDays, 19)
        let calls = await trace.paths.filter { !$0.hasSuffix("/Users/current") }
        XCTAssertEqual(calls, [
            "GET \(inventory)", "GET \(inventory)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            "GET \(inventory)", "POST \(write)", "GET \(inventory)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
        ])
    }

    func testLibraryPreviewThumbnailControlsRespectProviderCollectionAndAdvertisedTypes() async throws {
        let cases: [(kind: ServerKind, type: String?, options: String, cadence: Int?, storage: Bool?)] = [
            (.emby, "movies", #"{"ThumbnailImagesIntervalSeconds":17,"SaveLocalThumbnailSets":true}"#, 17, true),
            (.jellyfin, "movies", #"{"ThumbnailImagesIntervalSeconds":17,"SaveLocalThumbnailSets":true}"#, nil, nil),
            (.emby, "music", #"{"ThumbnailImagesIntervalSeconds":10,"SaveLocalThumbnailSets":false}"#, nil, nil),
            (.emby, "mixed", #"{"ThumbnailImagesIntervalSeconds":10,"SaveLocalThumbnailSets":false}"#, nil, nil),
            (.emby, nil, #"{"ThumbnailImagesIntervalSeconds":-1}"#, -1, nil),
            (.emby, "tvshows", #"{"ThumbnailImagesIntervalSeconds":-3,"SaveLocalThumbnailSets":false}"#, -3, false),
            (.emby, "homevideos", #"{"ThumbnailImagesIntervalSeconds":null,"SaveLocalThumbnailSets":false}"#, nil, false),
            (.emby, "musicvideos", #"{"ThumbnailImagesIntervalSeconds":17.5,"SaveLocalThumbnailSets":1}"#, nil, nil),
            (.emby, "movies", #"{"ThumbnailImagesIntervalSeconds":true,"SaveLocalThumbnailSets":"false"}"#, nil, nil),
        ]
        for scenario in cases {
            let trace = EncodingConfigurationTrace()
            let emby = scenario.kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let client = makeClient(kind: scenario.kind) { request in
                await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case user: return Self.adminPolicy
                case inventory:
                    var options = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(scenario.options.utf8)) as? [String: Any])
                    options["PathInfos"] = [["Path": "/srv/main"]]
                    options["EnableRealtimeMonitor"] = true
                    var row: [String: Any] = ["ItemId": "exact", "Name": "Library", "Locations": ["/srv/main"], "LibraryOptions": options]
                    row["CollectionType"] = scenario.type
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let settings = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            XCTAssertEqual(settings.previewThumbnailInterval, scenario.cadence)
            XCTAssertEqual(settings.savePreviewThumbnailsWithMedia, scenario.storage)
            XCTAssertEqual(settings.monitor, true)
            if let cadence = scenario.cadence {
                XCTAssertEqual(settings.previewThumbnailIntervals, [10, -1].contains(cadence) ? [10, -1] : [10, -1, cadence])
            } else {
                XCTAssertTrue(settings.previewThumbnailIntervals.isEmpty)
            }
            do {
                let proposed = scenario.cadence == nil ? 10 : 22
                _ = try await client.saveLibraryScanningSettings([.previewThumbnailInterval: .integer(proposed)], from: settings, isCurrent: { true })
                XCTFail("Unsupported or unadvertised cadence must never be written.")
            } catch AdministrationConfigurationError.unsupported {}
            if scenario.storage == nil {
                do {
                    _ = try await client.saveLibraryScanningSettings([.savePreviewThumbnailsWithMedia: .bool(true)], from: settings, isCurrent: { true })
                    XCTFail("Unavailable thumbnail storage must never be written.")
                } catch AdministrationConfigurationError.unsupported {}
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testEmbyThumbnailStoragePreservesAbsentExplicitDefaultAndMalformedRawCadence() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        for raw in ["{}", #"{"ThumbnailImagesIntervalSeconds":-1}"#, #"{"ThumbnailImagesIntervalSeconds":null}"#,
                    #"{"ThumbnailImagesIntervalSeconds":"17"}"#, #"{"ThumbnailImagesIntervalSeconds":-3}"#] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let posted = calls.contains("POST \(write)")
                var options = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
                options["PathInfos"] = [["Path": "/srv/films", "Unknown": "preserve"]]
                options["SaveLocalThumbnailSets"] = posted
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"): return Self.adminPolicy
                case ("GET", inventory):
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: ["Items": [row], "TotalRecordCount": 1])
                case ("POST", write):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "exact", "LibraryOptions": options] as NSDictionary)
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            let saved = try await client.saveLibraryScanningSettings([.savePreviewThumbnailsWithMedia: .bool(true)], from: original, isCurrent: { true })
            XCTAssertEqual(saved.previewThumbnailInterval, original.previewThumbnailInterval, raw)
            XCTAssertEqual(saved.savePreviewThumbnailsWithMedia, true, raw)
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(write)" }.count, 1, raw)
        }
    }

    func testEmbyThumbnailCadenceRejectsStaleValuesBeforeWriting() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        for scenario in ["changed interval", "removed interval", "malformed interval", "revoked", "retired", "already desired"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case "/media/Users/current":
                    if scenario == "revoked", reads > 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case inventory:
                    var options: [String: Any] = ["ThumbnailImagesIntervalSeconds": 17, "SaveLocalThumbnailSets": false,
                                                  "PathInfos": [["Path": "/srv/films"]]]
                    if reads > 2 {
                        switch scenario {
                        case "changed interval": options["ThumbnailImagesIntervalSeconds"] = 23
                        case "removed interval": options.removeValue(forKey: "ThumbnailImagesIntervalSeconds")
                        case "malformed interval": options["ThumbnailImagesIntervalSeconds"] = "10"
                        case "already desired": options["ThumbnailImagesIntervalSeconds"] = 10
                        default: break
                        }
                    }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: ["Items": [row], "TotalRecordCount": 1])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let settings = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            do {
                let verified = try await client.saveLibraryScanningSettings([.previewThumbnailInterval: .integer(10)], from: settings,
                                                                             isCurrent: { scenario != "retired" })
                XCTAssertEqual(scenario, "already desired")
                XCTAssertEqual(verified.previewThumbnailInterval, 10)
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["changed interval", "removed interval", "malformed interval"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testJellyfinLibraryTrickplayPreservesFreshPathsChapterAndUnknownOptions() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let write = inventory + "/LibraryOptions"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            let reads = calls.filter { $0 == "GET \(inventory)" }.count
            let writes = calls.filter { $0 == "POST \(write)" }.count
            let paths: [[String: Any]] = reads > 2
                ? [["Path": "/srv/films", "NetworkPath": "/fresh"], ["Path": "/srv/new", "Unknown": ["values": [2, 3]]]]
                : [["Path": "/srv/films", "NetworkPath": "/initial"]]
            let options: [String: Any] = [
                "PathInfos": paths, "EnableRealtimeMonitor": false, "AutomaticRefreshIntervalDays": 17,
                "PreferredMetadataLanguage": reads > 2 ? "fr" : "en", "EnableChapterImageExtraction": reads > 2,
                "ExtractChapterImagesDuringLibraryScan": false, "EnableTrickplayImageExtraction": writes > 1,
                "ExtractTrickplayImagesDuringLibraryScan": writes > 1, "SaveTrickplayWithMedia": writes == 1,
                "FutureOption": ["values": [NSNull(), true, "keep"]],
            ]
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", inventory):
                let selected: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": paths.compactMap { $0["Path"] as? String }, "LibraryOptions": options]
                let peer: [String: Any] = ["ItemId": "music", "Name": "Music", "CollectionType": "music", "Locations": ["/srv/music"],
                                          "LibraryOptions": ["PathInfos": [["Path": "/srv/music"]], "SaveTrickplayWithMedia": true]]
                return try JSONSerialization.data(withJSONObject: [selected, peer])
            case ("POST", write):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertNil(request.url?.query)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                XCTAssertEqual(body, ["Id": "library+exact", "LibraryOptions": options] as NSDictionary)
                if writes == 1 { throw URLError(.timedOut) }
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.managedLibraries()
        let loaded = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
        XCTAssertEqual(loaded.extractTrickplayImages, false)
        XCTAssertEqual(loaded.extractTrickplayImagesDuringScan, false)
        XCTAssertEqual(loaded.saveTrickplayWithMedia, false)
        let first = try await client.saveLibraryScanningSettings([.saveTrickplayWithMedia: .bool(true)], from: loaded, isCurrent: { true })
        XCTAssertEqual(first.extractTrickplayImages, false)
        XCTAssertEqual(first.extractTrickplayImagesDuringScan, false)
        XCTAssertEqual(first.saveTrickplayWithMedia, true)
        XCTAssertEqual(first.extractChapterImages, true)
        XCTAssertEqual(first.library.locations, ["/srv/films", "/srv/new"])
        let final = try await client.saveLibraryScanningSettings(
            [.extractTrickplayImages: .bool(true), .extractTrickplayImagesDuringScan: .bool(true), .saveTrickplayWithMedia: .bool(false)],
            from: first, isCurrent: { true }
        )
        XCTAssertEqual(final.extractTrickplayImages, true)
        XCTAssertEqual(final.extractTrickplayImagesDuringScan, true)
        XCTAssertEqual(final.saveTrickplayWithMedia, false)
        XCTAssertEqual(final.extractChapterImages, true)
        XCTAssertEqual(final.extractChapterImagesDuringScan, false)
        XCTAssertEqual(final.refreshDays, 17)
        let calls = await trace.paths.filter { !$0.hasSuffix("/Users/Me") }
        XCTAssertEqual(calls, [
            "GET \(inventory)", "GET \(inventory)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            "GET \(inventory)", "POST \(write)", "GET \(inventory)",
        ])
    }

    func testLibraryTrickplayRejectsOtherProvidersIneligibleCollectionsAndMalformedOptions() async throws {
        let cases: [(kind: ServerKind, type: String?, options: String, expected: [Bool?])] = [
            (.jellyfin, "movies", #"{"EnableTrickplayImageExtraction":true,"ExtractTrickplayImagesDuringLibraryScan":false,"SaveTrickplayWithMedia":true}"#, [true, false, true]),
            (.emby, "movies", #"{"EnableTrickplayImageExtraction":true,"ExtractTrickplayImagesDuringLibraryScan":false,"SaveTrickplayWithMedia":true}"#, [nil, nil, nil]),
            (.jellyfin, "music", #"{"EnableTrickplayImageExtraction":true,"SaveTrickplayWithMedia":true}"#, [nil, nil, nil]),
            (.jellyfin, "mixed", #"{"EnableTrickplayImageExtraction":true,"SaveTrickplayWithMedia":true}"#, [nil, nil, nil]),
            (.jellyfin, nil, #"{"ExtractTrickplayImagesDuringLibraryScan":true}"#, [nil, true, nil]),
            (.jellyfin, "tvshows", #"{"EnableTrickplayImageExtraction":1,"ExtractTrickplayImagesDuringLibraryScan":"true","SaveTrickplayWithMedia":false}"#, [nil, nil, false]),
        ]
        for scenario in cases {
            let trace = EncodingConfigurationTrace()
            let emby = scenario.kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let client = makeClient(kind: scenario.kind) { request in
                await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case user: return Self.adminPolicy
                case inventory:
                    var options = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(scenario.options.utf8)) as? [String: Any])
                    options["PathInfos"] = [["Path": "/srv/main"]]
                    options["EnableRealtimeMonitor"] = true
                    var row: [String: Any] = ["ItemId": "exact", "Name": "Library", "Locations": ["/srv/main"], "LibraryOptions": options]
                    row["CollectionType"] = scenario.type
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let settings = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            XCTAssertEqual([settings.extractTrickplayImages, settings.extractTrickplayImagesDuringScan, settings.saveTrickplayWithMedia],
                           scenario.expected)
            XCTAssertEqual(settings.monitor, true)
            let fields: [AdministrationLibraryScanningField] = [.extractTrickplayImages, .extractTrickplayImagesDuringScan, .saveTrickplayWithMedia]
            for (field, value) in zip(fields, scenario.expected) where value == nil {
                do {
                    _ = try await client.saveLibraryScanningSettings([field: .bool(true)], from: settings, isCurrent: { true })
                    XCTFail("The \(scenario.kind) \(scenario.type ?? "mixed") library must decline unpublished field \(field).")
                } catch AdministrationConfigurationError.unsupported {}
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }
    }

    func testJellyfinLibraryTrickplayRejectsStaleRolesAndDoesNotReplayAnAlreadyAppliedValue() async throws {
        let inventory = "/media/Library/VirtualFolders"
        for scenario in ["removed", "malformed", "changed collection", "role revoked", "retired", "already desired"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case "/media/Users/Me":
                    if scenario == "role revoked", reads > 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case inventory:
                    var type = "movies"
                    var options: [String: Any] = ["EnableTrickplayImageExtraction": false, "ExtractTrickplayImagesDuringLibraryScan": false,
                                                  "SaveTrickplayWithMedia": false, "PathInfos": [["Path": "/srv/films"]]]
                    if reads > 2 {
                        switch scenario {
                        case "removed": options.removeValue(forKey: "SaveTrickplayWithMedia")
                        case "malformed": options["SaveTrickplayWithMedia"] = 1
                        case "changed collection": type = "music"
                        case "already desired": options["SaveTrickplayWithMedia"] = true
                        default: break
                        }
                    }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": type,
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let settings = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            do {
                let verified = try await client.saveLibraryScanningSettings([.saveTrickplayWithMedia: .bool(true)], from: settings,
                                                                             isCurrent: { scenario != "retired" })
                XCTAssertEqual(scenario, "already desired")
                XCTAssertEqual(verified.saveTrickplayWithMedia, true)
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["removed", "malformed"].contains(scenario), scenario)
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertEqual(scenario, "changed collection")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testEmbySubtitleLanguageSettingsUseNamedCulturesAndPreserveRawPreferences() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        let catalog = "/media/Libraries/AvailableOptions"
        let cultures = "/media/Localization/Cultures"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            let reads = calls.filter { $0 == "GET \(inventory)" }.count
            let submitted = calls.contains("POST \(write)")
            let options: [String: Any] = [
                "PathInfos": [["Path": "/srv/mixed", "NetworkPath": reads > 2 ? "/fresh" : "/old"]],
                "SubtitleDownloadLanguages": submitted ? ["opaque", "ENG", "fre"] : ["eng", "opaque", "ENG", "eng"],
                "SubtitleFetcherOrder": reads > 2 ? ["Open Subtitles", "fresh", "legacy"] : ["Open Subtitles", "legacy"],
                "DisabledSubtitleFetchers": ["other", "other"],
                "RequirePerfectSubtitleMatch": true, "SaveSubtitlesWithMedia": true,
                "FutureOptions": ["queue": [true, NSNull(), "keep"] as [Any]],
            ]
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", catalog):
                let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(Set(query), [URLQueryItem(name: "LibraryContentType", value: "mixed"),
                                            URLQueryItem(name: "IsNewLibrary", value: "false")])
                XCTAssertEqual(query.count, 2)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"{"SubtitleFetchers":[{"Name":"Open Subtitles","DefaultEnabled":true}]}"#.utf8)
            case ("GET", cultures):
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                let entries: [[String: String]] = [
                    ["ThreeLetterISOLanguageName": "eng", "DisplayName": "English"],
                    ["ThreeLetterISOLanguageName": "fre", "TwoLetterISOLanguageName": "fr", "DisplayName": "French", "Name": "fr"],
                    ["ThreeLetterISOLanguageName": "FRE", "DisplayName": "French duplicate"],
                    ["TwoLetterISOLanguageName": "fr", "DisplayName": "Two-letter fallback"],
                ]
                let fresh = entries + [["ThreeLetterISOLanguageName": "deu", "Name": "German"]]
                return try JSONSerialization.data(withJSONObject: reads > 2 ? fresh : entries)
            case ("GET", inventory):
                let row: [String: Any] = ["ItemId": "mixed-exact", "Name": "Mixed", "CollectionType": "mixed",
                                          "Locations": ["/srv/mixed"], "LibraryOptions": options]
                return try JSONSerialization.data(withJSONObject: ["Items": [row], "TotalRecordCount": 1])
            case ("POST", write):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                XCTAssertNil(request.url?.query)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                XCTAssertEqual(body, ["Id": "mixed-exact", "LibraryOptions": options] as NSDictionary)
                throw URLError(.timedOut)
            default:
                throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.managedLibraries()
        let original = try await client.librarySubtitleLanguageSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
        XCTAssertEqual(original.choices, [
            AdministrationGeneralOption(code: "eng", title: "English"), AdministrationGeneralOption(code: "fre", title: "French"),
        ])
        XCTAssertEqual(original.selectedCodes, ["eng"])
        for invalid in [["fr"], ["fra"], ["ENG"], ["fre", "fre"], ["deu"]] {
            do {
                _ = try await client.saveLibrarySubtitleLanguageSettings(invalid, from: original, isCurrent: { true })
                XCTFail("A draft must choose an exact offered three-letter code.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let saved = try await client.saveLibrarySubtitleLanguageSettings(["fre"], from: original, isCurrent: { true })
        XCTAssertEqual(saved.selectedCodes, ["fre"])
        XCTAssertEqual(saved.choices.last, AdministrationGeneralOption(code: "deu", title: "German"))
        let calls = await trace.paths.filter { !$0.hasSuffix("/media/Users/current") }
        XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)", "GET \(cultures)",
                               "GET \(inventory)", "GET \(catalog)", "GET \(cultures)", "POST \(write)", "GET \(inventory)"])
    }

    func testSubtitleLanguageSettingsRejectUnavailableAndRetiredChoicesBeforeWrite() async throws {
        for scenario in ["absent", "null", "malformed", "no offer", "no cultures", "jellyfin", "retired language", "retired fetcher", "stale values", "revoked role"] {
            let emby = scenario != "jellyfin"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let cultures = "/media/Localization/Cultures"
            let admin = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case admin:
                    if scenario == "revoked role", calls.contains("GET \(cultures)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case inventory:
                    var options: [String: Any] = ["PathInfos": [["Path": "/srv/films"]], "SaveSubtitlesWithMedia": true]
                    switch scenario {
                    case "absent": break
                    case "null": options["SubtitleDownloadLanguages"] = NSNull()
                    case "malformed": options["SubtitleDownloadLanguages"] = [NSNull(), "eng"] as [Any]
                    case "stale values" where reads > 2: options["SubtitleDownloadLanguages"] = ["eng", "new current"]
                    default: options["SubtitleDownloadLanguages"] = ["eng", "legacy"]
                    }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case catalog:
                    let calls = calls.filter { $0 == "GET \(catalog)" }.count
                    if scenario == "no offer" || (scenario == "retired fetcher" && calls > 1) {
                        return Data(#"{"SubtitleFetchers":[]}"#.utf8)
                    }
                    return Data(#"{"SubtitleFetchers":[{"Name":"Open Subtitles"}]}"#.utf8)
                case cultures:
                    let calls = calls.filter { $0 == "GET \(cultures)" }.count
                    if scenario == "no cultures" { return Data("[]".utf8) }
                    if scenario == "retired language" && calls > 1 {
                        return Data(#"[{"ThreeLetterISOLanguageName":"eng","DisplayName":"English"}]"#.utf8)
                    }
                    return Data(#"[{"ThreeLetterISOLanguageName":"eng","DisplayName":"English"},{"ThreeLetterISOLanguageName":"fre","DisplayName":"French"}]"#.utf8)
                default:
                    throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            do {
                let original = try await client.librarySubtitleLanguageSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
                _ = try await client.saveLibrarySubtitleLanguageSettings(["fre"], from: original, isCurrent: { true })
                XCTFail("Subtitle language settings cannot change for \(scenario).")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["retired language", "retired fetcher", "stale values"].contains(scenario), scenario)
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["absent", "null", "malformed", "no offer", "no cultures", "jellyfin"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked role")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
            if ["absent", "null", "malformed", "no offer", "jellyfin"].contains(scenario) {
                XCTAssertFalse(calls.contains("GET \(cultures)"), scenario)
            }
        }
    }


    func testEmbySubtitleFetcherEditPreservesExactRawArraysAndConfirmsOnce() async throws {
        let field = try XCTUnwrap(AdministrationLibraryScanningField(rawValue: "DisabledSubtitleFetchers"))
        let inventory = "/media/Library/VirtualFolders/Query"
        let catalog = "/media/Libraries/AvailableOptions"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        let retained = ["legacy", "open subtitles", "legacy", "tail"]
        let original = ["legacy", "open subtitles", "Open Subtitles", "legacy", "tail"]
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            let reads = calls.filter { $0 == "GET \(inventory)" }.count
            let wrote = calls.contains("POST \(write)")
            let options: [String: Any] = [
                "PathInfos": [["Path": "/srv/mixed", "NetworkPath": reads > 2 ? "/fresh" : "/old"]],
                "DisabledSubtitleFetchers": wrote ? retained : original,
                "RequirePerfectSubtitleMatch": true, "SaveSubtitlesWithMedia": true,
                "SubtitleDownloadLanguages": reads > 2 ? ["eng", "opaque", "fre"] : ["eng", "opaque"],
                "SubtitleFetcherOrder": ["legacy order", "Open Subtitles", "tail"],
                "Unknown": ["nested": [true, NSNull(), "keep"] as [Any]],
            ]
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", catalog):
                let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(Set(query), [URLQueryItem(name: "LibraryContentType", value: "mixed"),
                                            URLQueryItem(name: "IsNewLibrary", value: "false")])
                XCTAssertEqual(query.count, 2)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"{"SubtitleFetchers":[{"Name":"Open Subtitles","DefaultEnabled":true,"Features":["RequiredSetup"]}]}"#.utf8)
            case ("GET", inventory):
                let selected: [String: Any] = ["ItemId": "mixed-exact", "Name": "Mixed", "CollectionType": "mixed",
                                              "Locations": ["/srv/mixed"], "LibraryOptions": options]
                return try JSONSerialization.data(withJSONObject: ["Items": [selected], "TotalRecordCount": 1])
            case ("POST", write):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                XCTAssertNil(request.url?.query)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                XCTAssertEqual(body, ["Id": "mixed-exact", "LibraryOptions": options] as NSDictionary)
                throw URLError(.timedOut)
            default:
                throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.managedLibraries()
        let initial = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
        for invalid in [["open subtitles", "legacy", "tail"], retained + ["unsupported"], Array(retained.reversed())] {
            do {
                _ = try await client.saveLibraryScanningSettings([field: .strings(invalid)], from: initial, isCurrent: { true })
                XCTFail("The edit must preserve exact disabled values outside the advertised selection.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let saved = try await client.saveLibraryScanningSettings([field: .strings(retained)], from: initial, isCurrent: { true })
        XCTAssertEqual(saved.library.serverID, "mixed-exact")
        let relevant = await trace.paths.filter { !$0.hasSuffix("/media/Users/current") }
        XCTAssertEqual(relevant, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)", "GET \(inventory)",
                                  "GET \(catalog)", "POST \(write)", "GET \(inventory)", "GET \(catalog)"])
    }

    func testSubtitleFetcherEditRejectsAbsentMalformedStaleAndUnadvertisedState() async throws {
        let field = try XCTUnwrap(AdministrationLibraryScanningField(rawValue: "DisabledSubtitleFetchers"))
        for scenario in ["absent", "null", "malformed", "no offer", "withdrawn", "changed raw list", "revoked role", "jellyfin"] {
            let emby = scenario != "jellyfin"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let admin = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case admin:
                    if scenario == "revoked role", calls.contains("GET \(catalog)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case inventory:
                    var options: [String: Any] = ["PathInfos": [["Path": "/srv/films"]], "SaveSubtitlesWithMedia": true]
                    switch scenario {
                    case "absent": break
                    case "null": options["DisabledSubtitleFetchers"] = NSNull()
                    case "malformed": options["DisabledSubtitleFetchers"] = ["Open Subtitles", NSNull()] as [Any]
                    case "changed raw list" where reads > 2: options["DisabledSubtitleFetchers"] = ["Open Subtitles", "other"]
                    default: options["DisabledSubtitleFetchers"] = ["Open Subtitles"]
                    }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies",
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [row], "TotalRecordCount": 1] as Any : [row])
                case catalog:
                    let reads = calls.filter { $0 == "GET \(catalog)" }.count
                    if scenario == "no offer" || (scenario == "withdrawn" && reads > 1) {
                        return Data(#"{"SubtitleFetchers":[]}"#.utf8)
                    }
                    return Data(#"{"SubtitleFetchers":[{"Name":"Open Subtitles","DefaultEnabled":true}]}"#.utf8)
                default:
                    throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let initial = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
            do {
                _ = try await client.saveLibraryScanningSettings([field: .strings([])], from: initial, isCurrent: { true })
                XCTFail("The stored downloader preference cannot change for \(scenario).")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["withdrawn", "changed raw list"].contains(scenario), scenario)
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["absent", "null", "malformed", "no offer", "jellyfin"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked role")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testEmbySubtitleRulesConfirmExactMixedOptionsAndPreserveUnavailableForcedField() async throws {
        let perfect = try XCTUnwrap(AdministrationLibraryScanningField(rawValue: "RequirePerfectSubtitleMatch"))
        let forced = try XCTUnwrap(AdministrationLibraryScanningField(rawValue: "ForcedSubtitlesOnly"))
        let inventory = "/media/Library/VirtualFolders/Query"
        let catalog = "/media/Libraries/AvailableOptions"
        let write = "/media/Library/VirtualFolders/LibraryOptions"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            let reads = calls.filter { $0 == "GET \(inventory)" }.count
            let posted = calls.contains("POST \(write)")
            let options: [String: Any] = [
                "PathInfos": [["Path": "/srv/mixed", "NetworkPath": reads > 2 ? "/fresh" : "/old"]],
                "RequirePerfectSubtitleMatch": !posted,
                "SkipSubtitlesIfAudioTrackMatches": false,
                "SkipSubtitlesIfEmbeddedSubtitlesPresent": true,
                "SaveSubtitlesWithMedia": false,
                "SubtitleDownloadLanguages": reads > 2 ? ["eng", "opaque", "deu"] : ["eng", "opaque"],
                "SubtitleFetcherOrder": ["Open Subtitles", "legacy"],
                "DisabledSubtitleFetchers": ["legacy"],
                "OtherSettings": ["order": [true, "opaque", NSNull()]],
            ]
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", catalog):
                let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(Set(query), [URLQueryItem(name: "LibraryContentType", value: "mixed"),
                                            URLQueryItem(name: "IsNewLibrary", value: "false")])
                XCTAssertEqual(query.count, 2)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"{"SubtitleFetchers":[{"Name":"Open Subtitles","DefaultEnabled":true,"Features":["RequiredSetup"]}]}"#.utf8)
            case ("GET", inventory):
                let selected: [String: Any] = ["ItemId": "mixed-exact", "Name": "Mixed", "CollectionType": "mixed",
                                              "Locations": ["/srv/mixed"], "LibraryOptions": options]
                return try JSONSerialization.data(withJSONObject: ["Items": [selected], "TotalRecordCount": 1])
            case ("POST", write):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                XCTAssertNil(request.url?.query)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                XCTAssertEqual(body, ["Id": "mixed-exact", "LibraryOptions": options] as NSDictionary)
                throw URLError(.timedOut)
            default:
                throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.managedLibraries()
        let original = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
        do {
            _ = try await client.saveLibraryScanningSettings([forced: .bool(true)], from: original, isCurrent: { true })
            XCTFail("The absent forced-subtitle rule cannot be enabled.")
        } catch AdministrationConfigurationError.unsupported {}
        let saved = try await client.saveLibraryScanningSettings([perfect: .bool(false)], from: original, isCurrent: { true })
        XCTAssertEqual(saved.library.serverID, "mixed-exact")
        XCTAssertEqual(saved.saveSubtitlesWithMedia, false)
        let relevant = await trace.paths.filter { !$0.hasSuffix("/media/Users/current") }
        XCTAssertEqual(relevant, ["GET \(inventory)", "GET \(inventory)", "GET \(catalog)", "GET \(inventory)",
                                  "GET \(catalog)", "POST \(write)", "GET \(inventory)", "GET \(catalog)"])
    }

    func testLibrarySubtitleRulesRefuseMissingAndRetiredAdvertisementsBeforeWrite() async throws {
        let perfect = try XCTUnwrap(AdministrationLibraryScanningField(rawValue: "RequirePerfectSubtitleMatch"))
        for scenario in ["no offer", "malformed offer", "withdrawn", "renamed", "jellyfin", "music"] {
            let emby = scenario != "jellyfin"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let catalog = "/media/Libraries/AvailableOptions"
            let admin = emby ? "/media/Users/current" : "/media/Users/Me"
            let collection = scenario == "music" ? "music" : "musicvideos"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let calls = await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case admin: return Self.adminPolicy
                case inventory:
                    let options: [String: Any] = ["PathInfos": [["Path": "/srv/options"]],
                                                  "RequirePerfectSubtitleMatch": true, "SaveSubtitlesWithMedia": true]
                    let item: [String: Any] = ["ItemId": "library", "Name": "Library", "CollectionType": collection,
                                              "Locations": ["/srv/options"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": [item], "TotalRecordCount": 1] as Any : [item])
                case catalog:
                    XCTAssertTrue(emby && collection == "musicvideos", scenario)
                    let count = calls.filter { $0 == "GET \(catalog)" }.count
                    if scenario == "no offer" || (scenario == "withdrawn" && count > 1) {
                        return Data(#"{"SubtitleFetchers":[]}"#.utf8)
                    }
                    if scenario == "malformed offer" { return Data(#"{"SubtitleFetchers":[{"Name":null}]}"#.utf8) }
                    let name = scenario == "renamed" && count > 1 ? "Another provider" : "Open Subtitles"
                    return try JSONSerialization.data(withJSONObject: ["SubtitleFetchers": [["Name": name]]])
                default:
                    throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
            do {
                _ = try await client.saveLibraryScanningSettings([perfect: .bool(false)], from: original, isCurrent: { true })
                XCTFail("The subtitle rule must not change for \(scenario).")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["withdrawn", "renamed"].contains(scenario), scenario)
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertFalse(["withdrawn", "renamed"].contains(scenario), scenario)
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
            if scenario == "jellyfin" || scenario == "music" {
                XCTAssertFalse(calls.contains("GET \(catalog)"), scenario)
            }
        }
    }

    func testLibrarySubtitleStorageOffersExactTypesAndExplicitBooleans() async throws {
        let scenarios: [(type: String?, storage: Any?, offered: Bool)] = [
            ("movies", false, true), ("tvshows", true, true), ("musicvideos", false, true), ("mixed", true, true),
            ("movies", nil, false), ("tvshows", NSNull(), false), ("musicvideos", "false", false), ("mixed", 1, false),
            ("music", false, false), ("homevideos", true, false), (nil, true, false), ("", false, false),
        ]
        let rows = scenarios.enumerated().map { index, scenario -> [String: Any] in
            var options: [String: Any] = ["PathInfos": [["Path": "/srv/subtitles"]]]
            options["SaveSubtitlesWithMedia"] = scenario.storage
            var row: [String: Any] = ["ItemId": "library-\(index)", "Name": "Library \(index)",
                                      "Locations": ["/srv/subtitles"], "LibraryOptions": options]
            row["CollectionType"] = scenario.type
            return row
        }
        for provider in [ServerKind.jellyfin, .emby] {
            let emby = provider == .emby
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let admin = emby ? "/media/Users/current" : "/media/Users/Me"
            let body = try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": rows.count] as Any : rows)
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: provider) { request in
                await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case admin: return Self.adminPolicy
                case inventory: return body
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            XCTAssertEqual(libraries.count, scenarios.count)
            for (library, scenario) in zip(libraries, scenarios) {
                let original = try await client.libraryScanningSettings(for: library, isCurrent: { true })
                XCTAssertEqual(original.hasEditableSettings, scenario.offered, library.name)
                if !scenario.offered, let field = AdministrationLibraryScanningField(rawValue: "SaveSubtitlesWithMedia") {
                    do {
                        _ = try await client.saveLibraryScanningSettings([field: .bool(true)], from: original, isCurrent: { true })
                        XCTFail("Subtitle storage is unavailable for \(library.name).")
                    } catch AdministrationConfigurationError.unsupported {}
                }
            }
            let paths = await trace.paths
            XCTAssertFalse(paths.contains { $0.hasPrefix("POST ") })
        }
    }

    func testLibrarySubtitleStorageMergesOneExactFieldAndConfirmsWithoutReplay() async throws {
        let field = try XCTUnwrap(AdministrationLibraryScanningField(rawValue: "SaveSubtitlesWithMedia"))
        for provider in [ServerKind.jellyfin, .emby] {
            let emby = provider == .emby
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let admin = emby ? "/media/Users/current" : "/media/Users/Me"
            let catalog = "/media/Libraries/AvailableOptions"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: provider) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let posted = calls.contains("POST \(write)")
                var options: [String: Any] = [
                    "PathInfos": [["Path": "/srv/subtitles", "NetworkPath": reads > 2 ? "/fresh" : "/old"]],
                    "SaveSubtitlesWithMedia": posted,
                    "SubtitleDownloadLanguages": reads > 2 ? ["eng", "deu", "legacy"] : ["eng", "legacy"],
                    "SubtitleFetcherOrder": ["legacy", "Open Subtitles"],
                    "DisabledSubtitleFetchers": ["legacy"],
                    "RequirePerfectSubtitleMatch": true,
                    "EnableChapterImageExtraction": false,
                    "FutureOptions": ["values": [NSNull(), "unchanged", true]],
                ]
                if emby { options["ForcedSubtitlesOnly"] = true }
                else { options["AllowEmbeddedSubtitles"] = "AllowImage" }
                switch (request.httpMethod, request.url?.path) {
                case ("GET", admin): return Self.adminPolicy
                case ("GET", catalog) where emby:
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
                    XCTAssertEqual(Set(query), [URLQueryItem(name: "LibraryContentType", value: "movies"),
                                                URLQueryItem(name: "IsNewLibrary", value: "false")])
                    XCTAssertEqual(query.count, 2)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    return Data(#"{"SubtitleFetchers":[]}"#.utf8)
                case ("GET", inventory):
                    let rows: [[String: Any]] = [
                        ["ItemId": "exact-movies", "Name": "Movies", "CollectionType": "movies",
                         "Locations": ["/srv/subtitles"], "LibraryOptions": options],
                        ["ItemId": "competing-peer", "Name": "Peer Movies", "CollectionType": "movies",
                         "Locations": ["/srv/other"], "LibraryOptions": ["PathInfos": [["Path": "/srv/other"]]]],
                    ]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": 2] as Any : rows)
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertNil(request.url?.query)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "exact-movies", "LibraryOptions": options] as NSDictionary)
                    throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            do {
                let libraries = try await client.managedLibraries()
                let original = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
                let confirmed = try await client.saveLibraryScanningSettings([field: .bool(true)], from: original, isCurrent: { true })
                XCTAssertEqual(confirmed.library.serverID, "exact-movies")
            } catch {
                let calls = await trace.paths
                return XCTFail("Subtitle storage roundtrip failed for \(provider) after \(calls): \(error)")
            }
            let calls = await trace.paths.filter { !$0.hasSuffix(admin) }
            let optionalRuleCatalog = emby ? ["GET \(catalog)"] : []
            XCTAssertEqual(calls, ["GET \(inventory)", "GET \(inventory)"] + optionalRuleCatalog
                           + ["GET \(inventory)", "POST \(write)", "GET \(inventory)"] + optionalRuleCatalog)
        }
    }

    func testLibraryChapterImagesUseIndependentOfferedFieldsAndPreserveOtherOptions() async throws {
        for kind in [ServerKind.emby, .jellyfin] {
            let emby = kind == .emby
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let writes = calls.filter { $0 == "POST \(write)" }.count
                let paths: [[String: Any]] = reads > 2
                    ? [["Path": "/srv/main", "NetworkPath": "/fresh"], ["Path": "/srv/extra", "Future": [true, NSNull()]]]
                    : [["Path": "/srv/main", "NetworkPath": "/old"]]
                var options: [String: Any] = [
                    "PathInfos": paths, "EnableChapterImageExtraction": writes == 1, "ExtractChapterImagesDuringLibraryScan": writes == 2,
                    "EnableRealtimeMonitor": false, "AutomaticRefreshIntervalDays": 17,
                    "PreferredMetadataLanguage": reads > 2 ? "fr" : "en", "OfflineOptions": ["mixed": [NSNull(), true, "legacy"]],
                ]
                if emby { options["ThumbnailImagesIntervalSeconds"] = 17 }
                else { options["EnableTrickplayImageExtraction"] = true }
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", inventory):
                    let selected: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                                  "Locations": paths.compactMap { $0["Path"] as? String }, "LibraryOptions": options]
                    let peer: [String: Any] = ["ItemId": "music", "Name": "Music", "CollectionType": "music", "Locations": ["/srv/peer"],
                                              "LibraryOptions": ["EnableChapterImageExtraction": true, "PathInfos": [["Path": "/srv/peer"]]]]
                    let rows = [selected, peer]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": 2] as Any : rows)
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    XCTAssertNil(request.url?.query)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary)
                    XCTAssertEqual(body, ["Id": "library+exact", "LibraryOptions": options] as NSDictionary)
                    if writes == 1 { throw URLError(.timedOut) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
            XCTAssertEqual(original.extractChapterImages, false)
            XCTAssertEqual(original.extractChapterImagesDuringScan, false)
            let first = try await client.saveLibraryScanningSettings([.extractChapterImages: .bool(true)], from: original, isCurrent: { true })
            XCTAssertEqual(first.extractChapterImages, true)
            XCTAssertEqual(first.extractChapterImagesDuringScan, false)
            XCTAssertEqual(first.library.locations, ["/srv/main", "/srv/extra"])
            let final = try await client.saveLibraryScanningSettings(
                [.extractChapterImages: .bool(false), .extractChapterImagesDuringScan: .bool(true)], from: first, isCurrent: { true }
            )
            XCTAssertEqual(final.extractChapterImages, false)
            XCTAssertEqual(final.extractChapterImagesDuringScan, true)
            XCTAssertEqual(final.monitor, false)
            XCTAssertEqual(final.refreshDays, 17)
            let calls = await trace.paths.filter { !$0.hasSuffix(user) }
            XCTAssertEqual(calls, [
                "GET \(inventory)", "GET \(inventory)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
                "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            ])
        }
    }

    func testLibraryChapterImagesOfferExactFlutterTypesAndOnlyValidAdvertisedBooleans() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let scenarios: [(type: String?, raw: String, extract: Bool?, during: Bool?)] = [
            ("movies", #"{"EnableChapterImageExtraction":false,"ExtractChapterImagesDuringLibraryScan":true}"#, false, true),
            ("homevideos", #"{"EnableChapterImageExtraction":true}"#, true, nil),
            ("musicvideos", #"{"ExtractChapterImagesDuringLibraryScan":false}"#, nil, false),
            ("tvshows", #"{"EnableChapterImageExtraction":1,"ExtractChapterImagesDuringLibraryScan":"true"}"#, nil, nil),
            (nil, #"{"EnableChapterImageExtraction":true}"#, true, nil),
            ("", #"{"ExtractChapterImagesDuringLibraryScan":true}"#, nil, true),
            ("mixed", #"{"EnableChapterImageExtraction":true,"ExtractChapterImagesDuringLibraryScan":true}"#, nil, nil),
            ("music", #"{"EnableChapterImageExtraction":true}"#, nil, nil),
            ("books", #"{"ExtractChapterImagesDuringLibraryScan":true}"#, nil, nil),
        ]
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case inventory:
                let rows = try scenarios.enumerated().map { index, scenario -> [String: Any] in
                    var row: [String: Any] = ["ItemId": "library-\(index)", "Name": "Library \(index)", "Locations": ["/srv/main"]]
                    row["CollectionType"] = scenario.type
                    var options = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(scenario.raw.utf8)) as? [String: Any])
                    options["PathInfos"] = [["Path": "/srv/main"]]
                    row["LibraryOptions"] = options
                    return row
                }
                return try JSONSerialization.data(withJSONObject: rows)
            default: throw MediaServerError.invalidResponse
            }
        }
        let libraries = try await client.managedLibraries()
        XCTAssertEqual(libraries.count, scenarios.count)
        for (library, scenario) in zip(libraries, scenarios) {
            let settings = try await client.libraryScanningSettings(for: library, isCurrent: { true })
            XCTAssertEqual(settings.extractChapterImages, scenario.extract, library.name)
            XCTAssertEqual(settings.extractChapterImagesDuringScan, scenario.during, library.name)
            if scenario.extract == nil {
                do {
                    _ = try await client.saveLibraryScanningSettings([.extractChapterImages: .bool(true)], from: settings, isCurrent: { true })
                    XCTFail("Unavailable chapter-image extraction cannot be enabled for \(library.name).")
                } catch AdministrationConfigurationError.unsupported {}
            }
            if scenario.during == nil {
                do {
                    _ = try await client.saveLibraryScanningSettings([.extractChapterImagesDuringScan: .bool(true)], from: settings, isCurrent: { true })
                    XCTFail("Unavailable during-scan extraction cannot be enabled for \(library.name).")
                } catch AdministrationConfigurationError.unsupported {}
            }
        }
        let calls = await trace.paths
        XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
    }

    func testLibraryChapterImagesDeclineRetiredFieldsAndRevokedRolesWithoutWriting() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        for scenario in ["missing", "malformed", "changed type", "revoked", "wrong data type", "already desired"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let count = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case "/media/Users/current":
                    if scenario == "revoked", count > 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case inventory:
                    var type = "movies"
                    var options: [String: Any] = ["EnableChapterImageExtraction": false, "ExtractChapterImagesDuringLibraryScan": false,
                                                  "PathInfos": [["Path": "/srv/films"]]]
                    if count > 2 {
                        switch scenario {
                        case "missing": options.removeValue(forKey: "ExtractChapterImagesDuringLibraryScan")
                        case "malformed": options["ExtractChapterImagesDuringLibraryScan"] = 1
                        case "changed type": type = "music"
                        case "already desired": options["ExtractChapterImagesDuringLibraryScan"] = true
                        default: break
                        }
                    }
                    let row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": type,
                                              "Locations": ["/srv/films"], "LibraryOptions": options]
                    return try JSONSerialization.data(withJSONObject: ["Items": [row], "TotalRecordCount": 1])
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            let edit: AdministrationConfigurationEdit = scenario == "wrong data type" ? .integer(1) : .bool(true)
            do {
                let verified = try await client.saveLibraryScanningSettings([.extractChapterImagesDuringScan: edit], from: original, isCurrent: { true })
                XCTAssertEqual(scenario, "already desired")
                XCTAssertEqual(verified.extractChapterImages, false)
                XCTAssertEqual(verified.extractChapterImagesDuringScan, true)
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertEqual(scenario, "wrong data type")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["missing", "malformed"].contains(scenario), scenario)
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertEqual(scenario, "changed type")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testLibraryScanningSettingsKeepFreshNestedPathsAndLegacyIntervalAfterUncertainMonitoringSave() async throws {
        for kind in [ServerKind.emby, .jellyfin] {
            let emby = kind == .emby
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let write = "/media/Library/VirtualFolders/LibraryOptions"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                let writes = calls.filter { $0 == "POST \(write)" }.count
                let locations = reads > 2 ? ["/srv/first", "/srv/new, nested"] : ["/srv/first"]
                let paths: [[String: Any]] = reads > 2
                    ? [["Path": "/srv/first", "NetworkPath": "/fresh/share"], ["Path": "/srv/new, nested", "Opaque": ["values": [1, 2]]]]
                    : [["Path": "/srv/first", "NetworkPath": "/old/share"]]
                let peer: [String: Any] = ["ItemId": "peer", "Name": "Films Archive", "CollectionType": "movies", "Locations": ["/srv/peer"],
                                           "LibraryOptions": ["PathInfos": [["Path": "/srv/peer"]], "EnableRealtimeMonitor": false,
                                                              "AutomaticRefreshIntervalDays": 90]]
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", inventory):
                    if reads > 1 { XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store") }
                    let options: [String: Any] = ["PathInfos": paths, "EnableRealtimeMonitor": writes > 0 ? !emby : emby,
                        "AutomaticRefreshIntervalDays": writes > 1 ? 60 : 17,
                        "PreferredMetadataLanguage": reads > 2 ? "fr" : "en",
                        "Future": ["mixed": [NSNull(), true, "preserve"]]]
                    let library: [String: Any] = ["ItemId": "library+exact", "Name": "Films", "CollectionType": "movies",
                                                 "Locations": locations, "LibraryOptions": options]
                    let rows = [library, peer]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows, "TotalRecordCount": 2] as Any : rows)
                case ("POST", write):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    XCTAssertNil(request.url?.query)
                    let data = try XCTUnwrap(request.httpBody)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
                    let expected: [String: Any] = ["Id": "library+exact", "LibraryOptions": [
                        "PathInfos": paths, "EnableRealtimeMonitor": !emby, "AutomaticRefreshIntervalDays": writes == 1 ? 17 : 60,
                        "PreferredMetadataLanguage": "fr", "Future": ["mixed": [NSNull(), true, "preserve"]],
                    ]]
                    XCTAssertEqual(body, expected as NSDictionary)
                    if writes == 1 { throw MediaServerError.http(503) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let listed = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(listed.first), isCurrent: { true })
            XCTAssertEqual(original.monitor, emby)
            XCTAssertEqual(original.refreshDays, 17)
            let monitored = try await client.saveLibraryScanningSettings([.monitor: .bool(!emby)], from: original, isCurrent: { true })
            XCTAssertEqual(monitored.monitor, !emby)
            XCTAssertEqual(monitored.refreshDays, 17)
            XCTAssertEqual(monitored.library.locations, ["/srv/first", "/srv/new, nested"])
            let final = try await client.saveLibraryScanningSettings([.refreshDays: .integer(60)], from: monitored, isCurrent: { true })
            XCTAssertEqual(final.refreshDays, 60)
            XCTAssertEqual(final.monitor, !emby)
            let requests = await trace.paths
            XCTAssertEqual(requests.filter { !$0.hasSuffix(user) }, [
                "GET \(inventory)", "GET \(inventory)", "GET \(inventory)", "POST \(write)", "GET \(inventory)",
                "GET \(inventory)", "POST \(write)", "GET \(inventory)",
            ])
        }
    }

    func testLibraryScanningSettingsRejectUnadvertisedAndStaleFieldsAndScopesWithoutWriting() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        let originalPaths = [["Path": "/srv/movies"]]
        for scenario in ["stale interval", "removed field", "invalid preset", "malformed field", "malformed paths", "changed ID", "duplicate name",
                         "incomplete list", "wrong account", "revoked", "retired", "unchanged", "already desired"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case "/media/Users/current":
                    if scenario == "revoked" && reads > 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case inventory:
                    var current: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies", "Locations": ["/srv/movies"]]
                    var options: [String: Any] = ["EnableRealtimeMonitor": false, "AutomaticRefreshIntervalDays": 17, "PathInfos": originalPaths]
                    var peer: [String: Any]?
                    if scenario == "malformed field" { options["AutomaticRefreshIntervalDays"] = true }
                    if reads > 2 {
                        switch scenario {
                        case "stale interval": options["AutomaticRefreshIntervalDays"] = 30
                        case "already desired": options["AutomaticRefreshIntervalDays"] = 60
                        case "removed field": options.removeValue(forKey: "AutomaticRefreshIntervalDays")
                        case "malformed paths": options["PathInfos"] = [["Path": "/srv/not-current"]]
                        case "changed ID": current["ItemId"] = "EXACT"
                        case "duplicate name": peer = ["ItemId": "competition", "Name": "FILMS", "Locations": []]
                        default: break
                        }
                    }
                    current["LibraryOptions"] = options
                    let rows = [current] + (peer.map { [$0] } ?? [])
                    let total = scenario == "incomplete list" && reads > 2 ? 9 : rows.count
                    return try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": total])
                default: throw MediaServerError.invalidResponse
                }
            }
            let libraries = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(libraries.first), isCurrent: { true })
            let edits: [AdministrationLibraryScanningField: AdministrationConfigurationEdit] = switch scenario {
            case "invalid preset": [.refreshDays: .integer(99)]
            case "unchanged": [:]
            default: [.refreshDays: .integer(60)]
            }
            if scenario == "wrong account" {
                let secondTrace = EncodingConfigurationTrace()
                let second = ServerAdministrationClient(session: ServerSession(
                    baseURL: URL(string: "https://example.test/media")!, serverName: "Other", kind: .emby,
                    userID: "other", userName: "Other", token: "other-token", deviceID: "test-device"
                )) { request in
                    await secondTrace.record(request)
                    throw MediaServerError.invalidResponse
                }
                do {
                    _ = try await second.saveLibraryScanningSettings(edits, from: original, isCurrent: { true })
                    XCTFail("A different account cannot apply a selected library draft.")
                } catch is CancellationError {}
                let calls = await secondTrace.paths
                XCTAssertTrue(calls.isEmpty)
                continue
            }
            do {
                let verified = try await client.saveLibraryScanningSettings(edits, from: original, isCurrent: { scenario != "retired" })
                XCTAssertTrue(["unchanged", "already desired"].contains(scenario), scenario)
                XCTAssertEqual(verified.refreshDays, scenario == "unchanged" ? 17 : 60)
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["malformed field", "invalid preset"].contains(scenario), scenario)
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["stale interval", "removed field", "malformed paths"].contains(scenario), scenario)
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertTrue(["changed ID", "duplicate name", "incomplete list"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let requests = await trace.paths
            XCTAssertFalse(requests.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testLibraryScanningSettingsRequireReadbackBeforeConfirmingAndNeverReplay() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let write = inventory + "/LibraryOptions"
        for scenario in ["retained", "readback permission revoked", "readback malformed"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let posted = calls.contains("POST \(write)")
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if posted && scenario == "readback permission revoked" {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", inventory):
                    if posted && scenario == "readback malformed" { return Data(#"[{"ItemId":"exact","Name":"Films"}]"#.utf8) }
                    return Data(#"[{"ItemId":"exact","Name":"Films","CollectionType":"movies","Locations":["/srv/main"],"LibraryOptions":{"PathInfos":[{"Path":"/srv/main"}],"EnableRealtimeMonitor":false,"AutomaticRefreshIntervalDays":17}}]"#.utf8)
                case ("POST", write): throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let list = try await client.managedLibraries()
            let original = try await client.libraryScanningSettings(for: XCTUnwrap(list.first), isCurrent: { true })
            do {
                _ = try await client.saveLibraryScanningSettings([.monitor: .bool(true)], from: original, isCurrent: { true })
                XCTFail("Expected readback uncertainty or lost authorization: \(scenario).")
            } catch AdministrationLibraryError.scanningOptionsUnconfirmed {
                XCTAssertNotEqual(scenario, "readback permission revoked")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "readback permission revoked")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(write)" }.count, 1, scenario)
            XCTAssertEqual(calls.filter { $0 == "GET \(inventory)" }.count, scenario == "readback permission revoked" ? 3 : 4, scenario)
        }
    }

    func testExistingLibraryRemovesTheExactProviderPathAndReconcilesOneUncertainResponse() async throws {
        let remove = "/media/Library/VirtualFolders/Paths"
        let selected = "/srv/Archive, Caf\u{00E9} & Shared"
        let peer = "/srv/Archive, Cafe\u{0301} & Shared"
        XCTAssertNotEqual(Data(selected.utf8), Data(peer.utf8))
        for kind in [ServerKind.emby, .jellyfin] {
            let emby = kind == .emby
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", inventory):
                    let locations = calls.contains("DELETE \(remove)") ? [peer] : [selected, peer]
                    if calls.filter({ $0 == "GET \(inventory)" }).count > 1 {
                        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    }
                    let rows: [[String: Any]] = [
                        ["ItemId": "movie+id", "Name": "Films & Series", "CollectionType": "movies", "Locations": locations],
                        ["ItemId": "peer", "Name": "Films Archive", "CollectionType": "movies", "Locations": ["/srv/other"]],
                    ]
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows] as Any : rows)
                case ("DELETE", remove):
                    let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                    let query = try XCTUnwrap(parts?.queryItems)
                    var expected = [URLQueryItem(name: "name", value: "Films & Series"), URLQueryItem(name: "path", value: selected),
                                    URLQueryItem(name: "refreshLibrary", value: "true")]
                    if emby { expected.append(URLQueryItem(name: "Id", value: "movie+id")) }
                    XCTAssertEqual(query.sorted { $0.name < $1.name }, expected.sorted { $0.name < $1.name })
                    let wirePath = try XCTUnwrap(query.first(where: { $0.name == "path" })?.value)
                    XCTAssertTrue(wirePath.utf8.elementsEqual(selected.utf8))
                    XCTAssertNil(request.httpBody)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    throw MediaServerError.http(503)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            let confirmed = try await client.removeLibraryFolder(selected, from: library, isCurrent: { true })
            XCTAssertEqual(confirmed.serverID, library.serverID)
            XCTAssertEqual(confirmed.locations?.map { Data($0.utf8) }, [Data(peer.utf8)])
            let traffic = await trace.paths
            XCTAssertEqual(traffic.filter { !$0.hasSuffix(user) }, [
                "GET \(inventory)", "GET \(inventory)", "DELETE \(remove)", "GET \(inventory)",
            ])
        }
    }

    func testExistingLibraryFolderRemovalRejectsStaleByteSpellingAliasesLastFolderChangesAndRevocation() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        let selected = "C:\\Media\\Original"
        let peer = "C:\\Media\\Archive"
        for scenario in ["retired", "revoked", "changed ID", "changed name", "ambiguous name", "ambiguous ID", "absent path",
                         "Windows alias replaces selected spelling", "normalized collision", "became last", "no longer last"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                XCTAssertEqual(request.httpMethod, "GET", scenario)
                switch request.url?.path {
                case "/media/Users/current":
                    if scenario == "revoked" && reads > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case inventory:
                    let locations = scenario == "no longer last" ? [selected] : [selected, peer]
                    var row: [String: Any] = ["ItemId": "primary", "Name": "Films", "CollectionType": "movies", "Locations": locations]
                    var other: [String: Any]?
                    if reads > 1 {
                        switch scenario {
                        case "changed ID": row["ItemId"] = "PRIMARY"
                        case "changed name": row["Name"] = "New Name"
                        case "ambiguous name": other = ["ItemId": "other", "Name": "FILMS", "Locations": ["/srv/other"]]
                        case "ambiguous ID": other = ["ItemId": "PRIMARY", "Name": "Backup", "Locations": ["/srv/backup"]]
                        case "absent path": row["Locations"] = [peer]
                        case "Windows alias replaces selected spelling": row["Locations"] = ["c:/media/Original/", peer]
                        case "normalized collision": row["Locations"] = ["c:/media/Original/", selected, peer]
                        case "became last": row["Locations"] = [selected]
                        case "no longer last": row["Locations"] = [selected, peer]
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: ["Items": [row] + (other.map { [$0] } ?? [])])
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            do {
                _ = try await client.removeLibraryFolder(selected, from: library, isCurrent: { scenario != "retired" })
                XCTFail("Removing a stale or unauthorized selection should fail: \(scenario).")
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertFalse(["revoked", "retired"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let traffic = await trace.paths
            XCTAssertTrue(traffic.allSatisfy { $0.hasPrefix("GET ") }, scenario)
            XCTAssertEqual(traffic.filter { $0 == "GET \(inventory)" }.count, ["revoked", "retired"].contains(scenario) ? 1 : 2)
        }
    }

    func testExistingLibraryFolderRemovalKeepsExactEmptyLibraryAndNeverRepeatsAnUnconfirmedDelete() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let remove = inventory + "/Paths"
        for scenario in ["final folder", "retained target", "only a normalized target alias remains", "lost peer", "missing locations", "readback revoked"] {
            let trace = EncodingConfigurationTrace()
            let selected = "/srv/selected"
            let original = scenario == "final folder" ? [selected] : [selected, "/srv/peer"]
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let attempted = calls.contains("DELETE \(remove)")
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if attempted && scenario == "readback revoked" { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", inventory):
                    var row: [String: Any] = ["ItemId": "movie+id", "Name": "Films", "CollectionType": "movies", "Locations": original]
                    if attempted {
                        switch scenario {
                        case "final folder", "lost peer": row["Locations"] = [String]()
                        case "only a normalized target alias remains": row["Locations"] = ["/srv/selected//./", "/srv/peer"]
                        case "missing locations": row.removeValue(forKey: "Locations")
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: [row])
                case ("DELETE", remove): throw URLError(.timedOut)
                default: throw MediaServerError.invalidResponse
                }
            }
            let rows = try await client.managedLibraries()
            let library = try XCTUnwrap(rows.first)
            do {
                let confirmed = try await client.removeLibraryFolder(selected, from: library, isCurrent: { true })
                XCTAssertEqual(scenario, "final folder")
                XCTAssertEqual(confirmed.serverID, library.serverID)
                XCTAssertEqual(confirmed.locations, [])
            } catch AdministrationLibraryError.folderRemovalUnconfirmed {
                XCTAssertFalse(["final folder", "readback revoked"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "readback revoked")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "DELETE \(remove)" }.count, 1, scenario)
            XCTAssertEqual(calls.filter { $0 == "GET \(inventory)" }.count, scenario == "readback revoked" ? 2 : 3, scenario)
        }
    }

    func testExistingLibraryFolderAdditionReconcilesExactProviderBodyAndAlphabeticalReadback() async throws {
        let writePath = "/media/Library/VirtualFolders/Paths"
        let validation = "/media/Environment/ValidatePath"
        let candidate = "/srv/movies/Archive, Second"
        let existing = "/srv/movies/Original"
        for kind in [ServerKind.emby, .jellyfin] {
            let emby = kind == .emby
            let inventory = "/media/Library/VirtualFolders" + (emby ? "/Query" : "")
            let user = emby ? "/media/Users/current" : "/media/Users/Me"
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", user): return Self.adminPolicy
                case ("GET", inventory):
                    let locations = calls.contains("POST \(writePath)") ? [candidate, existing] : [existing]
                    let main: [String: Any] = ["ItemId": "movie+id", "Name": "Films", "CollectionType": "movies", "Locations": locations]
                    let peer: [String: Any] = ["ItemId": "peer", "Name": "Films Archive", "CollectionType": "movies", "Locations": ["/srv/peer"]]
                    let rows = [main, peer]
                    if calls.filter({ $0 == "GET \(inventory)" }).count > 1 {
                        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    }
                    return try JSONSerialization.data(withJSONObject: emby ? ["Items": rows] as Any : rows)
                case ("POST", validation):
                    let body = try XCTUnwrap(request.httpBody)
                    let keys = emby ? "ValidateWriteable" : "ValidateWritable"
                    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? NSDictionary)
                    XCTAssertEqual(fields, ["Path": candidate, "IsFile": false, keys: false] as NSDictionary)
                    return Data()
                case ("POST", writePath):
                    let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                    XCTAssertEqual(parts?.queryItems, [URLQueryItem(name: "refreshLibrary", value: "true")])
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    let body = try XCTUnwrap(request.httpBody)
                    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? NSDictionary)
                    let expected: [String: Any] = emby ? ["Name": "Films", "Id": "movie+id", "PathInfo": ["Path": candidate]] : ["Name": "Films", "Path": candidate]
                    XCTAssertEqual(fields, expected as NSDictionary)
                    throw MediaServerError.http(503)
                default: throw MediaServerError.invalidResponse
                }
            }
            let listed = try await client.managedLibraries()
            let selected = try XCTUnwrap(listed.first)
            let confirmed = try await client.addLibraryFolder(candidate, to: selected, isCurrent: { true })
            XCTAssertEqual(confirmed.serverID, selected.serverID)
            XCTAssertEqual(confirmed.locations, [candidate, existing])
            let traffic = await trace.paths
            XCTAssertEqual(traffic.filter { !$0.hasSuffix(user) }, [
                "GET \(inventory)", "POST \(validation)", "GET \(inventory)", "POST \(writePath)", "GET \(inventory)",
            ])
        }
    }

    func testExistingLibraryFolderAdditionRejectsNormalizedDuplicatesInvalidFoldersAndChangedAuthorization() async throws {
        let inventory = "/media/Library/VirtualFolders/Query"
        let writePath = "/media/Library/VirtualFolders/Paths"
        let validation = "/media/Environment/ValidatePath"
        let original: [String: Any] = ["ItemId": "primary", "Name": "Films", "CollectionType": "movies",
                                      "Locations": ["/srv/main", "C:\\Media\\Films\\"]]
        for scenario in ["POSIX duplicate", "Windows duplicate", "fresh duplicate", "invalid file", "remote URL", "relative path",
                         "retired", "revoked", "changed ID", "changed name", "ambiguous name", "ambiguous ID", "missing paths"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(inventory)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "revoked", reads > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("POST", validation):
                    if scenario == "invalid file" { throw MediaServerError.http(404) }
                    return Data()
                case ("GET", inventory):
                    var row = original
                    var other: [String: Any]?
                    if reads > 1 {
                        switch scenario {
                        case "fresh duplicate": row["Locations"] = ["/srv/main", "/srv/add//./"]
                        case "changed ID": row["ItemId"] = "PRIMARY"
                        case "changed name": row["Name"] = "Renamed Films"
                        case "ambiguous name": other = ["ItemId": "other", "Name": "FILMS", "Locations": ["/srv/peer"]]
                        case "ambiguous ID": other = ["ItemId": "PRIMARY", "Name": "Other", "Locations": ["/srv/peer"]]
                        case "missing paths": row.removeValue(forKey: "Locations")
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: ["Items": [row] + (other.map { [$0] } ?? [])])
                default:
                    XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "") for \(scenario).")
                    throw MediaServerError.invalidResponse
                }
            }
            let items = try await client.managedLibraries()
            let selected = try XCTUnwrap(items.first)
            let candidate: String = switch scenario {
            case "POSIX duplicate": "/srv//main/./"
            case "Windows duplicate": "c:/media/Films"
            case "invalid file": "/srv/file.mkv"
            case "remote URL": "https://feed.invalid/server/path"
            case "relative path": "srv/relative"
            default: "/srv/add"
            }
            do {
                _ = try await client.addLibraryFolder(candidate, to: selected, isCurrent: { scenario != "retired" })
                XCTFail("Expected rejection for \(scenario).")
            } catch AdministrationLibraryError.folderAlreadyPresent {
                XCTAssertTrue(["POSIX duplicate", "Windows duplicate", "fresh duplicate"].contains(scenario))
            } catch AdministrationServerPathError.invalidLocalPath {
                XCTAssertTrue(["remote URL", "relative path"].contains(scenario))
            } catch AdministrationLibraryError.libraryChanged {
                XCTAssertTrue(["changed ID", "changed name", "ambiguous name", "ambiguous ID", "missing paths"].contains(scenario))
            } catch MediaServerError.http(404) {
                XCTAssertEqual(scenario, "invalid file")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let traffic = await trace.paths
            XCTAssertFalse(traffic.contains("POST \(writePath)"), scenario)
            if ["POSIX duplicate", "Windows duplicate", "remote URL", "relative path", "revoked", "retired"].contains(scenario) {
                XCTAssertFalse(traffic.contains("POST \(validation)"), scenario)
            }
        }
    }

    func testExistingLibraryFolderKeepsPOSIXUnicodeSpellingsDistinctAndNormalizesWindowsReadback() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let validation = "/media/Environment/ValidatePath"
        let writePath = inventory + "/Paths"
        let composed = "/srv/Caf\u{00E9}"
        let decomposed = "/srv/Cafe\u{0301}"
        XCTAssertNotEqual(Data(composed.utf8), Data(decomposed.utf8))
        for scenario in ["distinct POSIX siblings", "different POSIX spelling on readback", "Windows readback"] {
            let windows = scenario == "Windows readback"
            let original = scenario == "distinct POSIX siblings" ? composed : windows ? "C:\\Media\\Original" : "/srv/original"
            let candidate = windows ? "C:\\Media\\Added" : decomposed
            let returned = scenario == "different POSIX spelling on readback" ? composed : windows ? "c:/media/ADDED/" : candidate
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("POST", validation): return Data()
                case ("POST", writePath):
                    let body = try XCTUnwrap(request.httpBody)
                    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
                    let actual = try XCTUnwrap(fields["Path"])
                    XCTAssertTrue(actual.utf8.elementsEqual(candidate.utf8))
                    return Data()
                case ("GET", inventory):
                    let locations = calls.contains("POST \(writePath)") ? [returned, original] : [original]
                    return try JSONSerialization.data(withJSONObject: [["ItemId": "film", "Name": "Films", "Locations": locations]])
                default: throw MediaServerError.invalidResponse
                }
            }
            let items = try await client.managedLibraries()
            let selected = try XCTUnwrap(items.first)
            do {
                let confirmed = try await client.addLibraryFolder(candidate, to: selected, isCurrent: { true })
                XCTAssertNotEqual(scenario, "different POSIX spelling on readback")
                XCTAssertEqual(confirmed.locations?.map { Data($0.utf8) }, [Data(returned.utf8), Data(original.utf8)])
            } catch AdministrationLibraryError.folderAddUnconfirmed {
                XCTAssertEqual(scenario, "different POSIX spelling on readback")
            } catch {
                XCTFail("Unexpected folder identity result for \(scenario): \(error).")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(writePath)" }.count, 1, scenario)
        }
    }

    func testExistingLibraryFolderUncertainWriteDoesNotRetryWithoutCompleteReadback() async throws {
        let inventory = "/media/Library/VirtualFolders"
        let validation = "/media/Environment/ValidatePath"
        let writePath = inventory + "/Paths"
        for scenario in ["retained", "old folder vanished", "conflicting readback", "revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let posted = calls.contains("POST \(writePath)")
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if posted && scenario == "revoked" { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("POST", validation): return Data()
                case ("POST", writePath): throw URLError(.timedOut)
                case ("GET", inventory):
                    var row: [String: Any] = ["ItemId": "exact", "Name": "Films", "CollectionType": "movies", "Locations": ["/srv/original"]]
                    if posted && scenario == "old folder vanished" { row["Locations"] = ["/srv/new"] }
                    if posted && scenario == "conflicting readback" { row["Locations"] = ["/srv/original", "/srv/new", "/srv/new/"] }
                    return try JSONSerialization.data(withJSONObject: [row])
                default: throw MediaServerError.invalidResponse
                }
            }
            let items = try await client.managedLibraries()
            let selected = try XCTUnwrap(items.first)
            do {
                _ = try await client.addLibraryFolder("/srv/new", to: selected, isCurrent: { true })
                XCTFail("Expected unconfirmed or revoked status for \(scenario).")
            } catch AdministrationLibraryError.folderAddUnconfirmed {
                XCTAssertNotEqual(scenario, "revoked")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(writePath)" }.count, 1)
            XCTAssertEqual(calls.filter { $0 == "GET \(inventory)" }.count, scenario == "revoked" ? 2 : 3)
        }
    }

    func testEmbyGuideRefreshReadsOnlyVisibleExactTaskAndConfirmsUncertainExecutionWithoutRepeating() async throws {
        let tasks = "/media/ScheduledTasks"
        let target = tasks + "/Running/emby+guide refresh"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", tasks):
                let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(parts?.queryItems, [URLQueryItem(name: "IsHidden", value: "false")])
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                let reads = calls.filter { $0 == "GET \(tasks)" }.count
                var task: [String: Any] = ["Id": "emby+guide refresh", "Name": "Refresh Guide", "Key": "RefreshGuide",
                                           "State": reads == 1 ? "Running" : "Idle", "IsHidden": false]
                if reads == 1 { task["CurrentProgressPercentage"] = 37 }
                if calls.contains("POST \(target)") {
                    task["LastExecutionResult"] = ["Status": "Completed", "StartTimeUtc": "2026-12-14T12:05:00Z",
                                                   "EndTimeUtc": "2026-12-14T12:05:06Z"]
                }
                let entries: [[String: Any]] = [
                    ["Id": "similar", "Name": "Refresh Guide", "Key": "RefreshLibrary", "State": "Idle"],
                    ["Id": "hidden", "Name": "Refresh Guide", "Key": "RefreshGuide", "State": "Idle", "IsHidden": true],
                    task,
                ]
                return try JSONSerialization.data(withJSONObject: entries)
            case ("POST", target):
                let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(parts?.percentEncodedPath, "/media/ScheduledTasks/Running/emby%2Bguide%20refresh")
                XCTAssertNil(parts?.queryItems)
                XCTAssertNil(request.httpBody)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                throw MediaServerError.http(503)
            default: throw MediaServerError.invalidResponse
            }
        }
        let running = try await client.guideRefreshTask()
        let selectedRunning = try XCTUnwrap(running)
        XCTAssertEqual(selectedRunning.task.id, "emby+guide refresh")
        XCTAssertEqual(selectedRunning.progressFraction, 0.37)
        let runningCalls = await trace.paths
        XCTAssertFalse(runningCalls.contains { $0.hasPrefix("POST ") })

        let ready = try await client.guideRefreshTask()
        let selectedIdle = try XCTUnwrap(ready)
        guard case let .unconfirmed(previous) = try await client.startGuideRefresh(selectedIdle) else {
            return XCTFail("Emby's uncertain response must retain the exact visible task baseline.")
        }
        let readback = try await client.guideRefreshTask()
        let latest = try XCTUnwrap(readback)
        XCTAssertEqual(latest.task.lastStatus, "Completed")
        XCTAssertTrue(latest.hasNewExecution(since: previous))
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0.hasPrefix("POST ") }, ["POST \(target)"])
        let write = try XCTUnwrap(calls.firstIndex(of: "POST \(target)"))
        XCTAssertEqual(Array(calls[write...]), ["POST \(target)", "GET /media/Users/current", "GET \(tasks)"])
    }

    func testEmbyGuideRefreshRefusesHiddenReplacedRevokedOrRetiredTasks() async throws {
        let tasks = "/media/ScheduledTasks"
        for scenario in ["wrong account", "revoked", "retired", "hidden", "changed ID", "case alias", "running", "unavailable"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(tasks)" }.count
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case "/media/Users/current":
                    if reads == 1 && scenario == "revoked" {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case tasks:
                    var results: [[String: Any]] = [["Id": "exactTask", "Name": "Refresh Guide", "Key": "RefreshGuide", "State": "Idle"]]
                    if reads == 2 {
                        switch scenario {
                        case "retired": await scope.retire()
                        case "hidden": results[0]["IsHidden"] = true
                        case "changed ID": results[0]["Id"] = "ExactTask"
                        case "case alias":
                            results.append(["Id": "ExactTask", "Name": "Other", "Key": "RefreshLibrary", "State": "Idle"])
                        case "running":
                            results[0]["State"] = "Running"
                            results[0]["CurrentProgressPercentage"] = 59
                        default: break
                        }
                    }
                    if scenario == "unavailable" { results = [] }
                    return try JSONSerialization.data(withJSONObject: results)
                default: throw MediaServerError.invalidResponse
                }
            }
            let current = try await client.guideRefreshTask(isCurrent: { scope.current })
            if scenario == "unavailable" {
                XCTAssertNil(current)
                continue
            }
            let selected = try XCTUnwrap(current)
            if scenario == "wrong account" {
                let otherTrace = EncodingConfigurationTrace()
                let other = ServerAdministrationClient(session: ServerSession(
                    baseURL: URL(string: "https://example.test/media")!, serverName: "Another Emby account", kind: .emby,
                    userID: "other", userName: "Other", token: "different-token", deviceID: "test-device"
                )) { request in
                    await otherTrace.record(request)
                    throw MediaServerError.invalidResponse
                }
                do {
                    _ = try await other.startGuideRefresh(selected)
                    XCTFail("A guide task selected on another Emby account cannot start here.")
                } catch is CancellationError {}
                let otherCalls = await otherTrace.paths
                XCTAssertTrue(otherCalls.isEmpty)
                continue
            }
            do {
                let outcome = try await client.startGuideRefresh(selected, isCurrent: { scope.current })
                guard case let .running(snapshot) = outcome else {
                    return XCTFail("A refreshed task-state check must not start when \(scenario).")
                }
                XCTAssertEqual(scenario, "running")
                XCTAssertEqual(snapshot.progressFraction, 0.59)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "changed ID")
            } catch AdministrationGuideRefreshError.unavailable {
                XCTAssertTrue(["hidden", "case alias"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") }, scenario)
        }
    }

    func testJellyfinGuideRefreshUsesVisibleExactTaskAndRunningProgress() async throws {
        let tasks = "/media/ScheduledTasks"
        let target = tasks + "/Running/guide+ exact"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", tasks):
                let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(parts?.queryItems, [URLQueryItem(name: "isHidden", value: "false")])
                let reads = calls.filter { $0 == "GET \(tasks)" }.count
                let running = reads <= 2 || reads >= 5
                let visible: [String: Any] = ["Id": "guide+ exact", "Name": "Guide refresh", "Key": "RefreshGuide",
                                              "State": running ? "Running" : "Idle",
                                              "CurrentProgressPercentage": reads >= 5 ? 65 : 40]
                let entries: [[String: Any]] = [
                    ["Id": "lookalike", "Name": "Refresh Guide", "Key": "RefreshLibrary", "State": "Idle"],
                    ["Id": "hidden", "Name": "Hidden Guide", "Key": "RefreshGuide", "State": "Idle", "IsHidden": true],
                    visible,
                ]
                return try JSONSerialization.data(withJSONObject: entries)
            case ("POST", target):
                let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(parts?.percentEncodedPath, "/media/ScheduledTasks/Running/guide%2B%20exact")
                XCTAssertNil(parts?.queryItems)
                XCTAssertNil(request.httpBody)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let running = try await client.guideRefreshTask()
        let first = try XCTUnwrap(running)
        XCTAssertEqual(first.task.id, "guide+ exact")
        XCTAssertEqual(first.progressFraction, 0.4)
        guard case .running = try await client.startGuideRefresh(first) else {
            return XCTFail("An already-running guide refresh should report running without submitting again.")
        }
        let idle = try await client.guideRefreshTask()
        let ready = try XCTUnwrap(idle)
        XCTAssertNil(ready.progressFraction)
        guard case .started = try await client.startGuideRefresh(ready) else {
            return XCTFail("A fresh idle guide task should accept one explicit start.")
        }
        guard case let .running(current) = try await client.startGuideRefresh(ready) else {
            return XCTFail("Rechecking the now-running task should not submit another start.")
        }
        XCTAssertEqual(current.progressFraction, 0.65)
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0.hasPrefix("POST ") }, ["POST \(target)"])
    }

    func testJellyfinGuideRefreshRefusesRevokedRetiredChangedAndIneligibleTasks() async throws {
        let tasks = "/media/ScheduledTasks"
        for scenario in ["revoked", "retired", "changed", "hidden", "duplicate-key", "duplicate-id", "missing", "stopping"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(tasks)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", reads == 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", tasks):
                    var rows: [[String: Any]] = [["Id": "original", "Name": "Guide", "Key": "RefreshGuide", "State": "Idle"]]
                    if reads == 2 {
                        switch scenario {
                        case "retired": await scope.retire()
                        case "changed": rows[0]["Id"] = "replacement"
                        case "hidden": rows[0]["IsHidden"] = true
                        case "duplicate-key":
                            rows.append(["Id": "second", "Name": "Other", "Key": "RefreshGuide", "State": "Idle"])
                        case "duplicate-id":
                            rows.append(["Id": "original", "Name": "Other", "Key": "RefreshLibrary", "State": "Idle"])
                        case "missing":
                            rows = [["Id": "other", "Name": "Guide", "Key": "refreshguide", "State": "Idle"]]
                        case "stopping": rows[0]["State"] = "Cancelling"
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: rows)
                default: throw MediaServerError.invalidResponse
                }
            }
            let read = try await client.guideRefreshTask(isCurrent: { scope.current })
            let selected = try XCTUnwrap(read)
            do {
                _ = try await client.startGuideRefresh(selected, isCurrent: { scope.current })
                XCTFail("A stale or unauthorized guide refresh must not start: \(scenario).")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "changed")
            } catch AdministrationGuideRefreshError.unavailable {
                XCTAssertTrue(["hidden", "duplicate-key", "duplicate-id", "missing", "stopping"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertTrue(calls.filter { $0.hasPrefix("POST ") }.isEmpty)
        }
    }

    func testJellyfinGuideRefreshFencesAnotherAccountAndReportsARealCompletedExecutionAfterUncertainty() async throws {
        let tasks = "/media/ScheduledTasks"
        let target = tasks + "/Running/guide"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", tasks):
                if calls.contains("POST \(target)") {
                    return Data(#"[{"Id":"guide","Name":"Guide","Key":"RefreshGuide","State":"Idle","LastExecutionResult":{"Status":"Completed","StartTimeUtc":"2026-12-14T12:00:00Z","EndTimeUtc":"2026-12-14T12:00:03Z"}}]"#.utf8)
                }
                return Data(#"[{"Id":"guide","Name":"Guide","Key":"RefreshGuide","State":"Idle"}]"#.utf8)
            case ("POST", target): throw URLError(.timedOut)
            default: throw MediaServerError.invalidResponse
            }
        }
        let lookup = try await client.guideRefreshTask()
        let selected = try XCTUnwrap(lookup)

        let otherTrace = EncodingConfigurationTrace()
        let other = ServerAdministrationClient(session: ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: "Another account", kind: .jellyfin,
            userID: "other", userName: "Other", token: "different-token", deviceID: "test-device"
        )) { request in
            await otherTrace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await other.startGuideRefresh(selected)
            XCTFail("A snapshot from a different account cannot start its scheduled task.")
        } catch is CancellationError {}
        let otherCalls = await otherTrace.paths
        XCTAssertTrue(otherCalls.isEmpty)

        guard case let .unconfirmed(previous) = try await client.startGuideRefresh(selected) else {
            return XCTFail("A timed-out start should remain unconfirmed.")
        }
        let latest = try await client.guideRefreshTask()
        let completed = try XCTUnwrap(latest)
        XCTAssertTrue(completed.hasNewExecution(since: previous))
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0.hasPrefix("POST ") }, ["POST \(target)"])

        let unsupportedTrace = EncodingConfigurationTrace()
        let unsupported = makeClient(kind: .plex) { request in
            await unsupportedTrace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await unsupported.guideRefreshTask()
            XCTFail("Plex cannot use the Jellyfin and Emby guide refresh route.")
        } catch AdministrationConfigurationError.unsupported {}
        let unsupportedCalls = await unsupportedTrace.paths
        XCTAssertTrue(unsupportedCalls.isEmpty)
    }

    func testEmbyServerFilePickerUsesExactEmbyFlagsAndKeepsFolderValidationSeparate() async throws {
        let trace = EncodingConfigurationTrace()
        let directory = "/fixture/staging + folder"
        let playlist = directory + "/example.m3u"
        let client = makeClient(kind: .emby) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"):
                return Self.adminPolicy
            case ("GET", "/media/Environment/Drives"):
                XCTAssertNil(request.url?.query)
                return Data(#"""
                    [{"Name":"Fixture Drive","Path":"/fixture","Type":"Directory"},
                     {"Name":"Remote","Path":"https://untrusted.invalid/","Type":"Directory"},
                     {"Name":"File at root","Path":"/fixture/file.m3u","Type":"File"}]
                    """#.utf8)
            case ("GET", "/media/Environment/DirectoryContents"):
                let url = try XCTUnwrap(request.url)
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertTrue(url.absoluteString.contains("%2B"))
                XCTAssertEqual(query.first, URLQueryItem(name: "Path", value: directory))
                XCTAssertEqual(query.last, URLQueryItem(name: "IncludeDirectories", value: "true"))
                if query.contains(URLQueryItem(name: "IncludeFiles", value: "false")) {
                    XCTAssertEqual(query.count, 3)
                    return Data("[{\"Name\":\"Subfolder\",\"Path\":\"\(directory)/next\",\"Type\":\"Directory\"}]".utf8)
                }
                XCTAssertEqual(query, [URLQueryItem(name: "Path", value: directory),
                                       URLQueryItem(name: "IncludeFiles", value: "true"),
                                       URLQueryItem(name: "IncludeDirectories", value: "true")])
                return Data("""
                    [{"Name":"Subfolder","Path":"\(directory)/next","Type":"Directory"},
                     {"Name":"Playlist","Path":"\(playlist)","Type":"File"},
                     {"Name":"Invalid relative path","Path":"relative.m3u","Type":"File"},
                     {"Name":"Conflicting row","Path":"\(directory)/conflict","Type":"File","IsDirectory":true},
                     {"Name":"Unrecognized row","Path":"\(directory)/someone","Type":"Unrecognized"}]
                    """.utf8)
            case ("GET", "/media/Environment/ParentPath"):
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                               [URLQueryItem(name: "Path", value: directory)])
                return Data("/fixture".utf8)
            case ("POST", "/media/Environment/ValidatePath"):
                XCTAssertNil(request.url?.query)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["Path", "IsFile", "ValidateWriteable"])
                XCTAssertEqual(body["ValidateWriteable"] as? Bool, false)
                if body["Path"] as? String == playlist {
                    XCTAssertEqual(body["IsFile"] as? Bool, true)
                } else {
                    XCTAssertEqual(body["Path"] as? String, directory)
                    XCTAssertEqual(body["IsFile"] as? Bool, false)
                }
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let drives = try await client.embyServerFiles(path: nil)
        XCTAssertEqual(drives.map(\.path), ["/fixture"])
        let files = try await client.embyServerFiles(path: directory)
        XCTAssertEqual(files.map(\.path), [directory + "/next", playlist])
        XCTAssertEqual(files.map(\.kind), [.directory, .file])
        let parent = try await client.libraryParentPath(directory)
        XCTAssertEqual(parent, "/fixture")
        try await client.validateEmbyServerFile(playlist)
        let folders = try await client.libraryFolders(path: directory)
        XCTAssertEqual(folders.map(\.path), [directory + "/next"])
        try await client.validateLibraryFolder(directory)
        let paths = await trace.paths
        XCTAssertEqual(paths, ["GET /media/Users/current", "GET /media/Environment/Drives",
                               "GET /media/Users/current", "GET /media/Environment/DirectoryContents",
                               "GET /media/Users/current", "GET /media/Environment/ParentPath",
                               "GET /media/Users/current", "POST /media/Environment/ValidatePath",
                               "GET /media/Users/current", "GET /media/Environment/DirectoryContents",
                               "GET /media/Users/current", "POST /media/Environment/ValidatePath"])
    }

    func testEmbyServerFilePickerRefusesRemotePathsRetiredScopeWrongProviderAndRevocation() async throws {
        let untouched = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            await untouched.record(request)
            throw MediaServerError.invalidResponse
        }
        for path in ["https://untrusted.invalid/playlist.m3u", "file:///fixture/external.m3u", "relative.m3u"] {
            do {
                _ = try await client.embyServerFiles(path: path)
                XCTFail("The server browser must use an absolute local directory.")
            } catch AdministrationServerPathError.invalidLocalPath {}
            do {
                try await client.validateEmbyServerFile(path)
                XCTFail("The file picker must use an absolute local file.")
            } catch AdministrationServerPathError.invalidLocalPath {}
        }
        do {
            try await client.validateEmbyServerFile("/fixture/retired.m3u", isCurrent: { false })
            XCTFail("A retired scope cannot select server files.")
        } catch is CancellationError {}
        let wrong = makeClient(kind: .jellyfin) { request in
            await untouched.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await wrong.embyServerFiles(path: "/fixture")
            XCTFail("Jellyfin cannot use the Emby file picker mode.")
        } catch AdministrationConfigurationError.unsupported {}
        do {
            try await wrong.validateEmbyServerFile("/fixture/wrong.m3u")
            XCTFail("Jellyfin cannot use the Emby file validation mode.")
        } catch AdministrationConfigurationError.unsupported {}
        let noCalls = await untouched.paths
        XCTAssertTrue(noCalls.isEmpty)

        let denied = EncodingConfigurationTrace()
        let revoked = makeClient(kind: .emby) { request in
            let paths = await denied.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"):
                return paths.contains("GET /media/Environment/DirectoryContents")
                    ? Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) : Self.adminPolicy
            case ("GET", "/media/Environment/DirectoryContents"):
                return Data(#"[{"Name":"Fixture Playlist","Path":"/fixture/selected.m3u","Type":"File"}]"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let listing = try await revoked.embyServerFiles(path: "/fixture")
        XCTAssertEqual(listing.first?.path, "/fixture/selected.m3u")
        do {
            try await revoked.validateEmbyServerFile("/fixture/selected.m3u")
            XCTFail("A revoked administrator cannot validate the previously browsed file.")
        } catch MediaServerError.http(403) {}
        let deniedPaths = await denied.paths
        XCTAssertEqual(deniedPaths, ["GET /media/Users/current", "GET /media/Environment/DirectoryContents",
                                     "GET /media/Users/current"])
    }

    func testEmbyDiscoveryUsesTheUnfilteredEndpointAndSuppressesConfiguredOrAmbiguousHardware() async throws {
        let types = "/media/LiveTv/TunerHosts/Types"
        let discover = "/media/LiveTv/Tuners/Discover"
        let configuration = "/media/System/Configuration/livetv"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            _ = await trace.record(request)
            XCTAssertNil(request.url?.query)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", types): return Data(#"[{"Id":"hdhomerun","Name":"HD Homerun"}]"#.utf8)
            case ("GET", discover):
                return Data(#"""
                [
                  {"Id":null,"Type":"hdhomerun","DeviceId":"10000003","Url":"http://10.0.0.43","FriendlyName":"Available"},
                  {"Id":"","Type":"hdhomerun","DeviceId":"10000003","Url":"http://10.0.0.43"},
                  {"Type":"hdhomerun","DeviceId":"10000009","Url":"http://10.0.0.49"},
                  {"Type":"hdhomerun","DeviceId":"10000010","Url":"http://10.0.0.88"},
                  {"Id":"already saved","Type":"hdhomerun","DeviceId":"10000011","Url":"http://10.0.0.51"},
                  {"Type":"hdhomerun","DeviceId":"10000012","Url":"http://10.0.0.52"},
                  {"Type":"hdhomerun","DeviceId":"10000012","Url":"http://10.0.0.62"},
                  {"Type":"hdhomerun","DeviceId":"10000013","Url":"http://10.0.0.53"},
                  {"Type":"hdhomerun","DeviceId":"10000014","Url":"http://10.0.0.53/"},
                  {"Type":"m3u","DeviceId":"10000015","Url":"http://10.0.0.55"},
                  {"Type":"hdhomerun","DeviceId":"10000016","Url":"http://user:secret@10.0.0.56"}
                ]
                """#.utf8)
            case ("GET", configuration):
                return Data(#"""
                {"TunerHosts":[
                  {"Id":"paired","Type":"hdhomerun","DeviceId":"10000009","Url":"http://10.0.0.89"},
                  {"Id":"same-address","Type":"hdhomerun","DeviceId":"10000088","Url":"http://10.0.0.88/"}
                ]}
                """#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let results = try await client.embyDiscoverHDHomeRunTuners()
        XCTAssertEqual(results.map(\.deviceID), ["10000003"])
        XCTAssertEqual(results.first?.address, "http://10.0.0.43")
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/current", "GET \(types)", "GET /media/Users/current",
                               "GET \(discover)", "GET /media/Users/current", "GET \(configuration)"])
    }

    func testEmbyDiscoveredTunerAddRechecksExactHardwareAndNeverWritesAStaleOrUnauthorizedChoice() async throws {
        let types = "/media/LiveTv/TunerHosts/Types"
        let discover = "/media/LiveTv/Tuners/Discover"
        let configuration = "/media/System/Configuration/livetv"
        let save = "/media/LiveTv/TunerHosts"
        let result = #"{"Id":null,"Type":"hdhomerun","DeviceId":"10000003","Url":"http://10.0.0.43","FriendlyName":"Available","TunerCount":0}"#
        let saved = #"{"Id":"new-configuration","Type":"hdhomerun","DeviceId":"10000003","Url":"http://10.0.0.43","FriendlyName":"Available","TunerCount":2,"ImportFavoritesOnly":true,"AllowHWTranscoding":false}"#
        for scenario in ["confirmed", "already configured", "disappeared", "changed hardware", "changed address",
                         "source edited", "role revoked", "retired", "wrong saved hardware"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                XCTAssertNil(request.url?.query)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    let inventoryReads = calls.filter { $0 == "GET \(configuration)" }.count
                    if scenario == "role revoked", inventoryReads >= 2 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", types): return Data(#"[{"Id":"hdhomerun","Name":"HD Homerun"}]"#.utf8)
                case ("GET", discover):
                    if calls.filter({ $0 == "GET \(discover)" }).count >= 3 {
                        switch scenario {
                        case "disappeared": return Data("[]".utf8)
                        case "changed hardware": return Data("[\(result.replacingOccurrences(of: "10000003", with: "10000004"))]".utf8)
                        case "changed address": return Data("[\(result.replacingOccurrences(of: "10.0.0.43", with: "10.0.0.44"))]".utf8)
                        default: break
                        }
                    }
                    return Data("[\(result)]".utf8)
                case ("GET", configuration):
                    let reads = calls.filter { $0 == "GET \(configuration)" }.count
                    let posted = calls.contains("POST \(save)")
                    if posted || (scenario == "already configured" && reads >= 3) {
                        let host = scenario == "wrong saved hardware" ? saved.replacingOccurrences(of: "10000003", with: "10000007") : saved
                        return Data("{\"TunerHosts\":[\(host)]}".utf8)
                    }
                    return Data(#"{"TunerHosts":[]}"#.utf8)
                case ("POST", save):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                    XCTAssertEqual(Set(body.keys), ["Type", "Url", "DeviceId", "FriendlyName", "ImportFavoritesOnly", "AllowHWTranscoding"])
                    XCTAssertEqual(body["DeviceId"] as? String, "10000003")
                    XCTAssertEqual(body["Url"] as? String, "http://10.0.0.43")
                    XCTAssertEqual(body["FriendlyName"] as? String, "Available")
                    let response = scenario == "wrong saved hardware" ? saved.replacingOccurrences(of: "10000003", with: "10000007") : saved
                    return Data(response.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let candidates = try await client.embyDiscoverHDHomeRunTuners()
            let candidate = try XCTUnwrap(candidates.first)
            let seed = try await client.embyDiscoveredTunerSeed(for: candidate)
            let before = await trace.paths
            XCTAssertFalse(before.contains("POST \(save)"))
            var draft = seed.draft
            if scenario == "source edited" { draft.source = "http://10.0.0.77" }
            draft.importFavoritesOnly = true
            do {
                let confirmed = try await client.saveEmbyTuner(draft, using: seed, isCurrent: { scenario != "retired" })
                XCTAssertEqual(scenario, "confirmed")
                XCTAssertEqual(confirmed.id, "new-configuration")
            } catch AdministrationEmbyTunerError.discoveryChanged {
                XCTAssertTrue(["already configured", "disappeared", "changed hardware", "changed address", "source edited"].contains(scenario))
            } catch AdministrationEmbyTunerError.unconfirmed {
                XCTAssertEqual(scenario, "wrong saved hardware")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let paths = await trace.paths
            XCTAssertEqual(paths.filter { $0 == "POST \(save)" }.count,
                           ["confirmed", "wrong saved hardware"].contains(scenario) ? 1 : 0, scenario)
        }
    }

    func testEmbyHDHomeRunRemovalUsesTheExactConfigurationAndHardwareIdentity() async throws {
        let configuration = "/media/System/Configuration/livetv"
        let delete = "/media/LiveTv/TunerHosts/Delete"
        let selectedID = "hd+remove &live"
        let selected = #"{"Id":"hd+remove &live","Type":"hdhomerun","FriendlyName":"Shared name","Url":"10.0.0.30","DeviceId":"10000001"}"#
        let peer = #"{"Id":"other-hardware","Type":"hdhomerun","FriendlyName":"Shared name","Url":"10.0.0.31","DeviceId":"10000002"}"#
        let playlist = #"{"Id":"playlist","Type":"m3u","Url":"/mnt/playlist.m3u"}"#
        for scenario in ["confirmed", "response lost", "retained after response", "hardware changed",
                         "id case changed", "hardware unknown", "wrong requested kind", "profile retired", "role revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "role revoked", calls.contains("GET \(configuration)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", configuration):
                    let reads = calls.filter { $0 == "GET \(configuration)" }.count
                    var rows = [peer, playlist]
                    if !calls.contains("POST \(delete)") || scenario == "retained after response" {
                        let target: String
                        switch scenario {
                        case "hardware unknown": target = selected.replacingOccurrences(of: "10000001", with: "")
                        case "hardware changed" where reads > 1:
                            target = selected.replacingOccurrences(of: "10000001", with: "10000003")
                        case "id case changed" where reads > 1:
                            target = selected.replacingOccurrences(of: selectedID, with: selectedID.uppercased())
                        default: target = selected
                        }
                        rows.insert(target, at: 0)
                    }
                    return Data("{\"TunerHosts\":[\(rows.joined(separator: ","))]}".utf8)
                case ("POST", delete):
                    XCTAssertNil(request.httpBody)
                    let parts = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                    XCTAssertEqual(parts?.queryItems, [URLQueryItem(name: "Id", value: selectedID)])
                    if scenario != "confirmed" { throw MediaServerError.http(503) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyTunerInventory()
            let target = try XCTUnwrap(inventory.first)
            do {
                let kind: AdministrationEmbyTunerKind = scenario == "wrong requested kind" ? .m3u : .hdHomeRun
                let remaining = try await client.removeEmbyTuner(target, kind: kind, isCurrent: { scenario != "profile retired" })
                XCTAssertTrue(["confirmed", "response lost"].contains(scenario), "\(scenario)")
                XCTAssertEqual(remaining.map(\.id), ["other-hardware", "playlist"])
            } catch AdministrationEmbyTunerError.removalUnconfirmed {
                XCTAssertEqual(scenario, "retained after response")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["hardware changed", "id case changed"].contains(scenario), "\(scenario)")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["hardware unknown", "wrong requested kind"].contains(scenario), "\(scenario)")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile retired")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            }
            let calls = await trace.paths
            let posted = ["confirmed", "response lost", "retained after response"].contains(scenario)
            XCTAssertEqual(calls.filter { $0 == "POST \(delete)" }.count, posted ? 1 : 0, scenario)
            if posted {
                XCTAssertEqual(Array(calls.suffix(4)), ["GET /media/Users/current", "POST \(delete)",
                                                        "GET /media/Users/current", "GET \(configuration)"])
            }
        }
    }

    func testEmbyM3URemovalPostsOnlyTheSelectedIDAndConfirmsWithOneCompleteReadback() async throws {
        let config = "/media/System/Configuration/livetv"
        let delete = "/media/LiveTv/TunerHosts/Delete"
        let selectedID = "leave+now &exact"
        let selected = #"{"Id":"leave+now &exact","Type":"m3u","FriendlyName":"Shared Name","Url":"https://device.invalid/selected.m3u","DeviceId":"matching"}"#
        let peer = #"{"Id":"other","Type":"m3u","FriendlyName":"Shared Name","Url":"https://device.invalid/untouched.m3u"}"#
        for outcome in ["success", "lost response", "still present", "missing inventory", "malformed row", "case replacement"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"): return Self.adminPolicy
                case ("GET", config):
                    XCTAssertNil(request.url?.query)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    if !calls.contains("POST \(delete)") || outcome == "still present" {
                        return Data("{\"TunerHosts\":[\(selected),\(peer)]}".utf8)
                    }
                    switch outcome {
                    case "missing inventory": return Data(#"{"ListingProviders":[]}"#.utf8)
                    case "malformed row": return Data("{\"TunerHosts\":[null,\(peer)]}".utf8)
                    case "case replacement":
                        let alias = selected.replacingOccurrences(of: selectedID, with: selectedID.uppercased())
                        return Data("{\"TunerHosts\":[\(alias),\(peer)]}".utf8)
                    default: return Data("{\"TunerHosts\":[\(peer)]}".utf8)
                    }
                case ("POST", delete):
                    let url = try XCTUnwrap(request.url)
                    XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                                   [URLQueryItem(name: "Id", value: selectedID)])
                    XCTAssertTrue(url.absoluteString.contains("%2B"))
                    XCTAssertTrue(url.absoluteString.contains("%26"))
                    XCTAssertNil(request.httpBody)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    if outcome == "lost response" { throw URLError(.networkConnectionLost) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let configured = try await client.embyTunerInventory()
            let original = try XCTUnwrap(configured.first)
            XCTAssertEqual(original.id, selectedID)
            do {
                let remaining = try await client.removeEmbyTuner(original, kind: .m3u)
                XCTAssertTrue(["success", "lost response"].contains(outcome))
                XCTAssertEqual(remaining.map(\.id), ["other"])
                XCTAssertEqual(remaining.first?.friendlyName, "Shared Name")
            } catch AdministrationEmbyTunerError.removalUnconfirmed {
                XCTAssertTrue(["still present", "missing inventory", "malformed row", "case replacement"].contains(outcome))
            }
            let paths = await trace.paths
            XCTAssertEqual(paths, ["GET /media/Users/current", "GET \(config)", "GET /media/Users/current", "GET \(config)",
                                   "GET /media/Users/current", "POST \(delete)", "GET /media/Users/current", "GET \(config)"])
        }
    }

    func testEmbyM3URemovalRejectsRevocationRetirementAndChangedRawSourceBeforePosting() async throws {
        let config = "/media/System/Configuration/livetv"
        let delete = "/media/LiveTv/TunerHosts/Delete"
        let target = #"{"Id":"selected","Type":"m3u","FriendlyName":"Same","Url":"https://device.invalid/live.m3u?credential=original","DeviceId":"one"}"#
        for scenario in ["revoked", "retired", "source changed", "device changed", "renamed", "case collision", "case replacement", "wrong type"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "revoked", calls.contains("GET \(config)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", config):
                    var saved = target
                    if scenario == "wrong type" {
                        saved = target.replacingOccurrences(of: "m3u", with: "hdhomerun")
                    } else if calls.filter({ $0 == "GET \(config)" }).count > 1 {
                        switch scenario {
                        case "source changed": saved = target.replacingOccurrences(of: "credential=original", with: "credential=new")
                        case "device changed": saved = target.replacingOccurrences(of: #""DeviceId":"one""#, with: #""DeviceId":"two""#)
                        case "renamed": saved = target.replacingOccurrences(of: #""FriendlyName":"Same""#, with: #""FriendlyName":"Renamed""#)
                        case "case collision": saved += "," + target.replacingOccurrences(of: "selected", with: "SELECTED")
                        case "case replacement": saved = target.replacingOccurrences(of: "selected", with: "SELECTED")
                        default: break
                        }
                    }
                    return Data("{\"TunerHosts\":[\(saved)]}".utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyTunerInventory()
            let selection = try XCTUnwrap(inventory.first)
            do {
                _ = try await client.removeEmbyTuner(selection, kind: .m3u, isCurrent: { scenario != "retired" })
                XCTFail("A stale or unauthorized selection must never be removed.")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["source changed", "device changed", "renamed", "case collision", "case replacement"].contains(scenario))
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertEqual(scenario, "wrong type")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            }
            let paths = await trace.paths
            XCTAssertFalse(paths.contains("POST \(delete)"))
            XCTAssertEqual(paths.filter { $0 == "GET \(config)" }.count,
                           ["revoked", "retired", "wrong type"].contains(scenario) ? 1 : 2)
        }
    }

    func testEmbyHDHomeRunRetargetPreservesConfigurationIdentityAndConfirmsTheNewHardwareID() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let save = "/media/LiveTv/TunerHosts"
        let original = #"{"Id":"same-config","Type":"hdhomerun","Url":"10.0.0.30","FriendlyName":"Original","DeviceId":"10000001","ImportFavoritesOnly":false,"AllowHWTranscoding":false,"TunerCount":2,"FallbackMaxStreamingBitrate":20000000,"ProviderData":{"revision":1}}"#
        let fresh = original.replacingOccurrences(of: #""revision":1"#, with: #""revision":2"#)
            .replacingOccurrences(of: #""TunerCount":2"#, with: #""TunerCount":4"#)
        let returned = fresh.replacingOccurrences(of: "10.0.0.30", with: "http://10.0.0.60")
            .replacingOccurrences(of: "Original", with: "Renamed receiver")
            .replacingOccurrences(of: "10000001", with: "10000003")
            .replacingOccurrences(of: #""ImportFavoritesOnly":false"#, with: #""ImportFavoritesOnly":true"#)
            .replacingOccurrences(of: #""AllowHWTranscoding":false"#, with: #""AllowHWTranscoding":true"#)
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", types): return Data(#"[{"Id":"hdhomerun","Name":"HD Homerun"}]"#.utf8)
            case ("GET", config):
                let peer = #"{"Id":"unchanged","Type":"hdhomerun","DeviceId":"10000002","FriendlyName":"Original"}"#
                let reads = calls.filter { $0 == "GET \(config)" }.count
                let primary = calls.contains("POST \(save)") ? returned : (reads >= 3 ? fresh : original)
                return Data("{\"TunerHosts\":[\(primary),\(peer)]}".utf8)
            case ("POST", save):
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(body["Type"] as? String, "hdhomerun")
                XCTAssertEqual(body["Id"] as? String, "same-config")
                XCTAssertEqual(body["DeviceId"] as? String, "10000001")
                XCTAssertEqual(body["Url"] as? String, "http://10.0.0.60")
                XCTAssertEqual(body["FriendlyName"] as? String, "Renamed receiver")
                XCTAssertEqual(body["ImportFavoritesOnly"] as? Bool, true)
                XCTAssertEqual(body["AllowHWTranscoding"] as? Bool, true)
                XCTAssertEqual(body["TunerCount"] as? Int, 4)
                XCTAssertEqual(body["FallbackMaxStreamingBitrate"] as? Int, 20_000_000)
                XCTAssertEqual((body["ProviderData"] as? [String: Int])?["revision"], 2)
                return Data(returned.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.embyTunerInventory()
        let selected = try XCTUnwrap(inventory.first)
        let seed = try await client.embyTunerSeed(for: selected, kind: .hdHomeRun)
        var draft = seed.draft
        draft.source = "http://10.0.0.60"
        draft.friendlyName = "Renamed receiver"
        draft.importFavoritesOnly = true
        draft.allowHardwareTranscoding = true
        let edited = try await client.saveEmbyTuner(draft, using: seed)
        XCTAssertEqual(edited.id, selected.id)
        XCTAssertEqual(edited.displaySource, "http://10.0.0.60")
        XCTAssertEqual(edited.friendlyName, "Renamed receiver")
        let paths = await trace.paths
        XCTAssertEqual(paths.filter { $0.hasPrefix("POST ") }, ["POST \(save)"])
        XCTAssertEqual(Array(paths.suffix(4)), ["GET /media/Users/current", "POST \(save)",
                                                "GET /media/Users/current", "GET \(config)"])
    }

    func testEmbyHDHomeRunRequiresExactAdvertisedTypeAndConfirmedDeviceReadbackWithoutDuplicatePosts() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let save = "/media/LiveTv/TunerHosts"
        let response = #"{"Id":"created-hd","Type":"hdhomerun","DeviceId":"10000004","Url":"10.0.0.60","FriendlyName":"New receiver","ImportFavoritesOnly":true,"AllowHWTranscoding":false}"#
        for scenario in ["confirmed", "missing device", "device differs", "type removed", "invalid address", "revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let requests = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "revoked", requests.contains("GET \(types)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", types):
                    if scenario == "type removed", requests.filter({ $0 == "GET \(types)" }).count > 1 {
                        return Data(#"[{"Id":"m3u","Name":"M3U"}]"#.utf8)
                    }
                    return Data(#"[{"Id":"hdhomerun","Name":"HD Homerun"}]"#.utf8)
                case ("GET", config):
                    guard requests.contains("POST \(save)") else { return Data(#"{"TunerHosts":[]}"#.utf8) }
                    let saved = scenario == "device differs" ? response.replacingOccurrences(of: "10000004", with: "10000006") : response
                    return Data("{\"TunerHosts\":[\(saved)]}".utf8)
                case ("POST", save):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                    XCTAssertEqual(Set(body.keys), ["Type", "Url", "FriendlyName", "ImportFavoritesOnly", "AllowHWTranscoding"])
                    XCTAssertEqual(body["Type"] as? String, "hdhomerun")
                    XCTAssertEqual(body["Url"] as? String, "10.0.0.60")
                    XCTAssertEqual(body["ImportFavoritesOnly"] as? Bool, true)
                    XCTAssertEqual(body["AllowHWTranscoding"] as? Bool, false)
                    return Data((scenario == "missing device" ? response.replacingOccurrences(of: "10000004", with: "") : response).utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let seed = try await client.embyTunerSeed(kind: .hdHomeRun)
            var draft = seed.draft
            draft.source = scenario == "invalid address" ? "http://user:secret@10.0.0.60" : "10.0.0.60"
            draft.friendlyName = "New receiver"
            draft.userAgent = "Unrelated hidden M3U value"
            draft.tunerCount = "10"
            draft.importFavoritesOnly = true
            do {
                let saved = try await client.saveEmbyTuner(draft, using: seed)
                XCTAssertEqual(scenario, "confirmed")
                XCTAssertEqual(saved.id, "created-hd")
            } catch AdministrationEmbyTunerError.unconfirmed {
                XCTAssertTrue(["missing device", "device differs"].contains(scenario))
            } catch AdministrationEmbyTunerError.unavailable(let kind) {
                XCTAssertEqual(scenario, "type removed")
                XCTAssertEqual(kind, .hdHomeRun)
            } catch AdministrationEmbyTunerError.invalidHDHomeRunAddress {
                XCTAssertEqual(scenario, "invalid address")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0.hasPrefix("POST ") }.count,
                           ["confirmed", "missing device", "device differs"].contains(scenario) ? 1 : 0)
        }
    }


    func testEmbyM3UCreateAppliesOnlyVerifiedFieldsAndReadsBackItsExactNewHost() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let save = "/media/LiveTv/TunerHosts"
        let trace = EncodingConfigurationTrace()
        let returned = #"{"Id":"created-em","Type":"m3u","Url":"https://playlist.invalid/approved.m3u","FriendlyName":"Playlist","UserAgent":"Test UA","TunerCount":3,"ImportFavoritesOnly":true,"AllowHWTranscoding":true}"#
        let client = makeClient(kind: .emby) { request in
            let requests = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", types): return Data(#"[{"Id":"m3u","Name":"M3U"}]"#.utf8)
            case ("GET", config):
                let peer = #"{"Id":"peer","Type":"hdhomerun","Unknown":{"preserve":true}}"#
                let rows = requests.contains("POST \(save)") ? "\(peer),\(returned)" : peer
                return Data("{\"TunerHosts\":[\(rows)]}".utf8)
            case ("POST", save):
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["Type", "Url", "FriendlyName", "UserAgent", "TunerCount",
                                                "ImportFavoritesOnly", "AllowHWTranscoding"])
                XCTAssertEqual(body["Type"] as? String, "m3u")
                XCTAssertEqual(body["TunerCount"] as? Int, 3)
                XCTAssertEqual(body["Url"] as? String, "https://playlist.invalid/approved.m3u")
                XCTAssertEqual(body["FriendlyName"] as? String, "Playlist")
                XCTAssertEqual(body["UserAgent"] as? String, "Test UA")
                XCTAssertEqual(body["ImportFavoritesOnly"] as? Bool, true)
                XCTAssertEqual(body["AllowHWTranscoding"] as? Bool, true)
                return Data(returned.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let seed = try await client.embyTunerSeed(kind: .m3u)
        var draft = seed.draft
        draft.source = " https://playlist.invalid/approved.m3u "
        draft.friendlyName = "Playlist"
        draft.userAgent = "Test UA"
        draft.tunerCount = "3"
        draft.importFavoritesOnly = true
        draft.allowHardwareTranscoding = true
        let newTuner = try await client.saveEmbyTuner(draft, using: seed)
        XCTAssertEqual(newTuner.id, "created-em")
        let tracePaths = await trace.paths
        XCTAssertEqual(tracePaths.filter { $0.hasPrefix("POST ") }, ["POST \(save)"])
        XCTAssertEqual(Array(tracePaths.suffix(4)), ["GET /media/Users/current", "POST \(save)",
                                                    "GET /media/Users/current", "GET \(config)"])
    }

    func testEmbyM3UEditMergesFreshUnknownFieldsAndRefusesConflictsOrReplacementIdentities() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let save = "/media/LiveTv/TunerHosts"
        let original = #"{"Id":"em-selected","Type":"m3u","Url":"/fixture/original.m3u","FriendlyName":"Original","UserAgent":"Existing agent","TunerCount":1,"DeviceId":null,"AllowStreamSharing":true,"Future":{"revision":1}}"#
        let freshest = original.replacingOccurrences(of: #""revision":1"#, with: #""revision":2"#)
            .replacingOccurrences(of: #""AllowStreamSharing":true"#, with: #""AllowStreamSharing":false"#)
        let edited = freshest.replacingOccurrences(of: #""FriendlyName":"Original""#, with: #""FriendlyName":"Renamed""#)

        for scenario in ["merge", "already applied", "dirty conflict", "case replacement", "case duplicate", "type disappeared", "no edit", "wrong readback"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"): return Self.adminPolicy
                case ("GET", types):
                    let available = scenario != "type disappeared" || calls.filter { $0 == "GET \(types)" }.count == 1
                    return Data((available ? #"[{"Id":"m3u","Name":"M3U"}]"# : "[]").utf8)
                case ("GET", config):
                    let readCount = calls.filter { $0 == "GET \(config)" }.count
                    var row = original
                    if calls.contains("POST \(save)") {
                        row = scenario == "wrong readback" ? freshest : edited
                    } else if readCount >= 3 {
                        switch scenario {
                        case "already applied": row = edited
                        case "dirty conflict": row = freshest.replacingOccurrences(of: "Original", with: "Concurrent name")
                        case "case replacement": row = freshest.replacingOccurrences(of: "em-selected", with: "EM-SELECTED")
                        case "case duplicate":
                            row = freshest + "," + freshest.replacingOccurrences(of: "em-selected", with: "EM-SELECTED")
                        default: row = freshest
                        }
                    }
                    return Data("{\"TunerHosts\":[\(row),{\"Id\":\"peer\",\"Type\":\"hdhomerun\"}]}".utf8)
                case ("POST", save):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                    XCTAssertEqual(body["Id"] as? String, "em-selected")
                    XCTAssertEqual(body["FriendlyName"] as? String, "Renamed")
                    XCTAssertEqual(body["AllowStreamSharing"] as? Bool, false)
                    XCTAssertEqual((body["Future"] as? [String: Int])?["revision"], 2)
                    XCTAssertTrue(body["DeviceId"] is NSNull)
                    return Data(edited.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyTunerInventory()
            let seed = try await client.embyTunerSeed(for: try XCTUnwrap(inventory.first), kind: .m3u)
            var draft = seed.draft
            if scenario != "no edit" { draft.friendlyName = "Renamed" }
            do {
                let confirmed = try await client.saveEmbyTuner(draft, using: seed)
                XCTAssertTrue(["merge", "already applied", "no edit"].contains(scenario))
                XCTAssertEqual(confirmed.id, "em-selected")
                XCTAssertEqual(confirmed.friendlyName, scenario == "no edit" ? "Original" : "Renamed")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["dirty conflict", "case replacement", "case duplicate"].contains(scenario))
            } catch AdministrationEmbyTunerError.unavailable(.m3u) {
                XCTAssertEqual(scenario, "type disappeared")
            } catch AdministrationEmbyTunerError.unconfirmed {
                XCTAssertEqual(scenario, "wrong readback")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(save)" }.count, ["merge", "wrong readback"].contains(scenario) ? 1 : 0)
        }
    }

    func testEmbyM3USaveRefusesInvalidValuesRetiredProfilesAndRevokedAdministrators() async throws {
        let types = "/media/LiveTv/TunerHosts/Types"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"):
                return calls.contains("GET \(types)") ? Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) : Self.adminPolicy
            case ("GET", types): return Data(#"[{"Id":"m3u","Name":"M3U"}]"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let seed = try await client.embyTunerSeed(kind: .m3u)
        var draft = seed.draft
        draft.source = "ftp://invalid.example/guide.m3u"
        do {
            _ = try await client.saveEmbyTuner(draft, using: seed)
            XCTFail("This tuner accepts a server file path or an HTTP(S) URL.")
        } catch AdministrationEmbyTunerError.invalidSource {}
        draft.source = "/fixture/validated.m3u"
        draft.tunerCount = "-1"
        do {
            _ = try await client.saveEmbyTuner(draft, using: seed)
            XCTFail("A negative simultaneous connection limit must not reach the server.")
        } catch AdministrationEmbyTunerError.invalidCount {}
        draft.tunerCount = "0"
        do {
            _ = try await client.saveEmbyTuner(draft, using: seed, isCurrent: { false })
            XCTFail("A retired profile must not reach an Emby tuner endpoint.")
        } catch is CancellationError {}
        do {
            _ = try await client.saveEmbyTuner(draft, using: seed)
            XCTFail("A revoked administrator must not reach an Emby tuner endpoint.")
        } catch MediaServerError.http(403) {}
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/current", "GET \(types)", "GET /media/Users/current"])
    }

    func testEmbyTunerInventoryReadsOnlyTheNamedConfigurationAndSanitizesDisplaySources() async throws {
        let config = "/media/System/Configuration/livetv"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current":
                return Self.adminPolicy
            case config:
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"""
                    {"TunerHosts":[
                        {"Id":"playlist","Type":"m3u","FriendlyName":" Existing Emby playlist ",
                         "Url":"https://private-user:private-password@device.invalid/guide.m3u?token=private-query#private-fragment"},
                        {"Id":"network","Type":"hdhomerun","Url":"http://tuner.invalid/"},
                        {"Id":"future","Type":"new-type","Url":"/var/media/guide.m3u"},
                        {"FriendlyName":"Incomplete row"},null
                    ],"ListingProviders":[{"Id":"unrelated","Type":"m3u","FriendlyName":"Unrelated guide"}]}
                    """#.utf8)
            default:
                throw MediaServerError.http(404)
            }
        }
        let inventory = try await client.embyTunerInventory()
        XCTAssertEqual(inventory.map(\.id), ["playlist", "network", "future"])
        XCTAssertEqual(inventory.map(\.type), ["m3u", "hdhomerun", "new-type"])
        XCTAssertEqual(inventory.first?.friendlyName, "Existing Emby playlist")
        XCTAssertEqual(inventory.map(\.displaySource), ["https://device.invalid/guide.m3u", "http://tuner.invalid/", "/var/media/guide.m3u"])
        let paths = await trace.paths
        XCTAssertEqual(paths, ["GET /media/Users/current", "GET \(config)"])
    }

    func testEmbyAdvertisedTunerTypesPreserveProviderLabelsAndExactSeparateScope() async throws {
        let types = "/media/LiveTv/TunerHosts/Types"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            try Self.assertReadRequest(request)
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current":
                return Self.adminPolicy
            case types:
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"""
                    [{"Id":"hdhomerun","Name":"HD Homerun"},{"Id":"m3u","Name":"M3U"},
                     {"Id":"m3u","Name":"Duplicate ignored"},{"Id":"provider","Name":" "},{"Name":"Missing ID"},null]
                    """#.utf8)
            default:
                throw MediaServerError.http(404)
            }
        }
        let options = try await client.embyAdvertisedTunerTypes()
        XCTAssertEqual(options.map(\.id), ["hdhomerun", "m3u", "provider"])
        XCTAssertEqual(options.map(\.name), ["HD Homerun", "M3U", "provider"])
        let paths = await trace.paths
        XCTAssertEqual(paths, ["GET /media/Users/current", "GET \(types)"])
    }

    func testEmbyTunerReadsKeepEmptyInventoryAndUnsupportedOrMalformedTypesDistinct() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let empty = makeClient(kind: .emby) { request in
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case config: return Data(#"{"TunerHosts":[]}"#.utf8)
            case types: return Data("[]".utf8)
            default: throw MediaServerError.http(404)
            }
        }
        let noTuners = try await empty.embyTunerInventory()
        let noTypes = try await empty.embyAdvertisedTunerTypes()
        XCTAssertTrue(noTuners.isEmpty && noTypes.isEmpty)

        let malformed = makeClient(kind: .emby) { request in
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case config: return Data(#"{"TunerHosts":{"Id":"wrong shape"}}"#.utf8)
            case types: throw MediaServerError.http(404)
            default: throw MediaServerError.invalidResponse
            }
        }
        do {
            _ = try await malformed.embyTunerInventory()
            XCTFail("A malformed tuner configuration should surface a read error.")
        } catch MediaServerError.invalidResponse {}
        do {
            _ = try await malformed.embyAdvertisedTunerTypes()
            XCTFail("The client must preserve the server's unavailable type catalogue.")
        } catch MediaServerError.http(404) {}

        let malformedTypeCatalogue = makeClient(kind: .emby) { request in
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case types: return Data(#"{"Items":[]}"#.utf8)
            default: throw MediaServerError.http(404)
            }
        }
        do {
            _ = try await malformedTypeCatalogue.embyAdvertisedTunerTypes()
            XCTFail("A malformed type catalogue must surface a read error.")
        } catch MediaServerError.invalidResponse {}
    }

    func testEmbyTunerReadsRefuseAnotherProviderRetiredProfileAndRevokedAdministrator() async throws {
        let retiredTrace = EncodingConfigurationTrace()
        let retired = makeClient(kind: .emby) { request in
            await retiredTrace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await retired.embyTunerInventory(isCurrent: { false })
            XCTFail("The retired profile must not send a tuner inventory request.")
        } catch is CancellationError {}
        do {
            _ = try await retired.embyAdvertisedTunerTypes(isCurrent: { false })
            XCTFail("The retired profile must not send a tuner type request.")
        } catch is CancellationError {}
        let retiredPaths = await retiredTrace.paths
        XCTAssertTrue(retiredPaths.isEmpty)

        let deniedTrace = EncodingConfigurationTrace()
        let denied = makeClient(kind: .emby) { request in
            await deniedTrace.record(request)
            XCTAssertEqual(request.url?.path, "/media/Users/current")
            return Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
        }
        do {
            _ = try await denied.embyTunerInventory()
            XCTFail("A disabled administrator must not read the tuner inventory.")
        } catch MediaServerError.http(403) {}
        do {
            _ = try await denied.embyAdvertisedTunerTypes()
            XCTFail("A disabled administrator must not read the tuner types.")
        } catch MediaServerError.http(403) {}
        let deniedPaths = await deniedTrace.paths
        XCTAssertEqual(deniedPaths, ["GET /media/Users/current", "GET /media/Users/current"])

        let otherTrace = EncodingConfigurationTrace()
        let other = makeClient(kind: .jellyfin) { request in
            await otherTrace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await other.embyTunerInventory()
            XCTFail("The Emby inventory must only be opened on an Emby server.")
        } catch AdministrationConfigurationError.unsupported {}
        do {
            _ = try await other.embyAdvertisedTunerTypes()
            XCTFail("The Emby type catalogue must only be opened on an Emby server.")
        } catch AdministrationConfigurationError.unsupported {}
        let otherPaths = await otherTrace.paths
        XCTAssertTrue(otherPaths.isEmpty)
    }

    func testJellyfinSchedulesDirectCountriesUseTheExactScopedRegionalCatalogue() async throws {
        let countries = "/media/LiveTv/ListingProviders/SchedulesDirect/Countries"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"):
                return Self.adminPolicy
            case ("GET", countries):
                XCTAssertNil(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"""
                {"NorthAmerica":[{"shortName":"USA","fullName":"United States"},{"shortName":"CAN","fullName":"Canada"},
                                 {"shortName":"CAN","fullName":"Canada"},{"shortName":"!!!!","fullName":"Invalid code"}],
                 "LatinAmerica":[{"shortName":"MEX","fullName":"Mexico"},{"shortName":"ABC","fullName":""}],
                 "ZZZ":[{"shortName":"ZZZ","fullName":"Test region"}],"InvalidRegion":{"shortName":"BAD","fullName":"Invalid region"}}
                """#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let available = try await client.jellyfinSchedulesDirectCountries()
        XCTAssertEqual(available.map(\.id), ["CAN", "MEX", "USA"])
        XCTAssertEqual(available.map(\.name), ["Canada", "Mexico", "United States"])
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(countries)"])
    }

    func testJellyfinSchedulesDirectLineupsReadTheExactSavedProviderWithoutSendingItsCredentials() async throws {
        let config = "/media/System/Configuration/livetv"
        let lineups = "/media/LiveTv/ListingProviders/Lineups"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"):
                return Self.adminPolicy
            case ("GET", config):
                return Data(#"""
                {"TunerHosts":[],"ListingProviders":[
                    {"Id":"sd one+live","Type":"SchedulesDirect","Username":"login-sentinel","Password":"password-sentinel",
                     "Country":"CAN","ZipCode":" M5V 2T6 ","ListingsId":"CAN-OTA-1"},
                    {"Id":"sd-peer","Type":"SchedulesDirect","Country":"USA","ZipCode":"90210","ListingsId":"USA-other"}
                ]}
                """#.utf8)
            case ("GET", lineups):
                XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems,
                               [URLQueryItem(name: "Id", value: "sd one+live"),
                                URLQueryItem(name: "Location", value: "M5V 2T6"), URLQueryItem(name: "Country", value: "CAN")])
                XCTAssertNil(request.httpBody)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"""
                [{"Id":"CAN-OTA-1","Name":"Toronto Antenna"},{"Id":"CAN-CABLE-2","Name":"Toronto Cable"},
                 {"Id":"CAN-CABLE-2","Name":"Duplicate"},{"Id":"CAN-FALLBACK","Name":""},{"Name":"Missing identity"}]
                """#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.jellyfinGuideDataInventory()
        let provider = try XCTUnwrap(inventory.providers.first)
        let found = try await client.jellyfinSchedulesDirectLineups(for: provider)
        XCTAssertEqual(found.settings.country, "CAN")
        XCTAssertEqual(found.settings.postalCode, "M5V 2T6")
        XCTAssertEqual(found.settings.listingsID, "CAN-OTA-1")
        XCTAssertTrue(found.settings.hasStoredLogin)
        XCTAssertEqual(found.options?.map(\.id), ["CAN-OTA-1", "CAN-CABLE-2", "CAN-FALLBACK"])
        XCTAssertEqual(found.options?.map(\.name), ["Toronto Antenna", "Toronto Cable", "CAN-FALLBACK"])
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "GET \(config)",
                               "GET /media/Users/Me", "GET \(lineups)"])
    }

    func testJellyfinSchedulesDirectRefusesRetiredRevokedReplacedAndAmbiguousProviderReads() async throws {
        let config = "/media/System/Configuration/livetv"
        let lineups = "/media/LiveTv/ListingProviders/Lineups"
        let original = #"{"Id":"sd-choice","Type":"SchedulesDirect","Country":"USA","ZipCode":"90210","Username":"fixture","Password":"fixture"}"#
        for scenario in ["revoked", "retired", "replaced", "case collision", "different casing", "no login", "invalid postal"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", calls.contains("GET \(config)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", config):
                    var provider = original
                    if calls.filter({ $0 == "GET \(config)" }).count > 1 {
                        switch scenario {
                        case "replaced": provider = original.replacingOccurrences(of: "SchedulesDirect", with: "xmltv")
                        case "different casing": provider = original.replacingOccurrences(of: "sd-choice", with: "SD-CHOICE")
                        case "case collision": provider = original + "," + original.replacingOccurrences(of: "sd-choice", with: "SD-CHOICE")
                        case "no login": provider = original.replacingOccurrences(of: #""Password":"fixture""#, with: #""Password":"""#)
                        case "invalid postal": provider = original.replacingOccurrences(of: "90210", with: "invalid/location")
                        default: break
                        }
                    }
                    return Data("{\"ListingProviders\":[\(provider)],\"TunerHosts\":[]}".utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.jellyfinGuideDataInventory()
            let provider = try XCTUnwrap(inventory.providers.first)
            do {
                let result = try await client.jellyfinSchedulesDirectLineups(for: provider, isCurrent: { scenario != "retired" })
                XCTAssertTrue(["no login", "invalid postal"].contains(scenario))
                XCTAssertNil(result.options)
                if scenario == "no login" { XCTAssertFalse(result.settings.hasStoredLogin) }
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["replaced", "case collision", "different casing"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("GET \(lineups)"))
            XCTAssertFalse(calls.contains { $0.hasPrefix("POST ") })
        }

        let trace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await trace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await emby.jellyfinSchedulesDirectCountries()
            XCTFail("An Emby provider must use its separately supported guide catalogue")
        } catch AdministrationConfigurationError.unsupported {}
        let calls = await trace.paths
        XCTAssertTrue(calls.isEmpty)
    }

    func testJellyfinXMLTVRemovalTargetsTheExactProviderAndReadsBackTheRemainingPeer() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        let chosen = "guide+& exact"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", config):
                let peer = ["Id": "another", "Type": "xmltv", "Path": "/same.xml"]
                let selected = ["Id": chosen, "Type": "xmltv", "Path": "/same.xml"]
                let entries = calls.contains("DELETE \(providers)") ? [peer] : [selected, peer]
                return try JSONSerialization.data(withJSONObject: ["ListingProviders": entries])
            case ("DELETE", providers):
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "id", value: chosen)])
                XCTAssertEqual(components?.percentEncodedQuery, "id=guide%2B%26%20exact")
                XCTAssertNil(request.httpBody)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let inventory = try await client.jellyfinGuideDataInventory()
        XCTAssertEqual(inventory.providers.map(\.displaySource), ["/same.xml", "/same.xml"])
        let selected = try XCTUnwrap(inventory.providers.first)
        let remaining = try await client.removeJellyfinXMLTVGuideProvider(selected)
        XCTAssertEqual(remaining.providers.map(\.id), ["another"])
        let calls = await trace.paths
        XCTAssertEqual(calls, [
            "GET /media/Users/Me", "GET \(config)",
            "GET /media/Users/Me", "GET \(config)",
            "GET /media/Users/Me", "DELETE \(providers)",
            "GET /media/Users/Me", "GET \(config)",
        ])
    }

    func testJellyfinXMLTVRemovalRejectsRevokedRetiredReplacedAndDuplicateSelections() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        for scenario in ["revoked", "retired", "replaced", "duplicate", "missing"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(config)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", reads == 2 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", config):
                    var rows = [["Id": "selected", "Type": "xmltv", "Path": "/source.xml"]]
                    if reads == 2 {
                        switch scenario {
                        case "retired": await scope.retire()
                        case "replaced": rows[0]["Path"] = "/replacement.xml"
                        case "duplicate": rows.append(rows[0])
                        case "missing": rows = []
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: ["ListingProviders": rows])
                default: throw MediaServerError.invalidResponse
                }
            }
            let initial = try await client.jellyfinGuideDataInventory(isCurrent: { scope.current })
            let selected = try XCTUnwrap(initial.providers.first)
            do {
                _ = try await client.removeJellyfinXMLTVGuideProvider(selected, isCurrent: { scope.current })
                XCTFail("Removal requires the same authorized XMLTV provider: \(scenario).")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["replaced", "duplicate", "missing"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("DELETE \(providers)"))
        }
    }

    func testJellyfinXMLTVRemovalReconcilesUncertainRepliesWithoutAnotherDelete() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        for scenario in ["still-present", "lost-response", "malformed-inventory", "readback-unavailable"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", config):
                    if calls.contains("DELETE \(providers)") {
                        switch scenario {
                        case "lost-response": return Data(#"{"ListingProviders":[]}"#.utf8)
                        case "malformed-inventory": return Data(#"{}"#.utf8)
                        case "readback-unavailable": throw URLError(.cannotConnectToHost)
                        default: break
                        }
                    }
                    return Data(#"{"ListingProviders":[{"Id":"selected","Type":"xmltv","Path":"/source.xml"}]}"#.utf8)
                case ("DELETE", providers):
                    if scenario == "lost-response" { throw URLError(.timedOut) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let initial = try await client.jellyfinGuideDataInventory()
            let selected = try XCTUnwrap(initial.providers.first)
            do {
                let remaining = try await client.removeJellyfinXMLTVGuideProvider(selected)
                XCTAssertEqual(scenario, "lost-response")
                XCTAssertTrue(remaining.providers.isEmpty)
            } catch AdministrationJellyfinGuideError.removalUnconfirmed {
                XCTAssertNotEqual(scenario, "lost-response")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "DELETE \(providers)" }.count, 1)
            XCTAssertEqual(calls.filter { $0 == "GET \(config)" }.count, 3)
        }
    }

    func testXMLTVRemovalRejectsEmbyAndOtherGuideTypesBeforeTransport() async throws {
        let config = "/media/System/Configuration/livetv"
        let trace = EncodingConfigurationTrace()
        let jellyfin = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case config:
                return Data(#"{"ListingProviders":[{"Id":"xmltv","Type":"xmltv","Path":"/media.xml"},{"Id":"sd","Type":"SchedulesDirect"}]}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await jellyfin.jellyfinGuideDataInventory()
        let unsupported = try XCTUnwrap(inventory.providers.last)
        do {
            _ = try await jellyfin.removeJellyfinXMLTVGuideProvider(unsupported)
            XCTFail("A different guide type must not use the XMLTV removal action.")
        } catch AdministrationConfigurationError.unsupported {}
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(config)"])

        let forbidden = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await forbidden.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            let selected = try XCTUnwrap(inventory.providers.first)
            _ = try await emby.removeJellyfinXMLTVGuideProvider(selected)
            XCTFail("Emby must not issue Jellyfin guide deletion.")
        } catch AdministrationConfigurationError.unsupported {}
        let embyCalls = await forbidden.paths
        XCTAssertTrue(embyCalls.isEmpty)
    }

    func testEmbyXMLTVRemovalPostsExactIDAndReconcilesWithOneAuthorizedReadback() async throws {
        let configuration = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        let delete = "/media/LiveTv/ListingProviders/Delete"
        let id = "remove+guide &live"
        let selected = #"{"Id":"remove+guide &live","Type":"xmltv","Path":"https://guide.invalid/selected.xml?key=private"}"#
        let peer = #"{"Id":"xmltv-peer","Type":"xmltv","Path":"/feeds/peer.xml"}"#
        let independent = #"{"Id":"emby-guide","Type":"embygn","ListingsId":"Independent lineup"}"#
        for scenario in ["acknowledged", "lost applied", "lost retained", "invalid readback", "case alias remains",
                         "write denied", "readback revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let attempted = calls.contains("POST \(delete)")
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "readback revoked", attempted {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", available):
                    return Data(#"[{"Id":"xmltv"}]"#.utf8)
                case ("GET", configuration):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    if scenario == "invalid readback", attempted { return Data(#"{"ListingProviders":null}"#.utf8) }
                    var rows = [peer, independent]
                    if !attempted || scenario == "lost retained" { rows.insert(selected, at: 0) }
                    if attempted && scenario == "case alias remains" {
                        rows.append(selected.replacingOccurrences(of: id, with: id.uppercased()))
                    }
                    return Data("{\"ListingProviders\":[\(rows.joined(separator: ","))]}".utf8)
                case ("POST", delete):
                    let parts = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                    XCTAssertEqual(parts?.queryItems, [URLQueryItem(name: "Id", value: id)])
                    XCTAssertNil(request.httpBody)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                    if ["lost applied", "lost retained"].contains(scenario) { throw MediaServerError.http(503) }
                    if scenario == "write denied" { throw MediaServerError.http(403) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyGuideInventory()
            let target = try XCTUnwrap(inventory.configured.first)
            do {
                let remaining = try await client.removeEmbyXMLTVGuide(target)
                XCTAssertTrue(["acknowledged", "lost applied"].contains(scenario), scenario)
                XCTAssertEqual(remaining.map(\.id), ["xmltv-peer", "emby-guide"])
                XCTAssertEqual(remaining.first?.displaySource, "/feeds/peer.xml")
            } catch AdministrationJellyfinGuideError.removalUnconfirmed {
                XCTAssertTrue(["lost retained", "invalid readback", "case alias remains"].contains(scenario), scenario)
            } catch MediaServerError.http(403) {
                XCTAssertTrue(["write denied", "readback revoked"].contains(scenario), scenario)
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(delete)" }, ["POST \(delete)"])
            XCTAssertEqual(calls.filter { $0 == "GET \(configuration)" }.count,
                           ["write denied", "readback revoked"].contains(scenario) ? 2 : 3, scenario)
            XCTAssertEqual(calls.filter { $0 == "GET \(available)" }.count, 1)
        }
    }

    func testEmbyXMLTVRemovalRequiresAnIdentifiableConfiguredPath() async throws {
        let configuration = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        for path in ["null", "42", #""   ""#] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case "/media/Users/current": return Self.adminPolicy
                case available: return Data(#"[{"Id":"xmltv"}]"#.utf8)
                case configuration:
                    let reads = calls.filter { $0 == "GET \(configuration)" }.count
                    let listingsID = reads == 1 ? "display-only-before" : "display-only-after"
                    let row = #"{"Id":"unverified-xmltv","Type":"xmltv","Path":\#(path),"ListingsId":"\#(listingsID)"}"#
                    return Data(#"{"ListingProviders":[\#(row)]}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyGuideInventory()
            let original = try XCTUnwrap(inventory.configured.first)
            XCTAssertEqual(original.displaySource, "display-only-before")
            do {
                _ = try await client.removeEmbyXMLTVGuide(original)
                XCTFail("A display fallback does not verify the configured XMLTV source.")
            } catch AdministrationConfigurationError.changed {
                // No removal request may be sent for an unverifiable XMLTV path.
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "GET \(configuration)" }.count, 1)
            XCTAssertTrue(calls.allSatisfy { $0.hasPrefix("GET ") })
        }
    }

    func testEmbyXMLTVRemovalRefusesChangedOrUnscopedProvidersBeforeWriting() async throws {
        let configuration = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        let selected = #"{"Id":"selected","Type":"xmltv","Path":"https://guide.invalid/source.xml?key=old"}"#
        for scenario in ["retired", "revoked", "changed source", "changed type", "wrong type", "case replacement", "collision", "malformed"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case "/media/Users/current":
                    if scenario == "revoked", calls.contains("GET \(available)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case available:
                    return Data(#"[{"Id":"xmltv"}]"#.utf8)
                case configuration:
                    let reads = calls.filter { $0 == "GET \(configuration)" }.count
                    var row = selected
                    if scenario == "wrong type" || (scenario == "changed type" && reads > 1) {
                        row = row.replacingOccurrences(of: #""Type":"xmltv""#, with: #""Type":"embygn""#)
                    } else if reads > 1 {
                        switch scenario {
                        case "changed source": row = row.replacingOccurrences(of: "key=old", with: "key=new")
                        case "case replacement": row = row.replacingOccurrences(of: "selected", with: "SELECTED")
                        case "collision": row += "," + row.replacingOccurrences(of: "selected", with: "SELECTED")
                        case "malformed": return Data(#"{"ListingProviders":[{"Type":"xmltv"}]}"#.utf8)
                        default: break
                        }
                    }
                    return Data("{\"ListingProviders\":[\(row)]}".utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyGuideInventory()
            let target = try XCTUnwrap(inventory.configured.first)
            do {
                _ = try await client.removeEmbyXMLTVGuide(target, isCurrent: { scenario != "retired" })
                XCTFail("A changed, retired or unauthorized target must remain configured.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertEqual(scenario, "wrong type")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["changed source", "changed type", "case replacement", "collision"].contains(scenario), scenario)
            } catch MediaServerError.invalidResponse {
                XCTAssertEqual(scenario, "malformed")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertTrue(calls.allSatisfy { $0.hasPrefix("GET ") })
            XCTAssertEqual(calls.filter { $0 == "GET \(configuration)" }.count,
                           ["retired", "revoked", "wrong type"].contains(scenario) ? 1 : 2, scenario)
        }
    }

    func testEmbyXMLTVCreateUsesAdvertisedDefaultsAndExactAuthorizedReadback() async throws {
        let configured = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        let defaults = "/media/LiveTv/ListingProviders/Default"
        let save = "/media/LiveTv/ListingProviders"
        let trace = EncodingConfigurationTrace()
        let created = #"{"Id":"created","Type":"xmltv","Path":"/feeds/guide.xml","MovieCategories":["Film","Feature"],"KidsCategories":[],"NewsCategories":[],"SportsCategories":[],"ChannelMappings":[],"EnableAllTuners":true,"EnabledTuners":[],"TvgShiftTicks":90}"#
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            if request.url?.path != "/media/Users/current" { XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store") }
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", available): return Data(#"[{"Id":"xmltv","Name":"XmlTV"}]"#.utf8)
            case ("GET", defaults):
                return Data(#"{"Id":null,"ChannelMappings":[],"EnableAllTuners":true,"EnabledTuners":[],"TvgShiftTicks":90}"#.utf8)
            case ("GET", configured):
                return Data((calls.contains("POST \(save)") ? "{\"ListingProviders\":[\(created)]}" : #"{"ListingProviders":[]}"#).utf8)
            case ("POST", save):
                let parts = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                XCTAssertEqual(parts?.queryItems, [URLQueryItem(name: "ValidateListings", value: "true")])
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertNil(body["Id"])
                XCTAssertEqual(body["Type"] as? String, "xmltv")
                XCTAssertEqual(body["Path"] as? String, "/feeds/guide.xml")
                XCTAssertEqual(body["MovieCategories"] as? [String], ["Film", "Feature"])
                XCTAssertTrue(body["MoviePrefix"] is NSNull)
                XCTAssertEqual(body["EnableAllTuners"] as? Bool, true)
                XCTAssertEqual(body["EnabledTuners"] as? [String], [])
                XCTAssertEqual(body["ChannelMappings"] as? [[String: String]], [])
                XCTAssertEqual(body["TvgShiftTicks"] as? Int, 90)
                return Data(created.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let seed = try await client.embyXMLTVGuideSeed()
        let staged = await trace.paths
        XCTAssertFalse(staged.contains("POST \(save)"))
        var draft = seed.draft
        draft.path = "/feeds/guide.xml"
        draft.movieCategories = "Film | Feature"
        let saved = try await client.saveEmbyXMLTVGuide(draft, using: seed)
        XCTAssertEqual(saved.id, "created")
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0 == "POST \(save)" }, ["POST \(save)"])
        XCTAssertEqual(Array(calls.suffix(4)), ["GET /media/Users/current", "POST \(save)",
                                                "GET /media/Users/current", "GET \(configured)"])
    }

    func testEmbyXMLTVEditRejectsWrongScopeAndPreservesFreshProviderFields() async throws {
        let configured = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        let save = "/media/LiveTv/ListingProviders"
        let original = #"{"Id":"selected","Type":"xmltv","Path":"/feeds/old.xml","EnableAllTuners":false,"EnabledTuners":["a"],"ChannelMappings":[{"Name":"old"}],"UnknownSettings":{"revision":1}}"#
        let fresh = original.replacingOccurrences(of: #""revision":1"#, with: #""revision":2"#)
            .replacingOccurrences(of: #""Name":"old""#, with: #""Name":"fresh""#)
        let edited = fresh.replacingOccurrences(of: "/feeds/old.xml", with: "/feeds/new.xml")
        for scenario in ["confirmed", "role revoked", "retired", "type no longer advertised", "case collision",
                         "case replacement", "source replaced", "unconfirmed readback"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "role revoked", calls.filter({ $0 == "GET \(configured)" }).count >= 2 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", available):
                    if scenario == "type no longer advertised", calls.filter({ $0 == "GET \(available)" }).count >= 3 {
                        return Data(#"[{"Id":"embygn"}]"#.utf8)
                    }
                    return Data(#"[{"Id":"xmltv"}]"#.utf8)
                case ("GET", configured):
                    let reads = calls.filter { $0 == "GET \(configured)" }.count
                    let peer = #"{"Id":"peer","Type":"xmltv","Path":"/feeds/peer.xml"}"#
                    let rows: String
                    if calls.contains("POST \(save)") {
                        rows = scenario == "unconfirmed readback" ? fresh : edited
                    } else if reads >= 3 {
                        switch scenario {
                        case "case collision": rows = fresh + "," + fresh.replacingOccurrences(of: "selected", with: "SELECTED")
                        case "case replacement": rows = fresh.replacingOccurrences(of: "selected", with: "SELECTED")
                        case "source replaced": rows = fresh.replacingOccurrences(of: "/feeds/old.xml", with: "/feeds/different.xml")
                        default: rows = fresh
                        }
                    } else {
                        rows = original
                    }
                    return Data("{\"ListingProviders\":[\(rows),\(peer)]}".utf8)
                case ("POST", save):
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                    XCTAssertEqual(body["Id"] as? String, "selected")
                    XCTAssertEqual(body["Path"] as? String, "/feeds/new.xml")
                    XCTAssertEqual(body["EnableAllTuners"] as? Bool, false)
                    XCTAssertEqual(body["EnabledTuners"] as? [String], ["a"])
                    XCTAssertEqual((body["ChannelMappings"] as? [[String: String]])?.first?["Name"], "fresh")
                    XCTAssertEqual((body["UnknownSettings"] as? [String: Int])?["revision"], 2)
                    return Data(edited.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.embyGuideInventory()
            let originalRow = try XCTUnwrap(inventory.configured.first)
            let seed = try await client.embyXMLTVGuideSeed(for: originalRow)
            var draft = seed.draft
            draft.path = "/feeds/new.xml"
            do {
                let saved = try await client.saveEmbyXMLTVGuide(draft, using: seed, isCurrent: { scenario != "retired" })
                XCTAssertEqual(scenario, "confirmed")
                XCTAssertEqual(saved.id, originalRow.id)
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["type no longer advertised", "case collision", "case replacement", "source replaced"].contains(scenario))
            } catch AdministrationJellyfinGuideError.unconfirmed {
                XCTAssertEqual(scenario, "unconfirmed readback")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(save)" }.count,
                           ["confirmed", "unconfirmed readback"].contains(scenario) ? 1 : 0, scenario)
        }
    }

    func testEmbyGuideInventoryReadsNamedConfigurationAndExactAdvertisedTypesOnly() async throws {
        let configuration = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            _ = await trace.record(request)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.url?.query)
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case configuration:
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"""
                {"TunerHosts":[{"Id":"unrelated"}],"ListingProviders":[
                  {"Id":"xmltv-config","Type":"XMLTV","Path":"https://user:password@guide.invalid/schedule.xml?key=secret#private"},
                  {"Id":"guide-config","Type":"embygn","Path":"","ListingsId":"Fixture Lineup"},
                  {"Id":"custom-config","Type":"custom-guide","Path":"/srv/guide.xml"},
                  {"Type":"unidentified"},
                  false
                ]}
                """#.utf8)
            case available:
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"""
                [
                  {"Name":"Emby Guide Data","Id":"embygn","SetupUrl":"configurationpage?name=secret"},
                  {"Name":"XmlTV","Id":"xmltv","SetupUrl":"configurationpage?name=xmltv"},
                  {"Name":"Repeated","Id":"xmltv"},
                  {"Name":"Unknown","Id":"unsupported"},
                  {"Name":"Unknown"}
                ]
                """#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.embyGuideInventory()
        XCTAssertEqual(inventory.configured.map(\.id), ["xmltv-config", "guide-config", "custom-config"])
        XCTAssertEqual(inventory.configured.map(\.type), ["XMLTV", "embygn", "custom-guide"])
        XCTAssertEqual(inventory.configured.map(\.displaySource), ["https://guide.invalid/schedule.xml", "Fixture Lineup", "/srv/guide.xml"])
        XCTAssertEqual(inventory.advertised, [.embyGuideData, .xmltv])
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/current", "GET \(configuration)", "GET /media/Users/current", "GET \(available)"])
    }

    func testEmbyGuideInventoryDistinguishesEmptyMalformedRetiredAndRevokedReads() async throws {
        let configuration = "/media/System/Configuration/livetv"
        let available = "/media/LiveTv/ListingProviders/Available"
        for scenario in ["empty", "missing", "null", "malformed configuration", "malformed availability", "retired", "revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url?.path {
                case "/media/Users/current":
                    if scenario == "revoked", calls.contains("GET \(configuration)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case configuration:
                    switch scenario {
                    case "missing": return Data("{}".utf8)
                    case "null": return Data(#"{"ListingProviders":null}"#.utf8)
                    case "malformed configuration": return Data(#"{"ListingProviders":{"Id":"ambiguous"}}"#.utf8)
                    default: return Data(#"{"ListingProviders":[]}"#.utf8)
                    }
                case available:
                    return Data((scenario == "malformed availability" ? #"{"Items":[]}"# : "[]").utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            do {
                let inventory = try await client.embyGuideInventory(isCurrent: { scenario != "retired" })
                XCTAssertTrue(["empty", "missing", "null"].contains(scenario), scenario)
                XCTAssertTrue(inventory.configured.isEmpty && inventory.advertised.isEmpty)
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch MediaServerError.invalidResponse {
                XCTAssertTrue(["malformed configuration", "malformed availability"].contains(scenario), scenario)
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains { !$0.hasPrefix("GET ") }, scenario)
            XCTAssertEqual(calls.contains("GET \(available)"),
                           !["malformed configuration", "retired", "revoked"].contains(scenario), scenario)
            if scenario == "retired" { XCTAssertTrue(calls.isEmpty) }
        }

        let jellyfin = makeClient(kind: .jellyfin) { _ in
            XCTFail("An Emby guide inventory call must reject Jellyfin before a request.")
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await jellyfin.embyGuideInventory()
            XCTFail("Expected Emby-only guide inventory authority.")
        } catch AdministrationConfigurationError.unsupported {}
    }

    func testEmbyRecordingDefaultsReadBackOmittedAutomaticAndMergeOnlyDirtySettings() async throws {
        let path = "/media/System/Configuration/livetv"
        let trace = EncodingConfigurationTrace()
        let before = #"{"GuideDays":21,"WakeServer":true,"PrePaddingSeconds":90,"PostPaddingSeconds":150,"RecordingPath":"/old","Future":{"revision":1},"TunerHosts":[{"Id":"original"}]}"#
        let fresh = #"{"GuideDays":21,"WakeServer":true,"PrePaddingSeconds":90,"PostPaddingSeconds":210,"RecordingPath":"/concurrent","Future":{"revision":2},"TunerHosts":[{"Id":"original"},{"Id":"peer"}]}"#
        let confirmed = #"{"WakeServer":false,"PrePaddingSeconds":75,"PostPaddingSeconds":210,"RecordingPath":"/concurrent","Future":{"revision":2},"TunerHosts":[{"Id":"original"},{"Id":"peer"}]}"#
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            if request.url?.path == path {
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
            }
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/current"): return Self.adminPolicy
            case ("GET", path):
                if calls.contains("POST \(path)") { return Data(confirmed.utf8) }
                return Data((calls.filter { $0 == "GET \(path)" }.count == 1 ? before : fresh).utf8)
            case ("POST", path):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertTrue(body["GuideDays"] is NSNull)
                XCTAssertEqual(body["WakeServer"] as? Bool, false)
                XCTAssertEqual(body["PrePaddingSeconds"] as? Int, 75)
                XCTAssertEqual(body["PostPaddingSeconds"] as? Int, 210)
                XCTAssertEqual(body["RecordingPath"] as? String, "/concurrent")
                XCTAssertEqual((body["Future"] as? [String: Int])?["revision"], 2)
                XCTAssertEqual((body["TunerHosts"] as? [[String: String]])?.compactMap { $0["Id"] }, ["original", "peer"])
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.embyRecordingDefaults()
        let locale = Locale(identifier: "fr_FR")
        var draft = AdministrationRecordingDraft(configuration: original, locale: locale)
        XCTAssertEqual(draft.prePaddingMinutes, "1,5")
        draft.prePaddingMinutes = "1,25"
        draft.guideDays = nil
        draft.wakeServer = false
        let edits = try draft.edits(from: original, locale: locale)
        XCTAssertEqual(Set(edits.keys), [.guideDays, .wakeServer, .prePadding])
        let saved = try await client.saveEmbyRecordingDefaults(edits, from: original)
        XCTAssertNil(saved.guideDays)
        XCTAssertEqual(saved.wakeServer, false)
        XCTAssertEqual(saved.paddingSeconds(.prePadding), 75)
        XCTAssertEqual(saved.paddingSeconds(.postPadding), 210)
        let observed = await trace.paths
        XCTAssertEqual(observed, ["GET /media/Users/current", "GET \(path)", "GET /media/Users/current", "GET \(path)",
                                  "GET /media/Users/current", "POST \(path)", "GET /media/Users/current", "GET \(path)"])
    }

    func testEmbyRecordingDefaultsRejectRetiredAuthorityUnsupportedFieldsAndUnconfirmedReadback() async throws {
        let path = "/media/System/Configuration/livetv"
        for scenario in ["revoked", "retired", "invalid padding", "unverified path", "missing wake",
                         "wake removed", "dirty value changed", "wrong readback", "already applied"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/current"):
                    if scenario == "revoked", calls.contains("GET \(path)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", path):
                    if scenario == "missing wake" || (scenario == "wake removed" && calls.filter({ $0 == "GET \(path)" }).count > 1) {
                        return Data(#"{"PrePaddingSeconds":90,"PostPaddingSeconds":150}"#.utf8)
                    }
                    if scenario == "dirty value changed", calls.filter({ $0 == "GET \(path)" }).count > 1 {
                        return Data(#"{"WakeServer":true,"PrePaddingSeconds":120}"#.utf8)
                    }
                    if scenario == "already applied", calls.filter({ $0 == "GET \(path)" }).count > 1 {
                        return Data(#"{"WakeServer":true,"PrePaddingSeconds":75}"#.utf8)
                    }
                    return Data(#"{"WakeServer":true,"PrePaddingSeconds":90,"PostPaddingSeconds":150}"#.utf8)
                case ("POST", path): return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.embyRecordingDefaults()
            let edits: [AdministrationRecordingField: AdministrationConfigurationEdit]
            switch scenario {
            case "invalid padding": edits = [.prePadding: .integer(-1)]
            case "unverified path": edits = [.recordingPath: .string("/unexpected/path")]
            case "missing wake", "wake removed": edits = [.wakeServer: .bool(false)]
            default: edits = [.prePadding: .integer(75)]
            }
            do {
                let saved = try await client.saveEmbyRecordingDefaults(edits, from: original, isCurrent: { scenario != "retired" })
                XCTAssertEqual(scenario, "already applied")
                XCTAssertEqual(saved.paddingSeconds(.prePadding), 75)
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(["invalid padding", "unverified path", "missing wake"].contains(scenario))
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["wake removed", "dirty value changed", "wrong readback"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(path)" }.count, scenario == "wrong readback" ? 1 : 0, scenario)
        }

        let jellyfin = makeClient(kind: .jellyfin) { _ in
            XCTFail("The Emby recording settings path must reject a different provider before using the client.")
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await jellyfin.embyRecordingDefaults()
            XCTFail("An explicitly Emby settings request must require that provider.")
        } catch AdministrationConfigurationError.unsupported {}
    }

    func testJellyfinRecordingFoldersMergeAllThreeDestinationsAndValidateOnlyNonemptyEdits() async throws {
        let config = "/media/System/Configuration/livetv"
        let validate = "/media/Environment/ValidatePath"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", config):
                if calls.filter({ $0 == "GET \(config)" }).count == 1 {
                    return Data(#"{"MovieRecordingPath":"/old/movies","SeriesRecordingPath":"/old/series","PrePaddingSeconds":90}"#.utf8)
                }
                return Data(#"{"MovieRecordingPath":"/old/movies","SeriesRecordingPath":"/old/series","PrePaddingSeconds":150,"Future":{"revision":2},"ListingProviders":[{"Id":"peer"}]}"#.utf8)
            case ("POST", validate):
                let data = try XCTUnwrap(request.httpBody)
                let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let occurrence = calls.filter { $0 == "POST \(validate)" }.count
                XCTAssertEqual(encoded["Path"] as? String, occurrence <= 2 ? "/new/all + live" : "/new/movies")
                XCTAssertEqual(encoded["ValidateWritable"] as? Bool, occurrence.isMultiple(of: 2))
                if occurrence.isMultiple(of: 2) {
                    XCTAssertEqual(Set(encoded.keys), ["Path", "ValidateWritable"])
                } else {
                    XCTAssertEqual(encoded["IsFile"] as? Bool, false)
                    XCTAssertEqual(Set(encoded.keys), ["Path", "ValidateWritable", "IsFile"])
                }
                return Data()
            case ("POST", config):
                let data = try XCTUnwrap(request.httpBody)
                let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(encoded["RecordingPath"] as? String, "/new/all + live")
                XCTAssertEqual(encoded["MovieRecordingPath"] as? String, "/new/movies")
                XCTAssertEqual(encoded["SeriesRecordingPath"] as? String, "")
                XCTAssertEqual(encoded["PrePaddingSeconds"] as? Int, 150)
                XCTAssertEqual((encoded["Future"] as? [String: Int])?["revision"], 2)
                XCTAssertEqual((encoded["ListingProviders"] as? [[String: String]])?.first?["Id"], "peer")
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.jellyfinRecordingDefaults()
        XCTAssertEqual(original.directory(.recordingPath), "")
        XCTAssertEqual(original.directory(.movieRecordingPath), "/old/movies")
        XCTAssertEqual(original.directory(.seriesRecordingPath), "/old/series")
        var draft = AdministrationRecordingDraft(configuration: original)
        XCTAssertTrue(try draft.edits(from: original).isEmpty)
        draft.directories[.recordingPath] = "/new/all + live"
        draft.directories[.movieRecordingPath] = "/new/movies"
        draft.directories[.seriesRecordingPath] = ""
        let configuration = try await client.saveJellyfinRecordingDefaults(draft.edits(from: original), from: original)
        XCTAssertEqual(configuration.directory(.recordingPath), "/new/all + live")
        XCTAssertEqual(configuration.directory(.movieRecordingPath), "/new/movies")
        XCTAssertEqual(configuration.directory(.seriesRecordingPath), "")
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(config)",
                               "GET /media/Users/Me", "POST \(validate)", "GET /media/Users/Me", "POST \(validate)",
                               "GET /media/Users/Me", "POST \(validate)", "GET /media/Users/Me", "POST \(validate)",
                               "GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "POST \(config)"])
    }

    func testJellyfinRecordingFolderValidationRejectsFilesReadOnlyFoldersAndRetiredAuthorization() async throws {
        let config = "/media/System/Configuration/livetv"
        let validate = "/media/Environment/ValidatePath"
        for (scenario, expectedStatus, validationCount) in [("file", 404, 1), ("read-only", 500, 2), ("revoked", 403, 1)] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", calls.contains("POST \(validate)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", config):
                    return Data(#"{"RecordingPath":"/previous"}"#.utf8)
                case ("POST", validate):
                    if scenario == "file" { throw MediaServerError.http(404) }
                    if scenario == "read-only", calls.filter({ $0 == "POST \(validate)" }).count == 2 {
                        throw MediaServerError.http(500)
                    }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.jellyfinRecordingDefaults()
            do {
                _ = try await client.saveJellyfinRecordingDefaults([.recordingPath: .string("/selected")], from: original)
                XCTFail("The server must reject \(scenario) before a configuration write")
            } catch MediaServerError.http(let status) {
                XCTAssertEqual(status, expectedStatus)
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(validate)" }.count, validationCount)
            XCTAssertEqual(calls.filter { $0 == "GET \(config)" }.count, 1)
            XCTAssertFalse(calls.contains("POST \(config)"))
        }

        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            try await client.validateJellyfinWritableFolder("/selected", isCurrent: { false })
            XCTFail("A retired profile must not validate a folder")
        } catch is CancellationError {}
        do {
            try await client.validateJellyfinWritableFolder("https://public.invalid/selected")
            XCTFail("A URL is not a server directory")
        } catch AdministrationServerPathError.invalidLocalPath {}
        let emby = makeClient(kind: .emby) { request in
            await trace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            try await emby.validateJellyfinWritableFolder("/selected")
            XCTFail("Emby cannot use the Jellyfin write validation path")
        } catch AdministrationConfigurationError.unsupported {}
        let requests = await trace.paths
        XCTAssertTrue(requests.isEmpty)
    }

    func testJellyfinRecordingDefaultEditsMergeOnlyChangedExactValues() async throws {
        let route = "/media/System/Configuration/livetv"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", route):
                let first = calls.filter { $0 == "GET \(route)" }.count == 1
                return Data((first
                    ? #"{"GuideDays":21,"WakeServer":false,"PrePaddingSeconds":90,"PostPaddingSeconds":150,"Future":{"revision":1},"TunerHosts":[{"Id":"one"}]}"#
                    : #"{"GuideDays":21,"WakeServer":false,"PrePaddingSeconds":90,"PostPaddingSeconds":210,"Future":{"revision":2},"TunerHosts":[{"Id":"one"},{"Id":"peer"}],"RecordingPath":"/concurrent"}"#
                ).utf8)
            case ("POST", route):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(request.httpBody)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertTrue(json["GuideDays"] is NSNull)
                XCTAssertEqual(json["WakeServer"] as? Bool, true)
                XCTAssertEqual(json["PrePaddingSeconds"] as? Int, 75)
                XCTAssertEqual(json["PostPaddingSeconds"] as? Int, 210)
                XCTAssertEqual(json["RecordingPath"] as? String, "/concurrent")
                XCTAssertEqual((json["Future"] as? [String: Int])?["revision"], 2)
                XCTAssertEqual((json["TunerHosts"] as? [[String: String]])?.compactMap { $0["Id"] }, ["one", "peer"])
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.jellyfinRecordingDefaults()
        XCTAssertEqual(original.guideDays, 21)
        XCTAssertEqual(original.wakeServer, false)
        var draft = AdministrationRecordingDraft(configuration: original, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(draft.prePaddingMinutes, "1.5")
        XCTAssertEqual(draft.postPaddingMinutes, "2.5")
        XCTAssertTrue(try draft.edits(from: original).isEmpty)
        draft.guideDays = nil
        draft.wakeServer = true
        draft.prePaddingMinutes = "1.25"
        let saved = try await client.saveJellyfinRecordingDefaults(draft.edits(from: original), from: original)
        XCTAssertNil(saved.guideDays)
        XCTAssertEqual(saved.wakeServer, true)
        XCTAssertEqual(saved.paddingSeconds(.postPadding), 210)
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(route)", "GET /media/Users/Me", "GET \(route)",
                               "GET /media/Users/Me", "POST \(route)"])
    }

    func testJellyfinRecordingDefaultsValidateFractionalMinutesAndPreserveExistingValues() async throws {
        let locale = Locale(identifier: "en_US")
        let client = makeClient(kind: .jellyfin) { request in
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/System/Configuration/livetv":
                return Data(#"{"GuideDays":23,"PrePaddingSeconds":1,"PostPaddingSeconds":60}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.jellyfinRecordingDefaults()
        XCTAssertNil(original.wakeServer)
        var draft = AdministrationRecordingDraft(configuration: original, locale: locale)
        XCTAssertEqual(draft.guideDays, 23)
        XCTAssertTrue(try draft.edits(from: original, locale: locale).isEmpty)
        draft.postPaddingMinutes = "1.00"
        XCTAssertTrue(try draft.edits(from: original, locale: locale).isEmpty)
        draft.guideDays = 4
        draft.prePaddingMinutes = "1.025"
        draft.postPaddingMinutes = "0"
        let rounded = try draft.edits(from: original, locale: locale)
        guard case .integer(4)? = rounded[.guideDays], case .integer(62)? = rounded[.prePadding],
              case .integer(0)? = rounded[.postPadding] else { return XCTFail("Expected exact seconds rounded from decimal minutes") }
        draft.prePaddingMinutes = "0,25"
        let localized = try draft.edits(from: original, locale: Locale(identifier: "fr_FR"))
        guard case .integer(15)? = localized[.prePadding] else { return XCTFail("Expected localized decimal minutes") }
        for invalid in ["", "-", "-0.5", "NaN", "1e4", "2.2 extra", "1,000", "35791395"] {
            draft.prePaddingMinutes = invalid
            XCTAssertThrowsError(try draft.edits(from: original, locale: locale), invalid)
        }
        draft.prePaddingMinutes = "\(Double(Int32.max) / 60)"
        let upper = try draft.edits(from: original, locale: locale)
        guard case .integer(let seconds)? = upper[.prePadding] else { return XCTFail("Expected Int32 boundary") }
        XCTAssertEqual(seconds, Int(Int32.max))
    }

    func testJellyfinRecordingDefaultsRejectInvalidRevokedRetiredAndChangedEdits() async throws {
        let path = "/media/System/Configuration/livetv"
        for scenario in ["invalid", "revoked", "retired", "changed", "wake removed", "post revoked"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let accessChecks = calls.filter { $0 == "GET /media/Users/Me" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if (scenario == "revoked" && accessChecks == 2) || (scenario == "post revoked" && accessChecks == 3) {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", path):
                    if calls.filter({ $0 == "GET \(path)" }).count > 1 {
                        if scenario == "wake removed" { return Data(#"{"GuideDays":6,"PrePaddingSeconds":90}"#.utf8) }
                        if scenario == "changed" { return Data(#"{"GuideDays":11,"WakeServer":true,"PrePaddingSeconds":90}"#.utf8) }
                    }
                    return Data(#"{"GuideDays":6,"WakeServer":true,"PrePaddingSeconds":90}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.jellyfinRecordingDefaults()
            do {
                let edits: [AdministrationRecordingField: AdministrationConfigurationEdit]
                switch scenario {
                case "invalid": edits = [.guideDays: .integer(21)]
                case "wake removed": edits = [.wakeServer: .bool(false)]
                default: edits = [.guideDays: .integer(4)]
                }
                _ = try await client.saveJellyfinRecordingDefaults(edits, from: original, isCurrent: { scenario != "retired" })
                XCTFail("Unexpected save for \(scenario)")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertEqual(scenario, "invalid")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["changed", "wake removed"].contains(scenario))
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch MediaServerError.http(403) {
                XCTAssertTrue(["revoked", "post revoked"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("POST \(path)"))
        }

        let trace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await trace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await emby.jellyfinRecordingDefaults()
            XCTFail("Emby must not enter this Jellyfin recording settings route")
        } catch AdministrationConfigurationError.unsupported {}
        let requests = await trace.paths
        XCTAssertTrue(requests.isEmpty)
    }

    func testJellyfinGuideFileBrowserUsesExactDirectoryAndReadOnlyFileValidation() async throws {
        let drives = "/media/Environment/Drives"
        let contents = "/media/Environment/DirectoryContents"
        let parent = "/media/Environment/ParentPath"
        let validation = "/media/Environment/ValidatePath"
        let folder = #"D:\Guide + Daily"#
        let file = #"D:\Guide + Daily\Schedule & Data.xml"#
        let child = #"D:\Guide + Daily\Subfolder"#
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", drives):
                XCTAssertNil(items)
                return Data(#"[{"Name":"Media","Path":"D:\\","Type":"Directory"}]"#.utf8)
            case ("GET", contents):
                XCTAssertEqual(items, [URLQueryItem(name: "path", value: folder), URLQueryItem(name: "includeFiles", value: "true"),
                                       URLQueryItem(name: "includeDirectories", value: "true")])
                let listing: [[String: Any]] = [
                    ["Name": "Exact Guide", "Path": file, "Type": "File"],
                    ["Name": "Subfolder", "Path": child, "IsDirectory": true],
                    ["Name": "External", "Path": "https://source.invalid/guide.xml", "Type": "File"],
                    ["Name": "Unknown", "Path": "/srv/unknown", "Type": "Other"],
                    ["Name": "Ambiguous", "Path": "/srv/mismatch", "Type": "File", "IsDirectory": true],
                    ["Name": "Empty", "Path": "", "Type": "File"],
                ]
                return try JSONSerialization.data(withJSONObject: listing)
            case ("GET", parent):
                XCTAssertEqual(items, [URLQueryItem(name: "path", value: child)])
                return try JSONEncoder().encode(folder)
            case ("POST", validation):
                XCTAssertNil(items)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["Path", "IsFile", "ValidateWritable"])
                XCTAssertEqual(body["Path"] as? String, file)
                XCTAssertEqual(body["IsFile"] as? Bool, true)
                XCTAssertEqual(body["ValidateWritable"] as? Bool, false)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let roots = try await client.jellyfinServerFiles(path: nil)
        XCTAssertEqual(roots.map(\.path), [#"D:\"#])
        let entries = try await client.jellyfinServerFiles(path: folder)
        XCTAssertEqual(entries.map(\.path), [file, child])
        XCTAssertEqual(entries.map(\.kind), [.file, .directory])
        let up = try await client.libraryParentPath(child)
        XCTAssertEqual(up, folder)
        try await client.validateJellyfinServerFile(file)
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(drives)", "GET /media/Users/Me", "GET \(contents)",
                               "GET /media/Users/Me", "GET \(parent)", "GET /media/Users/Me", "POST \(validation)"])
    }

    func testJellyfinGuideFileBrowserRejectsRemotePathsDeniedRolesAndRetiredResults() async throws {
        let validation = "/media/Environment/ValidatePath"
        let contents = "/media/Environment/DirectoryContents"
        for scenario in ["revoked", "retired-before", "retired-after", "missing-file", "remote-path", "emby"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: scenario == "emby" ? .emby : .jellyfin) { request in
                await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    return scenario == "revoked" ? Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) : Self.adminPolicy
                case ("POST", validation):
                    if scenario == "retired-after" { await scope.retire() }
                    if scenario == "missing-file" { throw MediaServerError.http(404) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            if scenario == "retired-before" { await scope.retire() }
            if scenario == "remote-path" {
                do {
                    _ = try await client.jellyfinServerFiles(path: "https://untrusted.invalid/folder", isCurrent: { scope.current })
                    XCTFail("The server file browser must not send a remote URL to the filesystem endpoint.")
                } catch AdministrationServerPathError.invalidLocalPath {}
            }
            let file = scenario == "remote-path" ? "file:///srv/example.xml" : "/srv/example.xml"
            do {
                try await client.validateJellyfinServerFile(file, isCurrent: { scope.current })
                XCTFail("The invalid or retired file should not be selected: \(scenario).")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch MediaServerError.http(404) {
                XCTAssertEqual(scenario, "missing-file")
            } catch is CancellationError {
                XCTAssertTrue(scenario.hasPrefix("retired"))
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertEqual(scenario, "emby")
            } catch AdministrationServerPathError.invalidLocalPath {
                XCTAssertEqual(scenario, "remote-path")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("GET \(contents)"))
            XCTAssertEqual(calls.contains("POST \(validation)"), ["retired-after", "missing-file"].contains(scenario))
            if ["retired-before", "remote-path", "emby"].contains(scenario) { XCTAssertTrue(calls.isEmpty) }
        }
    }

    func testFolderBrowsingStillRequestsFoldersAndValidatesTheirExistingMode() async throws {
        let trace = EncodingConfigurationTrace()
        let directories = "/media/Environment/DirectoryContents"
        let validation = "/media/Environment/ValidatePath"
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", directories):
                let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(items, [URLQueryItem(name: "path", value: "/media"), URLQueryItem(name: "includeFiles", value: "false"),
                                       URLQueryItem(name: "includeDirectories", value: "true")])
                return Data(#"[{"Name":"Movies","Path":"/media/Movies"}]"#.utf8)
            case ("POST", validation):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(body["Path"] as? String, "/media/Movies")
                XCTAssertEqual(body["IsFile"] as? Bool, false)
                XCTAssertEqual(body["ValidateWritable"] as? Bool, true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let results = try await client.libraryFolders(path: "/media")
        let folder = try XCTUnwrap(results.first)
        XCTAssertEqual(folder.path, "/media/Movies")
        XCTAssertEqual(folder.kind, .unknown)
        try await client.validateLibraryFolder(folder.path, writable: true)
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
    }

    func testJellyfinChannelMappingWritesTheExactConfirmedProviderAndPair() async throws {
        let config = "/media/System/Configuration/livetv"
        let options = "/media/LiveTv/ChannelMappingOptions"
        let mappings = "/media/LiveTv/ChannelMappings"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", config):
                return Data(#"{"ListingProviders":[{"Id":"first+&","Type":"xmltv","Path":"/first.xml"},{"Id":"peer","Type":"xmltv","Path":"/peer.xml"}]}"#.utf8)
            case ("GET", options):
                let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                let query = try XCTUnwrap(parts?.queryItems?.first)
                XCTAssertEqual(parts?.queryItems?.count, 1)
                XCTAssertEqual(query.name, "providerId")
                if query.value == "peer" {
                    return Data(#"{"TunerChannels":[{"Id":"tuner","Name":"Local"}],"ProviderChannels":[{"Id":"peer.only","Name":"Peer only"}]}"#.utf8)
                }
                XCTAssertEqual(parts?.percentEncodedQuery, "providerId=first%2B%26")
                return Data(#"{"ProviderName":"XmlTV","TunerChannels":[{"Id":"tuner","Name":"Local","ProviderChannelId":"one","ProviderChannelName":"First"}],"ProviderChannels":[{"Id":"two","Name":"Second"},{"Id":"one","Name":"First"},{"Id":"peer.only","Name":"Foreign","ProviderId":"peer"}]}"#.utf8)
            case ("POST", mappings):
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                return Data(#"{"Id":"tuner","Name":"Local","ProviderChannelId":"two","ProviderChannelName":"Second"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }

        let inventory = try await client.jellyfinGuideDataInventory()
        let first = try XCTUnwrap(inventory.providers.first)
        let peer = try XCTUnwrap(inventory.providers.last)
        let peerSnapshot = try await client.jellyfinGuideChannelMappings(for: peer)
        XCTAssertEqual(peerSnapshot.providerChannels.map(\.id), ["peer.only"])
        let snapshot = try await client.jellyfinGuideChannelMappings(for: first)
        XCTAssertEqual(snapshot.providerChannels.map(\.id), ["one", "two"])
        XCTAssertEqual(snapshot.tunerChannels.first?.providerChannelID, "one")
        let staged = await trace.posts
        XCTAssertTrue(staged.isEmpty)
        do {
            _ = try await client.setJellyfinGuideChannelMapping(in: snapshot, tunerChannelID: "tuner", providerChannelID: "peer.only")
            XCTFail("A channel from another provider must not reach POST.")
        } catch AdministrationConfigurationError.changed {}
        let same = try await client.setJellyfinGuideChannelMapping(in: snapshot, tunerChannelID: "tuner", providerChannelID: "one")
        XCTAssertEqual(same.providerChannelID, "one")
        let unchanged = await trace.posts
        XCTAssertTrue(unchanged.isEmpty)
        let saved = try await client.setJellyfinGuideChannelMapping(in: snapshot, tunerChannelID: "tuner", providerChannelID: "two")
        XCTAssertEqual(saved.providerChannelID, "two")
        XCTAssertEqual(saved.providerChannelName, "Second")
        let writes = await trace.posts
        XCTAssertEqual(writes.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(writes.first)) as? [String: String])
        XCTAssertEqual(body, ["ProviderId": "first+&", "TunerChannelId": "tuner", "ProviderChannelId": "two"])
    }

    func testJellyfinChannelMappingRejectsRevokedAndStaleProviderOrChannelSelections() async throws {
        let config = "/media/System/Configuration/livetv"
        let options = "/media/LiveTv/ChannelMappingOptions"
        let mappings = "/media/LiveTv/ChannelMappings"
        for scenario in ["revoked", "retired", "provider-replaced", "duplicate-provider", "tuner-removed",
                         "mapping-changed", "provider-channel-removed", "duplicate-channel"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let inventoryReads = calls.filter { $0 == "GET \(config)" }.count
                let optionReads = calls.filter { $0 == "GET \(options)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", optionReads == 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case ("GET", config):
                    let old = ["Id": "selected", "Type": "xmltv", "Path": "/old.xml"]
                    var entries = [old]
                    if inventoryReads == 3, scenario == "provider-replaced" { entries[0]["Path"] = "/different.xml" }
                    if inventoryReads == 3, scenario == "duplicate-provider" { entries.append(old) }
                    return try JSONSerialization.data(withJSONObject: ["ListingProviders": entries])
                case ("GET", options):
                    var tuner = [["Id": "tuner", "Name": "Local", "ProviderChannelId": "one"]]
                    var known = [["Id": "one", "Name": "First"], ["Id": "two", "Name": "Second"]]
                    if optionReads == 2 {
                        switch scenario {
                        case "retired": await scope.retire()
                        case "tuner-removed": tuner = []
                        case "mapping-changed": tuner[0]["ProviderChannelId"] = "different"
                        case "provider-channel-removed": known.removeLast()
                        case "duplicate-channel": known.append(["Id": "two", "Name": "Conflicting"])
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: ["TunerChannels": tuner, "ProviderChannels": known])
                default: throw MediaServerError.invalidResponse
                }
            }

            let inventory = try await client.jellyfinGuideDataInventory(isCurrent: { scope.current })
            let record = try XCTUnwrap(inventory.providers.first)
            let snapshot = try await client.jellyfinGuideChannelMappings(for: record, isCurrent: { scope.current })
            do {
                _ = try await client.setJellyfinGuideChannelMapping(in: snapshot, tunerChannelID: "tuner", providerChannelID: "two",
                                                                  isCurrent: { scope.current })
                XCTFail("A stale or unauthorized mapping should fail: \(scenario).")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertFalse(["revoked", "retired"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("POST \(mappings)"))
        }
    }

    func testJellyfinChannelMappingRequiresMatchingAcknowledgementAndNeverRetriesWrite() async throws {
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", "/media/System/Configuration/livetv"):
                return Data(#"{"ListingProviders":[{"Id":"p","Type":"xmltv","Path":"/p.xml"}]}"#.utf8)
            case ("GET", "/media/LiveTv/ChannelMappingOptions"):
                return Data(#"{"TunerChannels":[{"Id":"t","Name":"Local"}],"ProviderChannels":[{"Id":"c","Name":"Guide"}]}"#.utf8)
            case ("POST", "/media/LiveTv/ChannelMappings"):
                return Data(#"{"Id":"unexpected","ProviderChannelId":"c","ProviderChannelName":"Guide"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.jellyfinGuideDataInventory()
        let provider = try XCTUnwrap(inventory.providers.first)
        let options = try await client.jellyfinGuideChannelMappings(for: provider)
        do {
            _ = try await client.setJellyfinGuideChannelMapping(in: options, tunerChannelID: "t", providerChannelID: "c")
            XCTFail("The interface must not report a mapping for the wrong tuner channel.")
        } catch AdministrationJellyfinMappingError.unconfirmed {}
        let writes = await trace.posts
        XCTAssertEqual(writes.count, 1)

        let embyTrace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await embyTrace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await emby.jellyfinGuideChannelMappings(for: provider)
            XCTFail("Emby must not use the Jellyfin channel mapping route.")
        } catch AdministrationConfigurationError.unsupported {}
        let embyCalls = await embyTrace.paths
        XCTAssertTrue(embyCalls.isEmpty)
    }

    func testJellyfinXMLTVCreationUsesItsAuthorizedDefaultsAndExactValidation() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", config):
                return Data(#"{"ListingProviders":[{"Id":"unknown","Type":"SchedulesDirect","ListingsId":"synthetic"}],"TunerHosts":[{"Id":"tuner-one","Type":"m3u"}]}"#.utf8)
            case ("GET", providers + "/Default"):
                XCTAssertNil(request.url?.query)
                return Data(#"{"Id":null,"MovieCategories":["movie","movies"],"KidsCategories":["kids","family"],"NewsCategories":["news"],"EnableAllTuners":true,"EnabledTuners":[],"Future":{"revision":3}}"#.utf8)
            case ("POST", providers):
                XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems,
                               [URLQueryItem(name: "ValidateListings", value: "true")])
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                return Data(#"{"Id":"created","Type":"xmltv","Path":"/guide.xml"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }

        let inventory = try await client.jellyfinGuideDataInventory()
        XCTAssertEqual(inventory.providers.map(\.id), ["unknown"])
        XCTAssertNil(inventory.xmltvSeed(for: try XCTUnwrap(inventory.providers.first)))
        let initial = await trace.paths
        XCTAssertFalse(initial.contains("GET \(providers)/Default"))
        let seed = try await client.newJellyfinXMLTVGuideSeed()
        XCTAssertEqual(seed.draft.movieCategories, "movie|movies")
        XCTAssertEqual(seed.draft.kidsCategories, "kids|family")
        var draft = seed.draft
        draft.path = " /guide.xml "
        draft.sportsCategories = " sport | | football | sport "
        let saved = try await client.saveJellyfinXMLTVGuide(draft, using: seed)
        XCTAssertEqual(saved.id, "created")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertNil(body["Id"])
        XCTAssertEqual(body["Type"] as? String, "xmltv")
        XCTAssertEqual(body["Path"] as? String, "/guide.xml")
        XCTAssertEqual(body["MovieCategories"] as? [String], ["movie", "movies"])
        XCTAssertEqual(body["KidsCategories"] as? [String], ["kids", "family"])
        XCTAssertEqual(body["NewsCategories"] as? [String], ["news"])
        XCTAssertEqual(body["SportsCategories"] as? [String], ["sport", "football", "sport"])
        XCTAssertEqual(body["EnableAllTuners"] as? Bool, true)
        XCTAssertEqual(body["EnabledTuners"] as? [String], [])
        XCTAssertTrue(body["MoviePrefix"] is NSNull)
        XCTAssertTrue(body["UserAgent"] is NSNull)
        XCTAssertEqual((body["Future"] as? [String: Int])?["revision"], 3)
    }

    func testJellyfinXMLTVEditPreservesFreshRawMappingsAndUntouchedTunerScope() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", config):
                let reads = calls.filter { $0 == "GET \(config)" }.count
                let provider: [String: Any] = [
                    "Id": "xmltv-one", "Type": "xmltv", "Path": "/old.xml",
                    "MoviePrefix": "movie:", "MovieCategories": ["movie"], "EnableAllTuners": false,
                    "EnabledTuners": ["retired", "tuner-one"],
                    "ChannelMappings": [["Name": "original", "Value": "fixture.\(reads)"]],
                    "Future": [NSNull(), reads],
                ]
                let configuration: [String: Any] = [
                    "ListingProviders": [provider], "TunerHosts": [["Id": "tuner-one", "Type": "m3u"]],
                    "RecordingPath": "/preserve/not-a-provider",
                ]
                return try JSONSerialization.data(withJSONObject: configuration)
            case ("POST", providers):
                return Data(#"{"Id":"xmltv-one","Type":"xmltv","Path":"/replacement.xml"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.jellyfinGuideDataInventory()
        let saved = try XCTUnwrap(inventory.providers.first)
        let seed = try XCTUnwrap(inventory.xmltvSeed(for: saved))
        var draft = seed.draft
        draft.path = "/replacement.xml"
        draft.moviePrefix = ""
        draft.newsCategories = "local| |world"
        let updated = try await client.saveJellyfinXMLTVGuide(draft, using: seed)
        XCTAssertEqual(updated.id, saved.id)
        let posts = await trace.posts
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["Id"] as? String, "xmltv-one")
        XCTAssertEqual(body["Path"] as? String, "/replacement.xml")
        XCTAssertTrue(body["MoviePrefix"] is NSNull)
        XCTAssertEqual(body["MovieCategories"] as? [String], ["movie"])
        XCTAssertEqual(body["NewsCategories"] as? [String], ["local", "world"])
        XCTAssertEqual(body["EnabledTuners"] as? [String], ["retired", "tuner-one"])
        XCTAssertEqual((body["ChannelMappings"] as? [[String: String]])?.first?["Value"], "fixture.2")
        XCTAssertEqual((body["Future"] as? [Any])?.last as? Int, 2)
        XCTAssertNil(body["RecordingPath"])
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "GET \(config)",
                               "GET /media/Users/Me", "POST \(providers)"])
    }

    func testJellyfinXMLTVTunerAssignmentUsesExactFreshDevicesAndRejectsRetiredSelections() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        for scenario in ["unchanged", "replaced", "removed", "duplicate"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", config):
                    let reads = calls.filter { $0 == "GET \(config)" }.count
                    let peer = ["Id": "tuner-two", "Type": "hdhomerun", "DeviceId": "stable-peer"]
                    let chosen = ["Id": "tuner-one", "Type": "m3u",
                                  "DeviceId": reads == 2 && scenario == "replaced" ? "reassigned" : "stable"]
                    var tuners = [chosen, peer]
                    if reads == 2 && scenario == "removed" { tuners = [peer] }
                    if reads == 2 && scenario == "duplicate" { tuners.append(chosen) }
                    let provider: [String: Any] = ["Id": "xmltv-one", "Path": "/old.xml", "Type": "xmltv",
                                                   "EnableAllTuners": true, "EnabledTuners": [String]()]
                    let configuration: [String: Any] = ["ListingProviders": [provider], "TunerHosts": tuners]
                    return try JSONSerialization.data(withJSONObject: configuration)
                case ("POST", providers): return Data(#"{"Id":"xmltv-one","Type":"xmltv"}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let listing = try await client.jellyfinGuideDataInventory()
            let seed = try XCTUnwrap(listing.xmltvSeed(for: try XCTUnwrap(listing.providers.first)))
            XCTAssertEqual(seed.draft.enabledTuners, ["tuner-one", "tuner-two"])
            var draft = seed.draft
            draft.enableAllTuners = false
            draft.enabledTuners = ["tuner-one"]
            do {
                _ = try await client.saveJellyfinXMLTVGuide(draft, using: seed)
                XCTAssertEqual(scenario, "unchanged")
                let payloads = await trace.posts
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(payloads.first)) as? [String: Any])
                XCTAssertEqual(body["EnableAllTuners"] as? Bool, false)
                XCTAssertEqual(body["EnabledTuners"] as? [String], ["tuner-one"])
            } catch AdministrationConfigurationError.changed {
                XCTAssertNotEqual(scenario, "unchanged")
                let payloads = await trace.posts
                XCTAssertTrue(payloads.isEmpty)
            }
        }
    }

    func testJellyfinXMLTVRejectsUnavailableChangedRevokedAndAmbiguousWrites() async throws {
        let config = "/media/System/Configuration/livetv"
        let providers = "/media/LiveTv/ListingProviders"
        for scenario in ["revoked", "retired", "changed", "duplicate", "removed", "unconfirmed"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(config)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    return scenario == "revoked" && reads == 1
                        ? Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) : Self.adminPolicy
                case ("GET", config):
                    let path = scenario == "changed" && reads == 2 ? "/concurrent.xml" : "/original.xml"
                    let row = ["Id": "xmltv-one", "Type": "xmltv", "Path": path]
                    if scenario == "retired" && reads == 2 { await scope.retire() }
                    var rows = [row]
                    if scenario == "duplicate" && reads == 2 { rows.append(row) }
                    if scenario == "removed" && reads == 2 { rows = [] }
                    return try JSONSerialization.data(withJSONObject: ["ListingProviders": rows, "TunerHosts": []])
                case ("POST", providers): return Data(#"{"Id":"wrong-provider","Type":"xmltv"}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let listing = try await client.jellyfinGuideDataInventory(isCurrent: { scope.current })
            let seed = try XCTUnwrap(listing.xmltvSeed(for: try XCTUnwrap(listing.providers.first)))
            var draft = seed.draft
            draft.path = "/replacement.xml"
            do {
                _ = try await client.saveJellyfinXMLTVGuide(draft, using: seed, isCurrent: { scope.current })
                XCTFail("This guide provider save must fail safely: \(scenario).")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["changed", "duplicate", "removed"].contains(scenario))
            } catch AdministrationJellyfinGuideError.unconfirmed {
                XCTAssertEqual(scenario, "unconfirmed")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(providers)" }.count, scenario == "unconfirmed" ? 1 : 0)
        }
        let trace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await trace.record(request)
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await emby.jellyfinGuideDataInventory()
            XCTFail("Emby must not use the Jellyfin guide inventory route.")
        } catch AdministrationConfigurationError.unsupported {}
        let embyCalls = await trace.paths
        XCTAssertTrue(embyCalls.isEmpty)
    }

    func testJellyfinTunerRemovalUsesExactEncodedIdentityAndFreshReadback() async throws {
        let config = "/media/System/Configuration/livetv"
        let tunerRoute = "/media/LiveTv/TunerHosts"
        let typeRoute = tunerRoute + "/Types"
        let trace = EncodingConfigurationTrace()
        let selectedID = "hardware+& saved"
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", typeRoute): return Data(#"[{"Id":"m3u"}]"#.utf8)
            case ("GET", config):
                let other = ["Id": "another", "Type": "m3u", "FriendlyName": "Same label"]
                let chosen = ["Id": selectedID, "Type": "hdhomerun", "FriendlyName": "Same label", "DeviceId": "saved-device"]
                let remaining = calls.contains("DELETE \(tunerRoute)") ? [other] : [chosen, other]
                return try JSONSerialization.data(withJSONObject: ["TunerHosts": remaining])
            case ("DELETE", tunerRoute):
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "id", value: selectedID)])
                XCTAssertEqual(components?.percentEncodedQuery, "id=hardware%2B%26%20saved")
                XCTAssertNil(request.httpBody)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.jellyfinTunerAdministration()
        let tuner = try XCTUnwrap(inventory.hosts.first)
        XCTAssertEqual(tuner.id, selectedID)
        XCTAssertFalse(inventory.canEdit(tuner))
        let remaining = try await client.removeJellyfinTuner(tuner)
        XCTAssertEqual(remaining.map(\.id), ["another"])
        let calls = await trace.paths
        XCTAssertEqual(calls, [
            "GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "GET \(typeRoute)",
            "GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "DELETE \(tunerRoute)",
            "GET /media/Users/Me", "GET \(config)",
        ])
    }

    func testJellyfinTunerRemovalRefusesRetiredRevokedAndChangedSelectionWithoutWriting() async throws {
        let config = "/media/System/Configuration/livetv"
        let tunerRoute = "/media/LiveTv/TunerHosts"
        let types = tunerRoute + "/Types"
        let original = ["Id": "primary", "Type": "m3u", "Url": "/original.m3u", "DeviceId": "attached", "FriendlyName": "Selected playlist"]
        for scenario in ["revoked", "retired", "renamed", "new-source", "replaced", "duplicate", "missing"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(config)" }.count
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", reads == 2 {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", types):
                    return Data(#"[{"Id":"m3u"}]"#.utf8)
                case ("GET", config):
                    var rows = [original]
                    if reads == 2 {
                        switch scenario {
                        case "retired": await scope.retire()
                        case "renamed": rows[0]["FriendlyName"] = "Different playlist"
                        case "new-source": rows[0]["Url"] = "/different.m3u"
                        case "replaced": rows[0]["DeviceId"] = "replacement"
                        case "duplicate": rows.append(original)
                        case "missing": rows = []
                        default: break
                        }
                    }
                    return try JSONSerialization.data(withJSONObject: ["TunerHosts": rows])
                default: throw MediaServerError.invalidResponse
                }
            }
            let initial = try await client.jellyfinTunerAdministration(isCurrent: { scope.current })
            let selected = try XCTUnwrap(initial.hosts.first)
            do {
                _ = try await client.removeJellyfinTuner(selected, isCurrent: { scope.current })
                XCTFail("Removal must require the same authorized, unambiguous tuner: \(scenario).")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["renamed", "new-source", "replaced", "duplicate", "missing"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("DELETE \(tunerRoute)"))
        }
    }

    func testJellyfinTunerRemovalReconcilesOneUncertainWriteWithoutRetrying() async throws {
        let config = "/media/System/Configuration/livetv"
        let tunerRoute = "/media/LiveTv/TunerHosts"
        for scenario in ["still-present", "lost-response-removed", "readback-unavailable", "malformed-readback"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"): return Self.adminPolicy
                case ("GET", tunerRoute + "/Types"): return Data(#"[{"Id":"m3u"}]"#.utf8)
                case ("GET", config):
                    let afterDelete = calls.contains("DELETE \(tunerRoute)")
                    if afterDelete, scenario == "readback-unavailable" { throw URLError(.cannotConnectToHost) }
                    if afterDelete, scenario == "malformed-readback" { return Data(#"{}"#.utf8) }
                    if afterDelete, scenario == "lost-response-removed" { return Data(#"{"TunerHosts":[]}"#.utf8) }
                    return Data(#"{"TunerHosts":[{"Id":"primary","Type":"m3u","Url":"/old.m3u"}]}"#.utf8)
                case ("DELETE", tunerRoute):
                    if scenario == "lost-response-removed" { throw URLError(.timedOut) }
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.jellyfinTunerAdministration()
            let selected = try XCTUnwrap(inventory.hosts.first)
            do {
                let remaining = try await client.removeJellyfinTuner(selected)
                XCTAssertEqual(scenario, "lost-response-removed")
                XCTAssertTrue(remaining.isEmpty)
            } catch AdministrationJellyfinTunerError.removalUnconfirmed {
                XCTAssertNotEqual(scenario, "lost-response-removed")
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "DELETE \(tunerRoute)" }.count, 1)
            XCTAssertEqual(calls.filter { $0 == "GET \(config)" }.count, 3)
        }
    }

    func testEmbyCannotUseJellyfinTunerRemovalRoute() async throws {
        let jellyfin = makeClient(kind: .jellyfin) { request in
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case "/media/System/Configuration/livetv":
                return Data(#"{"TunerHosts":[{"Id":"shared","Type":"m3u","Url":"/media.m3u"}]}"#.utf8)
            case "/media/LiveTv/TunerHosts/Types": return Data(#"[{"Id":"m3u"}]"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let trace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await trace.record(request)
            throw MediaServerError.invalidResponse
        }
        let inventory = try await jellyfin.jellyfinTunerAdministration()
        let tuner = try XCTUnwrap(inventory.hosts.first)
        do {
            _ = try await emby.removeJellyfinTuner(tuner)
            XCTFail("Emby must never issue Jellyfin's tuner DELETE request.")
        } catch AdministrationConfigurationError.unsupported {}
        let calls = await trace.paths
        XCTAssertTrue(calls.isEmpty)
    }

    func testJellyfinTunerDiscoveryUsesNewDevicesOnlyAndFiltersAmbiguousOrConfiguredRows() async throws {
        let discover = "/media/LiveTv/Tuners/Discover"
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let trace = EncodingConfigurationTrace()
        let records = Data(#"""
        [
            {"Type":"hdhomerun","DeviceId":"known","Url":"10.0.0.20","FriendlyName":"Saved by device"},
            {"Type":"hdhomerun","DeviceId":"another","Url":"http://10.0.0.30:80/","FriendlyName":"Saved by address"},
            {"Type":"hdhomerun","DeviceId":"target","Url":"http://10.0.0.90","FriendlyName":"Antenna"},
            {"Type":"hdhomerun","DeviceId":"TARGET","Url":"http://10.0.0.90:80/","FriendlyName":"Repeated packet"},
            {"Type":"hdhomerun","DeviceId":"conflict","Url":"http://10.0.0.50"},
            {"Type":"hdhomerun","DeviceId":"CONFLICT","Url":"http://10.0.0.51"},
            {"Type":"hdhomerun","DeviceId":"same-address-one","Url":"http://10.0.0.52"},
            {"Type":"hdhomerun","DeviceId":"same-address-two","Url":"10.0.0.52"},
            {"Type":"m3u","DeviceId":"unrelated","Url":"http://10.0.0.60"},
            {"Type":"hdhomerun","Url":"http://10.0.0.61"},
            {"Type":"hdhomerun","Id":"already-saved","DeviceId":"saved","Url":"http://10.0.0.62"}
        ]
        """#.utf8)
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", types): return Data(#"[{"Id":"hdhomerun"}]"#.utf8)
            case ("GET", discover):
                XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems,
                               [URLQueryItem(name: "NewDevicesOnly", value: "true")])
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return records
            case ("GET", config):
                return Data(#"{"TunerHosts":[{"Id":"saved-one","Type":"hdhomerun","DeviceId":"KNOWN","Url":"10.0.0.25"},{"Id":"saved-two","Type":"hdhomerun","Url":"10.0.0.30"}]}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let results = try await client.jellyfinDiscoverHDHomeRunTuners()
        XCTAssertEqual(results.map(\.deviceID), ["target"])
        XCTAssertEqual(results.map(\.address), ["http://10.0.0.90"])
        XCTAssertEqual(results.map(\.name), ["Antenna"])
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(types)", "GET /media/Users/Me", "GET \(discover)",
                               "GET /media/Users/Me", "GET \(config)"])
    }

    func testJellyfinDiscoveredHDHomeRunSaveConfirmsExactLiveIdentityAndPostsOnce() async throws {
        let route = "/media/LiveTv/TunerHosts"
        let config = "/media/System/Configuration/livetv"
        let discovery = "/media/LiveTv/Tuners/Discover"
        let types = route + "/Types"
        let trace = EncodingConfigurationTrace()
        let returned = #"{"Type":"hdhomerun","DeviceId":"device","Url":"http://10.0.0.90","FriendlyName":"Antenna","TunerCount":2}"#
        let saved = #"{"Id":"new","Type":"hdhomerun","DeviceId":"DEVICE","Url":"http://10.0.0.90","FriendlyName":"Antenna","FallbackMaxStreamingBitrate":30000000,"ImportFavoritesOnly":false,"AllowHWTranscoding":false,"TunerCount":3}"#
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", types): return Data(#"[{"Id":"hdhomerun"}]"#.utf8)
            case ("GET", discovery):
                let returnedCount = calls.filter { $0 == "GET \(discovery)" }.count == 1
                    ? returned : returned.replacingOccurrences(of: #""TunerCount":2"#, with: #""TunerCount":3"#)
                return Data("[\(returnedCount)]".utf8)
            case ("GET", config):
                return Data(calls.contains("POST \(route)") ? "{\"TunerHosts\":[\(saved)]}".utf8 : #"{"TunerHosts":[]}"#.utf8)
            case ("POST", route):
                let document = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertNil(document["Id"])
                XCTAssertEqual(document["DeviceId"] as? String, "device")
                XCTAssertEqual(document["Url"] as? String, "http://10.0.0.90")
                XCTAssertEqual(document["Type"] as? String, "hdhomerun")
                XCTAssertEqual(document["TunerCount"] as? Int, 3)
                return Data(saved.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let discovered = try await client.jellyfinDiscoverHDHomeRunTuners()
        let source = try XCTUnwrap(discovered.first)
        let stagedRequests = await trace.paths
        XCTAssertFalse(stagedRequests.contains("POST \(route)"))
        let added = try await client.saveJellyfinHDHomeRunTuner(source.draft, replacing: nil, discovered: source)
        XCTAssertEqual(added.id, "new")
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0 == "GET \(discovery)" }.count, 2)
        XCTAssertEqual(calls.filter { $0 == "GET \(config)" }.count, 3)
        XCTAssertEqual(calls.filter { $0 == "POST \(route)" }.count, 1)
    }

    func testJellyfinDiscoveryRefusesDisappearedMovedConfiguredAndRetiredAdds() async throws {
        let route = "/media/LiveTv/TunerHosts"
        let config = "/media/System/Configuration/livetv"
        let discovery = "/media/LiveTv/Tuners/Discover"
        let types = route + "/Types"
        let returned = #"{"Type":"hdhomerun","DeviceId":"device","Url":"http://10.0.0.90","FriendlyName":"Antenna"}"#
        for scenario in ["disappeared", "moved", "configured device", "configured address", "retired", "revoked", "edited address"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", calls.contains("GET \(config)") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", types): return Data(#"[{"Id":"hdhomerun"}]"#.utf8)
                case ("GET", discovery):
                    if calls.filter({ $0 == "GET \(discovery)" }).count > 1 {
                        if scenario == "disappeared" { return Data("[]".utf8) }
                        if scenario == "moved" { return Data("[\(returned.replacingOccurrences(of: "10.0.0.90", with: "10.0.0.91"))]".utf8) }
                    }
                    return Data("[\(returned)]".utf8)
                case ("GET", config):
                    if calls.filter({ $0 == "GET \(config)" }).count > 1 {
                        if scenario == "configured device" {
                            return Data(#"{"TunerHosts":[{"Id":"configured","Type":"hdhomerun","DeviceId":"DEVICE","Url":"10.0.0.25"}]}"#.utf8)
                        }
                        if scenario == "configured address" {
                            return Data(#"{"TunerHosts":[{"Id":"configured","Type":"hdhomerun","Url":"10.0.0.90:80/"}]}"#.utf8)
                        }
                    }
                    return Data(#"{"TunerHosts":[]}"#.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let detected = try await client.jellyfinDiscoverHDHomeRunTuners()
            let source = try XCTUnwrap(detected.first)
            var draft = source.draft
            if scenario == "edited address" { draft.address = "http://10.0.0.91" }
            do {
                _ = try await client.saveJellyfinHDHomeRunTuner(draft, replacing: nil, discovered: source,
                                                              isCurrent: { scenario != "retired" })
                XCTFail("A \(scenario) result must not be added")
            } catch AdministrationJellyfinTunerError.discoveryChanged {
                XCTAssertFalse(["revoked", "retired"].contains(scenario))
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("POST \(route)"))
            if ["revoked", "retired", "edited address"].contains(scenario) {
                XCTAssertEqual(calls.filter { $0 == "GET \(discovery)" }.count, 1)
            }
        }
    }

    func testJellyfinHDHomeRunCreateUsesAdvertisedTypeAndExactServerReadback() async throws {
        let route = "/media/LiveTv/TunerHosts"
        let config = "/media/System/Configuration/livetv"
        let tuner = #"{"Id":"saved","Type":"hdhomerun","DeviceId":"confirmed-device","Url":"10.0.0.80:80","FriendlyName":"Kitchen","ImportFavoritesOnly":true,"AllowHWTranscoding":true,"FallbackMaxStreamingBitrate":30500000}"#
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", route + "/Types"): return Data(#"[{"Id":"hdhomerun"},{"Id":"m3u"}]"#.utf8)
            case ("POST", route):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertNil(object["Id"])
                XCTAssertTrue(object["DeviceId"] is NSNull)
                XCTAssertEqual(object["Type"] as? String, "hdhomerun")
                XCTAssertEqual(object["Url"] as? String, "10.0.0.80:80")
                XCTAssertEqual(object["FriendlyName"] as? String, "Kitchen")
                XCTAssertEqual(object["ImportFavoritesOnly"] as? Bool, true)
                XCTAssertEqual(object["AllowHWTranscoding"] as? Bool, true)
                XCTAssertEqual(object["FallbackMaxStreamingBitrate"] as? Int, 30_500_000)
                XCTAssertNil(object["TunerCount"])
                XCTAssertNil(object["UserAgent"])
                XCTAssertNil(object["AllowStreamSharing"])
                return Data(tuner.utf8)
            case ("GET", config):
                return Data("{\"TunerHosts\":[\(tuner)]}".utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        var draft = AdministrationHDHomeRunTunerDraft()
        draft.address = "10.0.0.80:80"
        draft.friendlyName = "Kitchen"
        draft.maxBitrateMbps = "30.5"
        draft.importFavoritesOnly = true
        draft.allowHWTranscoding = true
        let saved = try await client.saveJellyfinHDHomeRunTuner(draft, replacing: nil)
        XCTAssertEqual(saved.id, "saved")
        XCTAssertEqual(saved.hdHomeRunDraft, draft)
        let calls = await trace.paths
        XCTAssertEqual(calls, ["GET /media/Users/Me", "GET \(route)/Types", "GET /media/Users/Me", "POST \(route)",
                               "GET /media/Users/Me", "GET \(config)"])
    }

    func testJellyfinHDHomeRunEditPreservesOnlyItsFreshTargetAndVerifiesChangedFields() async throws {
        let route = "/media/LiveTv/TunerHosts"
        let config = "/media/System/Configuration/livetv"
        let trace = EncodingConfigurationTrace()
        let starting = #"{"Id":"exact","Type":"hdhomerun","DeviceId":"before","Url":"10.0.0.25","FriendlyName":"Old","ImportFavoritesOnly":true,"AllowHWTranscoding":false,"Unknown":{"revision":1}}"#
        let updated = #"{"Id":"exact","Type":"hdhomerun","DeviceId":"after","Url":"http://10.0.0.30:80","ImportFavoritesOnly":true,"AllowHWTranscoding":true,"Unknown":{"revision":2}}"#
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/Me"): return Self.adminPolicy
            case ("GET", route + "/Types"): return Data(#"[{"Id":"hdhomerun"}]"#.utf8)
            case ("GET", config):
                let configs = calls.filter { $0 == "GET \(config)" }.count
                let source = configs == 1 ? starting : configs == 2
                    ? starting.replacingOccurrences(of: #""revision":1"#, with: #""revision":2"#)
                        .replacingOccurrences(of: #""AllowHWTranscoding":false"#, with: #""AllowHWTranscoding":true"#)
                    : updated
                return Data("{\"TunerHosts\":[\(source),{\"Id\":\"same-label\",\"Type\":\"m3u\",\"FriendlyName\":\"Old\"}]}".utf8)
            case ("POST", route):
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
                XCTAssertEqual(object["Id"] as? String, "exact")
                XCTAssertEqual(object["DeviceId"] as? String, "before")
                XCTAssertEqual(object["Type"] as? String, "hdhomerun")
                XCTAssertEqual(object["Url"] as? String, "http://10.0.0.30:80")
                XCTAssertTrue(object["FriendlyName"] is NSNull)
                XCTAssertEqual(object["AllowHWTranscoding"] as? Bool, true)
                XCTAssertEqual((object["Unknown"] as? [String: Int])?["revision"], 2)
                return Data(updated.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.jellyfinTunerAdministration()
        let original = try XCTUnwrap(inventory.hosts.first)
        XCTAssertTrue(inventory.supportsHDHomeRun)
        XCTAssertTrue(inventory.canEdit(original))
        XCTAssertFalse(inventory.supportsM3U)
        XCTAssertFalse(inventory.canEdit(try XCTUnwrap(inventory.hosts.last)))
        var draft = try XCTUnwrap(original.hdHomeRunDraft)
        draft.address = "http://10.0.0.30:80"
        draft.friendlyName = ""
        let saved = try await client.saveJellyfinHDHomeRunTuner(draft, replacing: original)
        XCTAssertEqual(saved.id, original.id)
        XCTAssertEqual(saved.hdHomeRunDraft?.friendlyName, "")
        XCTAssertEqual(saved.hdHomeRunDraft?.allowHWTranscoding, true)
        XCTAssertFalse(saved.matchesSavedDevice(original))
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0 == "POST \(route)" }.count, 1)
        XCTAssertEqual(calls.filter { $0 == "GET \(config)" }.count, 3)
    }

    func testJellyfinHDHomeRunRejectsCaseFoldedCollisionsAndRequiresTheExactID() async throws {
        let route = "/media/LiveTv/TunerHosts"
        let config = "/media/System/Configuration/livetv"
        let exact = #"{"Id":"saved-id","Type":"hdhomerun","DeviceId":"device","Url":"10.0.0.25","FriendlyName":"Original"}"#
        let edited = exact.replacingOccurrences(of: "Original", with: "Edited")
        for (beforeWrite, duplicate) in [(true, true), (true, false), (false, true), (false, false)] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    return Self.adminPolicy
                case ("GET", route + "/Types"):
                    return Data(#"[{"Id":"hdhomerun"}]"#.utf8)
                case ("GET", config):
                    let reads = calls.filter { $0 == "GET \(config)" }.count
                    var rows = reads > 2 ? [edited] : [exact]
                    if reads == (beforeWrite ? 2 : 3) {
                        let differentCase = rows[0].replacingOccurrences(of: "saved-id", with: "SAVED-ID")
                        rows = duplicate ? [differentCase, rows[0]] : [differentCase]
                    }
                    return Data("{\"TunerHosts\":[\(rows.joined(separator: ","))]}".utf8)
                case ("POST", route):
                    return Data(edited.utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.jellyfinTunerAdministration()
            let target = try XCTUnwrap(inventory.hosts.first)
            var draft = try XCTUnwrap(target.hdHomeRunDraft)
            draft.friendlyName = "Edited"
            do {
                _ = try await client.saveJellyfinHDHomeRunTuner(draft, replacing: target)
                XCTFail("A tuner with a case-folded ID mismatch or collision cannot be confirmed")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(beforeWrite)
            } catch AdministrationJellyfinTunerError.unconfirmed {
                XCTAssertFalse(beforeWrite)
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(route)" }.count, beforeWrite ? 0 : 1)
        }
    }

    func testJellyfinHDHomeRunRefusesInvalidRetiredRevokedStaleOrUnconfirmedSaves() async throws {
        let route = "/media/LiveTv/TunerHosts"
        let config = "/media/System/Configuration/livetv"
        let originalObject = #"{"Id":"entry","Type":"hdhomerun","DeviceId":"device","Url":"10.0.0.25","FriendlyName":"Old"}"#
        for scenario in ["revoked", "stale", "unadvertised", "missed readback", "changed readback"] {
            let trace = EncodingConfigurationTrace()
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/Me"):
                    if scenario == "revoked", calls.contains("GET \(route)/Types") {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case ("GET", route + "/Types"):
                    if scenario == "unadvertised", calls.filter({ $0 == "GET \(route)/Types" }).count > 1 {
                        return Data(#"[{"Id":"m3u"}]"#.utf8)
                    }
                    return Data(#"[{"Id":"hdhomerun"}]"#.utf8)
                case ("GET", config):
                    let previous = calls.filter { $0 == "GET \(config)" }.count
                    if scenario == "stale", previous > 1 {
                        let stale = originalObject.replacingOccurrences(of: "10.0.0.25", with: "10.0.0.60")
                        return Data("{\"TunerHosts\":[\(stale)]}".utf8)
                    }
                    if scenario == "missed readback", calls.contains("POST \(route)") {
                        return Data(#"{"TunerHosts":[]}"#.utf8)
                    }
                    return Data("{\"TunerHosts\":[\(originalObject)]}".utf8)
                case ("POST", route):
                    return Data(originalObject.replacingOccurrences(of: "Old", with: "Changed").utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let inventory = try await client.jellyfinTunerAdministration()
            let original = try XCTUnwrap(inventory.hosts.first)
            var draft = try XCTUnwrap(original.hdHomeRunDraft)
            draft.friendlyName = "Changed"
            do {
                _ = try await client.saveJellyfinHDHomeRunTuner(draft, replacing: original)
                XCTFail("Unexpected HDHomeRun save in \(scenario)")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "stale")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch AdministrationJellyfinTunerError.hdHomeRunUnavailable {
                XCTAssertEqual(scenario, "unadvertised")
            } catch AdministrationJellyfinTunerError.unconfirmed {
                XCTAssertTrue(["missed readback", "changed readback"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertEqual(calls.filter { $0 == "POST \(route)" }.count, scenario.hasSuffix("readback") ? 1 : 0)
        }

        let forbidden = EncodingConfigurationTrace()
        let jellyfin = makeClient(kind: .jellyfin) { request in
            await forbidden.record(request)
            throw MediaServerError.invalidResponse
        }
        let emby = makeClient(kind: .emby) { request in
            await forbidden.record(request)
            throw MediaServerError.invalidResponse
        }
        var draft = AdministrationHDHomeRunTunerDraft()
        for invalid in ["", "file:///tmp/test", "http://embedded:secret@10.0.0.20", "http://10.0.0.20?private=1", "http://[::1]:99999"] {
            draft.address = invalid
            do {
                _ = try await jellyfin.saveJellyfinHDHomeRunTuner(draft, replacing: nil)
                XCTFail("Invalid tuner address must fail before transport")
            } catch AdministrationJellyfinTunerError.invalidHDHomeRunAddress {}
        }
        draft.address = "10.0.0.20"
        do {
            _ = try await jellyfin.saveJellyfinHDHomeRunTuner(draft, replacing: nil, isCurrent: { false })
            XCTFail("A retired profile must not configure HDHomeRun")
        } catch is CancellationError {}
        do {
            _ = try await emby.saveJellyfinHDHomeRunTuner(draft, replacing: nil)
            XCTFail("Emby must not use the Jellyfin write contract")
        } catch AdministrationConfigurationError.unsupported {}
        let denied = await forbidden.paths
        XCTAssertTrue(denied.isEmpty)
    }

    func testJellyfinM3UTunerUsesAdvertisedTypeAndExactCreateFields() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let tuners = "/media/LiveTv/TunerHosts"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            await trace.record(request)
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/Me", "GET"): return Self.adminPolicy
            case (config, "GET"):
                return Data(#"{"TunerHosts":[{"Id":"h","Type":"hdhomerun","FriendlyName":"Hardware"},{"Id":"p","Type":"m3u","Url":"https://test.invalid/tv.m3u?key=fixture-reference"}]}"#.utf8)
            case (types, "GET"):
                return Data(#"[{"Id":"m3u","Name":"M3U Tuner"},{"Id":"hdhomerun","Name":"Other"}]"#.utf8)
            case (tuners, "POST"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data(#"{"Id":"created","Type":"m3u","Url":"/srv/tv.m3u"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }

        let inventory = try await client.jellyfinTunerAdministration()
        XCTAssertTrue(inventory.supportsM3U)
        XCTAssertEqual(inventory.hosts.map(\.id), ["h", "p"])
        XCTAssertEqual(inventory.hosts.map(\.type), ["hdhomerun", "m3u"])
        XCTAssertEqual(inventory.hosts.last?.displaySource, "https://test.invalid/tv.m3u")
        var draft = AdministrationM3UTunerDraft()
        draft.url = " /srv/tv.m3u "
        draft.tunerCount = "2"
        draft.maxBitrateMbps = " "
        draft.allowFmp4 = true
        draft.allowStreamSharing = false
        let created = try await client.saveJellyfinM3UTuner(draft, replacing: nil)
        XCTAssertEqual(created.id, "created")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertNil(body["Id"])
        XCTAssertEqual(body["Type"] as? String, "m3u")
        XCTAssertEqual(body["Url"] as? String, "/srv/tv.m3u")
        for field in ["FriendlyName", "UserAgent", "DeviceId"] { XCTAssertTrue(body[field] is NSNull) }
        XCTAssertEqual(body["TunerCount"] as? Int, 2)
        XCTAssertEqual(body["FallbackMaxStreamingBitrate"] as? Int, 30_000_000)
        XCTAssertEqual(body["AllowFmp4TranscodingContainer"] as? Bool, true)
        XCTAssertEqual(body["AllowStreamSharing"] as? Bool, false)
        XCTAssertEqual(body["EnableStreamLooping"] as? Bool, false)
        XCTAssertEqual(body["IgnoreDts"] as? Bool, true)
        XCTAssertEqual(body["ReadAtNativeFramerate"] as? Bool, true)
        XCTAssertEqual(body["AllowHWTranscoding"] as? Bool, false)
        XCTAssertEqual(body["ImportFavoritesOnly"] as? Bool, false)
        let calls = await trace.paths
        XCTAssertEqual(calls, [
            "GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "GET \(types)",
            "GET /media/Users/Me", "GET \(types)", "GET /media/Users/Me", "POST \(tuners)",
        ])
    }

    func testJellyfinM3UTunerEditTargetsOnlyItsFreshRawRow() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let tuners = "/media/LiveTv/TunerHosts"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let calls = await trace.record(request)
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/Me", "GET"): return Self.adminPolicy
            case (types, "GET"): return Data(#"[{"Id":"m3u"}]"#.utf8)
            case (config, "GET"):
                let reads = calls.filter { $0 == "GET \(config)" }.count
                let row: [String: Any] = [
                    "Id": "primary", "Type": "m3u", "DeviceId": "attached",
                    "Url": "/original.m3u", "FriendlyName": "Before", "UserAgent": "Old user agent",
                    "TunerCount": 2, "FallbackMaxStreamingBitrate": 0, "AllowHWTranscoding": true,
                    "AllowStreamSharing": reads == 1, "Vendor": [NSNull(), reads],
                ]
                return try JSONSerialization.data(withJSONObject: ["TunerHosts": [row], "ListingProviders": [["Id": "keep"]]])
            case (tuners, "POST"):
                return Data(#"{"Id":"primary","DeviceId":"attached","Type":"m3u","Url":"/original.m3u","FriendlyName":"After"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.jellyfinTunerAdministration()
        let selected = try XCTUnwrap(original.hosts.first)
        var edit = selected.draft
        edit.friendlyName = "After"
        edit.userAgent = ""
        edit.maxBitrateMbps = "12.5"
        let updated = try await client.saveJellyfinM3UTuner(edit, replacing: selected)
        XCTAssertEqual(updated.id, "primary")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["Id"] as? String, "primary")
        XCTAssertEqual(body["DeviceId"] as? String, "attached")
        XCTAssertEqual(body["Type"] as? String, "m3u")
        XCTAssertEqual(body["Url"] as? String, "/original.m3u")
        XCTAssertEqual(body["FriendlyName"] as? String, "After")
        XCTAssertTrue(body["UserAgent"] is NSNull)
        XCTAssertEqual(body["FallbackMaxStreamingBitrate"] as? Int, 12_500_000)
        XCTAssertEqual(body["TunerCount"] as? Int, 2)
        XCTAssertEqual(body["AllowHWTranscoding"] as? Bool, true)
        XCTAssertEqual(body["AllowStreamSharing"] as? Bool, false)
        XCTAssertEqual((body["Vendor"] as? [Any])?.last as? Int, 2)
        XCTAssertNil(body["ListingProviders"])
        let calls = await trace.paths
        XCTAssertEqual(calls, [
            "GET /media/Users/Me", "GET \(config)", "GET /media/Users/Me", "GET \(types)",
            "GET /media/Users/Me", "GET \(types)", "GET /media/Users/Me", "GET \(config)",
            "GET /media/Users/Me", "POST \(tuners)",
        ])
    }

    func testJellyfinTunerRejectsRevokedRetiredUnadvertisedChangedAndAmbiguousRecords() async throws {
        let config = "/media/System/Configuration/livetv"
        let types = "/media/LiveTv/TunerHosts/Types"
        let tuners = "/media/LiveTv/TunerHosts"
        for scenario in ["revoked", "retired", "unadvertised", "changed", "replaced", "duplicate"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let calls = await trace.record(request)
                let typeReads = calls.filter { $0 == "GET \(types)" }.count
                let configReads = calls.filter { $0 == "GET \(config)" }.count
                switch request.url?.path {
                case "/media/Users/Me":
                    if scenario == "revoked", typeReads == 1 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case types:
                    if scenario == "retired", typeReads == 2 { await scope.retire() }
                    if scenario == "unadvertised", typeReads == 2 { return Data(#"[{"Id":"hdhomerun"}]"#.utf8) }
                    return Data(#"[{"Id":"m3u"}]"#.utf8)
                case config:
                    let row: [String: Any] = [
                        "Id": "primary", "Type": "m3u", "Url": "/original.m3u",
                        "DeviceId": scenario == "replaced" && configReads == 2 ? "different" : "attached",
                        "FriendlyName": scenario == "changed" && configReads == 2 ? "Concurrent" : "Before",
                    ]
                    return try JSONSerialization.data(withJSONObject: ["TunerHosts": scenario == "duplicate" && configReads == 2 ? [row, row] : [row]])
                default: throw MediaServerError.invalidResponse
                }
            }
            let initial = try await client.jellyfinTunerAdministration(isCurrent: { scope.current })
            let selected = try XCTUnwrap(initial.hosts.first)
            var edit = selected.draft
            edit.friendlyName = "Proposed"
            do {
                _ = try await client.saveJellyfinM3UTuner(edit, replacing: selected, isCurrent: { scope.current })
                XCTFail("A revoked, stale or ambiguous tuner edit must never reach POST.")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationJellyfinTunerError.m3uUnavailable {
                XCTAssertEqual(scenario, "unadvertised")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["changed", "replaced", "duplicate"].contains(scenario))
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("POST \(tuners)"))
        }
    }

    func testJellyfinTunerRejectsInvalidDraftAndAvoidsRetryingAnUnconfirmedCreate() async throws {
        let types = "/media/LiveTv/TunerHosts/Types"
        let tuners = "/media/LiveTv/TunerHosts"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case types: return Data(#"[{"Id":"m3u"}]"#.utf8)
            case tuners: return Data(#"{"Type":"m3u","Url":"/tv.m3u"}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        var draft = AdministrationM3UTunerDraft()
        do {
            _ = try await client.saveJellyfinM3UTuner(draft, replacing: nil)
            XCTFail("An empty M3U source must fail before any request.")
        } catch AdministrationJellyfinTunerError.sourceRequired {}
        draft.url = "/tv.m3u"
        draft.maxBitrateMbps = "99999999"
        do {
            _ = try await client.saveJellyfinM3UTuner(draft, replacing: nil)
            XCTFail("An out-of-range bitrate must fail before any request.")
        } catch AdministrationJellyfinTunerError.invalidBitrate {}
        let before = await trace.paths
        XCTAssertTrue(before.isEmpty)
        draft.maxBitrateMbps = ""
        do {
            _ = try await client.saveJellyfinM3UTuner(draft, replacing: nil)
            XCTFail("A create without a confirmed server identity must remain unconfirmed.")
        } catch AdministrationJellyfinTunerError.unconfirmed {}
        let calls = await trace.paths
        XCTAssertEqual(calls.filter { $0 == "POST \(tuners)" }.count, 1)
    }

    func testEmbyAdvancedCodecEditsOnlyReorderTheirExactDecoderMediaGroup() async throws {
        let path = "/media/System/Configuration/encoding"
        let catalog = "/media/Encoding/CodecInformation/Video"
        let trace = EncodingConfigurationTrace()
        let av = AdministrationEmbyCodecIdentity(id: "av", direction: .decoder, mediaType: "H.264")
        let encoder = AdministrationEmbyCodecIdentity(id: "enc", direction: .encoder, mediaType: "H.264")
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/current", "GET"): return Self.adminPolicy
            case (catalog, "GET"):
                return Data(#"[{"Id":"qsv","Name":"Quick Sync","IsHardwareCodec":true,"Direction":"Decoder","MediaTypeName":"H.264"},{"Id":"av","Name":"VA-API","IsHardwareCodec":true,"Direction":"Decoder","MediaTypeName":"H.264"},{"Id":"enc","Name":"Encoder","IsHardwareCodec":true,"Direction":"Encoder","MediaTypeName":"H.264"},{"Id":"hevc","IsHardwareCodec":true,"Direction":"Decoder","MediaTypeName":"HEVC"},{"Id":"new","IsHardwareCodec":true,"Direction":"Decoder","MediaTypeName":"AV1","DefaultPriority":60,"IsEnabledByDefault":true},{"Id":"software","IsHardwareCodec":false,"Direction":"Encoder","MediaTypeName":"H.264"}]"#.utf8)
            case (path, "GET"):
                let reads = calls.filter { $0 == "GET \(path)" }.count
                return try JSONSerialization.data(withJSONObject: [
                    "HardwareAccelerationMode": 2,
                    "TranscodingTempPath": reads == 1 ? "/old" : "/concurrent",
                    "CodecConfigurations": [
                        ["CodecId": "qsv", "Priority": 90, "IsEnabled": true, "Opaque": ["retain", NSNull()]],
                        ["CodecId": "av", "Priority": 80, "IsEnabled": false],
                        ["CodecId": "enc", "Priority": 40, "IsEnabled": false],
                        ["CodecId": "hevc", "Priority": 290, "IsEnabled": true],
                        ["CodecId": "unknown", "Priority": 700, "Future": ["nested": true]],
                    ],
                ])
            case (path, "POST"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        _ = try await client.saveEncodingConfiguration([:], from: original, for: .emby, embyCodecEdits: [
            .move(av, .up, expectedGroup: ["qsv", "av"]),
            .enabled(encoder, true),
        ])
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["HardwareAccelerationMode"] as? Int, 2)
        XCTAssertEqual(body["TranscodingTempPath"] as? String, "/concurrent")
        let list = try XCTUnwrap(body["CodecConfigurations"] as? [[String: Any]])
        XCTAssertEqual(list.compactMap { $0["CodecId"] as? String }, ["qsv", "av", "enc", "hevc", "unknown", "new"])
        XCTAssertEqual(list.compactMap { $0["Priority"] as? Int }, [99, 100, 40, 290, 700, 0])
        XCTAssertEqual(list.compactMap { $0["IsEnabled"] as? Bool }, [true, false, true, true, false])
        XCTAssertTrue((list[0]["Opaque"] as? [Any])?.last is NSNull)
        XCTAssertEqual((list[4]["Future"] as? [String: Bool])?["nested"], true)
        let calls = await trace.paths
        XCTAssertEqual(calls, [
            "GET /media/Users/current", "GET \(path)", "GET /media/Users/current", "GET \(catalog)",
            "GET /media/Users/current", "GET \(path)", "GET /media/Users/current", "POST \(path)",
        ])
    }

    func testEmbyAdvancedCodecEditsRejectCrossGroupAndConcurrentChanges() async throws {
        let path = "/media/System/Configuration/encoding"
        let catalog = "/media/Encoding/CodecInformation/Video"
        let av = AdministrationEmbyCodecIdentity(id: "av", direction: .decoder, mediaType: "H.264")
        for scenario in ["list", "mode", "catalog", "wrongGroup", "boundary", "revoked", "retired"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .emby) { request in
                let calls = await trace.record(request)
                let reads = calls.filter { $0 == "GET \(path)" }.count
                switch (request.url?.path, request.httpMethod) {
                case ("/media/Users/current", "GET"):
                    if scenario == "revoked", reads > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case (catalog, "GET"):
                    if scenario == "retired" { await scope.retire() }
                    let mediaType = scenario == "catalog" ? "HEVC" : "H.264"
                    return try JSONSerialization.data(withJSONObject: [
                        ["Id": "qsv", "IsHardwareCodec": true, "Direction": "Decoder", "MediaTypeName": "H.264"],
                        ["Id": "av", "IsHardwareCodec": true, "Direction": "Decoder", "MediaTypeName": mediaType],
                        ["Id": "enc", "IsHardwareCodec": true, "Direction": "Encoder", "MediaTypeName": "H.264"],
                    ])
                case (path, "GET"):
                    return try JSONSerialization.data(withJSONObject: [
                        "HardwareAccelerationMode": scenario == "mode" && reads > 1 ? 1 : 2,
                        "CodecConfigurations": [
                            ["CodecId": "qsv", "Priority": scenario == "list" && reads > 1 ? 17 : 90, "IsEnabled": true],
                            ["CodecId": "av", "Priority": 80, "IsEnabled": false],
                        ],
                    ])
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.encodingConfiguration(for: .emby, isCurrent: { scope.current })
            let expected = scenario == "wrongGroup" ? ["qsv", "av", "enc"] : ["qsv", "av"]
            let direction: AdministrationEmbyCodecMovement = scenario == "boundary" ? .down : .up
            do {
                _ = try await client.saveEncodingConfiguration([:], from: original, for: .emby,
                                                                embyCodecEdits: [.move(av, direction, expectedGroup: expected)],
                                                                isCurrent: { scope.current })
                XCTFail("Stale or cross-group Emby codec edits must never reach the configuration POST.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["list", "mode", "catalog", "wrongGroup", "boundary"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let calls = await trace.paths
            XCTAssertFalse(calls.contains("POST \(path)"))
            XCTAssertEqual(calls.contains("GET \(catalog)"), scenario != "revoked")
        }
    }

    func testEmbyEnteringAdvancedSavesCodecEditsWithFreshDefaultsAndProtectsOtherModes() async throws {
        let path = "/media/System/Configuration/encoding"
        let catalog = "/media/Encoding/CodecInformation/Video"
        let codec = AdministrationEmbyCodecIdentity(id: "capture", direction: .decoder, mediaType: "AV1")
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            await trace.record(request)
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/current", "GET"): return Self.adminPolicy
            case (catalog, "GET"):
                return Data(#"[{"Id":"capture","IsHardwareCodec":true,"Direction":"Decoder","MediaTypeName":"AV1","DefaultPriority":90,"IsEnabledByDefault":false}]"#.utf8)
            case (path, "GET"):
                return Data(#"{"HardwareAccelerationMode":1,"CodecConfigurations":[],"EnableSoftwareToneMapping":true}"#.utf8)
            case (path, "POST"): return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        for changes: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [:], [.embyHardwareAcceleration: .integer(0)],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(changes, from: original, for: .emby,
                                                                embyCodecEdits: [.enabled(codec, true)])
                XCTFail("Only an Advanced Emby configuration can save codec preferences.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let before = await trace.paths
        XCTAssertEqual(before, ["GET /media/Users/current", "GET \(path)"])
        let updated = try await client.saveEncodingConfiguration([.embyHardwareAcceleration: .integer(2)], from: original,
                                                                  for: .emby, embyCodecEdits: [.enabled(codec, true)])
        XCTAssertEqual(updated.embyHardwareMode, .advanced)
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        let row = try XCTUnwrap((body["CodecConfigurations"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["CodecId"] as? String, "capture")
        XCTAssertEqual(row["IsEnabled"] as? Bool, true)
        XCTAssertEqual(row["Priority"] as? Int, 90)
        XCTAssertEqual(body["EnableSoftwareToneMapping"] as? Bool, true)
    }

    func testEmbyHardwareModeGatesOnlyNewAccelerationAndSeedsFreshAdvancedDefaults() async throws {
        let path = "/media/System/Configuration/encoding"
        let info = "/media/System/Info"
        let security = "/media/Plugins/SecurityInfo"
        let catalog = "/media/Encoding/CodecInformation/Video"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let requests = await trace.record(request)
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/current", "GET"): return Self.adminPolicy
            case (info, "GET"): return Data(#"{"HardwareAccelerationRequiresPremiere":true}"#.utf8)
            case (security, "GET"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"{"IsMBSupporter":false,"SupporterKey":"synthetic-private-reference"}"#.utf8)
            case (catalog, "GET"):
                return Data(#"[{"Id":"qsv-dec","IsHardwareCodec":true,"DefaultPriority":80,"IsEnabledByDefault":true},{"Id":"vaapi-enc","IsHardwareCodec":true},{"Id":"x264","IsHardwareCodec":false,"DefaultPriority":99,"IsEnabledByDefault":true}]"#.utf8)
            case (path, "GET"):
                let reads = requests.filter { $0 == "GET \(path)" }.count
                return try JSONSerialization.data(withJSONObject: [
                    "HardwareAccelerationMode": 0, "CodecConfigurations": [],
                    "EnableSoftwareToneMapping": true, "DownMixAudioBoost": reads == 1 ? 2 : 1.25,
                    "TranscodingTempPath": "/kept/temp", "Unknown": [NSNull(), reads],
                ])
            case (path, "POST"):
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        XCTAssertEqual(original.text(.embyHardwareAcceleration), "0")
        let edits: [AdministrationEncodingField: AdministrationConfigurationEdit] = [.embyHardwareAcceleration: .integer(2)]
        do {
            _ = try await client.saveEncodingConfiguration(edits, from: original, for: .emby, embyHardwarePremiereAcknowledged: .automatic)
            XCTFail("An acknowledgement for a different hardware mode must not allow Advanced.")
        } catch AdministrationEmbyHardwareError.premiereRequired(let mode) {
            XCTAssertEqual(mode, .advanced)
        }
        let blocked = await trace.paths
        XCTAssertEqual(blocked, [
            "GET /media/Users/current", "GET \(path)", "GET /media/Users/current", "GET \(info)", "GET /media/Users/current", "GET \(security)",
        ])
        let updated = try await client.saveEncodingConfiguration(edits, from: original, for: .emby,
                                                                  embyHardwarePremiereAcknowledged: .advanced)
        XCTAssertEqual(updated.text(.embyHardwareAcceleration), "2")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["HardwareAccelerationMode"] as? Int, 2)
        XCTAssertEqual(body["DownMixAudioBoost"] as? Double, 1.25)
        XCTAssertEqual(body["EnableSoftwareToneMapping"] as? Bool, true)
        XCTAssertEqual(body["TranscodingTempPath"] as? String, "/kept/temp")
        XCTAssertEqual((body["Unknown"] as? [Any])?.last as? Int, 2)
        XCTAssertNil(body["SupporterKey"])
        let codecs = try XCTUnwrap(body["CodecConfigurations"] as? [[String: Any]])
        XCTAssertEqual(codecs.compactMap { $0["CodecId"] as? String }, ["qsv-dec", "vaapi-enc"])
        XCTAssertEqual(codecs.compactMap { $0["Priority"] as? Int }, [80, 0])
        XCTAssertEqual(codecs.compactMap { $0["IsEnabled"] as? Bool }, [true, false])
        let paths = await trace.paths
        XCTAssertEqual(Array(paths.dropFirst(blocked.count)), [
            "GET /media/Users/current", "GET \(info)",
            "GET /media/Users/current", "GET \(security)",
            "GET /media/Users/current", "GET \(catalog)",
            "GET /media/Users/current", "GET \(path)",
            "GET /media/Users/current", "POST \(path)",
        ])
    }

    func testEmbyHardwareModeKeepsKnownAdvancedEntriesAndClearsOnlyCurrentCodecList() async throws {
        let path = "/media/System/Configuration/encoding"
        let catalog = "/media/Encoding/CodecInformation/Video"
        for scenario in ["seed", "missingCatalog", "clear", "conflict", "revoked", "retired"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .emby) { request in
                let requests = await trace.record(request)
                let reads = requests.filter { $0 == "GET \(path)" }.count
                switch (request.url?.path, request.httpMethod) {
                case ("/media/Users/current", "GET"):
                    if scenario == "revoked", reads > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case (catalog, "GET"):
                    if scenario == "missingCatalog" { throw MediaServerError.http(404) }
                    return Data(#"[{"Id":"saved","IsHardwareCodec":true,"DefaultPriority":99,"IsEnabledByDefault":true},{"Id":"new","IsHardwareCodec":true,"DefaultPriority":100,"IsEnabledByDefault":true}]"#.utf8)
                case (path, "GET"):
                    if scenario == "retired", reads == 2 { await scope.retire() }
                    let changing = ["seed", "missingCatalog"].contains(scenario)
                    return try JSONSerialization.data(withJSONObject: [
                        "HardwareAccelerationMode": changing ? 1 : 2,
                        "CodecConfigurations": [["CodecId": "saved", "Priority": scenario == "conflict" && reads == 2 ? 100 : 44,
                                                 "IsEnabled": false, "Extension": ["keep", NSNull()]]],
                    ])
                case (path, "POST"):
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.encodingConfiguration(for: .emby, isCurrent: { scope.current })
            do {
                let selected = ["seed", "missingCatalog"].contains(scenario) ? 2 : 0
                _ = try await client.saveEncodingConfiguration([.embyHardwareAcceleration: .integer(selected)],
                                                                from: original, for: .emby, isCurrent: { scope.current })
                XCTAssertTrue(["seed", "clear"].contains(scenario))
            } catch MediaServerError.http(404) {
                XCTAssertEqual(scenario, "missingCatalog")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "conflict")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let requests = await trace.paths
            let posts = await trace.posts
            XCTAssertEqual(requests.contains("GET \(catalog)"), ["seed", "missingCatalog"].contains(scenario))
            if ["seed", "clear"].contains(scenario) {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
                let codecs = try XCTUnwrap(body["CodecConfigurations"] as? [[String: Any]])
                if scenario == "seed" {
                    XCTAssertEqual(body["HardwareAccelerationMode"] as? Int, 2)
                    XCTAssertEqual(codecs.compactMap { $0["CodecId"] as? String }, ["saved", "new"])
                    XCTAssertEqual(codecs.compactMap { $0["Priority"] as? Int }, [44, 0])
                    XCTAssertEqual(codecs.compactMap { $0["IsEnabled"] as? Bool }, [false, false])
                    XCTAssertTrue((codecs.first?["Extension"] as? [Any])?.last is NSNull)
                } else {
                    XCTAssertEqual(body["HardwareAccelerationMode"] as? Int, 0)
                    XCTAssertTrue(codecs.isEmpty)
                }
            } else {
                XCTAssertFalse(requests.contains("POST \(path)"))
            }
        }
    }

    func testEmbyToneMappingLoadsAdvertisedModesAndSavesFreshFlagsWithoutKey() async throws {
        let path = "/media/System/Configuration/encoding"
        let options = "/media/Encoding/FullToneMapOptions"
        let security = "/media/Plugins/SecurityInfo"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let requests = await trace.record(request)
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/current", "GET"): return Self.adminPolicy
            case (options, "GET"):
                return Data(#"{"Object":{"OptionsVisibility":{"IsSoftwareToneMappingAvailable":true,"IsAnyHardwareToneMappingAvailable":false},"FeatureRequiresPremiere":true}}"#.utf8)
            case (security, "GET"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
                return Data(#"{"IsMBSupporter":true,"SupporterKey":"synthetic-private-reference"}"#.utf8)
            case (path, "GET"):
                let reads = requests.filter { $0 == "GET \(path)" }.count
                return try JSONSerialization.data(withJSONObject: [
                    "EnableSoftwareToneMapping": false,
                    "EnableHardwareToneMapping": true,
                    "EnableTonemapping": true,
                    "DownMixAudioBoost": reads == 1 ? 2 : 1.25,
                    "HardwareAccelerationMode": reads,
                    "TranscodingTempPath": "/media/cache",
                    "Unknown": [NSNull(), reads],
                ])
            case (path, "POST"):
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        let caps = try await client.embyToneMappingCapabilities()
        XCTAssertTrue(caps.software && caps.requiresPremiere)
        XCTAssertFalse(caps.hardware)
        let before = await trace.paths
        XCTAssertEqual(before, ["GET /media/Users/current", "GET \(path)", "GET /media/Users/current", "GET \(options)"])
        let active = try await client.embyToneMappingPremiereIsActive()
        XCTAssertTrue(active)
        let saved = try await client.saveEncodingConfiguration([.embySoftwareToneMapping: .bool(true)], from: original, for: .emby)
        XCTAssertEqual(saved.text(.embySoftwareToneMapping), "true")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let data = try XCTUnwrap(posts.first)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("synthetic-private-reference"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["EnableSoftwareToneMapping"] as? Bool, true)
        XCTAssertEqual(body["EnableHardwareToneMapping"] as? Bool, true)
        XCTAssertEqual(body["EnableTonemapping"] as? Bool, true)
        XCTAssertNil(body["SupporterKey"])
        XCTAssertEqual(body["DownMixAudioBoost"] as? Double, 1.25)
        XCTAssertEqual(body["HardwareAccelerationMode"] as? Int, 2)
        XCTAssertEqual(body["TranscodingTempPath"] as? String, "/media/cache")
        XCTAssertEqual((body["Unknown"] as? [Any])?.last as? Int, 2)
        let requests = await trace.paths
        XCTAssertEqual(requests, [
            "GET /media/Users/current", "GET \(path)",
            "GET /media/Users/current", "GET \(options)",
            "GET /media/Users/current", "GET \(security)",
            "GET /media/Users/current", "GET \(options)",
            "GET /media/Users/current", "GET \(security)",
            "GET /media/Users/current", "GET \(path)",
            "GET /media/Users/current", "POST \(path)",
        ])
    }

    func testEmbyToneMappingRechecksEntitlementVisibilityAndCurrentScopeBeforePosting() async throws {
        let path = "/media/System/Configuration/encoding"
        let options = "/media/Encoding/FullToneMapOptions"
        let security = "/media/Plugins/SecurityInfo"
        for scenario in ["inactive", "acknowledged", "ungated", "disable", "unadvertised", "malformed", "legacy", "revoked", "retired"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .emby) { request in
                let requests = await trace.record(request)
                let reads = requests.filter { $0 == "GET \(path)" }.count
                switch (request.url?.path, request.httpMethod) {
                case ("/media/Users/current", "GET"):
                    if scenario == "revoked", reads > 0 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case (path, "GET"):
                    return try JSONSerialization.data(withJSONObject: ["EnableHardwareToneMapping": scenario == "disable"])
                case (options, "GET"):
                    if scenario == "legacy" { throw MediaServerError.http(404) }
                    if scenario == "malformed" {
                        return Data(#"{"Object":{"OptionsVisibility":{"IsAnyHardwareToneMappingAvailable":"true"}}}"#.utf8)
                    }
                    if scenario == "retired" { await scope.retire() }
                    return try JSONSerialization.data(withJSONObject: ["Object": [
                        "OptionsVisibility": ["IsAnyHardwareToneMappingAvailable": scenario != "unadvertised"],
                        "FeatureRequiresPremiere": scenario != "ungated",
                    ]])
                case (security, "GET"):
                    return Data(#"{"IsMBSupporter":false,"SupporterKey":"synthetic-private-reference"}"#.utf8)
                case (path, "POST"):
                    XCTAssertTrue(["acknowledged", "ungated", "disable"].contains(scenario))
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.encodingConfiguration(for: .emby, isCurrent: { scope.current })
            let acknowledgement: Set<AdministrationEncodingField> = scenario == "acknowledged" ? [.embyHardwareToneMapping] : []
            do {
                _ = try await client.saveEncodingConfiguration([.embyHardwareToneMapping: .bool(scenario != "disable")],
                                                                from: original, for: .emby,
                                                                embyPremiereAcknowledged: acknowledgement,
                                                                isCurrent: { scope.current })
                XCTAssertTrue(["acknowledged", "ungated", "disable"].contains(scenario))
            } catch AdministrationEmbyToneMappingError.premiereRequired(let fields) {
                XCTAssertEqual(scenario, "inactive")
                XCTAssertEqual(fields, [.embyHardwareToneMapping])
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(["unadvertised", "malformed", "legacy"].contains(scenario))
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let requests = await trace.paths
            let posts = await trace.posts
            XCTAssertEqual(requests.contains("GET \(options)"), scenario != "revoked")
            XCTAssertEqual(requests.contains("GET \(security)"), ["inactive", "acknowledged"].contains(scenario))
            if ["acknowledged", "ungated", "disable"].contains(scenario) {
                XCTAssertEqual(requests.last, "POST \(path)")
                let data = try XCTUnwrap(posts.first)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(payload["EnableHardwareToneMapping"] as? Bool, scenario != "disable")
                XCTAssertNil(payload["SupporterKey"])
            } else {
                XCTAssertFalse(requests.contains("POST \(path)"))
                XCTAssertEqual(requests.filter { $0 == "GET \(path)" }.count, 1)
            }
        }
    }

    func testJellyfinCannotReadOrWriteEmbyToneMapping() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path: return Data(#"{"EnableSoftwareToneMapping":true,"EnableTonemapping":true}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration()
        XCTAssertEqual(original.text(.embySoftwareToneMapping), "false")
        XCTAssertEqual(original.text(.toneMapping), "true")
        do {
            _ = try await client.embyToneMappingCapabilities()
            XCTFail("Jellyfin cannot read the Emby tone mapping endpoint.")
        } catch AdministrationConfigurationError.unsupported {}
        do {
            _ = try await client.embyToneMappingPremiereIsActive()
            XCTFail("Jellyfin cannot read the Emby entitlement endpoint.")
        } catch AdministrationConfigurationError.unsupported {}
        do {
            _ = try await client.saveEncodingConfiguration([.embySoftwareToneMapping: .bool(true)], from: original)
            XCTFail("Jellyfin cannot write an Emby tone mapping flag.")
        } catch AdministrationConfigurationError.unsupported {}
        let requests = await trace.paths
        XCTAssertEqual(requests, ["GET /media/Users/Me", "GET \(path)"])
    }

    func testEmbyTranscodingTempPathUsesProviderFolderValidationAndFreshConfiguration() async throws {
        let path = "/media/System/Configuration/encoding"
        let directories = "/media/Environment/DirectoryContents"
        let validation = "/media/Environment/ValidatePath"
        let trace = EncodingConfigurationTrace()
        let selected = #"D:\Transcode & Preview"#
        let client = makeClient(kind: .emby) { request in
            let calls = await trace.record(request)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            switch (request.url?.path, request.httpMethod) {
            case ("/media/Users/current", "GET"): return Self.adminPolicy
            case (directories, "GET"):
                let url = try XCTUnwrap(request.url)
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) }),
                               ["Path": #"D:\"#, "IncludeFiles": "false", "IncludeDirectories": "true"])
                return try JSONSerialization.data(withJSONObject: [["Name": "Scratch", "Path": selected, "Type": "Directory"]])
            case (path, "GET"):
                let reads = calls.filter { $0 == "GET \(path)" }.count
                return try JSONSerialization.data(withJSONObject: [
                    "TranscodingTempPath": #"D:\Old cache"#,
                    "DownMixAudioBoost": reads == 1 ? 2 : 1.25,
                    "HardwareAccelerationMode": reads == 1 ? 2 : 1,
                    "CodecConfigurations": [["CodecId": "existing-encoder", "Priority": reads]],
                    "FallbackFontPath": "/future/font",
                    "Unknown": [NSNull(), "future", reads],
                ])
            case (validation, "POST"), (path, "POST"):
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        XCTAssertEqual(original.text(.transcodingTempPath), #"D:\Old cache"#)
        let folders = try await client.libraryFolders(path: #"D:\"#)
        XCTAssertEqual(folders.map(\.path), [selected])
        let updated = try await client.saveEncodingConfiguration([.transcodingTempPath: .string(selected)], from: original, for: .emby)
        XCTAssertEqual(updated.text(.transcodingTempPath), selected)
        XCTAssertEqual(updated.text(.downmixBoost), "1.25")
        let posts = await trace.posts
        guard posts.count == 3 else {
            return XCTFail("Emby should validate the directory, probe writable access, and then save the encoding configuration.")
        }
        let documents = try posts.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        XCTAssertEqual(Set(documents[0].keys), ["Path", "ValidateWriteable", "IsFile"])
        XCTAssertEqual(documents[0]["Path"] as? String, selected)
        XCTAssertEqual(documents[0]["ValidateWriteable"] as? Bool, false)
        XCTAssertEqual(documents[0]["IsFile"] as? Bool, false)
        XCTAssertEqual(Set(documents[1].keys), ["Path", "ValidateWriteable"])
        XCTAssertEqual(documents[1]["Path"] as? String, selected)
        XCTAssertEqual(documents[1]["ValidateWriteable"] as? Bool, true)
        XCTAssertEqual(documents[2]["TranscodingTempPath"] as? String, selected)
        XCTAssertEqual(documents[2]["FallbackFontPath"] as? String, "/future/font")
        XCTAssertEqual(documents[2]["HardwareAccelerationMode"] as? Int, 1)
        XCTAssertEqual((documents[2]["CodecConfigurations"] as? [[String: Any]])?.first?["Priority"] as? Int, 2)
        XCTAssertEqual((documents[2]["Unknown"] as? [Any])?.last as? Int, 2)
        let requests = await trace.paths
        XCTAssertEqual(requests, [
            "GET /media/Users/current", "GET \(path)",
            "GET /media/Users/current", "GET \(directories)",
            "GET /media/Users/current", "POST \(validation)",
            "GET /media/Users/current", "POST \(validation)",
            "GET /media/Users/current", "GET \(path)",
            "GET /media/Users/current", "POST \(path)",
        ])
    }

    func testEmbyTranscodingTempPathRejectsUnavailableFoldersRetiredScopesAndConflicts() async throws {
        let path = "/media/System/Configuration/encoding"
        let validation = "/media/Environment/ValidatePath"
        for scenario in ["notWritable", "notDirectory", "role", "roleAfterType", "retired", "conflict", "clear"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .emby) { request in
                let requests = await trace.record(request)
                let reads = requests.filter { $0 == "GET \(path)" }.count
                switch (request.url?.path, request.httpMethod) {
                case ("/media/Users/current", "GET"):
                    if (scenario == "role" && reads > 0) || (scenario == "roleAfterType" && requests.contains("POST \(validation)")) {
                        return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
                    }
                    return Self.adminPolicy
                case (path, "GET"):
                    if scenario == "conflict", reads == 2 {
                        return Data(#"{"TranscodingTempPath":"/concurrent","CodecConfigurations":null}"#.utf8)
                    }
                    return Data(#"{"TranscodingTempPath":"/source","CodecConfigurations":null}"#.utf8)
                case (validation, "POST"):
                    let count = requests.filter { $0 == "POST \(validation)" }.count
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                    XCTAssertEqual(body["Path"] as? String, "/requested")
                    XCTAssertEqual(body["ValidateWriteable"] as? Bool, count == 2)
                    if count == 1 { XCTAssertEqual(body["IsFile"] as? Bool, false) }
                    else { XCTAssertNil(body["IsFile"]) }
                    if scenario == "notDirectory" { throw MediaServerError.http(404) }
                    if scenario == "notWritable", count == 2 { throw MediaServerError.http(500) }
                    if scenario == "retired" { await scope.retire() }
                    return Data()
                case (path, "POST"):
                    XCTAssertEqual(scenario, "clear")
                    return Data()
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.encodingConfiguration(for: .emby, isCurrent: { scope.current })
            do {
                _ = try await client.saveEncodingConfiguration([.transcodingTempPath: .string(scenario == "clear" ? "" : "/requested")],
                                                                from: original, for: .emby, isCurrent: { scope.current })
                XCTAssertEqual(scenario, "clear")
            } catch MediaServerError.http(404) {
                XCTAssertEqual(scenario, "notDirectory")
            } catch MediaServerError.http(500) {
                XCTAssertEqual(scenario, "notWritable")
            } catch MediaServerError.http(403) {
                XCTAssertTrue(["role", "roleAfterType"].contains(scenario))
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "conflict")
            }
            let requests = await trace.paths
            let posts = await trace.posts
            let phaseCount = ["role", "clear"].contains(scenario) ? 0 : (["roleAfterType", "retired", "notDirectory"].contains(scenario) ? 1 : 2)
            XCTAssertEqual(requests.filter { $0 == "POST \(validation)" }.count, phaseCount)
            XCTAssertEqual(requests.filter { $0 == "GET \(path)" }.count, ["conflict", "clear"].contains(scenario) ? 2 : 1)
            if scenario == "clear" {
                XCTAssertEqual(requests.last, "POST \(path)")
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
                XCTAssertEqual(payload["TranscodingTempPath"] as? String, "")
                XCTAssertTrue(payload["CodecConfigurations"] is NSNull)
            } else {
                XCTAssertFalse(requests.contains("POST \(path)"))
            }
        }
    }

    func testEmbyTranscodingRejectsJellyfinFontFieldsEvenWhenKeysArePresent() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case path:
                return Data(#"{"EncoderAppPathDisplay":"/foreign","TranscodingTempPath":"/temp","FallbackFontPath":"/fonts","EnableFallbackFont":true}"#.utf8)
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        XCTAssertEqual(original.text(.encoderAppPath), "")
        XCTAssertEqual(original.text(.fallbackFontPath), "")
        for edits: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.fallbackFontPath: .string("/new")],
            [.enableFallbackFont: .bool(false)],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(edits, from: original, for: .emby)
                XCTFail("Emby must not write Jellyfin fallback font settings.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let requests = await trace.paths
        XCTAssertEqual(requests, ["GET /media/Users/current", "GET \(path)"])
    }

    func testJellyfinStreamingUsesExactBooleansAndBoundedTimersInFreshConfiguration() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let requests = await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                let reads = requests.filter { $0 == "GET \(path)" }.count
                let values: [String: Any] = [
                    "EnableSubtitleExtraction": false,
                    "EnableThrottling": false,
                    "EnableSegmentDeletion": false,
                    "ThrottleDelaySeconds": 60,
                    "SegmentKeepSeconds": 720,
                    "SubtitleExtractionTimeoutMinutes": 30,
                    "AllowOnDemandMetadataBasedKeyframeExtractionForExtensions": ["mkv", "future-extension"],
                    "HlsAudioSeekStrategy": "TrimCopiedAudio",
                    "HardwareAccelerationType": reads == 1 ? "qsv" : "nvenc",
                    "HardwareDecodingCodecs": ["h264", "future-codec"],
                    "TonemappingPeak": reads == 1 ? 100 : 400,
                    "Unknown": ["generation": reads, "items": [NSNull(), true]],
                ]
                return try JSONSerialization.data(withJSONObject: values)
            case path where request.httpMethod == "POST":
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let original = try await client.encodingConfiguration()
        XCTAssertEqual(original.text(.throttleDelay), "60")
        XCTAssertEqual(original.text(.segmentKeep), "720")
        XCTAssertEqual(AdministrationEncodingField.throttleDelay.clampedNumber(""), 180)
        XCTAssertEqual(AdministrationEncodingField.segmentKeep.clampedNumber("garbled"), 720)
        for field: AdministrationEncodingField in [.throttleDelay, .segmentKeep] {
            XCTAssertEqual(field.clampedNumber("5"), 10)
            XCTAssertEqual(field.clampedNumber("5000"), 3600)
            XCTAssertEqual(field.clampedNumber("23.5"), 23)
        }

        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.subtitleExtraction: .integer(1)], [.segmentDeletion: .string("true")],
            [.throttleDelay: .integer(9)], [.throttleDelay: .decimal(180)],
            [.segmentKeep: .integer(3601)], [.segmentKeep: .string("720")],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original)
                XCTFail("An invalid Streaming setting must never reach the configuration endpoint.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/Me", "GET \(path)"])
        let saved = try await client.saveEncodingConfiguration([
            .subtitleExtraction: .bool(true), .throttle: .bool(true), .segmentDeletion: .bool(true),
            .throttleDelay: .integer(180), .segmentKeep: .integer(10),
        ], from: original)
        XCTAssertEqual(saved.text(.segmentKeep), "10")
        XCTAssertEqual(saved.text(.throttleDelay), "180")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["EnableSubtitleExtraction"] as? Bool, true)
        XCTAssertEqual(body["EnableThrottling"] as? Bool, true)
        XCTAssertEqual(body["EnableSegmentDeletion"] as? Bool, true)
        XCTAssertEqual(body["ThrottleDelaySeconds"] as? Int, 180)
        XCTAssertEqual(body["SegmentKeepSeconds"] as? Int, 10)
        XCTAssertEqual(body["SubtitleExtractionTimeoutMinutes"] as? Int, 30)
        XCTAssertEqual(body["AllowOnDemandMetadataBasedKeyframeExtractionForExtensions"] as? [String], ["mkv", "future-extension"])
        XCTAssertEqual(body["HlsAudioSeekStrategy"] as? String, "TrimCopiedAudio")
        XCTAssertEqual(body["HardwareAccelerationType"] as? String, "nvenc")
        XCTAssertEqual(body["HardwareDecodingCodecs"] as? [String], ["h264", "future-codec"])
        XCTAssertEqual(body["TonemappingPeak"] as? Int, 400)
        XCTAssertEqual((body["Unknown"] as? [String: Any])?["generation"] as? Int, 2)
        let requests = await trace.paths
        XCTAssertEqual(requests, ["GET /media/Users/Me", "GET \(path)", "GET /media/Users/Me",
                                   "GET \(path)", "GET /media/Users/Me", "POST \(path)"])
    }

    func testJellyfinStreamingRejectsRetiredProfilesRevokedRolesAndConcurrentTimingEdits() async throws {
        let path = "/media/System/Configuration/encoding"
        for scenario in ["conflict", "role", "profile"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let requests = await trace.record(request)
                let reads = requests.filter { $0 == "GET \(path)" }.count
                if request.url?.path == "/media/Users/Me" {
                    if scenario == "role", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                }
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, "GET")
                if reads == 2 {
                    if scenario == "profile" { await scope.retire() }
                    if scenario == "conflict" { return Data(#"{"ThrottleDelaySeconds":300}"#.utf8) }
                }
                return Data(#"{"ThrottleDelaySeconds":60}"#.utf8)
            }
            let original = try await client.encodingConfiguration(isCurrent: { scope.current })
            do {
                _ = try await client.saveEncodingConfiguration([.throttleDelay: .integer(180)], from: original,
                                                                isCurrent: { scope.current })
                XCTFail("A Streaming setting must never be posted from a stale or unauthorized scope.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "conflict")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }
    }

    func testEmbyStreamingFlagsStayEditableAndIgnoreJellyfinOnlyTimingFields() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                return Data(#"{"EnableSubtitleExtraction":false,"EnableThrottling":false,"EnableSegmentDeletion":true,"ThrottleDelaySeconds":360,"SegmentKeepSeconds":1800,"DownMixAudioBoost":1}"#.utf8)
            case path where request.httpMethod == "POST": return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration(for: .emby)
        XCTAssertEqual(original.text(.subtitleExtraction), "false")
        XCTAssertEqual(original.text(.throttle), "false")
        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.segmentDeletion: .bool(false)], [.throttleDelay: .integer(180)], [.segmentKeep: .integer(720)],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original, for: .emby)
                XCTFail("Emby's editor must not submit Jellyfin-specific controls even when their keys are present.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/current", "GET \(path)"])
        _ = try await client.saveEncodingConfiguration([.subtitleExtraction: .bool(true), .throttle: .bool(true)],
                                                        from: original, for: .emby)
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["EnableSubtitleExtraction"] as? Bool, true)
        XCTAssertEqual(body["EnableThrottling"] as? Bool, true)
        XCTAssertEqual(body["EnableSegmentDeletion"] as? Bool, true)
        XCTAssertEqual(body["ThrottleDelaySeconds"] as? Int, 360)
        XCTAssertEqual(body["SegmentKeepSeconds"] as? Int, 1800)
        XCTAssertEqual(body["DownMixAudioBoost"] as? Int, 1)
    }

    func testJellyfinAudioUsesExactWireValuesAndPreservesConcurrentHardwareAndToneMapping() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let requests = await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                let reads = requests.filter { $0 == "GET \(path)" }.count
                let values: [String: Any] = [
                    "EnableAudioVbr": false,
                    "DownMixAudioBoost": 2,
                    "DownMixStereoAlgorithm": "future-stereo",
                    "HlsAudioSeekStrategy": "TrimCopiedAudio",
                    "MaxMuxingQueueSize": 2048,
                    "HardwareAccelerationType": reads == 1 ? "qsv" : "nvenc",
                    "HardwareDecodingCodecs": ["h264", "future-codec"],
                    "TonemappingPeak": reads == 1 ? 100 : 400,
                    "TonemappingAlgorithm": "future-tone",
                    "Unknown": ["generation": reads, "items": [NSNull(), true]],
                ]
                return try JSONSerialization.data(withJSONObject: values)
            case path where request.httpMethod == "POST":
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let original = try await client.encodingConfiguration()
        XCTAssertTrue(original.supportsHlsAudioSeek)
        XCTAssertEqual(original.text(.stereoDownmix), "future-stereo")
        XCTAssertEqual(original.text(.hlsAudioSeek), "TrimCopiedAudio")
        XCTAssertEqual(AdministrationEncodingField.downmixBoost.suggestedNumber(for: .jellyfin), 2)
        XCTAssertEqual(AdministrationEncodingField.downmixBoost.suggestedNumber(for: .emby), 1)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("", for: .jellyfin), 2)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("", for: .emby), 1)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("0,7", for: .jellyfin, decimalSeparator: ","), 0.7)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("4", for: .jellyfin), 3)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("0.2", for: .jellyfin), 0.5)
        XCTAssertEqual(AdministrationEncodingField.muxingQueue.clampedNumber(""), 2048)
        XCTAssertEqual(AdministrationEncodingField.muxingQueue.clampedNumber("-4"), 0)
        XCTAssertEqual(AdministrationEncodingField.muxingQueue.clampedNumber("4096.5"), 4096)
        XCTAssertEqual(AdministrationEncodingField.muxingQueue.clampedNumber("999999999999"), Int(Int32.max))

        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.audioVbr: .integer(1)], [.stereoDownmix: .string("RFC 7845")],
            [.hlsAudioSeek: .string("Transcode audio")], [.hlsAudioSeek: .string("transcodeaudio")],
            [.muxingQueue: .integer(-1)], [.muxingQueue: .integer(Int(Int32.max) + 1)],
            [.downmixBoost: .decimal(0.49)], [.downmixBoost: .decimal(.infinity)],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original)
                XCTFail("Unsupported audio values must never reach the server.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/Me", "GET \(path)"])
        let saved = try await client.saveEncodingConfiguration([
            .audioVbr: .bool(true), .downmixBoost: .decimal(0.7), .hlsAudioSeek: .string("TranscodeAudio"),
            .muxingQueue: .integer(4096),
        ], from: original)
        XCTAssertEqual(saved.text(.stereoDownmix), "future-stereo")
        XCTAssertEqual(saved.text(.hlsAudioSeek), "TranscodeAudio")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["EnableAudioVbr"] as? Bool, true)
        XCTAssertEqual(body["DownMixAudioBoost"] as? Double, 0.7)
        XCTAssertEqual(body["DownMixStereoAlgorithm"] as? String, "future-stereo")
        XCTAssertEqual(body["HlsAudioSeekStrategy"] as? String, "TranscodeAudio")
        XCTAssertEqual(body["MaxMuxingQueueSize"] as? Int, 4096)
        XCTAssertEqual(body["HardwareAccelerationType"] as? String, "nvenc")
        XCTAssertEqual(body["HardwareDecodingCodecs"] as? [String], ["h264", "future-codec"])
        XCTAssertEqual(body["TonemappingPeak"] as? Int, 400)
        XCTAssertEqual(body["TonemappingAlgorithm"] as? String, "future-tone")
        XCTAssertEqual((body["Unknown"] as? [String: Any])?["generation"] as? Int, 2)
        let requests = await trace.paths
        XCTAssertEqual(requests, ["GET /media/Users/Me", "GET \(path)", "GET /media/Users/Me",
                                   "GET \(path)", "GET /media/Users/Me", "POST \(path)"])
    }

    func testAudioSeekCapabilityAndAuthorizationAreFreshAndProviderScoped() async throws {
        let path = "/media/System/Configuration/encoding"
        for scenario in ["legacy", "removed", "conflict", "role", "profile", "emby"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let emby = scenario == "emby"
            let administrator = emby ? "/media/Users/current" : "/media/Users/Me"
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                let requests = await trace.record(request)
                let reads = requests.filter { $0 == "GET \(path)" }.count
                if request.url?.path == administrator {
                    if scenario == "role", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                }
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, "GET")
                if scenario == "legacy" || (scenario == "removed" && reads == 2) {
                    return Data(#"{"EnableAudioVbr":false,"DownMixAudioBoost":2}"#.utf8)
                }
                if reads == 2 {
                    if scenario == "profile" { await scope.retire() }
                    if scenario == "conflict" { return Data(#"{"HlsAudioSeekStrategy":"future-policy"}"#.utf8) }
                }
                return Data(#"{"HlsAudioSeekStrategy":"TrimCopiedAudio","DownMixAudioBoost":2}"#.utf8)
            }
            let original = try await client.encodingConfiguration(for: emby ? .emby : .jellyfin, isCurrent: { scope.current })
            XCTAssertEqual(original.supportsHlsAudioSeek, scenario != "legacy" && !emby)
            do {
                _ = try await client.saveEncodingConfiguration([.hlsAudioSeek: .string("TranscodeAudio")], from: original,
                                                                for: emby ? .emby : .jellyfin, isCurrent: { scope.current })
                XCTFail("An unavailable or unauthorized audio seek strategy must never be posted.")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertTrue(scenario == "legacy" || emby)
                let requests = await trace.paths
                XCTAssertEqual(requests, ["GET \(administrator)", "GET \(path)"])
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(scenario == "removed" || scenario == "conflict")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }
    }

    func testLegacyJellyfinAudioSavesVbrWithoutAddingAnAudioSeekStrategy() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                return Data(#"{"EnableAudioVbr":false,"DownMixStereoAlgorithm":"None","MaxMuxingQueueSize":2048}"#.utf8)
            case path where request.httpMethod == "POST": return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration()
        XCTAssertFalse(original.supportsHlsAudioSeek)
        let updated = try await client.saveEncodingConfiguration([
            .audioVbr: .bool(true), .stereoDownmix: .string("Rfc7845"),
        ], from: original)
        XCTAssertFalse(updated.supportsHlsAudioSeek)
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["EnableAudioVbr"] as? Bool, true)
        XCTAssertEqual(body["DownMixStereoAlgorithm"] as? String, "Rfc7845")
        XCTAssertEqual(body["MaxMuxingQueueSize"] as? Int, 2048)
        XCTAssertNil(body["HlsAudioSeekStrategy"])
        XCTAssertNil(body["DownMixAudioBoost"])
    }

    func testJellyfinToneMappingModesAndNumberBoundsFollowTheSource() throws {
        typealias Field = AdministrationEncodingField
        typealias Mode = AdministrationJellyfinHardwareMode
        let software: Set<Field> = [.toneAlgorithm, .toneRange, .toneDesaturation, .tonePeak, .toneParameter]
        let hardware = software.union([.toneMapping, .toneMode])
        let vpp = hardware.union([.vppToneMapping, .vppBrightness, .vppContrast])
        XCTAssertEqual(Mode.none.toneMappingFields, software)
        XCTAssertTrue(Mode.v4l2m2m.toneMappingFields.isEmpty)
        for mode: Mode in [.amf, .nvenc, .rkmpp] { XCTAssertEqual(mode.toneMappingFields, hardware) }
        for mode: Mode in [.qsv, .vaapi] { XCTAssertEqual(mode.toneMappingFields, vpp) }
        XCTAssertEqual(Mode.videotoolbox.toneMappingFields, hardware.union([.videoToolboxToneMapping]))
        XCTAssertEqual(Field.vppBrightness.clampedDecimal("120"), 100)
        XCTAssertEqual(Field.vppBrightness.clampedDecimal("-2"), 0)
        XCTAssertEqual(Field.vppBrightness.clampedDecimal(""), 16)
        XCTAssertEqual(Field.vppContrast.clampedDecimal("0.7"), 1)
        XCTAssertEqual(Field.vppContrast.clampedDecimal("2.7"), 2)
        XCTAssertEqual(Field.vppContrast.clampedDecimal("1,5", decimalSeparator: ","), 1.5)
        XCTAssertEqual(Field.tonePeak.clampedDecimal("400"), 400)
        XCTAssertEqual(Field.tonePeak.clampedDecimal("NaN"), 100)
        XCTAssertEqual(Field.toneDesaturation.clampedDecimal("-1"), 0)
        XCTAssertEqual(Field.toneParameter.clampedDecimal(""), 0)

        let missing = try AdministrationEncodingConfiguration(accountID: "fixture", values: [:])
        let null = try AdministrationEncodingConfiguration(accountID: "fixture", values: ["HardwareAccelerationType": NSNull()])
        let retired = try AdministrationEncodingConfiguration(accountID: "fixture", values: ["HardwareAccelerationType": "legacy"])
        XCTAssertEqual(missing.text(.hardwareAcceleration), "none")
        XCTAssertEqual(null.text(.hardwareAcceleration), "none")
        XCTAssertNil(Mode(rawValue: retired.text(.hardwareAcceleration)))
    }

    func testJellyfinToneMappingMergesExactVisibleFieldsIntoFreshEncoding() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let paths = await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                let reads = paths.filter { $0 == "GET \(path)" }.count
                let values: [String: Any] = [
                    "HardwareAccelerationType": "qsv",
                    "EnableVppTonemapping": true,
                    "VppTonemappingBrightness": 16,
                    "VppTonemappingContrast": reads == 1 ? 1.25 : 1.5,
                    "TonemappingAlgorithm": "future-tone",
                    "TonemappingMode": "rgb",
                    "TonemappingRange": "future-range",
                    "TonemappingPeak": 100,
                    "Future": ["generation": reads, "unknown": NSNull()],
                ]
                return try JSONSerialization.data(withJSONObject: values)
            case path where request.httpMethod == "POST":
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration()
        XCTAssertEqual(original.text(.toneAlgorithm), "future-tone")
        XCTAssertEqual(original.text(.toneRange), "future-range")
        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.toneAlgorithm: .string("Hable")], [.toneRange: .string("future-range")], [.toneMode: .string("TV")],
            [.tonePeak: .decimal(.infinity)], [.toneDesaturation: .decimal(-0.1)],
            [.vppBrightness: .decimal(101)], [.vppContrast: .decimal(0.9)],
            [.videoToolboxToneMapping: .bool(true)],
            [.hardwareAcceleration: .string("videotoolbox"), .vppBrightness: .decimal(20)],
            [.hardwareAcceleration: .string("none"), .toneMode: .string("max")],
            [.hardwareAcceleration: .string("v4l2m2m"), .tonePeak: .decimal(400)],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original)
                XCTFail("The selected backend must not submit hidden or unknown tone mapping settings.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/Me", "GET \(path)"])
        let updated = try await client.saveEncodingConfiguration([
            .hardwareAcceleration: .string("videotoolbox"), .videoToolboxToneMapping: .bool(true),
            .toneAlgorithm: .string("hable"), .tonePeak: .decimal(400),
        ], from: original)
        XCTAssertEqual(updated.text(.toneRange), "future-range")
        XCTAssertEqual(updated.text(.tonePeak), "400")
        let requests = await trace.paths
        XCTAssertEqual(requests, ["GET /media/Users/Me", "GET \(path)", "GET /media/Users/Me",
                                   "GET \(path)", "GET /media/Users/Me", "POST \(path)"])
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["HardwareAccelerationType"] as? String, "videotoolbox")
        XCTAssertEqual(body["EnableVideoToolboxTonemapping"] as? Bool, true)
        XCTAssertEqual(body["TonemappingAlgorithm"] as? String, "hable")
        XCTAssertEqual(body["TonemappingPeak"] as? Double, 400)
        XCTAssertEqual(body["TonemappingRange"] as? String, "future-range")
        XCTAssertEqual(body["TonemappingMode"] as? String, "rgb")
        XCTAssertEqual(body["EnableVppTonemapping"] as? Bool, true)
        XCTAssertEqual(body["VppTonemappingBrightness"] as? Double, 16)
        XCTAssertEqual(body["VppTonemappingContrast"] as? Double, 1.5)
        XCTAssertEqual((body["Future"] as? [String: Any])?["generation"] as? Int, 2)
        XCTAssertNil(body["TonemappingParam"])
    }

    func testJellyfinToneMappingRejectsChangedBackendRevokedRoleAndEmby() async throws {
        let path = "/media/System/Configuration/encoding"
        for scenario in ["backend", "permission", "profile"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let paths = await trace.record(request)
                let reads = paths.filter { $0 == "GET \(path)" }.count
                if request.url?.path == "/media/Users/Me" {
                    if scenario == "permission", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                }
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, "GET")
                if reads == 2 {
                    if scenario == "profile" { await scope.retire() }
                    if scenario == "backend" {
                        return Data(#"{"HardwareAccelerationType":"vaapi","VppTonemappingContrast":1}"#.utf8)
                    }
                }
                return Data(#"{"HardwareAccelerationType":"qsv","VppTonemappingContrast":1}"#.utf8)
            }
            let original = try await client.encodingConfiguration(isCurrent: { scope.current })
            do {
                _ = try await client.saveEncodingConfiguration([.vppContrast: .decimal(1.5)], from: original,
                                                                 isCurrent: { scope.current })
                XCTFail("Tone mapping must never save against a rotated backend or authorization.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "backend")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "permission")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }

        let embyTrace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await embyTrace.record(request)
            if request.url?.path == "/media/Users/current" { return Self.adminPolicy }
            return Data(#"{"HardwareAccelerationType":"qsv","TonemappingMode":"rgb"}"#.utf8)
        }
        let embyPrevious = try await emby.encodingConfiguration(for: .emby)
        do {
            _ = try await emby.saveEncodingConfiguration([.toneMode: .string("max")], from: embyPrevious, for: .emby)
            XCTFail("Emby must use its own tone mapping capability contract.")
        } catch AdministrationConfigurationError.unsupported {}
        let embyRequests = await embyTrace.paths
        XCTAssertEqual(embyRequests, ["GET /media/Users/current", "GET \(path)"])
    }

    func testJellyfinHardwareModesExposeTheExactSourceCodecAndControlMatrix() {
        typealias Mode = AdministrationJellyfinHardwareMode
        let expected: [Mode: [String]] = [
            .none: [],
            .amf: ["h264", "hevc", "mpeg2video", "vc1", "vp8", "vp9", "av1"],
            .nvenc: ["h264", "hevc", "mpeg2video", "mpeg4", "vc1", "vp8", "vp9", "av1"],
            .qsv: ["h264", "hevc", "mpeg2video", "vc1", "vp8", "vp9", "av1"],
            .vaapi: ["h264", "hevc", "mpeg2video", "mpeg4", "vc1", "vp8", "vp9", "av1"],
            .rkmpp: ["h264", "hevc", "mpeg1video", "mpeg2video", "mpeg4", "vp8", "vp9", "av1"],
            .videotoolbox: ["h264", "hevc", "vp8", "vp9", "av1"],
            .v4l2m2m: ["h264"],
        ]
        XCTAssertEqual(Set(Mode.allCases), Set(expected.keys))
        for (mode, codecs) in expected {
            XCTAssertEqual(mode.codecs.map(\.rawValue), codecs, mode.rawValue)
            XCTAssertEqual(mode.fields.contains(.hardwareEncoding), mode != .none)
            XCTAssertEqual(mode.fields.contains(.hardwareDecodingCodecs), !codecs.isEmpty)
            XCTAssertEqual(mode.fields.contains(.vaapiDevice), mode == .vaapi)
            XCTAssertEqual(mode.fields.contains(.qsvDevice), mode == .qsv)
            XCTAssertEqual(mode.fields.contains(.enhancedNvdec), mode == .nvenc)
            XCTAssertEqual(mode.fields.contains(.preferNativeDecoder), mode == .qsv)
            for field: AdministrationEncodingField in [.hevc10Bit, .vp910Bit] {
                XCTAssertEqual(mode.fields.contains(field), [.amf, .nvenc, .qsv, .vaapi, .rkmpp].contains(mode))
            }
            for field: AdministrationEncodingField in [.hevcRext10Bit, .hevcRext12Bit] {
                XCTAssertEqual(mode.fields.contains(field), [.nvenc, .qsv, .vaapi].contains(mode))
            }
            for field: AdministrationEncodingField in [.h264LowPower, .hevcLowPower] {
                XCTAssertEqual(mode.fields.contains(field), [.qsv, .vaapi].contains(mode))
            }
        }
        let original = ["h264", "vc1", "mpeg1video", "future-codec"]
        XCTAssertEqual(Mode.nvenc.projectedCodecs(original: original, draft: ["vc1", "mpeg4"]),
                       ["vc1", "mpeg1video", "future-codec", "mpeg4"])
        XCTAssertEqual(Mode.v4l2m2m.projectedCodecs(original: original, draft: ["h264", "mpeg4"]),
                       original)
    }

    func testJellyfinHardwareEncodesEditsOnlyForTheSelectedTypeAndPreservesHiddenValues() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let paths = await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                let reads = paths.filter { $0 == "GET \(path)" }.count
                let values: [String: Any] = [
                    "HardwareAccelerationType": "vaapi",
                    "VaapiDevice": "/dev/dri/renderD128",
                    "QsvDevice": reads == 1 ? "" : "new-unrelated-device",
                    "HardwareDecodingCodecs": ["h264", "vc1", "mpeg1video", "future-codec"],
                    "EnableIntelLowPowerH264HwEncoder": true,
                    "EnableEnhancedNvdecDecoder": false,
                    "Unsupported": ["futureValue": NSNull()],
                ]
                return try JSONSerialization.data(withJSONObject: values)
            case path where request.httpMethod == "POST":
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }
        let original = try await client.encodingConfiguration()
        XCTAssertEqual(original.text(.hardwareAcceleration), "vaapi")
        XCTAssertEqual(original.text(.vaapiDevice), "/dev/dri/renderD128")
        XCTAssertEqual(original.text(.qsvDevice), "")
        XCTAssertEqual(original.hardwareCodecs, ["h264", "vc1", "mpeg1video", "future-codec"])

        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.hardwareAcceleration: .string("unknown")],
            [.hardwareAcceleration: .string("nvenc"), .qsvDevice: .string("cross-device")],
            [.hardwareAcceleration: .string("nvenc"), .hardwareDecodingCodecs: .strings(["vc1", "mpeg4"])],
            [.hardwareAcceleration: .string("nvenc"), .hardwareDecodingCodecs: .strings(["vc1", "mpeg1video", "future-codec", "another-unknown"])],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original)
                XCTFail("A hidden or unknown hardware edit must never reach the configuration endpoint.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/Me", "GET \(path)"])
        let saved = try await client.saveEncodingConfiguration([
            .hardwareAcceleration: .string("nvenc"),
            .hardwareDecodingCodecs: .strings(["vc1", "mpeg1video", "future-codec", "mpeg4"]),
            .enhancedNvdec: .bool(true), .hardwareEncoding: .bool(true),
        ], from: original)
        XCTAssertEqual(saved.text(.hardwareAcceleration), "nvenc")
        XCTAssertEqual(saved.text(.qsvDevice), "new-unrelated-device")
        let requests = await trace.paths
        XCTAssertEqual(requests, ["GET /media/Users/Me", "GET \(path)", "GET /media/Users/Me",
                                   "GET \(path)", "GET /media/Users/Me", "POST \(path)"])
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["HardwareDecodingCodecs"] as? [String], ["vc1", "mpeg1video", "future-codec", "mpeg4"])
        XCTAssertEqual(body["HardwareAccelerationType"] as? String, "nvenc")
        XCTAssertEqual(body["EnableEnhancedNvdecDecoder"] as? Bool, true)
        XCTAssertEqual(body["EnableHardwareEncoding"] as? Bool, true)
        XCTAssertEqual(body["VaapiDevice"] as? String, "/dev/dri/renderD128")
        XCTAssertEqual(body["EnableIntelLowPowerH264HwEncoder"] as? Bool, true)
        XCTAssertTrue((body["Unsupported"] as? [String: Any])?["futureValue"] is NSNull)
    }

    func testHardwareRejectsAConcurrentModeSwitchAndPreservesMalformedOrOtherProviderData() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            let paths = await trace.record(request)
            if request.url?.path == "/media/Users/Me" { return Self.adminPolicy }
            XCTAssertEqual(request.url?.path, path)
            XCTAssertEqual(request.httpMethod, "GET")
            let readCount = paths.filter { $0 == "GET \(path)" }.count
            return readCount == 1 ? Data(#"{"HardwareAccelerationType":"qsv","EnableHardwareEncoding":false}"#.utf8)
                                  : Data(#"{"HardwareAccelerationType":"nvenc","EnableHardwareEncoding":false}"#.utf8)
        }
        let original = try await client.encodingConfiguration()
        do {
            _ = try await client.saveEncodingConfiguration([.hardwareEncoding: .bool(true)], from: original)
            XCTFail("A same-named control from a stale hardware mode must never be posted.")
        } catch AdministrationConfigurationError.changed {}
        let posts = await trace.posts
        XCTAssertTrue(posts.isEmpty)

        let malformed = try AdministrationEncodingConfiguration(accountID: "fixture", values: ["HardwareDecodingCodecs": ["h264", 2]])
        XCTAssertNil(malformed.hardwareCodecs)
        let empty = try AdministrationEncodingConfiguration(accountID: "fixture", values: ["HardwareDecodingCodecs": NSNull()])
        XCTAssertEqual(empty.hardwareCodecs, [])
        XCTAssertEqual(empty.text(.hardwareAcceleration), "none")

        let embyTrace = EncodingConfigurationTrace()
        let emby = makeClient(kind: .emby) { request in
            await embyTrace.record(request)
            if request.url?.path == "/media/Users/current" { return Self.adminPolicy }
            return Data(#"{"HardwareAccelerationType":"qsv","HardwareAccelerationMode":1}"#.utf8)
        }
        let embyPrevious = try await emby.encodingConfiguration(for: .emby)
        do {
            _ = try await emby.saveEncodingConfiguration([.hardwareAcceleration: .string("nvenc")], from: embyPrevious, for: .emby)
            XCTFail("An Emby administrator must never submit the Jellyfin hardware schema.")
        } catch AdministrationConfigurationError.unsupported {}
        let embyRequests = await embyTrace.paths
        XCTAssertEqual(embyRequests, ["GET /media/Users/current", "GET \(path)"])
    }

    func testEmbyTranscodingSendsTypedKnownFieldsAndKeepsExactNamedConfiguration() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .emby) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let paths = await trace.record(request)
            switch request.url?.path {
            case "/media/Users/current": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                let readCount = paths.filter { $0 == "GET \(path)" }.count
                let values: [String: Any] = [
                    "EnableHevcEncoding": false,
                    "AllowHevcEncoding": true,
                    "EnableThrottling": false,
                    "TranscodingMaxWidth": 2560,
                    "DownMixAudioBoost": 2,
                    "CodecConfigurations": [["CodecId": "encoder", "Priority": readCount == 1 ? 7 : 9]],
                    "HardwareAccelerationMode": 2,
                    "Future": ["items": [NSNull(), "preserved"]],
                ]
                return try JSONSerialization.data(withJSONObject: values)
            case path where request.httpMethod == "POST":
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let original = try await client.encodingConfiguration(for: .emby)
        XCTAssertEqual(original.text(.maximumWidth), "2560")
        XCTAssertEqual(original.text(.downmixBoost), "2")
        XCTAssertEqual(original.text(.embyHevc), "false")
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix(""), 1)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("NaN"), 1)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("0.4"), 0.5)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("3.1"), 3)
        XCTAssertEqual(AdministrationEncodingField.clampedDownmix("0,7", decimalSeparator: ","), 0.7)
        let absent = try AdministrationEncodingConfiguration(accountID: "fixture-account", values: [:], provider: .emby)
        XCTAssertEqual(absent.text(.maximumWidth), "0")
        XCTAssertEqual(absent.text(.downmixBoost), "")

        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.hevc: .bool(false)], [.av1: .bool(true)], [.maximumWidth: .integer(2560)],
            [.downmixBoost: .decimal(.infinity)], [.downmixBoost: .decimal(0.45)], [.downmixBoost: .string("0.7")],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: original, for: .emby)
                XCTFail("An unsupported Emby option must never reach the server.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let beforeSave = await trace.paths
        XCTAssertEqual(beforeSave, ["GET /media/Users/current", "GET \(path)"])
        let saved = try await client.saveEncodingConfiguration([
            .embyHevc: .bool(true), .throttle: .bool(true), .subtitleExtraction: .bool(true), .downmixBoost: .decimal(0.7),
        ], from: original, for: .emby)
        XCTAssertEqual(saved.text(.maximumWidth), "2560")
        XCTAssertEqual(saved.text(.downmixBoost), "0.7")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["EnableHevcEncoding"] as? Bool, true)
        XCTAssertEqual(body["AllowHevcEncoding"] as? Bool, true)
        XCTAssertEqual(body["EnableThrottling"] as? Bool, true)
        XCTAssertEqual(body["EnableSubtitleExtraction"] as? Bool, true)
        XCTAssertNil(body["EnableOnTheFlyAttachmentExtraction"])
        XCTAssertEqual(body["TranscodingMaxWidth"] as? Int, 2560)
        XCTAssertEqual(body["DownMixAudioBoost"] as? Double, 0.7)
        XCTAssertEqual(body["HardwareAccelerationMode"] as? Int, 2)
        XCTAssertEqual((body["CodecConfigurations"] as? [[String: Any]])?.first?["Priority"] as? Int, 9)
        XCTAssertEqual(((body["Future"] as? [String: Any])?["items"] as? [Any])?.count, 2)
        let paths = await trace.paths
        XCTAssertEqual(paths, ["GET /media/Users/current", "GET \(path)", "GET /media/Users/current",
                               "GET \(path)", "GET /media/Users/current", "POST \(path)"])
    }

    func testEmbyTranscodingRejectsJellyfinConflictsAndScopeLossBeforeWrite() async throws {
        let path = "/media/System/Configuration/encoding"
        let jellyfin = makeClient(kind: .jellyfin) { _ in
            XCTFail("Jellyfin must never request Emby's provider-scoped editor.")
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await jellyfin.encodingConfiguration(for: .emby)
            XCTFail("Emby's encoding fields require an Emby profile.")
        } catch AdministrationConfigurationError.unsupported {}

        for scenario in ["revoked", "retired", "concurrent"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .emby) { request in
                let paths = await trace.record(request)
                let reads = paths.filter { $0 == "GET \(path)" }.count
                if request.url?.path == "/media/Users/current" {
                    if scenario == "revoked", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                }
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, "GET")
                if reads == 2 {
                    if scenario == "retired" { await scope.retire() }
                    if scenario == "concurrent" { return Data(#"{"TranscodingMaxWidth":720}"#.utf8) }
                }
                return Data(#"{"TranscodingMaxWidth":2560}"#.utf8)
            }
            let original = try await client.encodingConfiguration(for: .emby, isCurrent: { scope.current })
            do {
                _ = try await client.saveEncodingConfiguration([.maximumWidth: .integer(1920)], from: original,
                                                                 for: .emby, isCurrent: { scope.current })
                XCTFail("Unverified Emby encoding settings must never be posted.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "concurrent")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "revoked")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "retired")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }
    }

    func testJellyfinVideoEncodingPreservesUnknownOptionalAndConcurrentConfiguration() async throws {
        let path = "/media/System/Configuration/encoding"
        let trace = EncodingConfigurationTrace()
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
            let paths = await trace.record(request)
            switch request.url?.path {
            case "/media/Users/Me": return Self.adminPolicy
            case path where request.httpMethod == "GET":
                return Data(paths.filter { $0 == "GET \(path)" }.count == 1
                    ? #"{"AllowHevcEncoding":false,"EncoderPreset":"fast","EncodingThreadCount":-1,"DeinterlaceMethod":"future-mode","H264Crf":2,"MaxMuxingQueueSize":2048,"Future":{"items":[null,true]}}"#.utf8
                    : #"{"AllowHevcEncoding":false,"EncoderPreset":"fast","EncodingThreadCount":-1,"DeinterlaceMethod":"future-mode","H264Crf":2,"MaxMuxingQueueSize":4096,"Future":{"items":[null,true]}}"#.utf8)
            case path where request.httpMethod == "POST":
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                return Data()
            default: throw MediaServerError.invalidResponse
            }
        }

        let previous = try await client.encodingConfiguration()
        XCTAssertEqual(previous.text(.preset), "fast")
        XCTAssertEqual(previous.text(.threads), "-1")
        XCTAssertEqual(previous.text(.deinterlace), "future-mode")
        XCTAssertEqual(previous.text(.h265), "")
        XCTAssertEqual(AdministrationEncodingField.h264.suggestedNumber, 23)
        XCTAssertEqual(AdministrationEncodingField.h265.suggestedNumber, 28)
        XCTAssertEqual(AdministrationEncodingField.h264.clampedNumber("60"), 51)
        XCTAssertEqual(AdministrationEncodingField.h265.clampedNumber("-5"), 0)
        XCTAssertEqual(AdministrationEncodingField.h265.clampedNumber(""), 28)
        XCTAssertEqual(AdministrationEncodingField.h264.clampedNumber("12.8"), 12)

        for invalid: [AdministrationEncodingField: AdministrationConfigurationEdit] in [
            [.h264: .integer(52)], [.preset: .string("")], [.threads: .integer(17)], [.hevc: .integer(1)],
        ] {
            do {
                _ = try await client.saveEncodingConfiguration(invalid, from: previous)
                XCTFail("An unsupported encoding edit must never reach the server.")
            } catch AdministrationConfigurationError.unsupported {}
        }
        let updated = try await client.saveEncodingConfiguration([
            .hevc: .bool(true), .preset: .string("auto"), .h264: .integer(51), .threads: .integer(0),
        ], from: previous)
        XCTAssertEqual(updated.text(.preset), "auto")
        XCTAssertEqual(updated.text(.threads), "0")
        XCTAssertEqual(updated.text(.h264), "51")
        let posts = await trace.posts
        XCTAssertEqual(posts.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.first)) as? [String: Any])
        XCTAssertEqual(body["AllowHevcEncoding"] as? Bool, true)
        XCTAssertEqual(body["EncoderPreset"] as? String, "auto")
        XCTAssertEqual(body["H264Crf"] as? Int, 51)
        XCTAssertEqual(body["EncodingThreadCount"] as? Int, 0)
        XCTAssertEqual(body["DeinterlaceMethod"] as? String, "future-mode")
        XCTAssertEqual(body["MaxMuxingQueueSize"] as? Int, 4096)
        XCTAssertNil(body["AllowAv1Encoding"])
        XCTAssertNil(body["H265Crf"])
        XCTAssertNil(body["DeinterlaceDoubleRate"])
        XCTAssertEqual(((body["Future"] as? [String: Any])?["items"] as? [Any])?.count, 2)
        let paths = await trace.paths
        XCTAssertEqual(paths, ["GET /media/Users/Me", "GET \(path)", "GET /media/Users/Me",
                               "GET \(path)", "GET /media/Users/Me", "POST \(path)"])
    }

    func testEncodingRejectsEmbyConflictRoleRevocationAndRetiredScope() async throws {
        let path = "/media/System/Configuration/encoding"
        let emby = makeClient(kind: .emby) { _ in
            XCTFail("Emby's Transcoding page uses different provider fields and capabilities.")
            throw MediaServerError.invalidResponse
        }
        do {
            _ = try await emby.encodingConfiguration()
            XCTFail("Jellyfin encoding must be scoped to Jellyfin.")
        } catch AdministrationConfigurationError.unsupported {}

        for scenario in ["conflict", "role", "retired", "wrong-account"] {
            let trace = EncodingConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: .jellyfin) { request in
                let paths = await trace.record(request)
                let reads = paths.filter { $0 == "GET \(path)" }.count
                if request.url?.path == "/media/Users/Me" {
                    if scenario == "role", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                }
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, "GET")
                if reads == 2 {
                    if scenario == "retired" { await scope.retire() }
                    if scenario == "conflict" { return Data(#"{"EncoderPreset":"slow"}"#.utf8) }
                }
                return Data(#"{"EncoderPreset":"fast"}"#.utf8)
            }
            let original = if scenario == "wrong-account" {
                try AdministrationEncodingConfiguration(accountID: "retired-account", values: ["EncoderPreset": "fast"])
            } else {
                try await client.encodingConfiguration(isCurrent: { scope.current })
            }
            do {
                _ = try await client.saveEncodingConfiguration([.preset: .string("auto")], from: original,
                                                                 isCurrent: { scope.current })
                XCTFail("Unverified encoding settings must never be posted.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertEqual(scenario, "conflict")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertTrue(scenario == "retired" || scenario == "wrong-account")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }
    }

    private actor EncodingConfigurationTrace {
        private(set) var paths: [String] = []
        private(set) var posts: [Data] = []

        @discardableResult
        func record(_ request: URLRequest) -> [String] {
            paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            if request.httpMethod == "POST", let body = request.httpBody { posts.append(body) }
            return paths
        }
    }

    func testGeneralSettingsUsesProviderCapabilitiesAndMergesAuthorizedDirtyFields() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let emby = kind == .emby
            let trace = GeneralConfigurationTrace()
            let client = makeClient(kind: kind) { request in
                let path = try XCTUnwrap(request.url?.path)
                if request.httpMethod == "GET" { try Self.assertReadRequest(request) }
                XCTAssertNil(request.url?.query)
                await trace.record(request)
                switch path {
                case emby ? "/media/Users/current" : "/media/Users/Me": return Self.adminPolicy
                case "/media/System/Info":
                    XCTAssertTrue(emby)
                    return Data(#"{"Version":"4.10.0.4"}"#.utf8)
                case "/media/System/Configuration":
                    if request.httpMethod == "POST" { return Data() }
                    let reads = await trace.reads
                    let configuration: [String: Any] = [
                        "ServerName": reads >= 3 ? "Renamed" : "Original",
                        "QuickConnectAvailable": reads < 3 || emby,
                        "UICulture": reads >= 3 ? "fr-FR" : "previous-region",
                        "MinResumePct": reads == 1 ? 5 : 7,
                        "BannerText": "Original banner",
                        "MetadataCountryCode": NSNull(),
                        "Unknown": ["items": [NSNull(), true, "future"], "generation": reads],
                    ]
                    return try JSONSerialization.data(withJSONObject: configuration)
                case "/media/Localization/Options":
                    return Data(#"[{"Value":"fr-FR","Name":"French"},{"Value":"fr-FR","Name":"Duplicate"},{"Value":"","Name":"Invalid"}]"#.utf8)
                case "/media/Localization/Countries":
                    return Data(#"[{"Name":"US","DisplayName":"United States"}]"#.utf8)
                case "/media/Localization/Cultures":
                    throw MediaServerError.http(404)
                default: throw MediaServerError.invalidResponse
                }
            }

            let current = try await client.generalSettings()
            XCTAssertEqual(current.configuration.text(.serverName), "Original")
            XCTAssertEqual(current.configuration.text(.displayLanguage), "previous-region")
            XCTAssertEqual(current.configuration.fields.contains(.quickConnect), !emby)
            XCTAssertEqual(current.configuration.fields.contains(.banner), emby)
            XCTAssertEqual(current.options[.displayLanguage], [.init(code: "fr-FR", title: "French")])
            XCTAssertEqual(current.options[.metadataCountry], [.init(code: "US", title: "United States")])
            XCTAssertTrue(current.options[.metadataLanguage]?.isEmpty == true)

            do {
                _ = try await client.saveGeneralSettings(emby ? [.quickConnect: .bool(false)] : [.banner: .omit],
                                                         from: current.configuration)
                XCTFail("A field from the other provider cannot be edited even if its key exists.")
            } catch AdministrationConfigurationError.unsupported {}
            let initialReads = await trace.reads
            XCTAssertEqual(initialReads, 1)
            let currentPosts = await trace.posts
            XCTAssertTrue(currentPosts.isEmpty)

            var edits: [AdministrationGeneralField: AdministrationConfigurationEdit] = [
                .serverName: .string("Renamed"), .displayLanguage: .string("fr-FR"),
            ]
            if emby { edits[.banner] = .omit }
            else { edits[.quickConnect] = .bool(false) }
            let saved = try await client.saveGeneralSettings(edits, from: current.configuration)
            XCTAssertEqual(saved.text(.serverName), "Renamed")
            XCTAssertEqual(saved.text(.displayLanguage), "fr-FR")
            let posts = await trace.posts
            let bytes = try XCTUnwrap(posts.first)
            XCTAssertEqual(posts.count, 1)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(body["ServerName"] as? String, "Renamed")
            XCTAssertEqual(body["UICulture"] as? String, "fr-FR")
            XCTAssertEqual(body["QuickConnectAvailable"] as? Bool, emby)
            XCTAssertEqual(body["BannerText"] as? String, emby ? nil : "Original banner")
            XCTAssertNil(body["PreferredMetadataLanguage"])
            XCTAssertTrue(body["MetadataCountryCode"] is NSNull)
            XCTAssertEqual(body["MinResumePct"] as? Int, 7)
            let unknown = try XCTUnwrap(body["Unknown"] as? [String: Any])
            XCTAssertEqual(unknown["generation"] as? Int, 2)
            XCTAssertEqual((unknown["items"] as? [Any])?.count, 3)
        }
    }

    func testGeneralSettingsWithholdsPostsOnConflictRoleRetirementOrCapabilityChange() async throws {
        for scenario in ["conflict", "role", "profile", "old-version", "downgrade"] {
            let emby = scenario == "old-version" || scenario == "downgrade"
            let trace = GeneralConfigurationTrace()
            let scope = await MainActor.run { MediaSummaryScope() }
            let client = makeClient(kind: emby ? .emby : .jellyfin) { request in
                await trace.record(request)
                let reads = await trace.reads
                switch request.url?.path {
                case emby ? "/media/Users/current" : "/media/Users/Me":
                    if scenario == "role", reads == 2 { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                    return Self.adminPolicy
                case "/media/System/Info":
                    let version = scenario == "old-version" || reads >= 2 ? "4.9.1.80" : "4.10.0.4"
                    return Data("{\"Version\":\"\(version)\"}".utf8)
                case "/media/System/Configuration":
                    XCTAssertEqual(request.httpMethod, "GET")
                    if scenario == "profile", reads == 2 { await scope.retire() }
                    if scenario == "conflict", reads == 2 { return Data(#"{"ServerName":"concurrent"}"#.utf8) }
                    return Data(#"{"ServerName":"original","BannerText":"before"}"#.utf8)
                case "/media/Localization/Options", "/media/Localization/Cultures", "/media/Localization/Countries":
                    return Data("[]".utf8)
                default: throw MediaServerError.invalidResponse
                }
            }
            let original = try await client.generalSettings(isCurrent: { scope.current }).configuration
            XCTAssertEqual(original.fields.contains(.banner), scenario == "downgrade")
            do {
                let edits: [AdministrationGeneralField: AdministrationConfigurationEdit] =
                    emby ? [.banner: .string("Banner")] : [.serverName: .string("My draft")]
                _ = try await client.saveGeneralSettings(edits, from: original, isCurrent: { scope.current })
                XCTFail("An unverified configuration must never be posted.")
            } catch AdministrationConfigurationError.changed {
                XCTAssertTrue(scenario == "conflict" || scenario == "downgrade")
            } catch AdministrationConfigurationError.unsupported {
                XCTAssertEqual(scenario, "old-version")
            } catch MediaServerError.http(403) {
                XCTAssertEqual(scenario, "role")
            } catch is CancellationError {
                XCTAssertEqual(scenario, "profile")
            }
            let posts = await trace.posts
            XCTAssertTrue(posts.isEmpty)
        }
    }

    private actor GeneralConfigurationTrace {
        private(set) var reads = 0
        private(set) var posts: [Data] = []

        func record(_ request: URLRequest) {
            guard request.url?.path == "/media/System/Configuration" else { return }
            if request.httpMethod == "GET" {
                reads += 1
            } else {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("authenticated-token") == true)
                if let data = request.httpBody { posts.append(data) }
            }
        }
    }

    private static let adminPolicy = Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":false}}"#.utf8)
    private static let bookCountQuery = [
        "IncludeItemTypes": "Book", "Recursive": "true", "Limit": "1", "EnableTotalRecordCount": "true",
    ]

    @MainActor private final class MediaSummaryScope {
        private(set) var current = true
        func retire() { current = false }
    }

    private actor MediaSummaryTrace {
        struct Entry: Sendable {
            let path: String?
            let query: [String: String]
        }

        private(set) var requests: [Entry] = []

        @discardableResult
        func record(_ request: URLRequest) -> Int {
            let fields = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: fields.compactMap { field in field.value.map { (field.name, $0) } })
            requests.append(Entry(path: request.url?.path, query: query))
            return requests.count
        }
    }

}
