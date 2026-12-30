import Foundation
import SwiftUI

struct PlaybackLyrics {
    struct Line {
        let text: String
        let start: Double?
    }

    let lines: [Line]

    var isSynced: Bool { lines.contains { ($0.start ?? 0) > 0 } }

    func activeIndex(at seconds: Double) -> Int? {
        guard isSynced, seconds.isFinite, seconds >= 0 else { return nil }
        return lines.lastIndex { line in line.start.map { $0 <= seconds } ?? false }
    }

    static func jellyfin(_ data: Data) throws -> Self {
        let response = try JSONDecoder().decode(JellyfinResponse.self, from: data)
        return Self(lines: (response.lines ?? []).map {
            Line(text: $0.text ?? "", start: $0.ticks.map { Double(max(0, $0)) / 10_000_000 })
        })
    }

    static func plex(_ data: Data) throws -> Self {
        let document = try JSONDecoder().decode(PlexResponse.self, from: data).container.lyrics?.first
        return Self(lines: (document?.lines ?? []).map { line in
            let start = document?.timed == true ? Double(max(0, line.offset ?? 0)) / 1000 : nil
            return Line(text: (line.words ?? []).compactMap(\.text).joined(), start: start)
        })
    }

    private struct JellyfinResponse: Decodable {
        struct Entry: Decodable {
            let ticks: Int64?
            let text: String?
            enum CodingKeys: String, CodingKey { case ticks = "Start", text = "Text" }
        }
        let lines: [Entry]?
        enum CodingKeys: String, CodingKey { case lines = "Lyrics" }
    }

    private struct PlexResponse: Decodable {
        struct Container: Decodable {
            struct Lyrics: Decodable {
                struct Entry: Decodable {
                    struct Word: Decodable { let text: String? }
                    let offset: Int64?
                    let words: [Word]?
                    enum CodingKeys: String, CodingKey { case offset = "startOffset", words = "Span" }
                }
                let timed: Bool?
                let lines: [Entry]?
                enum CodingKeys: String, CodingKey { case timed, lines = "Line" }
            }
            let lyrics: [Lyrics]?
            enum CodingKeys: String, CodingKey { case lyrics = "Lyrics" }
        }
        let container: Container
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
    }
}

struct PlaybackLyricsClient: Sendable {
    let server: MediaServer

    init(server: MediaServer) { self.server = server }

    init?(playback: PlaybackRequest) {
        guard playback.localURL == nil, let url = playback.serverURL, let kind = playback.serverKind,
              kind == .jellyfin || kind == .plex else { return nil }
        server = MediaServer(session: ServerSession(baseURL: url, serverName: "", kind: kind,
            userID: playback.userID, userName: "", token: playback.accessToken, deviceID: playback.deviceID ?? "moonfin-native"))
    }

    func lyrics(for id: String) async throws -> PlaybackLyrics {
        switch server.session.kind {
        case .jellyfin:
            do {
                let data = try await server.send(server.request(path: ["Audio", id, "Lyrics"]))
                return try PlaybackLyrics.jellyfin(data)
            } catch MediaServerError.http(404) { return PlaybackLyrics(lines: []) }
        case .plex:
            guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { throw MediaServerError.invalidURL }
            let data = try await server.send(plexStreamRequest("/library/metadata/\(id)"))
            let metadata = try JSONDecoder().decode(PlexMetadata.self, from: data)
            guard let key = metadata.lyricKey else { return PlaybackLyrics(lines: []) }
            return try await PlaybackLyrics.plex(server.send(plexStreamRequest(key)))
        case .emby:
            return PlaybackLyrics(lines: [])
        }
    }

    func plexStreamRequest(_ path: String) throws -> URLRequest {
        var request = URLRequest(url: try PlexCatalog.url(base: server.session.baseURL, path: path))
        server.authorize(&request)
        return request
    }

    private struct PlexMetadata: Decodable {
        struct Container: Decodable {
            let metadata: [Entry]?
            enum CodingKeys: String, CodingKey { case metadata = "Metadata" }
        }

        struct Entry: Decodable {
            let media: [Media]?
            enum CodingKeys: String, CodingKey { case media = "Media" }
        }

        struct Media: Decodable {
            let parts: [Part]?
            enum CodingKeys: String, CodingKey { case parts = "Part" }
        }

        struct Part: Decodable {
            let streams: [Stream]?
            enum CodingKeys: String, CodingKey { case streams = "Stream" }
        }

        struct Stream: Decodable {
            let streamType: Int?
            let key: String?
        }

        let container: Container
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }

        var lyricKey: String? {
            let media = (container.metadata ?? []).flatMap { $0.media ?? [] }
            let parts = media.flatMap { $0.parts ?? [] }
            let streams = parts.flatMap { $0.streams ?? [] }
            return streams.first { $0.streamType == 4 && $0.key != nil }?.key
        }
    }
}

