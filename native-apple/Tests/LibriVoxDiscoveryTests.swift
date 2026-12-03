import Foundation
import XCTest
@testable import MoonfinNative

final class LibriVoxDiscoveryTests: XCTestCase {
    // Translates the genre, cover and article-stripping cases of book_discover_screen_test.dart.
    func testGenreDiscoveryAndArticleFreeTitleSearchUsePublicLibriVox() async throws {
        let client = LibriVoxClient { request in
            let query = try Self.query(request)
            XCTAssertEqual(request.url?.host, "librivox.org")
            XCTAssertEqual(request.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")), "api/feed/audiobooks")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(query["format"], "json")
            XCTAssertEqual(query["limit"], "24")
            XCTAssertEqual(query["coverart"], "1")
            if query["genre"] == "Fantasy Fiction" {
                XCTAssertEqual(query["sort_order"], "desc")
                XCTAssertEqual(query["sort_field"], "popularity")
                return Self.response(#"{"books":[{"id":"52","title":"War of the Worlds","url_iarchive":"https://archive.org/details/lv-fantasy","totaltimesecs":"7211","authors":[{"id":"9","first_name":"H. G.","last_name":"Wells"}],"language":"English"}]}"#)
            }
            XCTAssertEqual(query["title"], "^time")
            return Self.response(#"{"books":[{"id":53,"title":"Time Machine","authors":[{"id":9,"first_name":"H. G.","last_name":"Wells"}]}]}"#)
        }
        let fantasy = try await client.books(in: "Fantasy Fiction")
        let book = try XCTUnwrap(fantasy.books.first)
        XCTAssertEqual(book.title, "War of the Worlds")
        XCTAssertEqual(book.authors.first?.name, "H. G. Wells")
        XCTAssertEqual(book.duration, 7_211)
        XCTAssertEqual(book.coverURL?.absoluteString, "https://archive.org/services/img/lv-fantasy")
        XCTAssertNil(fantasy.nextOffset)

        let search = try await client.search("  The time  ")
        XCTAssertEqual(search.books.map(\.title), ["Time Machine"])
        let empty = try await client.search("   ")
        XCTAssertTrue(empty.books.isEmpty)
    }

    // Translates the Authors index and verifies the provider's surname query never merges different authors.
    func testAuthorIndexAndAuthorResultsUseStableIdentity() async throws {
        let authors = #"[{"id":"9","first_name":"H. G.","last_name":"Wells"}]"#
        let client = LibriVoxClient { request in
            let query = try Self.query(request)
            XCTAssertEqual(query["author"], "Wells")
            XCTAssertEqual(query["offset"], "24")
            return Self.response(#"{"books":[{"id":52,"title":"War of the Worlds","authors":\#(authors)},{"id":18,"title":"Another Wells","authors":[{"id":"17","first_name":"Carolyn","last_name":"Wells"}]}]}"#)
        }
        let seed = try JSONDecoder().decode(LibriVoxBook.self, from: Data(#"{"id":"53","title":"Time Machine","authors":\#(authors)}"#.utf8))
        let groups = LibriVoxAuthorGroup.groups(in: [seed, seed])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.books.map(\.id), ["53"])
        let author = try XCTUnwrap(groups.first?.author)
        let page = try await client.books(by: author, offset: 24)
        XCTAssertEqual(page.books.map(\.title), ["War of the Worlds"])
    }

    func testSearchWithNoMatchesReturnsEmptyAndServiceErrorsRemainRetryable() async throws {
        let empty = LibriVoxClient { _ in Self.response("", status: 404) }
        let page = try await empty.search("missing")
        XCTAssertTrue(page.books.isEmpty)

        let failed = LibriVoxClient { _ in Self.response("Busy", status: 429) }
        do {
            _ = try await failed.search("time")
            XCTFail("A rate limit was returned as a successful empty search")
        } catch LibriVoxError.http(429) {}
    }

    // Uses LibriVox's extended sections rather than trying to stream its recording ZIP.
    func testDetailOrdersPlayableChaptersAndPreservesMetadata() async throws {
        let client = LibriVoxClient { request in
            let query = try Self.query(request)
            XCTAssertEqual(query["id"], "52")
            XCTAssertEqual(query["extended"], "1")
            return Self.response(#"""
            {"books":[{"id":"52","title":"Fixture Audiobook","description":"<p>Public &amp; free.</p>","language":"English","num_sections":"4","copyright_year":1898,
              "coverart_thumbnail":"https://librivox.org/cover/52.jpg","genres":[{"name":"Fantasy Fiction"}],
              "sections":[
                {"id":"b","section_number":"2","title":"Second","listen_url":"http://archive.org/download/fixture/two.mp3","playtime":"62"},
                {"id":"a","section_number":1,"title":"First","listen_url":"https://archive.org/download/fixture/one.mp3","readers":[{"display_name":"Reader One"}]},
                {"id":"unsafe","section_number":3,"title":"Invalid","listen_url":"file:///private/media.mp3"},
                {"id":"missing","section_number":4,"title":"Missing"}
              ]}]}
            """#)
        }
        let book = try await client.detail(id: "52")
        XCTAssertEqual(book.description, "Public & free.")
        XCTAssertEqual(book.copyrightYear, 1898)
        XCTAssertEqual(book.genres, ["Fantasy Fiction"])
        XCTAssertEqual(book.coverURL?.absoluteString, "https://librivox.org/cover/52.jpg")
        XCTAssertEqual(book.chapters.map(\.title), ["First", "Second"])
        XCTAssertEqual(book.chapters.last?.url.scheme, "https")
        XCTAssertEqual(book.chapters.last?.duration, 62)
        XCTAssertEqual(book.readerNames, ["Reader One"])
        let chapters = try await client.chapters(for: book)
        XCTAssertEqual(chapters, book.chapters)
    }

    func testTracksUseProjectIDWhenBookDetailDoesNotCarrySections() async throws {
        let client = LibriVoxClient { request in
            let query = try Self.query(request)
            XCTAssertTrue(request.url?.path.contains("audiotracks") == true)
            XCTAssertEqual(query["project_id"], "52")
            XCTAssertEqual(query["format"], "json")
            return Self.response(#"{"sections":[{"id":8,"section_number":1,"title":"Chapter One","listen_url":"https://archive.org/download/fixture/one.mp3"}]}"#)
        }
        let book = try JSONDecoder().decode(LibriVoxBook.self, from: Data(#"{"id":"52","title":"Fixture Audiobook"}"#.utf8))
        let chapters = try await client.chapters(for: book)
        XCTAssertEqual(chapters.map(\.id), ["8"])
        XCTAssertEqual(chapters.first?.title, "Chapter One")
    }

    private static func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
    }

    private static func response(_ body: String, status: Int = 200) -> (Data, Int) { (Data(body.utf8), status) }
}
