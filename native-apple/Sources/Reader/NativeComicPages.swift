#if os(iOS)
import ImageIO
import SwiftUI

struct NativeComicSpread: View {
    let publication: ReaderPublication
    let sections: [ReaderSection]
    let rightToLeft: Bool
    let onAction: (ComicReadingAction) -> Void

    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0

    private var displayZoom: Double { min(4, max(1, zoom * pinch)) }

    var body: some View {
        GeometryReader { viewport in
            let size = viewport.size
            ScrollView([.horizontal, .vertical]) {
                HStack(spacing: 1) {
                    ForEach(sections) { section in
                        ComicImagePage(publication: publication, section: section, fillsWidth: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: size.width * displayZoom, height: size.height * displayZoom)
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
                    onAction(.horizontal(left: value.translation.width > 0, rightToLeft: rightToLeft))
                }
            )
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { gesture in
                    switch gesture {
                    case .first: zoom = zoom > 1 ? 1 : 2
                    case .second(let tap):
                        onAction(.tap(x: tap.location.x, width: size.width, rightToLeft: rightToLeft, zoom: displayZoom))
                    }
                }
            )
            .background(.black)
        }
    }
}

struct NativeComicContinuous: View {
    let publication: ReaderPublication
    let index: Int
    let onRead: (Int) -> Void
    let onToggleControls: () -> Void

    @State private var visiblePage: Int?
    @State private var scrolling = false

    init(publication: ReaderPublication, index: Int, onRead: @escaping (Int) -> Void, onToggleControls: @escaping () -> Void) {
        self.publication = publication
        self.index = index
        self.onRead = onRead
        self.onToggleControls = onToggleControls
        _visiblePage = State(initialValue: index)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(publication.sections.indices, id: \.self) { position in
                    ComicImagePage(publication: publication, section: publication.sections[position], fillsWidth: true)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: 1_024)
            .frame(maxWidth: .infinity)
        }
        .background(.black)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { onToggleControls() })
        .accessibilityIdentifier("bookReader.comicScroll")
        .scrollPosition(id: $visiblePage, anchor: .top)
        .onScrollPhaseChange { _, phase in
            switch phase {
            case .interacting, .decelerating:
                scrolling = true
            case .idle:
                if scrolling, let visiblePage { onRead(visiblePage) }
                scrolling = false
            default: break
            }
        }
        .onChange(of: visiblePage) { _, page in
            if scrolling, let page { onRead(page) }
        }
        .onChange(of: index) { _, page in
            if visiblePage != page { visiblePage = page }
        }
    }
}

private struct ComicImagePage: View {
    let publication: ReaderPublication
    let section: ReaderSection
    let fillsWidth: Bool

    @State private var image: CGImage?
    @State private var aspect: CGFloat = 0.66
    @State private var error: String?

    var body: some View {
        if fillsWidth {
            page.aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
        } else {
            page
        }
    }

    private var page: some View {
        Group {
            if let image {
                Image(image, scale: 1, label: Text(section.title))
                    .resizable()
                    .scaledToFit()
            } else if let error {
                ContentUnavailableView("Page Unavailable", systemImage: "photo", description: Text(error))
                    .foregroundStyle(.white)
            } else {
                ProgressView("Loading Page").tint(.white).foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await load() }
        .onDisappear { image = nil }
    }

    private func load() async {
        guard image == nil else { return }
        do {
            let decode = Task.detached(priority: .userInitiated) { [publication, section, fillsWidth] in
                try Self.decode(publication.data(for: section.path), maximumSize: fillsWidth ? 2_048 : 4_096)
            }
            let rendered = try await withTaskCancellationHandler {
                try await decode.value
            } onCancel: { decode.cancel() }
            if !Task.isCancelled {
                aspect = CGFloat(rendered.width) / CGFloat(rendered.height)
                image = rendered
            }
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private nonisolated static func decode(_ data: Data, maximumSize: Int) throws -> CGImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            throw ReaderError.invalidPublication
        }
        let size: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, size as CFDictionary) else {
            throw ReaderError.invalidPublication
        }
        return image
    }
}
#endif
