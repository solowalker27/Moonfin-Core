import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationLibraryTests: XCTestCase {
    // Translates the guard against restarting the scheduled RefreshLibrary task.
    func testScanAllStartsRefreshLibraryTaskAndLeavesAnActiveTaskRunning() async throws {
        for state in ["Idle", "Running"] {
            let scans = RecordedPaths()
            let client = makeClient(.jellyfin) { request in
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/ScheduledTasks"):
                    XCTAssertEqual(request.url?.query, "isHidden=false")
                    return Data("[{\"Id\":\"ignored\",\"Name\":\"Other Task\",\"Key\":\"Other\"},{\"Id\":\"scan-task\",\"Name\":\"Scan Libraries\",\"Key\":\"RefreshLibrary\",\"State\":\"\(state)\"}]".utf8)
                case ("POST", "/media/ScheduledTasks/Running/scan-task"):
                    await scans.record("scan-task")
                    return Data()
                default:
                    return try Self.reject(request)
                }
            }
            let started = try await client.scanAllLibraries()
            let recorded = await scans.paths
            XCTAssertEqual(started, state == "Idle")
            XCTAssertEqual(recorded, state == "Idle" ? ["scan-task"] : [])
        }
    }

    // Translates the individual refresh presets and exact replacement options.
    func testRefreshLibraryUsesRequestedScanPreset() async throws {
        let calls = RecordedPaths()
        let client = makeClient(.jellyfin) { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Items/lib1/Refresh")
            let query = try Self.query(request)
            XCTAssertEqual(query["Recursive"], "true")
            XCTAssertEqual(query["MetadataRefreshMode"], query["ImageRefreshMode"])
            XCTAssertEqual(query["ReplaceAllImages"], "false")
            let mode = try XCTUnwrap(query["MetadataRefreshMode"])
            if mode == "FullRefresh" {
                XCTAssertEqual(query["ReplaceAllMetadata"], "true")
                XCTAssertEqual(query["RegenerateTrickplay"], "true")
            } else {
                XCTAssertEqual(query["ReplaceAllMetadata"], "false")
                XCTAssertEqual(query["RegenerateTrickplay"], "false")
            }
            await calls.record(mode)
            return Data()
        }
        try await client.scanLibrary(id: "lib1", mode: .replaceAll, replaceImages: false, regenerateTrickplay: true)
        try await client.scanLibrary(id: "lib1", mode: .scan, replaceImages: true, regenerateTrickplay: true)
        let modes = await calls.paths
        XCTAssertEqual(modes, ["FullRefresh", "Default"])
    }

    // Translates mixed-library omission, required folders, and a folder containing commas.
    func testCreatingLibraryValidatesFoldersAndPreservesCommasInOptions() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind) { request in
                switch (request.httpMethod, request.url?.path) {
                case ("POST", "/media/Environment/ValidatePath"):
                    let body = try Self.body(request)
                    XCTAssertEqual(body["Path"] as? String, "/media/Families, A + B")
                    XCTAssertEqual(body["IsFile"] as? Bool, false)
                    XCTAssertEqual(body[kind == .emby ? "ValidateWriteable" : "ValidateWritable"] as? Bool, false)
                    return Data()
                case ("GET", "/media/Libraries/AvailableOptions"):
                    XCTAssertEqual(try Self.query(request), [kind == .emby ? "IsNewLibrary" : "isNewLibrary": "false"])
                    return Data(kind == .emby ? #"{"DefaultLibraryOptions":{"EnablePhotos":true,"FutureKey":3}}"#.utf8 : #"{}"#.utf8)
                case ("POST", "/media/Library/VirtualFolders"):
                    XCTAssertEqual(try Self.query(request), ["name": "Family Media", "refreshLibrary": "true"])
                    let options = try XCTUnwrap(Self.body(request)["LibraryOptions"] as? [String: Any])
                    XCTAssertEqual(options["PathInfos"] as? [[String: String]], [["Path": "/media/Families, A + B"]])
                    XCTAssertEqual(options["EnablePhotos"] as? Bool, true)
                    if kind == .emby { XCTAssertEqual(options["FutureKey"] as? Int, 3) }
                    return Data()
                default:
                    return try Self.reject(request)
                }
            }
            try await client.createLibrary(name: " Family Media ", type: .mixed, paths: ["/media/Families, A + B"])
        }
        let rejectsMissingPath = makeClient(.jellyfin) { try Self.reject($0) }
        do {
            try await rejectsMissingPath.createLibrary(name: "Empty", type: .movies, paths: [])
            XCTFail("The application created a library without a folder")
        } catch AdministrationLibraryError.missingFolders {}
    }

    func testRenameAndRemovalUseExactProviderIdentity() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind) { request in
                let library = #"{"Id":"lib + 1","Name":"Kids & Family","Locations":["/media/family"]}"#
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Library/VirtualFolders") where kind == .jellyfin:
                    return Data("[\(library)]".utf8)
                case ("GET", "/media/Library/VirtualFolders/Query") where kind == .emby:
                    return Data("{\"Items\":[\(library)]}".utf8)
                case ("POST", "/media/Library/VirtualFolders/Name"), ("DELETE", "/media/Library/VirtualFolders"):
                    let query = try Self.query(request)
                    XCTAssertEqual(query["name"], "Kids & Family")
                    XCTAssertEqual(query["newName"], request.httpMethod == "POST" ? "Family + Friends" : nil)
                    XCTAssertEqual(query["Id"], kind == .emby ? "lib + 1" : nil)
                    XCTAssertEqual(query["refreshLibrary"], "true")
                    return Data()
                default:
                    return try Self.reject(request)
                }
            }
            let libraries = try await client.managedLibraries()
            let first = try XCTUnwrap(libraries.first)
            XCTAssertEqual(first.id, "lib + 1")
            XCTAssertEqual(first.locations, ["/media/family"])
            try await client.renameLibrary(first, name: "Family + Friends")
            try await client.removeLibrary(first)
        }
    }

    // Translates choosing or typing a server folder and supports Emby's plain parent response.
    func testBrowseServerDrivesDirectoriesAndParentPath() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind) { request in
                switch request.url?.path {
                case "/media/Environment/Drives":
                    return Data(#"[{"Name":"Media","Path":"/media","Type":"Directory"}]"#.utf8)
                case "/media/Environment/DirectoryContents":
                    XCTAssertEqual(try Self.query(request), kind == .emby
                        ? ["Path": "/media", "IncludeFiles": "false", "IncludeDirectories": "true"]
                        : ["path": "/media", "includeFiles": "false", "includeDirectories": "true"])
                    return Data(#"[{"Name":"Kids","Path":"/media/kids","Type":"Directory"}]"#.utf8)
                case "/media/Environment/ParentPath":
                    XCTAssertEqual(try Self.query(request), [kind == .emby ? "Path" : "path": "/media/kids"])
                    return Data(kind == .emby ? "/media".utf8 : #""/media""#.utf8)
                default:
                    return try Self.reject(request)
                }
            }
            let drives = try await client.libraryFolders(path: nil)
            XCTAssertEqual(drives.map(\.path), ["/media"])
            let directories = try await client.libraryFolders(path: "/media")
            XCTAssertEqual(directories.map(\.name), ["Kids"])
            let parent = try await client.libraryParentPath("/media/kids")
            XCTAssertEqual(parent, "/media")
        }
    }

    private func makeClient(
        _ kind: ServerKind, send: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> ServerAdministrationClient {
        let session = ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: kind.name, kind: kind,
            userID: "current", userName: "Chris", token: "test-admin", deviceID: "device"
        )
        return ServerAdministrationClient(session: session) { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("test-admin") == true)
            if request.url?.path == (kind == .emby ? "/media/Users/current" : "/media/Users/Me") {
                return Data(#"{"Id":"current","Policy":{"IsAdministrator":true}}"#.utf8)
            }
            return try await send(request)
        }
    }

    private static func reject(_ request: URLRequest) throws -> Data {
        XCTFail("Unexpected \(request.httpMethod ?? "") to \(request.url?.path ?? "")")
        throw MediaServerError.http(404)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor RecordedPaths {
        private(set) var paths: [String] = []
        func record(_ value: String) { paths.append(value) }
    }
}
