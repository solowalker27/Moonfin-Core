import ImageIO
import SwiftUI

struct MoonbaseGamesLink: View {
    let client: MoonbaseGamesClient
    let libraries: [MoonbaseGameLibrary]

    var body: some View {
        NavigationLink {
            MoonbaseGameLibrariesView(client: client, libraries: libraries)
        } label: {
            Label("Games", systemImage: "gamecontroller")
        }
        .accessibilityIdentifier("games.settings")
    }
}

private struct MoonbaseGameLibrariesView: View {
    let client: MoonbaseGamesClient
    let libraries: [MoonbaseGameLibrary]

    var body: some View {
        GameAccess {
            List(libraries) { library in
                NavigationLink {
                    MoonbaseGameSystemsView(client: client, library: library)
                } label: {
                    Label(library.name, systemImage: "gamecontroller")
                }
                .accessibilityIdentifier("games.library.\(library.id)")
            }
            .navigationTitle("Games")
        }
    }
}

private struct MoonbaseGameSystemsView: View {
    let client: MoonbaseGamesClient
    let library: MoonbaseGameLibrary
    @State private var rommAvailable = false

    var body: some View {
        GameAccess {
            GameLoadView { try await client.systems(in: library.id) } content: { systems in
                List {
                    if systems.isEmpty {
                        ContentUnavailableView("No Systems", systemImage: "gamecontroller")
                    } else {
                        Section("Systems") {
                            ForEach(systems) { system in
                                NavigationLink {
                                    MoonbaseGameCatalogView(client: client, library: library, system: system)
                                } label: {
                                    LabeledContent {
                                        Text(system.gameCount == 1 ? "1 game" : "\(system.gameCount) games")
                                    } label: {
                                        Label(system.name, systemImage: "gamecontroller")
                                    }
                                }
                                .accessibilityIdentifier("games.system.\(system.id)")
                            }
                        }
                    }
                    if rommAvailable {
                        Section {
                            NavigationLink {
                                RommAccountView(client: client)
                            } label: {
                                Label("RomM Account", systemImage: "link")
                            }
                            .accessibilityIdentifier("romm.account")
                        }
                    }
                }
            }
            .navigationTitle(library.name)
            .task(id: client.identity) {
                rommAvailable = false
                let account = try? await client.account()
                guard !Task.isCancelled else { return }
                rommAvailable = account?.available == true
            }
        }
    }
}

private struct MoonbaseGameCatalogView: View {
    let client: MoonbaseGamesClient
    let library: MoonbaseGameLibrary
    let system: MoonbaseGameSystem
    @State private var query = ""
    @State private var descending = false

    var body: some View {
        GameAccess {
            GameLoadView { try await client.games(in: library.id, systemID: system.id) } content: { games in
                let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let visible = games.filter { search.isEmpty || $0.title.localizedStandardContains(search) }.sorted {
                    let result = $0.title.localizedStandardCompare($1.title)
                    if result == .orderedSame { return $0.id < $1.id }
                    return descending ? result == .orderedDescending : result == .orderedAscending
                }
                Group {
                    if games.isEmpty {
                        ContentUnavailableView("No Games", systemImage: "gamecontroller")
                    } else if visible.isEmpty {
                        ContentUnavailableView.search(text: search)
                    } else {
                        List(visible) { game in
                            NavigationLink {
                                MoonbaseGameDetailView(client: client, library: library, summary: game, systemCatalog: games)
                            } label: {
                                MoonbaseGameRow(client: client, libraryID: library.id, game: game)
                            }
                            .accessibilityIdentifier("games.game.\(game.id)")
                        }
                    }
                }
                .searchable(text: $query, prompt: "Search Games")
                .toolbar {
                    ToolbarItem {
                        Menu("Sort Games", systemImage: "arrow.up.arrow.down") {
                            Picker("Sort Order", selection: $descending) {
                                Text("Title, A to Z").tag(false)
                                Text("Title, Z to A").tag(true)
                            }
                        }
                    }
                }
            }
            .navigationTitle(system.name)
        }
    }
}

struct MoonbaseGameDetailView: View {
    let client: MoonbaseGamesClient
    let library: MoonbaseGameLibrary
    let summary: MoonbaseGame
    var systemCatalog: [MoonbaseGame]? = nil
    @State private var relatedCatalog: [MoonbaseGame] = []
    @State private var launch: NativeGameLaunchMode?
    @State private var saveRevision = UUID()
    @State private var availableSave: SaveQuery?

    private struct SaveQuery: Equatable {
        let identity: MoonbaseGamesClient.Identity
        let gameID: String
        let revision: UUID
    }

