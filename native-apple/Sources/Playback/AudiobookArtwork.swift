import AVFoundation
import ImageIO

enum AudiobookArtwork {
    static let maximumBytes = 2 * 1_048_576

    static func data(at url: URL?) async -> Data? {
        guard let url else { return nil }
        if url.isFileURL {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true,
                  (values?.fileSize ?? Int.max) <= maximumBytes else { return nil }
            return validated(try? Data(contentsOf: url, options: .mappedIfSafe))
        }
        let request = URLRequest(url: url, timeoutInterval: 10)
        guard let (data, response) = try? await PlaybackHTTP.data(for: request),
              response.statusCode == 200 else { return nil }
        return validated(data)
    }

    static func embedded(in url: URL?) async -> Data? {
        guard let url, url.isFileURL, let metadata = try? await AVURLAsset(url: url).load(.commonMetadata),
              let cover = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first else {
            return nil
        }
        return validated(try? await cover.load(.dataValue))
    }

    static func validated(_ data: Data?) -> Data? {
        guard let data, source(for: data) != nil else { return nil }
        return data
    }

    static func image(from data: Data) -> CGImage? {
        guard let source = source(for: data) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1_200] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func source(for data: Data) -> CGImageSource? {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return source
    }
}
