import SwiftUI

struct TitleChapterLinks: View {
    let chapters: [TitleChapter]
    let itemID: String
    let server: MediaServer
    var showsHeading = false
    var usesGrid = false
    var restoresPlaybackFocus = false
    let play: (TitleChapter) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType
    #if os(tvOS)
    @Environment(\.tvPlaybackIsPresented) private var playbackIsPresented
    @FocusState private var focusedChapter: TitleChapter.ID?
    @State private var playedChapter: TitleChapter?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeading {
                Text("Chapters")
                    .font(.headline)
                    .padding(.horizontal, CatalogLayout.inset)
                    .accessibilityAddTraits(.isHeader)
            }
            if dynamicType.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(chapters, content: link)
                }
                .padding(.horizontal, CatalogLayout.inset)
            } else if usesGrid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 14)], spacing: 14) {
                    ForEach(chapters, content: link)
                }
                .padding(.horizontal, CatalogLayout.inset)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(chapters) { chapter in
                            link(chapter).frame(width: width)
                        }
                    }
                }
                .contentMargins(.horizontal, CatalogLayout.inset, for: .scrollContent)
            }
        }
        #if os(tvOS)
        .focusSection()
        .task(id: playbackIsPresented) {
            guard restoresPlaybackFocus, !playbackIsPresented, let playedChapter else { return }
            await Task.yield()
            guard !Task.isCancelled, self.playedChapter == playedChapter else { return }
            self.playedChapter = nil
            if chapters.contains(playedChapter) { focusedChapter = playedChapter.id }
        }
        #endif
    }

    private var width: CGFloat {
        #if os(tvOS)
        250
        #else
        150
        #endif
    }

    private static var artworkPlaceholder: some View {
        Rectangle().fill(.quaternary)
            .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
    }

    private func ordinaryArtwork(_ chapter: TitleChapter) -> some View {
        AsyncImage(url: chapter.artworkURL(itemID: itemID, server: server)) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Self.artworkPlaceholder
            }
        }
    }

    #if os(iOS) || os(tvOS)
    private struct VerifiedEditionChapterArtwork: View {
        let request: URLRequest?
        @State private var loaded: (request: URLRequest, image: CGImage)?

        var body: some View {
            Group {
                if let loaded, loaded.request == request {
                    Image(decorative: loaded.image, scale: 1).resizable().scaledToFill()
                } else {
                    TitleChapterLinks.artworkPlaceholder
                }
            }
            .task(id: request) {
                guard let request, let image = await PlaybackNavigationImages.indexedJPEG(request),
                      !Task.isCancelled else { return }
                loaded = (request, image)
            }
        }
    }
    #endif

    @ViewBuilder private func link(_ chapter: TitleChapter) -> some View {
        let seconds = Double(chapter.startTicks) / 10_000_000
        let time = Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
        let card = Button {
            #if os(tvOS)
            if restoresPlaybackFocus { playedChapter = chapter }
            #endif
            play(chapter)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear.aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay {
                        #if os(iOS) || os(tvOS)
                        if chapter.verifiedArtworkItemID != nil {
                            VerifiedEditionChapterArtwork(request: chapter.verifiedEditionArtworkRequest(server: server))
                        } else {
                            ordinaryArtwork(chapter)
                        }
                        #else
                        ordinaryArtwork(chapter)
                        #endif
                    }
                    .clipShape(.rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(chapter.title)
                    .font(.subheadline.weight(.medium))
                Text(time)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(chapter.title)
        .accessibilityValue(time)
        .accessibilityHint("Play from this chapter")
        #if os(tvOS)
        if restoresPlaybackFocus {
            card.focused($focusedChapter, equals: chapter.id)
        } else {
            card
        }
        #else
        card
        #endif
    }
}
