#if os(iOS)
import SwiftUI
import WebKit

struct NativeEPUBPage: View {
    let publication: ReaderPublication
    let section: ReaderSection
    let initialOffset: Double
    let fragment: String?
    let appearance: ReaderAppearance
    let onLink: (String, String?) -> Void
    let onScroll: (Double) -> Void
    let highlightRequest: Int
    let onHighlight: (String?) -> Void

    @State private var page: WebPage?
    @State private var scrollPosition = ScrollPosition()
    @State private var scrollExtent: CGFloat = 0
    @State private var scrollApplied = false
    @State private var loadingFinished = false
    @State private var error: String?

    private static let selectionWorld = WKContentWorld.world(name: "MoonfinBookSelection")

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Chapter Unavailable", systemImage: "book.closed", description: Text(error))
            } else if let page {
                WebView(page)
                    .webViewBackForwardNavigationGestures(.disabled)
                    .webViewLinkPreviews(.disabled)
                    .webViewTextSelection(.enabled)
                    .webViewElementFullscreenBehavior(.disabled)
                    .webViewScrollPosition($scrollPosition)
                    .webViewOnScrollGeometryChange(for: ScrollMetrics.self, of: ScrollMetrics.init) { _, geometry in
                        updateScroll(geometry)
                    }
                    .accessibilityIdentifier("bookReader.chapter")
            } else {
                ProgressView("Loading Chapter")
            }
        }
        .task { await start() }
        .task(id: highlightRequest) {
            guard highlightRequest > 0, let page else { return }
            // Only this app-owned function runs in its isolated content world.
            // Archived markup never supplies script source or bridge arguments.
            let selection = try? await page.callJavaScript("return window.getSelection()?.toString().slice(0, 4096) || '';",
                                                            contentWorld: Self.selectionWorld)
            if !Task.isCancelled { onHighlight(selection as? String) }
        }
    }

    private func start() async {
        do {
            guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "MoonfinBookResourceRules1",
                encodedContentRuleList: #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]"#
            ) else { throw ReaderError.invalidPublication }
            try Task.checkCancellation()
            var configuration = WebPage.Configuration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultNavigationPreferences.allowsContentJavaScript = false
            configuration.deviceSensorAuthorization = .init(decision: .deny)
            configuration.allowsAirPlayForMediaPlayback = false
            configuration.userContentController.add(rules)
            guard let scheme = URLScheme(EPUBResources.scheme),
                  let url = EPUBResources.url(for: section.path, fragment: fragment) else {
                throw ReaderError.invalidPublication
            }
            configuration.urlSchemeHandlers = [scheme: EPUBResources(publication: publication, appearance: appearance)]
            let page = WebPage(
                configuration: configuration,
                navigationDecider: EPUBNavigation(path: section.path, onLink: onLink)
            )
            self.page = page
            for try await event in page.load(url) {
                if event == .finished {
                    loadingFinished = true
                    applySavedOffset()
                }
            }
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func updateScroll(_ geometry: ScrollMetrics) {
        scrollExtent = geometry.extent
        if !scrollApplied {
            applySavedOffset()
            return
        }
        if scrollExtent > 1 {
            let fraction = geometry.offset / scrollExtent
            onScroll(min(1, max(0, fraction)))
        }
    }

    private struct ScrollMetrics: Hashable {
        let offset: CGFloat
        let extent: CGFloat

        init(_ geometry: ScrollGeometry) {
            offset = geometry.contentOffset.y + geometry.contentInsets.top
            extent = max(0, geometry.contentSize.height + geometry.contentInsets.top +
                         geometry.contentInsets.bottom - geometry.containerSize.height)
        }
    }

    private func applySavedOffset() {
        guard loadingFinished, !scrollApplied else { return }
        guard initialOffset <= 0 || scrollExtent > 1 || fragment != nil else { return }
        scrollApplied = true
        if initialOffset > 0, fragment == nil {
            scrollPosition.scrollTo(y: min(initialOffset, 1) * scrollExtent)
        }
    }
}

private struct EPUBNavigation: WebPage.NavigationDeciding {
    let path: String
    let onLink: (String, String?) -> Void

    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        preferences.allowsContentJavaScript = false
        guard !action.shouldPerformDownload, action.target?.isMainFrame != false, let url = action.request.url,
              let destination = EPUBResources.path(for: url) else { return .cancel }
        if destination == path { return .allow }
        if action.navigationType == .linkActivated {
            onLink(destination, url.fragment)
        }
        return .cancel
    }
}

private struct EPUBResources: URLSchemeHandler {
    static let scheme = "moonfin-book"
    private static let host = "publication"
    private static let policy = """
    default-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none';     form-action 'none'; base-uri 'none'; style-src moonfin-book: 'unsafe-inline';     img-src moonfin-book: data:; font-src moonfin-book: data:
    """

    let publication: ReaderPublication
    let appearance: ReaderAppearance

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    guard let url = request.url, let path = Self.path(for: url),
                          let mime = Self.mediaType(path) else { throw ReaderError.missingResource }
                    let original = try publication.data(for: path)
                    let bytes = mime == "application/xhtml+xml" || mime.hasPrefix("text/html")
                        ? appearance.apply(to: original)
                        : original
                    try Task.checkCancellation()
                    guard let response = HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: nil,
                        headerFields: [
                            "Content-Type": mime,
                            "Content-Length": String(bytes.count),
                            "Content-Security-Policy": Self.policy,
                            "X-Content-Type-Options": "nosniff"
                        ]
                    ) else { throw ReaderError.missingResource }
                    continuation.yield(.response(response))
                    continuation.yield(.data(bytes))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func url(for path: String, fragment: String?) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        parts.path = "/" + path
        parts.fragment = fragment
        return parts.url
    }

    static func path(for url: URL) -> String? {
        guard url.scheme == scheme, url.host == host,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil,
              parts.percentEncodedPath.hasPrefix("/") else { return nil }
        let rawPath = String(parts.percentEncodedPath.dropFirst())
        return ReaderPublication.resolve(rawPath, relativeTo: "")
    }

    private static func mediaType(_ path: String) -> String? {
        switch (path as NSString).pathExtension.lowercased() {
        case "xhtml": "application/xhtml+xml"
        case "html", "htm": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "svg": "image/svg+xml"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "avif": "image/avif"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        default: nil
        }
    }
}
#endif
