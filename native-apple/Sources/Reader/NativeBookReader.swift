#if os(iOS)
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var readerReadStateContext: BookReadStateContext? = nil
}

struct BookReadStateContext {
    let scope: JellyfinBookReadScope
    let status: BookReadState
    let isCurrent: @MainActor () -> Bool
    let didUpdate: @MainActor (MediaItem) -> Void
}

@MainActor
@Observable
final class BookReadState {
    private var snapshot: (scope: JellyfinBookReadScope, played: Bool)?
    private var revision = UUID()
    private(set) var updating = false
    private(set) var error: String?

    func played(in scope: JellyfinBookReadScope) -> Bool? {
        snapshot?.scope == scope ? snapshot?.played : nil
    }

    func load(_ context: BookReadStateContext) async {
        guard context.isCurrent(), !updating else { return }
        let request = UUID()
        revision = request
        let server = MediaServer(session: context.scope.session)
        guard let item = try? await server.item(context.scope.key.itemID),
              !Task.isCancelled, !updating, revision == request, context.isCurrent(),
              context.scope.matches(item), let played = item.userData?.played else { return }
        snapshot = (context.scope, played)
    }

    func toggle(_ context: BookReadStateContext) async {
        guard !updating, context.isCurrent(), let played = played(in: context.scope) else { return }
        updating = true
        revision = UUID()
        error = nil
        defer { updating = false }
        do {
            let updated = try await BookProgressWriter.shared.setRead(!played, scope: context.scope, isCurrent: context.isCurrent)
            guard !Task.isCancelled, context.isCurrent(), let confirmed = updated.userData?.played else { return }
            snapshot = (context.scope, confirmed)
            context.didUpdate(updated)
        } catch where !Task.isCancelled && context.isCurrent() {
            self.error = error.localizedDescription
        } catch {}
    }
}

