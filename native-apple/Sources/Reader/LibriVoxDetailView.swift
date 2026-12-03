import SwiftUI

struct LibriVoxDetailView: View {
    let client: LibriVoxClient
    let book: LibriVoxBook
    let related: [LibriVoxBook]
    @State private var detail: LibriVoxBook?
    @State private var chapters: [LibriVoxChapter] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0
    @State private var start: Start?
    @AppStorage private var savedPosition: Data

    init(client: LibriVoxClient, book: LibriVoxBook, related: [LibriVoxBook]) {
        self.client = client
        self.book = book
        self.related = related
        _savedPosition = AppStorage(wrappedValue: Data(), "librivox.listening.\(book.id)")
    }

    var body: some View {
        List {
            HStack(alignment: .top, spacing: 16) {
                LibriVoxArtwork(url: current.coverURL).frame(width: 88, height: 88)
                VStack(alignment: .leading, spacing: 6) {
                    Text(current.title).font(.title2.bold())
                    Text(current.authorName).foregroundStyle(.secondary)
                    if let duration = current.duration, duration > 0 { Text(libriVoxTime(duration)).foregroundStyle(.secondary) }
                }
            }
            if !chapters.isEmpty {
                Section {
                    Button(resumeIndex == nil ? "Play Audiobook" : "Resume Audiobook", systemImage: "play.fill") {
                        start = Start(index: resumeIndex ?? 0, elapsed: resumeIndex == nil ? 0 : resume?.elapsed ?? 0)
                    }
                    .accessibilityIdentifier("librivox.play")
                }
            }
            Section("Overview") {
                Text(current.description.isEmpty ? "No description is available for this recording." : current.description)
                    .foregroundStyle(current.description.isEmpty ? .secondary : .primary)
                if let language = current.language { LabeledContent("Language", value: language) }
                if let year = current.copyrightYear, year > 0 { LabeledContent("Copyright Year", value: String(year)) }
                if !current.genres.isEmpty { LabeledContent("Genres", value: current.genres.joined(separator: ", ")) }
                if !readerNames.isEmpty { LabeledContent("Readers", value: readerNames.joined(separator: ", ")) }
            }
            if !current.authors.isEmpty {
                Section("Authors") {
                    ForEach(current.authors) { author in
                        LibriVoxAuthorLink(author: author, related: LibriVoxBook.unique([current] + related))
                    }
                }
            }
            Section("Chapters") {
                if loading && chapters.isEmpty { ProgressView("Loading Chapters") }
                ForEach(chapters) { chapter in
                    Button {
                        if let index = chapters.firstIndex(where: { $0.id == chapter.id }) { start = Start(index: index, elapsed: 0) }
                    } label: {
                        LibriVoxChapterRow(chapter: chapter, systemImage: "play.circle")
                    }
                    .accessibilityIdentifier("librivox.chapter.\(chapter.id)")
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { retry += 1 }
                } else if !loading && chapters.isEmpty {
                    Text("This recording does not have chapters available for streaming.").foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            if current.catalogURL != nil || archiveURL != nil || current.rssURL != nil || current.zipURL != nil {
                Section("Links") {
                    if let url = current.catalogURL { Link("LibriVox Page", destination: url) }
                    if let url = archiveURL { Link("Internet Archive", destination: url) }
                    if let url = current.rssURL { Link("RSS Feed", destination: url) }
                    if let url = current.zipURL { Link("Download ZIP", destination: url) }
                }
            }
            #endif
        }
        .navigationTitle("Audiobook")
        .task(id: retry) { await load() }
        .sheet(item: $start) { selection in
            LibriVoxPlayerView(book: current, chapters: chapters, index: selection.index, elapsed: selection.elapsed) { position in
                savedPosition = position.flatMap { try? JSONEncoder().encode($0) } ?? Data()
            }
        }
    }

    private var current: LibriVoxBook { detail ?? book }
    private var archiveURL: URL? { current.archiveURL ?? book.archiveURL }
    private var resume: LibriVoxListeningPosition? { try? JSONDecoder().decode(LibriVoxListeningPosition.self, from: savedPosition) }
    private var resumeIndex: Int? {
        guard let resume, resume.elapsed.isFinite else { return nil }
        return chapters.firstIndex { $0.id == resume.chapterID }
    }

    private var readerNames: [String] {
        var seen: Set<String> = []
        return (current.readerNames + chapters.flatMap(\.readers)).filter { seen.insert($0).inserted }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { if !Task.isCancelled { loading = false } }
        var detailed = current
        do {
            let fetched = try await client.detail(id: book.id)
            guard !Task.isCancelled else { return }
            detail = fetched
            detailed = fetched
        } catch {
            if Task.isCancelled { return }
        }
        do {
            let fetched = try await client.chapters(for: detailed)
            if !Task.isCancelled { chapters = fetched }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private struct Start: Identifiable {
        let index: Int
        let elapsed: TimeInterval
        let id = UUID()
    }
}

private struct LibriVoxPlayerView: View {
    private var playbackSkips = PlaybackSkipPreferences()
    let book: LibriVoxBook
    let index: Int
    let initialElapsed: TimeInterval
    let recordPosition: (LibriVoxListeningPosition?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var playback: LibriVoxPlayback
    @State private var scrub: TimeInterval?
    @State private var lastSaved: LibriVoxListeningPosition?
    @State private var began = false

    init(book: LibriVoxBook, chapters: [LibriVoxChapter], index: Int, elapsed: TimeInterval,
         recordPosition: @escaping (LibriVoxListeningPosition?) -> Void) {
        self.book = book
        self.index = index
        initialElapsed = elapsed
        self.recordPosition = recordPosition
        _playback = State(initialValue: LibriVoxPlayback(chapters: chapters))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 12) {
                        LibriVoxArtwork(url: book.coverURL).frame(width: 120, height: 120)
                        Text(playback.currentChapter?.title ?? book.title).font(.title2.bold()).multilineTextAlignment(.center)
                            .accessibilityIdentifier("librivox.now-playing-chapter")
                        Text(book.title).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        transport
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical)
                }
                if let failure = playback.failure {
                    Section {
                        Text(failure).foregroundStyle(.secondary)
                        Button("Try Again") { playback.toggle() }
                    }
                }
                Section("Chapters") {
                    ForEach(Array(playback.chapters.enumerated()), id: \.element.id) { index, chapter in
                        Button { playback.play(chapterAt: index) } label: {
                            LibriVoxChapterRow(chapter: chapter, systemImage: index == playback.currentIndex ? "speaker.wave.2" : "play.circle")
                        }
                        .accessibilityIdentifier("librivox.player.chapter.\(chapter.id)")
                    }
                }
            }
            .navigationTitle("Now Playing")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            guard !began else { return }
            began = true
            playback.play(chapterAt: index, from: initialElapsed)
        }
        .onChange(of: playback.elapsed) { _, _ in savePosition() }
        .onChange(of: playback.currentChapter?.id) { _, _ in savePosition(force: true) }
        .onChange(of: playback.isFinished) { _, finished in if finished { recordPosition(nil) } }
        .onDisappear {
            if began {
                savePosition(force: true)
                playback.stop()
            }
        }
    }

    private var transport: some View {
        VStack(spacing: 12) {
            #if os(iOS)
            Slider(value: Binding(get: { min(scrub ?? playback.elapsed, max(1, playback.duration)) }, set: { newValue in
                if scrub != nil { scrub = newValue } else { playback.seek(to: newValue) }
            }), in: 0...max(1, playback.duration)) { editing in
                if editing {
                    scrub = playback.elapsed
                } else if let target = scrub {
                    playback.seek(to: target)
                    scrub = nil
                    savePosition(force: true)
                }
            }
            .disabled(playback.duration <= 0)
            .accessibilityLabel("Chapter Position")
            #else
            ProgressView(value: min(playback.elapsed, max(1, playback.duration)), total: max(1, playback.duration))
                .accessibilityLabel("Chapter Position")
            #endif
            HStack {
                Text(libriVoxClock(scrub ?? playback.elapsed))
                Spacer()
                Text(libriVoxClock(playback.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            HStack(spacing: 18) {
                Button("Previous Chapter", systemImage: "backward.end.fill") { playback.goBack() }
                    .disabled(!playback.canGoBack)
                Button(playbackSkips.backward.title(for: .backward), systemImage: playbackSkips.backward.symbol(for: .backward)) {
                    playback.seek(to: playback.elapsed + playbackSkips.offset(for: .backward))
                }
                Button(playback.isPlaying || playback.isBuffering ? "Pause" : "Play",
                       systemImage: playback.isPlaying || playback.isBuffering ? "pause.fill" : "play.fill") {
                    playback.toggle()
                    savePosition(force: true)
                }
                .accessibilityIdentifier("librivox.play-pause")
                Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                    playback.seek(to: playback.elapsed + playbackSkips.offset(for: .forward))
                }
                Button("Next Chapter", systemImage: "forward.end.fill") { playback.goForward() }.disabled(!playback.canGoForward)
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .buttonStyle(.borderless)
            HStack {
                Menu("Playback Speed", systemImage: "speedometer") {
                    Picker("Playback Speed", selection: Binding(get: { playback.speed }, set: playback.changeSpeed)) {
                        ForEach([Float(0.75), 1, 1.25, 1.5, 1.75, 2], id: \.self) { speed in
                            Text("\(speed, format: .number)×").tag(speed)
                        }
                    }
                }
                if playback.isBuffering { ProgressView("Buffering").font(.caption) }
                if playback.isFinished { Label("Audiobook Finished", systemImage: "checkmark.circle") }
            }
            .font(.subheadline)
        }
    }

    private func savePosition(force: Bool = false) {
        guard let chapter = playback.currentChapter, !playback.isFinished, playback.elapsed.isFinite else { return }
        let position = LibriVoxListeningPosition(chapterID: chapter.id, elapsed: playback.elapsed)
        if force || lastSaved?.chapterID != position.chapterID || abs((lastSaved?.elapsed ?? 0) - position.elapsed) >= 10 {
            lastSaved = position
            recordPosition(position)
        }
    }
}

private struct LibriVoxChapterRow: View {
    let chapter: LibriVoxChapter
    let systemImage: String

    var body: some View {
        HStack {
            Image(systemName: systemImage).accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(chapter.title)
                if !chapter.readers.isEmpty {
                    Text(chapter.readers.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let length = chapter.duration, length > 0 {
                Spacer()
                Text(libriVoxClock(TimeInterval(length))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

private func libriVoxTime(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
}

private func libriVoxClock(_ interval: TimeInterval) -> String {
    let seconds = interval.isFinite ? Int(min(max(0, interval), Double(Int.max).nextDown)) : 0
    return seconds >= 3_600 ? String(format: "%ld:%02ld:%02ld", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        : String(format: "%ld:%02ld", seconds / 60, seconds % 60)
}
