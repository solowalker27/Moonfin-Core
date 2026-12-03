#if os(iOS)
import PDFKit
import QuickLook
import SwiftUI

struct NativePDFReader: View {
    let fileURL: URL
    let bookmarkKey: ReaderBookmarkKey
    let api: BookProgressAPI?
    let remote: OfflineResumeBookmark?

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var loaded = false
    @State private var previewURL: URL?
    @State private var document: PDFDocument?
    @State private var password = ""
    @State private var requiresPassword = false
    @State private var passwordRejected = false

    var body: some View {
        Group {
            if let document, requiresPassword {
                VStack(spacing: 16) {
                    Label("Password-Protected PDF", systemImage: "lock.doc")
                        .font(.headline)
                    SecureField("PDF Password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.go)
                        .onSubmit { unlock(document) }
                    if passwordRejected { Text("Incorrect password.").foregroundStyle(.secondary) }
                    Button("Unlock") { unlock(document) }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: 330)
                .padding()
            } else if let document, document.pageCount > 0 {
                PDFPageReader(document: document, key: bookmarkKey, api: api, remote: remote)
            } else if loaded {
                ContentUnavailableView("PDF Unavailable", systemImage: "doc.text.magnifyingglass")
                    .safeAreaInset(edge: .bottom) {
                        if kidsModePolicy.allows(.systemPreview) {
                            Button("Open Preview") { previewURL = fileURL }.buttonStyle(.bordered)
                        }
                    }
            } else {
                ProgressView("Opening PDF")
            }
        }
        .quickLookPreview($previewURL)
        .task(id: fileURL) {
            let opened = PDFDocument(url: fileURL)
            requiresPassword = opened?.isLocked == true
            document = opened
            loaded = true
        }
    }

    private func unlock(_ document: PDFDocument) {
        passwordRejected = !document.unlock(withPassword: password)
        if !passwordRejected {
            requiresPassword = false
            password = ""
        }
    }
}

private struct PDFPageReader: View {
    let document: PDFDocument
    let key: ReaderBookmarkKey
    let api: BookProgressAPI?
    let imported: OfflineResumeBookmark?
    let outline: [PDFOutlineEntry]

    @Environment(\.openURL) private var openURL
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var pages: PDFPageState
    @State private var savedPlaces: [ReaderSavedPlace]
    @State private var showsContents = false
    @State private var searchRequest = 0

    private let bookmarks = ReaderBookmarkStore()
    private let savedPlaceStore = ReaderSavedPlaceStore()

    init(document: PDFDocument, key: ReaderBookmarkKey, api: BookProgressAPI?, remote: OfflineResumeBookmark?) {
        self.document = document
        self.key = key
        self.api = api
        outline = PDFOutlineEntry.entries(in: document)
        let bookmark = ReaderBookmarkStore().load(for: key)
        var pageState = PDFPageState(pageCount: document.pageCount, bookmark: bookmark)
        if api?.supportsPagedBooks == true, let remote = BookProgressPolicy.imported(remote, replacing: bookmark),
           let location = BookProgressScale(pages: document.pageCount).location(for: remote.ticks) {
            pageState.select(location.index)
            imported = remote
        } else {
            imported = nil
        }
        _pages = State(initialValue: pageState)
        _savedPlaces = State(initialValue: ReaderSavedPlaceStore().load(for: key))
    }

