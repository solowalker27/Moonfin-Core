import Foundation

struct JellyfinTVTopShelfManifest: Codable {
    struct Tile: Codable {
        let id: String
        let title: String
        let displayURL: URL
        let imageName: String?
        let offersPlay: Bool?

        var playURL: URL? {
            guard offersPlay == true,
                  var components = URLComponents(url: displayURL, resolvingAgainstBaseURL: false) else { return nil }
            components.host = "play"
            return components.url
        }
    }

    let version: Int
    let items: [Tile]

    init(items: [Tile]) {
        version = 1
        self.items = items
    }
}

struct JellyfinTVTopShelfStore {
    struct Entry {
        let id: String
        let title: String
        let displayURL: URL
        let artwork: Data?
        var offersPlay = false
    }

    static let maximumItems = 15
    static let maximumImageBytes = 768 * 1024
    private static let maximumManifestBytes = 64 * 1024
    private static let group = "group.org.moonfin.native.tv"
    let directory: URL

    static var shared: Self? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group).map {
            Self(directory: $0.appending(path: "Library/Caches/MoonfinTopShelf", directoryHint: .isDirectory))
        }
    }

    private var manifest: URL { directory.appending(path: "latest.json") }

    func read() -> JellyfinTVTopShelfManifest? {
        guard let file = try? FileHandle(forReadingFrom: manifest) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: Self.maximumManifestBytes + 1),
              data.count <= Self.maximumManifestBytes,
              let snapshot = try? JSONDecoder().decode(JellyfinTVTopShelfManifest.self, from: data),
              snapshot.version == 1, !snapshot.items.isEmpty, snapshot.items.count <= Self.maximumItems,
              snapshot.items.allSatisfy({ Self.isDisplayLink($0.displayURL, itemID: $0.id) }) else { return nil }
        return snapshot
    }

    func replace(with entries: [Entry]) throws {
        guard !entries.isEmpty else { invalidate(); return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let generation = UUID().uuidString
        var staged = Set<String>()
        do {
            let tiles = try entries.prefix(Self.maximumItems).enumerated().map { index, entry in
                var imageName: String?
                if let artwork = entry.artwork, !artwork.isEmpty, artwork.count <= Self.maximumImageBytes {
                    let name = "\(generation)-\(index).jpg"
                    try artwork.write(to: directory.appending(path: name), options: .atomic)
                    staged.insert(name)
                    imageName = name
                }
                return JellyfinTVTopShelfManifest.Tile(id: entry.id, title: entry.title,
                                                      displayURL: entry.displayURL, imageName: imageName,
                                                      offersPlay: entry.offersPlay ? true : nil)
            }
            guard tiles.allSatisfy({ Self.isDisplayLink($0.displayURL, itemID: $0.id) }) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let contents = try JSONEncoder().encode(JellyfinTVTopShelfManifest(items: tiles))
            guard contents.count <= Self.maximumManifestBytes else { throw CocoaError(.fileWriteUnknown) }
            try contents.write(to: manifest, options: .atomic)
        } catch {
            for name in staged { try? FileManager.default.removeItem(at: directory.appending(path: name)) }
            throw error
        }
        pruneImages(keeping: staged)
    }

    func invalidate() {
        do { try FileManager.default.removeItem(at: manifest) }
        catch {
            if FileManager.default.fileExists(atPath: manifest.path),
               let empty = try? JSONEncoder().encode(JellyfinTVTopShelfManifest(items: [])) {
                try? empty.write(to: manifest, options: .atomic)
            }
        }
        pruneImages(keeping: [])
    }

    func imageURL(for tile: JellyfinTVTopShelfManifest.Tile) -> URL? {
        guard let name = tile.imageName, Self.ownsImage(named: name) else { return nil }
        let url = directory.appending(path: name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...Self.maximumImageBytes).contains(size) else { return nil }
        return url
    }

    private func pruneImages(keeping names: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where Self.ownsImage(named: file.lastPathComponent) && !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func ownsImage(named name: String) -> Bool {
        guard name.hasSuffix(".jpg"), let separator = name.lastIndex(of: "-"),
              UUID(uuidString: String(name[..<separator])) != nil,
              let index = Int(name[name.index(after: separator)..<name.index(name.endIndex, offsetBy: -4)]) else { return false }
        return (0..<maximumItems).contains(index)
    }

    private static func isDisplayLink(_ url: URL, itemID: String) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "moonfin", components.host == "item", components.percentEncodedPath.isEmpty,
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil,
              let query = components.queryItems, query.map(\.name) == ["id", "serverId", "userId"],
              query[0].value == itemID, let address = query[1].value,
              let server = URLComponents(string: address), ["http", "https"].contains(server.scheme ?? ""),
              server.host?.isEmpty == false, server.user == nil, server.password == nil,
              server.query == nil, server.fragment == nil,
              let viewer = query[2].value, !viewer.isEmpty else { return false }
        return true
    }
}