struct BookReadStateButton: View {
    let context: BookReadStateContext
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if context.isCurrent(), let played = context.status.played(in: context.scope) {
                Button {
                    Task { await context.status.toggle(context) }
                } label: {
                    let title = played ? LocalizedStringResource("Mark Unread") : LocalizedStringResource("Mark as Read")
                    Label(title, systemImage: played ? "circle" : "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(identifier)
                .disabled(context.status.updating)
                if let error = context.status.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .task(id: context.scope) { await context.status.load(context) }
    }
}

struct NativeBookReaderButton: View {
    let server: MediaServer
    let item: MediaItem
    var readScope: JellyfinBookReadScope? = nil
    var isCurrent: @MainActor () -> Bool = { false }
    var didUpdateReadState: @MainActor (MediaItem) -> Void = { _ in }

    @State private var isPresented = false
    @State private var readStatus = BookReadState()

    private var readContext: BookReadStateContext? {
        readScope.map { .init(scope: $0, status: readStatus, isCurrent: isCurrent, didUpdate: didUpdateReadState) }
    }

    var body: some View {
        Button("Read", systemImage: "book") { isPresented = true }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("bookReader.open")
            .fullScreenCover(isPresented: $isPresented, onDismiss: refreshReadState) {
                NativeBookReader(server: server, item: item)
                    .environment(\.readerReadStateContext, readContext)
            }
        if let readContext {
            BookReadStateButton(context: readContext, identifier: "detail.book-read-state")
        }
    }

    private func refreshReadState() {
        guard let readContext else { return }
        Task { await readStatus.load(readContext) }
    }
}

struct NativeBookReader: View {
    private let title: String
    private let bookmarkKey: ReaderBookmarkKey
    private let source: Source

    @Environment(\.dismiss) private var dismiss
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var document: Document?
    @State private var initialServerProgress: OfflineResumeBookmark?
    @State private var error: String?
    @State private var previewURL: URL?
    @State private var retry = 0

    fileprivate init(server: MediaServer, item: MediaItem) {
        title = item.name
        bookmarkKey = ReaderBookmarkKey(accountID: server.session.accountID, itemID: item.id)
        source = .server(server, item)
    }

    init(title: String, accountID: String, itemID: String, fileURL: URL) {
        self.title = title
        bookmarkKey = ReaderBookmarkKey(accountID: accountID, itemID: itemID)
        source = .file(fileURL)
    }

    private var progressAPI: BookProgressAPI? {
        guard case .server(let server, let item) = source, server.session.kind != .plex else { return nil }
        return BookProgressAPI(server: server, itemID: item.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    switch document {
                    case .publication(let publication):
                        PublicationReader(publication: publication, bookmarkKey: bookmarkKey, api: progressAPI,
                                          initialServerProgress: initialServerProgress)
                    case .pdf(let url, _):
                        NativePDFReader(fileURL: url, bookmarkKey: bookmarkKey, api: progressAPI, remote: initialServerProgress)
                    case .preview(let url, _):
                        if kidsModePolicy.allows(.systemPreview) {
                            VStack(spacing: 16) {
                                Button("Open Preview", systemImage: "doc.text.magnifyingglass") { previewURL = url }
                                    .buttonStyle(.borderedProminent)
                            }
                            .quickLookPreview($previewURL)
                            .task { previewURL = url }
                        } else {
                            ContentUnavailableView("Preview Unavailable in Kids Mode", systemImage: "lock")
                        }
                    }
                } else if let error {
                    ContentUnavailableView {
                        Label("Couldn’t Open Book", systemImage: "book.closed")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                } else {
                    ProgressView("Opening Book")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("bookReader.done")
                }
            }
        }
        .task(id: retry) {
            error = nil
            do {
                async let remote = progressAPI?.remote()
                let loaded = try await source.load()
                initialServerProgress = try? await remote
                try Task.checkCancellation()
                document = loaded
            } catch where Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private extension NativeBookReader {
    enum Document: Sendable {
        case publication(ReaderPublication)
        case pdf(URL, TemporaryPreview?)
        case preview(URL, TemporaryPreview?)
    }

    final class TemporaryPreview: Sendable {
        let folder: URL

        init(folder: URL) { self.folder = folder }

        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    enum Source: Sendable {
        case server(MediaServer, MediaItem)
        case file(URL)

        nonisolated func load() async throws -> Document {
            switch self {
            case .file(let url):
                return try await open(url, name: url.lastPathComponent, mimeType: nil)
            case .server(let server, let item):
                let version = item.preferredMediaSourceID ?? item.mediaSources?.first?.id
                let query = version.map { [URLQueryItem(name: "MediaSourceId", value: $0)] } ?? []
                for endpoint in ["Download", "File"] {
                    var request = try server.request(path: ["Items", item.id, endpoint], query: query)
                    request.setValue("*/*", forHTTPHeaderField: "Accept")
                    let (temporary, response) = try await MediaServer.download(request)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    try Task.checkCancellation()
                    guard let response = response as? HTTPURLResponse else { throw MediaServerError.invalidResponse }
                    if endpoint == "Download", [404, 405].contains(response.statusCode) { continue }
                    guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
                    let name = response.suggestedFilename ?? item.name
                    let hint = ReaderFormat.identify(fileName: name, mimeType: response.mimeType) ??
                        ReaderFormat.identify(fileName: item.name, mimeType: nil) ??
                        ReaderFormat.identify(fileName: "book." + (item.mediaSources?.first?.container ?? ""), mimeType: nil)
                    let detected = try await open(temporary, name: name, mimeType: response.mimeType, hint: hint)
                    switch detected {
                    case .pdf(let url, _): return try copyPreview(url, name: name, mimeType: response.mimeType, asPDF: true)
                    case .preview(let url, _): return try copyPreview(url, name: name, mimeType: response.mimeType)
                    case .publication: return detected
                    }
                }
                throw ReaderError.unsupportedFormat
            }
        }

        private nonisolated func open(
            _ url: URL, name: String, mimeType: String?, hint: ReaderFormat? = nil
        ) async throws -> Document {
            let task = Task.detached(priority: .userInitiated) {
                let detected = hint ?? ReaderFormat.identify(fileName: name, mimeType: mimeType)
                // Some servers use a generic filename and MIME type. The header
                // can still identify an EPUB, comic archive, or PDF.
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let prefix = try file.read(upToCount: 512) ?? Data()
                if PDFPageState.hasPDFHeader(prefix) { return Document.pdf(url, nil) }
                if detected != nil || prefix.starts(with: [0x50, 0x4b, 0x03, 0x04]) || ReaderArchive.hasTarHeader(prefix) ||
                    ReaderCompressedComicArchive.recognizes(prefix) {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= ReaderArchive.Limits().maximumArchiveBytes else { throw ReaderError.archiveTooLarge }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    return Document.publication(try ReaderPublication(data: data, format: detected))
                }

                guard let ext = previewExtension(name: name, mimeType: mimeType) else { throw ReaderError.unsupportedFormat }
                return ext == "pdf" ? Document.pdf(url, nil) : Document.preview(url, nil)
            }
            return try await withTaskCancellationHandler {
                let document = try await task.value
                try Task.checkCancellation()
                return document
            } onCancel: { task.cancel() }
        }

        private nonisolated func copyPreview(_ url: URL, name: String, mimeType: String?, asPDF: Bool = false) throws -> Document {
            guard let ext = asPDF ? "pdf" : previewExtension(name: name, mimeType: mimeType) else {
                throw ReaderError.unsupportedFormat
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let lease = TemporaryPreview(folder: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let displayName = name.replacingOccurrences(of: "/", with: "–").replacingOccurrences(of: "\\", with: "–")
            let filename = String((displayName as NSString).deletingPathExtension.prefix(80))
            let target = folder.appendingPathComponent(filename.isEmpty || filename.hasPrefix(".") ? "Book" : filename)
                .appendingPathExtension(ext)
            try FileManager.default.moveItem(at: url, to: target)
            return asPDF ? .pdf(target, lease) : .preview(target, lease)
        }

        private nonisolated func previewExtension(name: String, mimeType: String?) -> String? {
            let ext = (name as NSString).pathExtension
            let types = [UTType(filenameExtension: ext), mimeType.flatMap { UTType(mimeType: $0) }]
            return types.compactMap { $0 }.first {
                $0.conforms(to: .pdf) || $0.conforms(to: .image) || $0.conforms(to: .plainText)
            }?.preferredFilenameExtension
        }
    }
}

private struct PublicationReader: View {
    let publication: ReaderPublication
    let bookmarkKey: ReaderBookmarkKey
    let api: BookProgressAPI?
    let initialServerProgress: OfflineResumeBookmark?

    @State private var index: Int
    @State private var changedPosition = false
    @State private var scrollFraction: Double
    @State private var fragment: String?
    @State private var savedPlaces: [ReaderSavedPlace]
    @State private var highlights: [ReaderHighlight]
    @State private var highlightRequest = 0
    @State private var needsTextSelection = false
    @State private var requestedOffset = 0
    @State private var showContents = false
    @State private var showComicOptions = false
    @AppStorage("moonfin.reader.appearance.v1") private var storedAppearance = Data()
    @AppStorage("moonfin.reader.comicDirection") private var direction: ComicDirection = .book
    @AppStorage("moonfin.reader.comicLayout") private var comicLayout: ComicReadingLayout = .single
    @AppStorage("moonfin.reader.comicAutoHide") private var autoHideComicControls = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @FocusState private var comicFocused: Bool
    @State private var comicControls = ComicControlsVisibility()
    @State private var controlsHovered = false
    @State private var canFitSpread = false
    @State private var showAppearance = false

    private let bookmarks = ReaderBookmarkStore()
    private let savedPlaceStore = ReaderSavedPlaceStore()
    private let highlightStore = ReaderHighlightStore()

    init(publication: ReaderPublication, bookmarkKey: ReaderBookmarkKey, api: BookProgressAPI?,
         initialServerProgress: OfflineResumeBookmark?) {
        self.publication = publication
        self.bookmarkKey = bookmarkKey
        self.api = api
        self.initialServerProgress = initialServerProgress
        let saved = ReaderBookmarkStore().load(for: bookmarkKey)
        _savedPlaces = State(initialValue: ReaderSavedPlaceStore().load(for: bookmarkKey))
        _highlights = State(initialValue: ReaderHighlightStore().load(for: bookmarkKey))
        if let imported = Self.importedLocation(publication: publication, api: api,
                remote: initialServerProgress, replacing: saved)?.location {
            _index = State(initialValue: imported.index)
            _scrollFraction = State(initialValue: imported.offset)
        } else {
            let section = saved.flatMap { bookmark in
                publication.sections.firstIndex { $0.path == bookmark.section }
            }
            _index = State(initialValue: section ?? 0)
            _scrollFraction = State(initialValue: section == nil ? 0 : saved?.scrollFraction ?? 0)
        }
    }

    private var progressScale: BookProgressScale {
        BookProgressScale(format: publication.format, sectionCount: publication.sections.count)
    }

    private static func importedLocation(publication: ReaderPublication, api: BookProgressAPI?,
                                         remote: OfflineResumeBookmark?, replacing saved: ReaderBookmark?)
        -> (location: BookProgressLocation, progress: OfflineResumeBookmark)? {
        let scale = BookProgressScale(format: publication.format, sectionCount: publication.sections.count)
        guard api?.supports(publication.format) == true,
              let imported = BookProgressPolicy.imported(remote, replacing: saved),
              let location = scale.location(for: imported.ticks) else { return nil }
        return (location, imported)
    }

    private var appearance: ReaderAppearance { ReaderAppearance(data: storedAppearance) }
    private var section: ReaderSection { publication.sections[index] }
    private var isComic: Bool { publication.format == .comic }
    private var comicSequence: ComicPageSequence {
        ComicPageSequence(pageCount: publication.sections.count, usesSpreads: comicLayout == .twoPage && canFitSpread)
    }
    private var comicPages: [Int] { comicSequence.visiblePages(at: index, rightToLeft: rightToLeft) }
    private var showsControls: Bool { !isComic || comicControls.isVisible }
    private var holdsComicControlsOpen: Bool { showContents || showComicOptions || controlsHovered || voiceOverEnabled }
    private var comicControlsDeadline: ContinuousClock.Instant? {
        guard isComic else { return nil }
        return comicControls.deadline(autoHide: autoHideComicControls, heldOpen: holdsComicControlsOpen)
    }
    private var positionLabel: String {
        let total = publication.sections.count
        guard isComic else { return "\(index + 1) of \(total)" }
        if let first = comicPages.min(), let last = comicPages.max(), first != last {
            return "Pages \(first + 1)–\(last + 1) of \(total)"
        }
        return "Page \(index + 1) of \(total)"
    }
    private var rightToLeft: Bool {
        guard isComic else { return publication.rightToLeft }
        return switch direction {
        case .book: publication.rightToLeft
        case .leftToRight: false
        case .rightToLeft: true
        }
    }

    var body: some View {
        Group {
            if isComic {
                ZStack { comicContent }
                    .focusable(interactions: .edit)
                    .focused($comicFocused)
                    .focusEffectDisabled()
                    .task {
                        await Task.yield()
                        comicFocused = true
                    }
                    .onKeyPress(phases: [.down, .repeat]) { key in
                        guard let action = ComicReadingAction.key(key.key, rightToLeft: rightToLeft,
                                                                 controlsVisible: comicControls.isVisible) else { return .ignored }
                        performComicAction(action)
                        return .handled
                    }
                    .onContinuousHover { phase in
                        if case .active = phase, autoHideComicControls { comicControls.reveal() }
                    }
                    .accessibilityAction(named: Text(showsControls ? "Hide Reader Controls" : "Show Reader Controls")) {
                        performComicAction(.toggleControls)
                    }
            } else {
                NativeEPUBPage(
                    publication: publication, section: section, initialOffset: scrollFraction, fragment: fragment,
                    appearance: appearance, onLink: openLink,
                    onScroll: { fraction in
                        let rounded = (fraction * 1000).rounded() / 1000
                        guard abs(rounded - scrollFraction) > 0.001 else { return }
                        scrollFraction = rounded
                        changedPosition = true
                    },
                    highlightRequest: highlightRequest, onHighlight: { saveHighlight($0, chapter: section.path) }
                )
                .id(appearance)
                .id(section.id)
                .id(requestedOffset)
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            ComicReadingLayout.twoPage.usesSpreads(width: geometry.size.width, height: geometry.size.height)
        } action: { canFitSpread = $0 }
        .defaultFocus($comicFocused, true)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsControls { readingControls }
        }
        .toolbarVisibility(showsControls ? .automatic : .hidden, for: .navigationBar)
        .statusBarHidden(!showsControls)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Contents", systemImage: "list.bullet") { showContents = true }
                    .accessibilityIdentifier("bookReader.contents")
            }
            ToolbarItem(placement: .topBarTrailing) {
                ReaderBookmarkButton(isSaved: savedPlaces.contains { $0.section == section.path }, toggle: toggleBookmark)
            }
            if !isComic {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Highlight Selection", systemImage: "highlighter") { highlightRequest += 1 }
                        .accessibilityIdentifier("bookReader.highlight")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reading Appearance", systemImage: "textformat.size") { showAppearance = true }
                        .accessibilityIdentifier("bookReader.appearance")
                }
            }
            if isComic {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Comic Layout", systemImage: "rectangle.split.2x1") { showComicOptions = true }
                        .accessibilityIdentifier("bookReader.comicLayout")
                }
            }
        }
        .sheet(isPresented: $showContents) { contents }
        .sheet(isPresented: $showComicOptions) { comicOptions }
        .alert("Select Text to Highlight", isPresented: $needsTextSelection) { Button("OK", role: .cancel) {} }
        .sheet(isPresented: $showAppearance) {
            ReaderAppearanceSheet(appearance: appearance) { options in
                storedAppearance = options.data
            }
        }
        .onAppear {
            if isComic {
                comicControls.registerActivity()
            }
            if let imported = Self.importedLocation(publication: publication, api: api, remote: initialServerProgress,
                                                        replacing: bookmarks.load(for: bookmarkKey)) {
                bookmarks.save(ReaderBookmark(section: publication.sections[imported.location.index].path,
                    scrollFraction: imported.location.offset, savedAt: imported.progress.updatedAt,
                    reportedTicks: imported.progress.ticks), for: bookmarkKey)
            }
        }
        .onChange(of: showContents) { _, presented in
            if isComic, !presented {
                comicControls.registerActivity()
                comicFocused = true
            }
        }
        .onChange(of: showComicOptions) { _, presented in
            if !presented {
                comicControls.registerActivity()
                comicFocused = true
            }
        }
        .onChange(of: autoHideComicControls) { comicControls.registerActivity() }
        .onChange(of: comicLayout) { comicControls.registerActivity() }
        .onChange(of: direction) { comicControls.registerActivity() }
        .onChange(of: index) {
            if isComic, !showContents, !showComicOptions { comicFocused = true }
        }
        .onChange(of: voiceOverEnabled) { _, enabled in
            if isComic, enabled { comicControls.reveal() }
        }
        .task(id: comicControlsDeadline) {
            if let deadline = comicControlsDeadline {
                do {
                    try await ContinuousClock().sleep(until: deadline)
                    try Task.checkCancellation()
                    if comicControls.hideIfIdle(autoHide: autoHideComicControls, heldOpen: holdsComicControlsOpen) {
                        await Task.yield()
                        comicFocused = true
                    }
                } catch {}
            }
        }
        .task(id: scrollFraction) {
            do {
                try await Task.sleep(for: .milliseconds(350))
                saveBookmark()
            } catch {}
        }
        .onDisappear { saveBookmark() }
    }

    @ViewBuilder private var comicContent: some View {
        if comicLayout == .continuous {
            NativeComicContinuous(publication: publication, index: index, onRead: { select($0) },
                                  onToggleControls: { performComicAction(.toggleControls) })
        } else {
            NativeComicSpread(publication: publication, sections: comicPages.map { publication.sections[$0] },
                              rightToLeft: rightToLeft, onAction: performComicAction)
                .id(comicPages)
        }
    }

    private func performComicAction(_ action: ComicReadingAction) {
        switch action {
        case .previousPage: turn(-1)
        case .nextPage: turn(1)
        case .toggleControls:
            controlsHovered = false
            comicControls.toggle()
            comicFocused = true
        }
    }

    private var comicOptions: some View {
        NavigationStack {
            Form {
                Picker("Page Layout", selection: $comicLayout) {
                    ForEach(ComicReadingLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Reading Direction", selection: $direction) {
                    ForEach(ComicDirection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Hide Controls Automatically", isOn: $autoHideComicControls)
            }
            .navigationTitle("Comic Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showComicOptions = false }
                        .accessibilityIdentifier("bookReader.comicOptions.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var readingControls: some View {
        HStack {
            navigationButton(previous: !rightToLeft, image: "chevron.left")
            Spacer()
            Text(positionLabel)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("bookReader.position")
            Spacer()
            navigationButton(previous: rightToLeft, image: "chevron.right")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(.bar)
        .onHover { hovering in
            guard isComic else { return }
            controlsHovered = hovering
            comicControls.registerActivity()
        }
    }

    private var contents: some View {
        ReaderContentsSheet(title: "Contents", locationLabel: isComic ? "Pages" : "Chapters", savedPlaces: savedPlaces,
                            jumpTo: jumpToBookmark, remove: removeBookmark, highlights: isComic ? nil : highlights,
                            jumpToHighlight: jumpToHighlight, removeHighlight: removeHighlight) {
            ForEach(Array(publication.sections.enumerated()), id: \.element.id) { position, chapter in
                Button {
                    select(position)
                    showContents = false
                } label: {
                    HStack {
                        Text(chapter.title)
                        Spacer()
                        if position == index { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
                .accessibilityIdentifier("bookReader.section.\(position)")
            }
        }
    }

    private func toggleBookmark() {
        if isComic { comicControls.registerActivity() }
        if let saved = savedPlaces.first(where: { $0.section == section.path }) {
            removeBookmark(saved)
        } else {
            let place = ReaderSavedPlace(section: section.path, title: section.title,
                                         index: index, offset: scrollFraction)
            savedPlaceStore.add(place, for: bookmarkKey)
            savedPlaces = savedPlaceStore.load(for: bookmarkKey)
        }
    }

    private func removeBookmark(_ place: ReaderSavedPlace) {
        savedPlaceStore.remove(section: place.section, for: bookmarkKey)
        savedPlaces = savedPlaceStore.load(for: bookmarkKey)
    }

    private func jumpToBookmark(_ place: ReaderSavedPlace) {
        if let position = publication.sections.firstIndex(where: { $0.path == place.section }) {
            select(position, offset: place.offset)
        }
        showContents = false
    }

    private func saveHighlight(_ selection: String?, chapter: String) {
        guard let selection, ReaderHighlight.snippet(from: selection) != nil else {
            needsTextSelection = true
            return
        }
        highlightStore.add(selection: selection, chapter: chapter, for: bookmarkKey)
        highlights = highlightStore.load(for: bookmarkKey)
    }

    private func jumpToHighlight(_ highlight: ReaderHighlight) {
        if let chapter = publication.sections.firstIndex(where: { $0.path == highlight.chapter }) { select(chapter, offset: 0) }
        showContents = false
    }

    private func removeHighlight(_ highlight: ReaderHighlight) {
        highlightStore.remove(id: highlight.id, for: bookmarkKey)
        highlights = highlightStore.load(for: bookmarkKey)
    }

    private func navigationButton(previous: Bool, image: String) -> some View {
        Button(previous ? "Previous Page" : "Next Page", systemImage: image) { turn(previous ? -1 : 1) }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .disabled(page(moving: previous ? -1 : 1) == nil)
            .accessibilityIdentifier(previous ? "bookReader.previous" : "bookReader.next")
    }

    private func page(moving direction: Int) -> Int? {
        if isComic { return comicSequence.page(after: index, moving: direction) }
        let destination = index + direction
        return publication.sections.indices.contains(destination) ? destination : nil
    }

    private func turn(_ direction: Int) {
        if isComic { comicControls.registerActivity() }
        if let destination = page(moving: direction) { select(destination) }
    }

    private func openLink(path: String, anchor: String?) {
        guard let index = publication.sections.firstIndex(where: { $0.path == path }) else { return }
        select(index, anchor: anchor)
    }

    private func select(_ position: Int, anchor: String? = nil, offset: Double? = nil) {
        guard publication.sections.indices.contains(position) else { return }
        if position == index {
            guard let offset, offset != scrollFraction else { return }
            requestedOffset += 1
        }
        index = position
        changedPosition = true
        scrollFraction = offset ?? 0
        fragment = anchor
        saveBookmark()
    }

    private func saveBookmark() {
        guard changedPosition else { return }
        let previous = bookmarks.load(for: bookmarkKey)
        guard previous?.section != section.path || previous?.scrollFraction != scrollFraction else { return }
        let bookmark = ReaderBookmark(section: section.path, scrollFraction: scrollFraction, savedAt: Date(),
                                      reportedTicks: previous?.reportedTicks)
        bookmarks.save(bookmark, for: bookmarkKey)
        guard let api, api.supports(publication.format) else { return }
        let ticks = progressScale.ticks(for: BookProgressLocation(index: index, offset: scrollFraction))
        let finished = isComic
            ? Double((comicPages.max() ?? index) + 1) / Double(publication.sections.count) >= 0.98
            : index == publication.sections.count - 1 && scrollFraction >= 0.99
        BookProgressWriter.shared.submit(api: api, key: bookmarkKey, bookmark: bookmark, ticks: ticks, finished: finished)
    }
}

private enum ComicDirection: String, CaseIterable {
    case book = "Book Default"
    case leftToRight = "Left to Right"
    case rightToLeft = "Right to Left"
}

#elseif os(tvOS)
import SwiftUI

struct TVBookReadingAvailabilityButton: View {
    let resumesReading: Bool
    @State private var showsNotice = false
    @FocusState private var readFocused: Bool

    var body: some View {
        Button {
            showsNotice = true
        } label: {
            Label {
                if resumesReading {
                    Text("Resume Reading")
                } else {
                    Text("Read")
                }
            } icon: {
                Image(systemName: "book")
            }
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("bookReader.open")
        .focused($readFocused)
        .defaultFocus($readFocused, true)
        .alert("Books can't be read on Apple TV", isPresented: $showsNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Open it in Moonfin on a phone, tablet or computer to read it. Audiobooks still play here.")
        }
        .onChange(of: showsNotice) { wasPresented, isPresented in
            guard wasPresented, !isPresented else { return }
            Task { @MainActor in
                await Task.yield()
                readFocused = true
            }
        }
    }
}
#endif
