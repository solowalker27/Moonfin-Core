import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPeopleTests: XCTestCase {
    func testPersonLinksUseOnlyValidatedExplicitProviderIDsInDisplayOrder() throws {
        let person = try decodePerson(imdb: "nm0085312", tmdb: 70851)
        XCTAssertEqual(person.profileLinks.map(\.site), [.imdb, .tmdb])
        XCTAssertEqual(person.profileLinks.map(\.url.absoluteString), [
            "https://www.imdb.com/name/nm0085312/", "https://www.themoviedb.org/person/70851",
        ])
        XCTAssertEqual(try decodePerson(imdb: nil, tmdb: "12835").profileLinks.map(\.url.absoluteString), [
            "https://www.themoviedb.org/person/12835",
        ])
        XCTAssertEqual(try decodePerson(imdb: "nm0004874", tmdb: nil).profileLinks.map(\.url.absoluteString), [
            "https://www.imdb.com/name/nm0004874/",
        ])
    }

    func testPersonLinksRejectMediaIDsAndValuesThatCouldChangeTheDestination() throws {
        let malformed: [(Any, Any)] = [
            ("tt0085312", "movie:70851"), ("nm1/../nm2", "7/8"), ("nm1?other=2", "70851?other=2"),
            ("nm１", "１２"), ("nm0", 0), ("nm", -7), (true, ["70851"]), ("nm1\n", "70851\n"),
        ]
        for (imdb, tmdb) in malformed {
            XCTAssertTrue(try decodePerson(imdb: imdb, tmdb: tmdb).profileLinks.isEmpty, "\(imdb), \(tmdb)")
        }
        XCTAssertTrue(try decodePerson(imdb: nil, tmdb: nil).profileLinks.isEmpty)
    }

    private func decodePerson(imdb: Any?, tmdb: Any?) throws -> SiloPerson {
        var fields: [String: Any] = ["id": "70851", "name": "Silo fixture person", "tvdb_id": 70851]
        fields["imdb_id"] = imdb
        fields["tmdb_id"] = tmdb
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try JSONDecoder().decode(SiloPerson.self, from: data)
    }

    func testTitleCreditsPreserveBillingOrderRolesAndDistinctCrewKinds() throws {
        let data = Data("""
        {"content_id":"movie-fixture","type":"movie","title":"Fixture Film","cast":[
          {"person_id":8,"name":"Third Performer","order":7},
          {"person_id":1,"name":"Lead Performer","character":"Captain","order":0},
          {"person_id":"2","name":"Second Performer","character":"Co-Pilot","order":0},
          {"person_id":1,"name":"Duplicate Role","order":8},
          {"name":"Unlinked Narrator","character":"Narrator"},
          {"person_id":9,"order":1},
          "broken"
        ],"crew":[
          {"person_id":30,"name":"The Editor","job":"Editor"},
          {"person_id":40,"name":"Unknown Job","job":"Gaffer"},
          {"person_id":1,"name":"Lead Performer","job":"Executive Producer"},
          {"person_id":1,"name":"Duplicate Producer","job":"Producer"},
          {"person_id":20,"name":"The Director","job":"Director"},
          {"person_id":25,"name":"The Writer","job":"Screenplay"}
        ]}
        """.utf8)
        let title = try JSONDecoder().decode(SiloTitle.self, from: data)
        let cast = title.credits.filter { $0.kind == .cast }
        XCTAssertEqual(cast.map(\.name), ["Lead Performer", "Second Performer", "Third Performer", "Unlinked Narrator"])
        XCTAssertEqual(cast.map(\.personID), ["1", "2", "8", nil])
        XCTAssertEqual(cast.first?.role, "Captain")
        let crew = title.credits.filter { $0.kind != .cast }
        XCTAssertEqual(crew.map(\.kind), [.director, .writer, .producer, .editor])
        XCTAssertEqual(crew.map(\.role), [nil, "Screenplay", "Executive Producer", nil])
        XCTAssertNotEqual(cast.first?.id, crew.first(where: { $0.personID == "1" })?.id)
    }

    func testPersonAndFilmographyKeepOneProfileAndExactCursorQuery() async throws {
        let transport = SiloPeopleTransport()
        let (client, profile) = try await signedIn(transport)
        let person = try await client.person("123004", forProfile: profile)
        XCTAssertEqual(person.id, "123004")
        XCTAssertEqual(person.name, "Alex Vale")
        XCTAssertEqual(person.biography, "Captain Meridian led the second expedition.")
        XCTAssertEqual(person.birthplace, "Cedar Point")
        XCTAssertNotNil(person.birthDate)
        XCTAssertNil(person.deathDate)
        let first = try await client.personFilmography("123004", cursor: nil, forProfile: profile)
        XCTAssertEqual(first.items.map(\.id), ["movie-first"])
        XCTAssertEqual(first.nextCursor, "older-person-page")
        let second = try await client.personFilmography("123004", cursor: first.nextCursor, forProfile: profile)
        XCTAssertEqual(second.items.map(\.id), ["movie-next"])
        XCTAssertNil(second.nextCursor)
        let cursors = await transport.cursors
        XCTAssertEqual(cursors, [nil, "older-person-page"])
    }

    func testWrongPersonIsRejectedAndRetiredProfileCannotReturnInflightFilmography() async throws {
        let transport = SiloPeopleTransport(wrongPerson: true)
        let (client, profile) = try await signedIn(transport)
        do {
            _ = try await client.person("123004", forProfile: profile)
            XCTFail("A different person response must not populate this credit's detail.")
        } catch SiloClientError.invalidResponse {}
        let pending = Task { try await client.personFilmography("123004", cursor: "hold", forProfile: profile) }
        await transport.waitForHeldRequest()
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        await transport.releaseHeldRequest()
        do {
            _ = try await pending.value
            XCTFail("The previous profile must not receive the delayed filmography page.")
        } catch is CancellationError {}
        do {
            _ = try await client.personFilmography("123004", cursor: "other", forProfile: profile)
            XCTFail("A retired selection must not request another page.")
        } catch is CancellationError {}
        let cursors = await transport.cursors
        XCTAssertEqual(cursors, ["hold"])
    }

    private func signedIn(_ transport: SiloPeopleTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloPeopleTransport {
    let wrongPerson: Bool
    private(set) var cursors: [String?] = []
    private var hold: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?

    init(wrongPerson: Bool = false) { self.wrongPerson = wrongPerson }

    func waitForHeldRequest() async {
        if hold != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func releaseHeldRequest() {
        hold?.resume()
        hold = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        let path = url.path
        switch path {
        case "/root/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/root/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"fixture-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        }
        switch path {
        case "/root/api/v2/catalog/people/123004":
            XCTAssertNil(url.query())
            return json("""
            {"id":\(wrongPerson ? 999 : 123004),"name":"Alex Vale","bio":"Captain Meridian led the second expedition.",
             "birth_date":"1975-01-22","death_date":"unknown","birthplace":"Cedar Point","photo_url":"/portrait.png"}
            """)
        case "/root/api/v2/catalog":
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            var fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            let cursor = fields.removeValue(forKey: "cursor")
            XCTAssertEqual(fields, ["image_size": "medium", "limit": "100", "source": "person",
                                    "person_id": "123004", "sort": "-release_date"])
            cursors.append(cursor)
            if cursor == "hold" {
                await withCheckedContinuation { continuation in
                    hold = continuation
                    arrival?.resume()
                    arrival = nil
                }
            }
            if cursor == nil {
                return json(#"{"items":[{"content_id":"movie-first","type":"movie","title":"First"}],"page":{"has_more":true,"next_cursor":"older-person-page"}}"#)
            }
            return json(#"{"items":[{"content_id":"movie-next","type":"movie","title":"Second"}],"page":{"has_more":false}}"#)
        default:
            XCTFail("Unexpected fixture path \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ data: String) -> (Data, Int) { (Data(data.utf8), 200) }
}