    var body: some View {
        PDFCanvas(document: document, page: pages.index, searchRequest: searchRequest, onPageChange: turn,
                  onLink: { url in
                      if kidsModePolicy.allows(.externalLinks) { openURL(url) }
                  })
            .accessibilityIdentifier("bookReader.pdf")
            .safeAreaInset(edge: .bottom, spacing: 0) { navigation }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Contents", systemImage: "list.bullet") { showsContents = true }
                        .accessibilityIdentifier("bookReader.contents")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ReaderBookmarkButton(isSaved: savedPlaces.contains { $0.section == pages.bookmark.section }, toggle: toggleBookmark)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Search PDF", systemImage: "magnifyingglass") { searchRequest += 1 }
                        .accessibilityIdentifier("bookReader.pdf.search")
                }
            }
            .sheet(isPresented: $showsContents) { contents }
            .onAppear {
                if let imported, BookProgressPolicy.imported(imported, replacing: bookmarks.load(for: key)) != nil {
                    var bookmark = pages.bookmark
                    bookmark.savedAt = imported.updatedAt
                    bookmark.reportedTicks = imported.ticks
                    bookmarks.save(bookmark, for: key)
                }
            }
    }

    private var navigation: some View {
        HStack {
            Button("Previous Page", systemImage: "chevron.left") { turn(pages.index - 1) }
                .disabled(pages.index == 0)
                .accessibilityIdentifier("bookReader.previous")
            Spacer()
            Button { showsContents = true } label: {
                Text("Page \(pages.index + 1) of \(pages.pageCount)")
                    .font(.footnote.monospacedDigit())
            }
            .accessibilityIdentifier("bookReader.position")
            Spacer()
            Button("Next Page", systemImage: "chevron.right") { turn(pages.index + 1) }
                .disabled(pages.index == pages.pageCount - 1)
                .accessibilityIdentifier("bookReader.next")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var contents: some View {
        ReaderContentsSheet(title: "Contents", locationLabel: "Pages", savedPlaces: savedPlaces,
                            jumpTo: { jump(to: $0.index) }, remove: removeBookmark) {
            if !outline.isEmpty {
                Section("Outline") {
                    ForEach(Array(outline.enumerated()), id: \.offset) { index, entry in
                        Button { jump(to: entry.page) } label: {
                            LabeledContent(entry.title, value: "\(entry.page + 1)")
                                .padding(.leading, CGFloat(min(entry.depth, 6)) * 12)
                        }
                        .accessibilityIdentifier("bookReader.pdf.outline.\(index)")
                    }
                }
            }
            Section("Pages") {
                ForEach(0..<pages.pageCount, id: \.self) { index in
                    Button { jump(to: index) } label: {
                        HStack {
                            Text("Page \(index + 1)")
                            Spacer()
                            if index == pages.index { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .accessibilityIdentifier("bookReader.section.\(index)")
                }
            }
        }
    }

    private func toggleBookmark() {
        let section = pages.bookmark.section
        if let saved = savedPlaces.first(where: { $0.section == section }) {
            removeBookmark(saved)
        } else {
            let place = ReaderSavedPlace(section: section, title: "Page \(pages.index + 1)", index: pages.index, offset: 0)
            savedPlaceStore.add(place, for: key)
            savedPlaces = savedPlaceStore.load(for: key)
        }
    }

    private func removeBookmark(_ place: ReaderSavedPlace) {
        savedPlaceStore.remove(section: place.section, for: key)
        savedPlaces = savedPlaceStore.load(for: key)
    }

    private func jump(to page: Int) {
        turn(page)
        showsContents = false
    }

    private func turn(_ page: Int) {
        guard pages.select(page) else { return }
        var bookmark = pages.bookmark
        bookmark.savedAt = Date()
        bookmark.reportedTicks = bookmarks.load(for: key)?.reportedTicks
        bookmarks.save(bookmark, for: key)
        guard let api, api.supportsPagedBooks else { return }
        let ticks = BookProgressScale(pages: pages.pageCount).ticks(for: BookProgressLocation(index: pages.index, offset: 0))
        let finished = Double(pages.index + 1) / Double(pages.pageCount) >= 0.98
        BookProgressWriter.shared.submit(api: api, key: key, bookmark: bookmark, ticks: ticks, finished: finished)
    }
}

private struct PDFCanvas: UIViewRepresentable {
    let document: PDFDocument
    let page: Int
    let searchRequest: Int
    let onPageChange: (Int) -> Void
    let onLink: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displayBox = .cropBox
        view.backgroundColor = .systemBackground
        view.isFindInteractionEnabled = true
        view.document = document
        view.delegate = context.coordinator
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPageChange = onPageChange
        coordinator.onLink = onLink
        if coordinator.currentPage != page, let destination = document.page(at: page) {
            coordinator.currentPage = page
            Task { @MainActor in
                guard coordinator.currentPage == page, view.currentPage != destination else { return }
                view.go(to: destination)
            }
        }
        if coordinator.searchRequest != searchRequest {
            coordinator.searchRequest = searchRequest
            Task { @MainActor in view.findInteraction.presentFindNavigator(showingReplace: false) }
        }
    }

    static func dismantleUIView(_ uiView: PDFView, coordinator: Coordinator) {
        uiView.delegate = nil
        NotificationCenter.default.removeObserver(coordinator, name: .PDFViewPageChanged, object: uiView)
    }

    @MainActor final class Coordinator: NSObject, PDFViewDelegate {
        var currentPage: Int?
        var searchRequest = 0
        var onPageChange: ((Int) -> Void)?
        var onLink: ((URL) -> Void)?

        @objc func pageChanged(_ note: Notification) {
            guard let view = note.object as? PDFView, let document = view.document,
                  let page = view.currentPage else { return }
            let index = document.index(for: page)
            guard document.pageCount > index, index >= 0, index != currentPage else { return }
            currentPage = index
            Task { @MainActor in
                if currentPage == index { onPageChange?(index) }
            }
        }

        nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme), url.host != nil else { return }
            Task { @MainActor in onLink?(url) }
        }

        nonisolated func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoTo action: PDFActionRemoteGoTo) {}
    }
}
#endif
