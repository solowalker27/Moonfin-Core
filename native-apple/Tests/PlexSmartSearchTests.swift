import Foundation
import XCTest
@testable import MoonfinNative

final class PlexSmartSearchTests: XCTestCase {
    // test/viewmodels/search_view_model_smart_test.dart
    func testPlexSmartSearchPreservesNativeMediaAndPersonIdentity() throws {
        let data = Data(#"""
            {"Ready":true,"Items":[
              {"ratingKey":"512","type":"movie","title":"Cast Away","year":2000,
               "thumb":"/library/metadata/512/thumb/1700000000","art":"/library/metadata/512/art/1700000000",
               "Genre":[{"tag":"Drama"}]},
              {"type":"person","id":12345,"tag":"Tom Hanks","thumb":"https://metadata-static.plex.tv/people/hanks.jpg"},
              {"type":"person","id":"678","tag":"Helen Hunt"},
              {"type":"person","id":"../invalid","tag":"Untrusted ID"},
              {"ratingKey":"512","type":"movie","title":"Duplicate"}
            ],"Seerr":[{"id":47,"mediaType":"movie","title":"Compatible Request Result"}]}
            """#.utf8)
        let result = try NativeSmartSearchResult.decode(data, provider: .plex)
        XCTAssertEqual(result.items.map(\.id), ["512", "plex-person:12345", "plex-person:678"])
        XCTAssertEqual(result.items.map(\.name), ["Cast Away", "Tom Hanks", "Helen Hunt"])
        XCTAssertEqual(result.items.map(\.type), ["Movie", "Person", "Person"])
        let film = try XCTUnwrap(result.items.first)
        let hanks = try XCTUnwrap(result.items.first { $0.name == "Tom Hanks" })
        let hunt = try XCTUnwrap(result.items.first { $0.name == "Helen Hunt" })
        XCTAssertEqual(film.productionYear, 2000)
        XCTAssertEqual(film.genres, ["Drama"])
        XCTAssertEqual(film.imageTags?["Primary"], "/library/metadata/512/thumb/1700000000")
        XCTAssertEqual(film.backdropImageTags, ["/library/metadata/512/art/1700000000"])
        XCTAssertEqual(hanks.imageTags?["Primary"], "https://metadata-static.plex.tv/people/hanks.jpg")
        XCTAssertNil(hunt.imageTags?["Primary"])
        XCTAssertEqual(result.seerr.map(\.name), ["Compatible Request Result"])

        let account = plexSmartFixtureProfile(at: URL(string: "https://plex.example.test/pms")!)
        let media = MediaServer(session: account)
        let movie = try media.request(for: .detail(film.id))
        let person = try media.request(for: .detail(hanks.id))
        XCTAssertEqual(movie.url?.path, "/pms/library/metadata/512")
        XCTAssertEqual(person.url?.path, "/pms/library/people/12345/media")
    }

    func testPlexSmartSearchWaitsForTheIndexAndRequiresAnAuthorizedScope() throws {
        let unavailable = Data(#"{"Ready":false,"Items":[{"ratingKey":"512","type":"movie","title":"Not Ready"}]}"#.utf8)
        XCTAssertTrue(try NativeSmartSearchResult.decode(unavailable, provider: .plex).items.isEmpty)

        let session = plexSmartFixtureProfile(at: URL(string: "https://plex.example.test/pms")!)
        let media = MediaServer(session: session)
        XCTAssertThrowsError(try NativeSmartSearch(server: media).request("Cast Away"))
        let location = try PlexMoonbaseEndpoint("https://companion.example.test/path")
        let companion = NativeSmartSearch(server: media, companion: location)
        let request = try companion.request("a mystery + drama")
        XCTAssertEqual(request.url?.host, "companion.example.test")
        XCTAssertEqual(request.url?.path, "/path/Moonfin/SmartSearch")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), session.token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.timeoutInterval, 10)
        let query = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems })
        XCTAssertEqual(query, [URLQueryItem(name: "query", value: "a mystery + drama"), URLQueryItem(name: "limit", value: "20")])

        let scope = try XCTUnwrap(MoonbaseFeatureContext(session: session, companion: location))
        XCTAssertNotNil(NativeSmartSearch.Query(term: "  Cast Away ", context: scope))
        XCTAssertNil(NativeSmartSearch.Query(term: "Harbor", context: scope))
        XCTAssertNil(NativeSmartSearch.Query(term: "studio:Moonfin Studio", context: scope))
    }

    #if targetEnvironment(simulator)
    func testSignedPlexSmartSearchKeepsTheOrdinaryProviderAndRejectsOldCompanionAnswers() async throws {
        let media = try fixtureURL("MOONFIN_PLEX_SMART_PMS")
        let oldOrigin = try fixtureURL("MOONFIN_PLEX_SMART_COMPANION")
        let nextOrigin = try fixtureURL("MOONFIN_PLEX_SMART_REPLACEMENT")
        let session = plexSmartFixtureProfile(at: media)
        let oldEndpoint = try PlexMoonbaseEndpoint(oldOrigin.absoluteString)
        let nextEndpoint = try PlexMoonbaseEndpoint(nextOrigin.absoluteString)
        let oldContext = try XCTUnwrap(MoonbaseFeatureContext(session: session, companion: oldEndpoint))
        let nextContext = try XCTUnwrap(MoonbaseFeatureContext(session: session, companion: nextEndpoint))
        let previous = try XCTUnwrap(NativeSmartSearch.Query(term: "Replaced Harbor", context: oldContext))
        let current = try XCTUnwrap(NativeSmartSearch.Query(term: "Replaced Harbor", context: nextContext))
        let oldAvailability = await previous.client.availability()
        let nextAvailability = await current.client.availability()
        XCTAssertEqual(oldAvailability?.enabled, true)
        XCTAssertEqual(nextAvailability?.enabled, true)

        let held = Task { try await previous.client.search(previous.term) }
        defer { held.cancel() }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(6)
        var started = false
        while clock.now < deadline {
            let pending: Bool = try await fixtureRequest("/fixture/pending/replaced harbor", at: oldOrigin)
            if pending { started = true; break }
            try await Task.sleep(for: .milliseconds(60))
        }
        guard started else { return XCTFail("The original companion did not begin the held request.") }
        let ordinary = try await MediaServer(session: session).page(.search("Replacement Harbor")).items
        XCTAssertEqual(ordinary.map(\.name), ["Replacement Ordinary Movie"])

        let nextResult = try await current.client.search(current.term)
        XCTAssertEqual(nextResult.items.map(\.id), ["518"])
        let allowed = NativeSmartSearch.Answer(query: current, value: nextResult)
        XCTAssertEqual(allowed.result(for: current)?.items.map(\.name), ["Replacement Smart Movie"])
        XCTAssertNil(allowed.result(for: previous))

        let _: [String: String] = try await fixtureRequest("/fixture/release/replaced harbor", at: oldOrigin)
        let oldResult = try await held.value
        XCTAssertEqual(oldResult.items.map(\.id), ["517"])
        let late = NativeSmartSearch.Answer(query: previous, value: oldResult)
        XCTAssertNil(late.result(for: current))
        XCTAssertNotNil(late.result(for: previous))
        XCTAssertNil(late.result(for: nil))

        do {
            _ = try await current.client.search("Blocked Harbor")
            XCTFail("A rejected companion must not return additional results.")
        } catch MediaServerError.http(let status) {
            XCTAssertEqual(status, 403)
        }
        let stillOrdinary = try await MediaServer(session: session).page(.search("Blocked Harbor")).items
        XCTAssertEqual(stillOrdinary.map(\.name), ["Ordinary Movie During Denial"])
        let pmsTraffic: Receipt = try await fixtureRequest("/fixture/receipt", at: media)
        let oldTraffic: Receipt = try await fixtureRequest("/fixture/receipt", at: oldOrigin)
        let nextTraffic: Receipt = try await fixtureRequest("/fixture/receipt", at: nextOrigin)
        XCTAssertFalse(pmsTraffic.paths.contains { $0.contains("Moonfin") })
        XCTAssertEqual(oldTraffic.search.filter { $0 == "replaced harbor" }.count, 1)
        XCTAssertEqual(nextTraffic.search.filter { $0 == "replaced harbor" }.count, 1)
        XCTAssertTrue(oldTraffic.rejected.isEmpty)
        XCTAssertTrue(nextTraffic.rejected.isEmpty)
    }

    private struct Receipt: Decodable {
        let paths: [String]
        let search: [String]
        let rejected: [String]
    }

    private func fixtureURL(_ key: String) throws -> URL {
        guard let address = ProcessInfo.processInfo.environment[key],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with separate Plex media and two companion fixture endpoints.")
        }
        return url
    }

    private func fixtureRequest<T: Decodable>(_ path: String, at origin: URL) async throws -> T {
        var components = try XCTUnwrap(URLComponents(url: origin, resolvingAgainstBaseURL: false))
        components.path = path
        let (data, response) = try await URLSession.shared.data(from: XCTUnwrap(components.url))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(T.self, from: data)
    }
    #endif
}

func plexSmartFixtureProfile(at media: URL) -> ServerSession {
    ServerSession(baseURL: media, serverName: "Plex Smart Search Fixture", kind: .plex,
                  userID: "fixture-viewer", userName: "Fixture Plex Viewer", token: "fixture-smart-search-plex-resource",
                  deviceID: "fixture-smart-search-device",
                  plexHome: PlexHomeCredential(cloudToken: "fixture-smart-search-cloud",
                                               serverIdentifier: "fixture-smart-search-server"))
}
