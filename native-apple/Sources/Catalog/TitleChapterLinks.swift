import SwiftUI

struct TitleChapterLinks: View {
    let chapters: [TitleChapter]
    let itemID: String
    let server: MediaServer
    var showsHeading = false
    var usesGrid = false
    let play: (TitleChapter) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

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
        #endif
    }

    private var width: CGFloat {
        #if os(tvOS)
        250
        #else
        150
        #endif
    }

    private func link(_ chapter: TitleChapter) -> some View {
        let seconds = Double(chapter.startTicks) / 10_000_000
        let time = Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
        return Button {
            play(chapter)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear.aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay {
                        AsyncImage(url: chapter.artworkURL(itemID: itemID, server: server)) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                Rectangle().fill(.quaternary)
                                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                            }
                        }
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
    }
}