    var body: some View {
        GameAccess {
            GameLoadView { try await client.game(in: library.id, id: summary.id) } content: { game in
                let core = BundledGameCore.installedURL(for: game.core)
                let saveQuery = SaveQuery(identity: client.identity, gameID: game.id, revision: saveRevision)
                let canContinue = availableSave == saveQuery
                let related = game.relatedGames(in: systemCatalog ?? relatedCatalog)
                List {
                    Section {
                        MoonbaseGameArtwork(client: client, libraryID: library.id, gameID: game.id, maxSize: 700)
                            .frame(maxWidth: .infinity)
                            .frame(height: 264)
                            .listRowBackground(Color.clear)
                        if let overview = game.overview, !overview.isEmpty {
                            Text(overview)
                        }
                    }
                    if core == nil {
                        Section {
                            Text("This game’s emulator core isn’t available in this build.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Details") {
                        metadata("System", game.system)
                        metadata("Genre", game.genre)
                        metadata("Developer", game.developer)
                        metadata("Publisher", game.publisher)
                        metadata("Franchise", game.franchise)
                        metadata("Region", game.region)
                        if let year = game.year {
                            LabeledContent("Year", value: String(year))
                                .accessibilityIdentifier("games.detail.year")
                        }
                        if let players = game.players { LabeledContent("Players", value: players.formatted()) }
                        if let rating = game.rating, rating.isFinite {
                            LabeledContent("Rating", value: rating.formatted(.number.precision(.fractionLength(0...1))))
                        }
                        metadata("File", game.fileName)
                        if !game.bios.isEmpty {
                            LabeledContent("BIOS", value: game.bios.map(\.fileName).joined(separator: ", "))
                        }
                        if let size = game.sizeBytes, size > 0 {
                            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                    }
                    if !related.isEmpty {
                        Section("More from This System") {
                            ForEach(related) { other in
                                NavigationLink {
                                    MoonbaseGameDetailView(client: client, library: library, summary: other,
                                        systemCatalog: systemCatalog ?? relatedCatalog)
                                } label: {
                                    MoonbaseGameRow(client: client, libraryID: library.id, game: other)
                                }
                                .accessibilityIdentifier("games.related.\(other.id)")
                            }
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        if core != nil {
                            Button {
                                launch = canContinue ? .resume : .play
                            } label: {
                                if canContinue {
                                    Label("Continue", systemImage: "play.fill")
                                } else {
                                    Label("Play", systemImage: "play.fill")
                                }
                            }
                            .accessibilityIdentifier("games.play")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        if core != nil, canContinue {
                            Button("Start Fresh", systemImage: "arrow.counterclockwise") { launch = .fresh }
                                .accessibilityIdentifier("games.startFresh")
                        }
                    }
                }
                .task(id: saveQuery) {
                    guard let core,
                          let location = try? NativeGameSaveLocation(applicationSupportFor: saveQuery.identity.account.accountID,
                              libraryID: library.id, gameID: game.id, core: game.core ?? core.lastPathComponent) else { return }
                    let store = NativeGameSaveStore(location: location, remote: client.saveRemote)
                    let found = (try? await store.hasRestorableState()) == true
                    if !Task.isCancelled { availableSave = found ? saveQuery : nil }
                }
                .task(id: game.id) {
                    guard systemCatalog == nil, let system = summary.system ?? game.system, !system.isEmpty,
                          let games = try? await client.games(in: library.id, systemID: system), !Task.isCancelled else { return }
                    relatedCatalog = games
                }
                .fullScreenCover(item: $launch, onDismiss: { saveRevision = UUID() }) { launch in
                    if let core {
                        NativeGamePlaybackView(client: client, libraryID: library.id, game: game, core: core, launchMode: launch)
                    }
                }
            }
            .navigationTitle(summary.title)
        }
    }

    @ViewBuilder
    private func metadata(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label, value: value)
        }
    }
}

private struct MoonbaseGameRow: View {
    let client: MoonbaseGamesClient
    let libraryID: String
    let game: MoonbaseGame

    var body: some View {
        HStack(spacing: 12) {
            MoonbaseGameArtwork(client: client, libraryID: libraryID, gameID: game.id, maxSize: 128)
                .frame(width: 52, height: 52)
            Text(game.title)
        }
    }
}

struct MoonbaseGameArtwork: View {
    let client: MoonbaseGamesClient
    let libraryID: String
    let gameID: String
    let maxSize: Int
    @State private var picture: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "gamecontroller")
                    .font(maxSize > 128 ? .largeTitle : .body)
                    .foregroundStyle(.secondary)
            }
        }
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityHidden(true)
        .task(id: gameID) {
            picture = nil
            guard let data = try? await client.artwork(in: libraryID, gameID: gameID),
                  !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSize
            ]
            picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

struct GameAccess<Content: View>: View {
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @ViewBuilder let content: () -> Content

    var body: some View {
        if kidsModePolicy.enabled {
            ContentUnavailableView("Games Unavailable in Kids Mode", systemImage: "lock")
        } else {
            content()
        }
    }
}

private struct GameLoadView<Value, Content: View>: View {
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let failure {
                ContentUnavailableView {
                    Label("Games Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { attempt += 1 }
                }
            } else {
                ProgressView("Loading Games")
            }
        }
        .task(id: attempt) {
            failure = nil
            do {
                let loaded = try await load()
                try Task.checkCancellation()
                value = loaded
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
