import AVFoundation
import ImageIO
import SwiftUI

struct NativeMakDMediaBar: View {
    let catalog: CatalogModel
    let item: NativeMediaBarSlide
    let height: CGFloat
    let inset: CGFloat
    var previewPlayer: AVPlayer? = nil
    var releaseBadge: NativeMediaBarReleaseBadge? = nil
    var ratings: NativeMediaBarRatingPresentation? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let centered = sizeClass == .compact
        NativeMediaBarArtwork(catalog: catalog, slide: item, wide: true, prominent: true)
            .frame(height: height)
            .mediaBarPreviewVideo(previewPlayer)
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.28), .init(color: .black.opacity(0.9), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: centered ? .bottom : .bottomLeading) {
                VStack(alignment: centered ? .center : .leading, spacing: 8) {
                    CatalogTitleArtwork(name: item.name, url: item.localItem.flatMap { catalog.server?.titleLogoArtwork(for: $0) },
                                        logoHeight: height * 0.38, logoAlignment: centered ? .center : .leading)
                    if let releaseBadge { NativeMediaBarReleaseLine(badge: releaseBadge) }
                    if !item.metadata.isEmpty {
                        Text(item.metadata).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.86))
                    }
                    if let ratings { NativeMediaBarRatingsRow(presentation: ratings) }
                }
                .multilineTextAlignment(centered ? .center : .leading)
                .foregroundStyle(.white)
                .padding(inset)
            }
            .clipShape(.rect(cornerRadius: 24))
    }
}

struct NativeAyaMediaBar: View {
    let catalog: CatalogModel
    let item: NativeMediaBarSlide
    let height: CGFloat
    let inset: CGFloat
    var previewPlayer: AVPlayer? = nil
    var releaseBadge: NativeMediaBarReleaseBadge? = nil

    var body: some View {
        let frameWidth: CGFloat = 4
        NativeMediaBarArtwork(catalog: catalog, slide: item, wide: true, prominent: true)
            .frame(height: height - 2 * frameWidth)
            .mediaBarPreviewVideo(previewPlayer)
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.78), location: 0),
                                       .init(color: .black.opacity(0.35), location: 0.37),
                                       .init(color: .clear, location: 0.72)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    CatalogTitleArtwork(name: item.name, url: item.localItem.flatMap { catalog.server?.titleLogoArtwork(for: $0) },
                                        logoHeight: height * 0.30, logoAlignment: .leading)
                    if let releaseBadge { NativeMediaBarReleaseLine(badge: releaseBadge) }
                }
                .foregroundStyle(.white)
                .padding(inset)
            }
            .clipShape(.rect(cornerRadius: 20))
            .padding(frameWidth)
            .background(.regularMaterial, in: .rect(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24).strokeBorder(.secondary.opacity(0.24))
            }
    }
}

struct CatalogTitleArtwork: View {
    let name: String
    let url: URL?
    let logoHeight: CGFloat
    let logoAlignment: Alignment
    var logoIdentifier = "home.mediaBar.titleLogo"
    var nameIdentifier = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var logo: RenderedLogo?

    var body: some View {
        Group {
            if let logo, logo.url == logoURL {
                Image(logo.image, scale: 1, label: Text(name))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 320, maxHeight: logoHeight, alignment: logoAlignment)
                    .accessibilityIdentifier(logoIdentifier)
            } else {
                Text(name).font(.largeTitle.bold()).lineLimit(2)
                    .accessibilityIdentifier(nameIdentifier, isEnabled: !nameIdentifier.isEmpty)
            }
        }
        .task(id: logoURL) {
            logo = nil
            guard let url = logoURL, let data = try? await MediaServer.sendRequest(URLRequest(url: url)),
                  !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 600,
                  ] as CFDictionary) else { return }
            logo = RenderedLogo(url: url, image: image)
        }
    }

    private var logoURL: URL? { dynamicTypeSize.isAccessibilitySize ? nil : url }

    private struct RenderedLogo {
        let url: URL
        let image: CGImage
    }
}
