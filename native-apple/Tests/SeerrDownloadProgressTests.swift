import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrDownloadProgressTests: XCTestCase {
    // test/data/services/seerr/seerr_download_progress_test.dart
    func testSeasonPacksCountOnceAndReleasesWithoutDownloadIDsAreSkipped() throws {
        let summary = try progress("""
            [
              {"downloadId":"S03","size":10000,"sizeLeft":2000},
              {"downloadId":"S03","size":10000,"sizeLeft":2000},
              {"downloadId":"S04","size":14000,"sizeLeft":14000},
              {"size":23000,"sizeLeft":23000,"status":"delay"},
              {"downloadId":"backup","size":23000,"sizeLeft":23000,"status":"Fallback"}
            ]
            """)
        XCTAssertEqual(summary?.totalBytes, 24_000)
        XCTAssertEqual(summary?.downloadedBytes, 8_000)
        XCTAssertEqual(summary?.percent, 33)
        XCTAssertNil(try progress(#"[{"size":23,"sizeLeft":23}]"#))
    }

    func testStatusRankingKeepsStallsAndFailuresVisible() throws {
        let warning = try progress("""
            [
              {"downloadId":"done","size":100,"sizeLeft":0},
              {"downloadId":"active","size":100,"sizeLeft":10,"status":"downloading","timeLeft":"00:02:00"},
              {"downloadId":"stuck","size":0,"status":"Warning"}
            ]
            """)
        XCTAssertEqual(warning?.state, .stalled)
        XCTAssertNil(warning?.timeLeft)
        XCTAssertEqual(try progress(#"[{"downloadId":"X","status":"downloadClientUnavailable"}]"#)?.state, .stalled)
        XCTAssertEqual(try progress(#"[{"downloadId":"X","status":"Paused"}]"#)?.state, .paused)
        XCTAssertEqual(try progress(#"[{"downloadId":"X","status":"queued"}]"#)?.state, .queued)
        XCTAssertEqual(try progress(#"[{"downloadId":"X","status":"failed","size":10,"sizeLeft":0}]"#)?.state, .failed)
        let completed = try progress(#"[{"downloadId":"X","status":"completed","size":10,"sizeLeft":3}]"#)
        XCTAssertEqual(completed?.state, .waitingForImport)
        XCTAssertEqual(completed?.percent, 100)
        let noByteCount = try progress(#"[{"downloadId":"X","status":"downloading","size":10}]"#)
        XCTAssertEqual(noByteCount?.state, .downloading)
        XCTAssertEqual(noByteCount?.percent, 0)
        let activeUnknownSize = try progress("""
            [{"downloadId":"X","size":10,"sizeLeft":0},{"downloadId":"Y","status":"downloading"}]
            """)
        XCTAssertEqual(activeUnknownSize?.state, .downloading)
        XCTAssertEqual(activeUnknownSize?.percent, 99)
    }

    func testETAMatchesSlowestActiveDownloadAndIgnoresFinishedSiblings() throws {
        let summary = try progress("""
            [
              {"downloadId":"done","size":10,"sizeLeft":0,"status":"completed"},
              {"downloadId":"quick","size":10,"sizeLeft":5,"timeLeft":"00:05:00"},
              {"downloadId":"slow","size":10,"sizeLeft":5,"timeLeft":"1.02:00:00.9"}
            ]
            """)
        XCTAssertEqual(summary?.timeLeft, 93_600)
        XCTAssertNil(try progress("""
            [{"downloadId":"first","timeLeft":"00:05:00"},{"downloadId":"waiting","status":"paused"}]
            """)?.timeLeft)
        XCTAssertNil(try progress("""
            [{"downloadId":"first","timeLeft":"00:05:00"},{"downloadId":"unknown","timeLeft":"unknown"}]
            """)?.timeLeft)
    }

    func testOnlyCurrentQualityAndDownloadableMediaStatusSupplyProgress() throws {
        let media = """
            "status":3,"status4k":4,
            "downloadStatus":[{"downloadId":"hd","size":100,"sizeLeft":50}],
            "downloadStatus4k":[{"downloadId":"uhd","size":100,"sizeLeft":25}]
            """
        let series = try decode(SeerrTitle.self, """
            {"id":67,"mediaType":"tv","name":"Fixture","mediaInfo":{\(media)}}
            """)
        XCTAssertEqual(series.mediaInfo?.downloadProgress(quality: .hd)?.percent, 50)
        XCTAssertEqual(series.mediaInfo?.downloadProgress(quality: .ultraHD)?.percent, 75)

        let standard = try decode(SeerrRequestEntry.self, """
            {"id":23,"type":"tv","status":2,"is4k":false,"media":{\(media)}}
            """)
        let ultraHD = try decode(SeerrRequestEntry.self, """
            {"id":24,"type":"tv","status":2,"is4k":true,"media":{\(media)}}
            """)
        let failed = try decode(SeerrRequestEntry.self, """
            {"id":25,"type":"tv","status":4,"is4k":true,"media":{\(media)}}
            """)
        XCTAssertEqual(standard.downloadProgress?.percent, 50)
        XCTAssertEqual(ultraHD.downloadProgress?.percent, 75)
        XCTAssertNil(failed.downloadProgress)
        XCTAssertNil(try decode(SeerrTitle.self, """
            {"id":67,"title":"Available film","mediaInfo":{"status":5,
            "downloadStatus":[{"downloadId":"stale","size":100,"sizeLeft":40}]}}
            """).mediaInfo?.downloadProgress(quality: .hd))
    }

    private func progress(_ json: String) throws -> SeerrDownloadProgress? {
        .summarize(try decode([SeerrDownloadItem].self, json))
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
