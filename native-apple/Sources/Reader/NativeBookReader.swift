#if os(iOS)
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct NativeBookReaderButton: View {
    let server: MediaServer
    let item: MediaItem
    @State private var isPresented = false

    var body: some View {
        Button("Read", systemImage: "book") { isPresented = true }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("bookReader.open")
            .fullScreenCover(isPresented: $isPresented) {
                NativeBookReader(server: server, item: item)
            }
    }
}

struct NativeBookReader: View {
    private let title: String
    private let bookmarkKey: ReaderBookmarkKey
    private let source: Source

    @Environment(\.dismiss) private var dismiss
    @State private var document: Document?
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

    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    switch document {
                    case .publication(let publication):
                        PublicationReader(publication: publication, bookmarkKey: bookmarkKey)
                    case .preview(let url, _):
                        VStack(spacing: 16) {
                            Button("Open Preview", systemImage: "doc.text.magnifyingglass") { previewURL = url }
                                .buttonStyle(.borderedProminent)
                        }
                        .quickLookPreview($previewURL)
                        .task { previewURL = url }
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
                let loaded = try await source.load()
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
                    if case .preview(let url, _) = detected {
                        return try copyPreview(url, name: name, mimeType: response.mimeType)
                    }
                    return detected
                }
                throw ReaderError.unsupportedFormat
            }
        }

        private nonisolated func open(
            _ url: URL, name: String, mimeType: String?, hint: ReaderFormat? = nil
        ) async throws -> Document {
            let task = Task.detached(priority: .userInitiated) {
                let detected = hint ?? ReaderFormat.identify(fileName: name, mimeType: mimeType)
                // Some servers use a generic filename and MIME type. ZIP magic
                // still lets the archive identify EPUB and image publications.
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let prefix = try file.read(upToCount: 4) ?? Data()
                if detected != nil || prefix.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= ReaderArchive.Limits().maximumArchiveBytes else { throw ReaderError.archiveTooLarge }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    return Document.publication(try ReaderPublication(data: data, format: detected))
                }

                guard previewExtension(name: name, mimeType: mimeType) != nil else {
                    throw ReaderError.unsupportedFormat
                }
                return Document.preview(url, nil)
            }
            return try await withTaskCancellationHandler {
                let document = try await task.value
                try Task.checkCancellation()
                return document
            } onCancel: { task.cancel() }
        }

        private nonisolated func copyPreview(_ url: URL, name: String, mimeType: String?) throws -> Document {
            guard let ext = previewExtension(name: name, mimeType: mimeType) else {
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
            return .preview(target, lease)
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

    @State private var index: Int
    @State private var scrollFraction: Double
    @State private var fragment: String?
    @State private var showContents = false
    @AppStorage("moonfin.reader.appearance.v1") private var storedAppearance = Data()
    @AppStorage("moonfin.reader.comicDirection") private var direction: ComicDirection = .book
    @State private var showAppearance = false

    private let bookmarks = ReaderBookmarkStore()

    init(publication: ReaderPublication, bookmarkKey: ReaderBookmarkKey) {
        self.publication = publication
        self.bookmarkKey = bookmarkKey
        let saved = ReaderBookmarkStore().load(for: bookmarkKey)
        let section = saved.flatMap { bookmark in
            publication.sections.firstIndex { $0.path == bookmark.section }
        }
        _index = State(initialValue: section ?? 0)
        _scrollFraction = State(initialValue: section == nil ? 0 : saved?.scrollFraction ?? 0)
    }

    private var appearance: ReaderAppearance { ReaderAppearance(data: storedAppearance) }
    private var section: ReaderSection { publication.sections[index] }
    private var isComic: Bool { publication.format == .comic }
    private var rightToLeft: Bool {
        switch direction {
        case .book: publication.rightToLeft
        case .leftToRight: false
        case .rightToLeft: true
        }
    }

    var body: some View {
        Group {
            if isComic {
                NativeComicPage(publication: publication, section: section, left: { turn(rightToLeft ? 1 : -1) },
                                right: { turn(rightToLeft ? -1 : 1) })
            } else {
                NativeEPUBPage(
                    publication: publication, section: section, initialOffset: scrollFraction, fragment: fragment,
                    appearance: appearance, onLink: openLink,
                    onScroll: { fraction in
                        scrollFraction = (fraction * 1000).rounded() / 1000
                    }
                )
                .id(appearance)
            }
        }
        .id(section.id)
        .safeAreaInset(edge: .bottom, spacing: 0) { readingControls }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Contents", systemImage: "list.bullet") { showContents = true }
                    .accessibilityIdentifier("bookReader.contents")
            }
            if !isComic {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reading Appearance", systemImage: "textformat.size") { showAppearance = true }
                        .accessibilityIdentifier("bookReader.appearance")
                }
            }
            if isComic {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Reading Direction", systemImage: "arrow.left.and.right") {
                        Picker("Reading Direction", selection: $direction) {
                            ForEach(ComicDirection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showContents) { contents }
        .sheet(isPresented: $showAppearance) {
            ReaderAppearanceSheet(appearance: appearance) { options in
                storedAppearance = options.data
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

    private var readingControls: some View {
        HStack {
            navigationButton(previous: !rightToLeft, image: "chevron.left")
            Spacer()
            Text(isComic ? "Page \(index + 1) of \(publication.sections.count)" : "\(index + 1) of \(publication.sections.count)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("bookReader.position")
            Spacer()
            navigationButton(previous: rightToLeft, image: "chevron.right")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var contents: some View {
        NavigationStack {
            List(Array(publication.sections.enumerated()), id: \.element.id) { position, section in
                Button {
                    select(position)
                    showContents = false
                } label: {
                    HStack {
                        Text(section.title)
                        Spacer()
                        if position == index {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
                .accessibilityIdentifier("bookReader.section.\(position)")
            }
            .navigationTitle(isComic ? "Pages" : "Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showContents = false }
                }
            }
        }
    }

    private func navigationButton(previous: Bool, image: String) -> some View {
        Button(previous ? "Previous Page" : "Next Page", systemImage: image) { turn(previous ? -1 : 1) }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .disabled(previous ? index == 0 : index == publication.sections.count - 1)
            .accessibilityIdentifier(previous ? "bookReader.previous" : "bookReader.next")
    }

    private func turn(_ amount: Int) { select(index + amount) }

    private func openLink(path: String, anchor: String?) {
        guard let index = publication.sections.firstIndex(where: { $0.path == path }) else { return }
        select(index, anchor: anchor)
    }

    private func select(_ position: Int, anchor: String? = nil) {
        guard publication.sections.indices.contains(position), position != index else { return }
        index = position
        scrollFraction = 0
        fragment = anchor
        saveBookmark()
    }

    private func saveBookmark() {
        bookmarks.save(ReaderBookmark(section: section.path, scrollFraction: scrollFraction), for: bookmarkKey)
    }
}

private enum ComicDirection: String, CaseIterable {
    case book = "Book Default"
    case leftToRight = "Left to Right"
    case rightToLeft = "Right to Left"
}

private struct NativeComicPage: View {
    let publication: ReaderPublication
    let section: ReaderSection
    let left: () -> Void
    let right: () -> Void

    @State private var image: CGImage?
    @State private var error: String?
    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0

    private var displayZoom: Double { min(4, max(1, zoom * pinch)) }

    var body: some View {
        GeometryReader { viewport in
            if let image {
                let size = viewport.size
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width * displayZoom, height: size.height * displayZoom)
                        .accessibilityLabel(section.title)
                }
                .defaultScrollAnchor(.center)
                .scrollDisabled(displayZoom == 1)
                .simultaneousGesture(
                    MagnifyGesture()
                        .updating($pinch) { value, pinch, _ in pinch = value.magnification }
                        .onEnded { value in zoom = min(4, max(1, zoom * value.magnification)) }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 25).onEnded { value in
                        guard displayZoom == 1, abs(value.translation.width) > abs(value.translation.height),
                              abs(value.translation.width) > 45 else { return }
                        if value.translation.width < 0 { right() } else { left() }
                    }
                )
                .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
                .background(.black)
            } else if let error {
                ContentUnavailableView("Page Unavailable", systemImage: "photo", description: Text(error))
            } else {
                ProgressView("Loading Page").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            do {
                let decode = Task.detached(priority: .userInitiated) { [publication, section] in
                    try Self.decode(publication.data(for: section.path))
                }
                let rendered = try await withTaskCancellationHandler {
                    try await decode.value
                } onCancel: { decode.cancel() }
                if !Task.isCancelled { image = rendered }
            } catch where Task.isCancelled {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private nonisolated static func decode(_ data: Data) throws -> CGImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            throw ReaderError.invalidPublication
        }
        let size: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4_096
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, size as CFDictionary) else {
            throw ReaderError.invalidPublication
        }
        return image
    }
}
#endif