struct PlaybackLyricsButton: View {
    let client: PlaybackLyricsClient
    let session: NativePlayerSession
    var usesNavigationLink = false
    var open: (() -> Void)?
    @State private var showing = false

    var body: some View {
        let label = Label("Lyrics", systemImage: "quote.bubble")
        Group {
            if let open {
                Button(action: open) { label }
            } else if usesNavigationLink {
                NavigationLink {
                    PlaybackLyricsView(client: client, session: session, insideNavigationStack: true)
                } label: { label }
            } else {
                Button { showing = true } label: { label }
                    .sheet(isPresented: $showing) {
                        PlaybackLyricsView(client: client, session: session)
                    }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityIdentifier("playback.lyrics")
    }
}

struct PlaybackLyricsView: View {
    let client: PlaybackLyricsClient
    let session: NativePlayerSession
    var insideNavigationStack = false
    var authorizesPlayback: () -> Bool = { true }
    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @FocusState private var focusedLyric: Int?
    #endif
    @State private var lyrics: PlaybackLyrics?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        let lyricsContent = Group {
            Group {
                if let lyrics {
                    if lyrics.lines.isEmpty {
                        ContentUnavailableView("No Lyrics Available", systemImage: "quote.bubble")
                    } else if lyrics.isSynced {
                        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                            lyricList(lyrics, active: lyrics.activeIndex(at: session.navigationPosition))
                        }
                    } else {
                        lyricList(lyrics, active: nil)
                    }
                } else if let error {
                    ContentUnavailableView {
                        Label("Lyrics Unavailable", systemImage: "quote.bubble")
                    } description: { Text(error) } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                } else {
                    ProgressView("Loading Lyrics")
                }
            }
            .navigationTitle("Lyrics")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "xmark") { dismiss() }
                }
            }
        }
        Group {
            if insideNavigationStack {
                lyricsContent
                #if os(tvOS)
                    .onExitCommand { dismiss() }
                #endif
            } else {
                NavigationStack { lyricsContent }
            }
        }
        .task(id: retry) {
            guard authorizesPlayback() else { return }
            error = nil
            do {
                let result = try await client.lyrics(for: session.request.itemID)
                try Task.checkCancellation()
                guard authorizesPlayback() else { return }
                lyrics = result
            } catch where !Task.isCancelled && authorizesPlayback() {
                self.error = error.localizedDescription
            } catch {}
        }
    }

    private func lyricList(_ lyrics: PlaybackLyrics, active: Int?) -> some View {
        ScrollViewReader { scroll in
            Group {
                #if os(tvOS)
                if insideNavigationStack {
                    let firstTimedLine = lyrics.lines.firstIndex { $0.start != nil && !$0.text.isEmpty }
                    List { lyricRows(lyrics, active: active) }
                        .focusSection()
                        .defaultFocus($focusedLyric, firstTimedLine)
                        .task(id: firstTimedLine) {
                            guard lyrics.isSynced, let firstTimedLine else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            focusedLyric = firstTimedLine
                        }
                        .onExitCommand { dismiss() }
                } else {
                    lyricScroll(lyrics, active: active)
                }
                #else
                lyricScroll(lyrics, active: active)
                #endif
            }
            .onChange(of: active, initial: true) {
                if let active { withAnimation { scroll.scrollTo(active, anchor: .center) } }
            }
        }
    }

    private func lyricScroll(_ lyrics: PlaybackLyrics, active: Int?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                lyricRows(lyrics, active: active)
            }
            .padding()
        }
    }

    private func lyricRows(_ lyrics: PlaybackLyrics, active: Int?) -> some View {
        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
            if lyrics.isSynced, let start = line.start, !line.text.isEmpty {
                Button {
                    Task {
                        guard !Task.isCancelled, authorizesPlayback() else { return }
                        await session.seekFromNavigation(to: start)
                    }
                } label: {
                    lyricLine(line, active: index == active)
                }
                .buttonStyle(.plain)
                #if os(tvOS)
                .focused($focusedLyric, equals: index)
                #endif
                .accessibilityAddTraits(index == active ? .isSelected : [])
                .id(index)
            } else {
                lyricLine(line, active: index == active).id(index)
            }
        }
    }

    private func lyricLine(_ line: PlaybackLyrics.Line, active: Bool) -> some View {
        Text(verbatim: line.text.isEmpty ? " " : line.text)
            .font(.title3.weight(active ? .bold : .regular))
            .nativeThemeTextGlow(active: active)
            .multilineTextAlignment(.leading)
            .foregroundStyle(active ? .primary : .secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
