import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationPluginTests: XCTestCase {
    // Translates Jellyfin's installed filters and Emby's case-insensitive update identity.
    func testInstalledFiltersAndUpdateMatchingNormalizeProviderStatusAndVersions() async throws {
        let client = makeClient(.emby) { request in
            switch request.url?.path {
            case "/media/Plugins":
                return Data(#"[{"Id":"f1","Name":"Example","Version":"1.9.1","Status":"Active"},{"Id":"f2","Name":"Old Tool","Version":"1.2","Status":"Superceded"}]"#.utf8)
            case "/media/Packages":
                XCTAssertEqual(try Self.query(request), ["TargetSystems": "Server", "IsAdult": "false", "PackageType": "UserInstalled"])
                return Data(#"[{"name":"Example","guid":"F1","isPremium":true,"versions":[{"versionStr":"1.9.2"},{"versionStr":"1.10.0","classification":"Beta"},{"versionStr":"1.8.9"}]}]"#.utf8)
            default:
                return try Self.reject(request)
            }
        }
        let installed = try await client.installedPlugins()
        let catalog = try await client.pluginCatalog()
        XCTAssertEqual(installed.first?.id, "f1")
        XCTAssertEqual(AdministrationPlugin.matching(installed, status: .superseded).map(\.id), ["f2"])
        let package = try XCTUnwrap(catalog.first)
        XCTAssertTrue(package.premium)
        XCTAssertEqual(package.update(after: try XCTUnwrap(installed.first))?.version, "1.10.0")
        XCTAssertEqual(package.update(after: try XCTUnwrap(installed.first))?.classification, "Beta")
        XCTAssertNil(package.update(after: try XCTUnwrap(installed.last)))
    }

    // Translates toggles only for removable Jellyfin plugins and numeric-version retry on 404.
    func testJellyfinDoesNotChangeBundledPluginsAndRetriesLegacyVersionRoute() async throws {
        let bundled = try decodePlugin(#"{"Id":"builtin","Name":"Bundled","Version":"2.0","CanUninstall":false}"#)
        let plugin = try decodePlugin(#"{"Id":"removable","Name":"Optional","Version":"1.2.3-beta","CanUninstall":true}"#)
        let calls = RecordedPaths()
        let client = makeClient(.jellyfin) { request in
            let path = try XCTUnwrap(request.url?.path)
            await calls.append(path)
            if path.contains("-beta") { throw MediaServerError.http(404) }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(path, "/media/Plugins/removable/1.2.3/Disable")
            return Data()
        }
        do {
            try await client.changePlugin(bundled, action: .disable)
            XCTFail("A bundled plugin was modified")
        } catch AdministrationPluginError.unsupportedAction {}
        try await client.changePlugin(plugin, action: .disable)
        let paths = await calls.paths
        XCTAssertEqual(paths, ["/media/Plugins/removable/1.2.3-beta/Disable", "/media/Plugins/removable/1.2.3/Disable"])
    }

    // Translates Emby's lack of toggles and plugin delete support regardless of CanUninstall.
    func testEmbyOnlyUsesItsUninstallShapeAndDoesNotExposeRepositories() async throws {
        let plugin = try decodePlugin(#"{"Id":"emby-id","Name":"Fixture Plugin","CanUninstall":false}"#)
        let client = makeClient(.emby) { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Plugins/emby-id/Delete")
            return Data()
        }
        do {
            try await client.changePlugin(plugin, action: .enable)
            XCTFail("Emby exposes no plugin enable action")
        } catch AdministrationPluginError.unsupportedAction {}
        try await client.changePlugin(plugin, action: .uninstall)
        let repositories = try await client.pluginRepositories()
        XCTAssertTrue(repositories.isEmpty)
    }

    // Translates official Jellyfin installs, confirmation for a third-party update, and Emby release channel parameters.
    func testInstallsOnlySendTheSelectedVersionAndRespectSourceConfirmation() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let package = try decodePackage(#"{"name":"Example + Tools","guid":"PLUGIN-ID","versions":[{"version":"1.2.3","repositoryUrl":"https://repo.jellyfin.org.example.test/manifest.json","classification":"Beta"}]}"#)
            let version = try XCTUnwrap(package.versions.first)
            XCTAssertTrue(version.requiresConfirmation)
            let client = makeClient(kind) { request in
                XCTAssertEqual(request.httpMethod, "POST")
                let url = try XCTUnwrap(request.url)
                let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
                XCTAssertEqual(path, "/media/Packages/Installed/Example%20%2B%20Tools")
                let query = try Self.query(request)
                XCTAssertEqual(query, kind == .jellyfin
                    ? ["assemblyGuid": "plugin-id", "version": "1.2.3", "repositoryUrl": "https://repo.jellyfin.org.example.test/manifest.json"]
                    : ["AssemblyGuid": "plugin-id", "Version": "1.2.3", "UpdateClass": "Beta"])
                return Data()
            }
            do {
                try await client.installPlugin(package, version: version, confirmed: false)
                XCTFail("An unconfirmed third-party installation reached the server")
            } catch AdministrationPluginError.confirmationRequired {}
            try await client.installPlugin(package, version: version, confirmed: true)
        }
        let official = try decodePackage(#"{"name":"Official","guid":"official","versions":[{"version":"2.0","repositoryUrl":"https://repo.jellyfin.org/releases/manifest.json"}]}"#)
        let version = try XCTUnwrap(official.versions.first)
        XCTAssertFalse(version.requiresConfirmation)
        let jellyfin = makeClient(.jellyfin) { request in
            XCTAssertEqual(try Self.query(request)["repositoryUrl"], "https://repo.jellyfin.org/releases/manifest.json")
            return Data()
        }
        try await jellyfin.installPlugin(official, version: version, confirmed: false)
    }

    func testEditingARepositoryOnlyChangesTheTargetAndPreservesServerOrder() async throws {
        let client = makeClient(.jellyfin) { request in
            XCTAssertEqual(request.url?.path, "/media/Repositories")
            if request.httpMethod == "GET" {
                return Data(#"[{"Name":"Official","Url":"https://repo.jellyfin.org/manifest.json","Enabled":true,"FutureKey":3},{"Name":"Fixture","Url":"https://example.test/manifest.json","Enabled":true}]"#.utf8)
            }
            XCTAssertEqual(request.httpMethod, "POST")
            let data = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            XCTAssertEqual(payload.map { $0["Name"] as? String }, ["Official", "Fixture"])
            XCTAssertEqual(payload[0]["Enabled"] as? Bool, true)
            XCTAssertEqual(payload[0]["FutureKey"] as? Int, 3)
            XCTAssertEqual(payload[1]["Enabled"] as? Bool, false)
            return Data()
        }
        let repositories = try await client.pluginRepositories()
        XCTAssertEqual(repositories.map(\.name), ["Official", "Fixture"])
        try await client.editPluginRepository(.setEnabled(url: "https://example.test/manifest.json", enabled: false))
    }

    private func decodePlugin(_ json: String) throws -> AdministrationPlugin {
        try JSONDecoder().decode(AdministrationPlugin.self, from: Data(json.utf8))
    }

    private func decodePackage(_ json: String) throws -> AdministrationPluginPackage {
        try JSONDecoder().decode(AdministrationPluginPackage.self, from: Data(json.utf8))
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

    private static func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor RecordedPaths {
        private(set) var paths: [String] = []
        func append(_ value: String) { paths.append(value) }
    }
}
