import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PlaybackNavigationImages {
    static func crop(_ image: CGImage, to rect: CGRect?) -> CGImage? {
        guard let rect else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard bounds.contains(rect) else { return nil }
        return image.cropping(to: rect)
    }

    static func remote(_ request: URLRequest) async -> CGImage? {
        guard let (data, response) = try? await PlaybackHTTP.data(for: request),
              response.statusCode == 200, data.count <= 8 * 1_048_576 else { return nil }
        return image(from: data)
    }

    static func indexedJPEG(_ request: URLRequest) async -> CGImage? {
        guard let (bytes, response) = try? await MediaServer.stream(for: request, allowsRedirects: false),
              response.statusCode == 200, response.mimeType == "image/jpeg",
              let data = try? await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                               limit: 2 * 1_048_576,
                                                               oversizedError: URLError(.dataLengthExceedsMaximum)) else {
            return nil
        }
        return image(from: data, expectedType: .jpeg, maxDimension: 640)
    }

    static func image(from data: Data, expectedType: UTType? = nil, maxDimension: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              expectedType == nil || CGImageSourceGetType(source).map({ $0 as String }) == expectedType?.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...(24_000_000 / width)).contains(height) else {
            return nil
        }
        if let maxDimension, max(width, height) > maxDimension {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func local(_ imageGenerator: AVAssetImageGenerator, position: Double) async -> CGImage? {
        guard position.isFinite, position >= 0 else { return nil }
        let result = try? await imageGenerator.image(at: CMTime(seconds: position, preferredTimescale: 600))
        return result?.image
    }

    static func localChapters(for asset: AVAsset) async -> [PlaybackChapter] {
        (try? await embeddedChapters(for: asset)) ?? []
    }

    static func embeddedChapters(for asset: AVAsset) async throws -> [PlaybackChapter] {
        let locales = try await asset.load(.availableChapterLocales)
        guard let locale = locales.first(where: { $0.language.languageCode == Locale.current.language.languageCode })
                    ?? locales.first else { return [] }
        let groups = try await asset.loadChapterMetadataGroups(withTitleLocale: locale)
        var chapters: [PlaybackChapter] = []
        for (index, group) in groups.enumerated() {
            let name = try? await group.items.first(where: { $0.commonKey == .commonKeyTitle })?.load(.stringValue)
            chapters.append(PlaybackChapter(title: name ?? "Chapter \(index + 1)", start: group.timeRange.start.seconds))
        }
        return chapters
    }
}
