import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum JellyfinSplashFormat: String, CaseIterable, Sendable {
    case png = "image/png"
    case jpeg = "image/jpeg"
    case webP = "image/webp"
    case gif = "image/gif"
    case bmp = "image/bmp"

    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "webp": self = .webP
        case "gif": self = .gif
        case "bmp": self = .bmp
        default: return nil
        }
    }

    init?(contentType: String?) {
        guard let type = contentType?.prefix(while: { $0 != ";" })
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        let aliases = ["image/jpg": Self.jpeg.rawValue, "image/x-ms-bmp": Self.bmp.rawValue]
        self.init(rawValue: aliases[type] ?? type)
    }

    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .webP: .webP
        case .gif: .gif
        case .bmp: .bmp
        }
    }

    static let acceptedMIMEs = allCases.map(\.rawValue).joined(separator: ",")
}

enum JellyfinSplashError: Error {
    case disabled, invalidImage, changed, unverified
}

struct JellyfinSplashPicture: Sendable {
    static let maximumBytes = 16 * 1_048_576
    private static let maximumDimension = 16_384
    private static let maximumPixels = 40_000_000

    let image: CGImage
    let identity: SHA256.Digest
    let width: Int
    let height: Int

    init(_ data: Data, declaredMIME: String?) throws {
        guard !data.isEmpty, data.count <= Self.maximumBytes,
              let format = JellyfinSplashFormat(contentType: declaredMIME),
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source), UTType(type as String) == format.type,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...Self.maximumDimension).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...min(Self.maximumDimension, Self.maximumPixels / width)).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_920,
              ] as CFDictionary) else { throw JellyfinSplashError.invalidImage }

        self.image = image
        identity = SHA256.hash(data: data)
        self.width = width
        self.height = height
    }

    func hasSameDimensions(as other: Self) -> Bool {
        (width == other.width && height == other.height) || (height == other.width && width == other.height)
    }
}

struct JellyfinSplashUpload: Sendable {
    let bytes: Data
    let format: JellyfinSplashFormat
    let picture: JellyfinSplashPicture

    static func prepare(_ data: Data, fileName: String) throws -> Self {
        guard let format = JellyfinSplashFormat(fileExtension: (fileName as NSString).pathExtension) else {
            throw JellyfinSplashError.invalidImage
        }
        return Self(bytes: data, format: format, picture: try JellyfinSplashPicture(data, declaredMIME: format.rawValue))
    }

    #if os(iOS)
    static func readFile(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw JellyfinSplashError.invalidImage }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Self, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readable in
            result = Result {
                guard try readable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw JellyfinSplashError.invalidImage
                }
                let handle = try FileHandle(forReadingFrom: readable)
                defer { try? handle.close() }
                let maximum = JellyfinSplashPicture.maximumBytes
                let bytes = try handle.read(upToCount: maximum + 1) ?? Data()
                return try prepare(bytes, fileName: url.lastPathComponent)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw JellyfinSplashError.invalidImage }
        return try result.get()
    }
    #endif
}

enum JellyfinSplashOperation: Sendable {
    case preview, upload(JellyfinSplashUpload), remove

    var method: String {
        switch self {
        case .preview: "GET"
        case .upload: "POST"
        case .remove: "DELETE"
        }
    }

    var upload: JellyfinSplashUpload? {
        if case .upload(let image) = self { return image }
        return nil
    }
}

extension ServerAdministrationClient {
    func jellyfinSplashPreview(isCurrent: @escaping CurrentScope) async throws -> JellyfinSplashPicture? {
        try await jellyfinSplashRequest(.preview, isCurrent: isCurrent)
    }

    func saveJellyfinSplash(_ upload: JellyfinSplashUpload, isCurrent: @escaping CurrentScope) async throws -> JellyfinSplashPicture? {
        _ = try await jellyfinSplashRequest(.upload(upload), isCurrent: isCurrent)
        return try await jellyfinSplashPreview(isCurrent: isCurrent)
    }

    func removeJellyfinSplash(matching picture: JellyfinSplashPicture,
                             isCurrent: @escaping CurrentScope) async throws -> JellyfinSplashPicture? {
        let current = try await jellyfinSplashPreview(isCurrent: isCurrent)
        guard current?.identity == picture.identity else { throw JellyfinSplashError.changed }
        _ = try await jellyfinSplashRequest(.remove, isCurrent: isCurrent)
        return try await jellyfinSplashPreview(isCurrent: isCurrent)
    }
}

struct AdministrationBrandingSplashEditor: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    @Binding var busy: Bool

    @State private var loaded = false
    @State private var preview: JellyfinSplashPicture?
    @State private var pending: JellyfinSplashUpload?
    @State private var issue: Issue?
    @State private var notice: LocalizedStringResource?
    @State private var work: Task<Void, Never>?
    @State private var choosingFile = false
    @State private var confirmsRemoval = false

    private enum Issue: Equatable {
        case load, upload, remove, invalidFile, permission, disabled, changed, unverified

        var title: LocalizedStringResource {
            switch self {
            case .load: "Couldn’t Load Splash Image"
            case .upload: "Failed to upload splashscreen"
            case .remove: "Couldn’t Remove Splash Image"
            case .invalidFile: "Choose a supported image up to 16 MB."
            case .permission: "Administrator Access Required"
            case .disabled: "The server has disabled the splash screen."
            case .changed: "The Splash Image Changed on the Server"
            case .unverified: "Couldn’t Verify the Splash Image"
            }
        }

        init(_ error: any Error, fallback: Self) {
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { self = .permission }
            else if case JellyfinSplashError.disabled = error { self = .disabled }
            else if case JellyfinSplashError.changed = error { self = .changed }
            else if case JellyfinSplashError.unverified = error { self = .unverified }
            else { self = fallback }
        }
    }

    private var mayEdit: Bool { isCurrent() && !busy && issue != .permission && issue != .disabled }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview {
                picture(preview, title: "Splash Image Preview", identifier: "admin.branding.splash.preview")
            } else if !loaded, issue == nil {
                ProgressView("Loading Splash Image…")
            } else if issue == nil {
                Label("No custom splashscreen", systemImage: "photo")
            }
            if let issue { Label { Text(issue.title) } icon: { Image(systemName: "exclamationmark.circle") } }
            if let notice { Label { Text(notice) } icon: { Image(systemName: "checkmark.circle") } }

            #if os(iOS)
            Button("Upload image", systemImage: "folder") { choosingFile = true }
                .disabled(!mayEdit)
                .accessibilityIdentifier("admin.branding.splash.choose")
            Text("Custom images should be in a 16x9 aspect ratio at a minimum size of 1920x1080.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let pending {
                picture(pending.picture, title: "Selected Splash Image", identifier: "admin.branding.splash.pending")
                Button("Save Image") { upload(pending) }
                    .disabled(!mayEdit)
                    .accessibilityIdentifier("admin.branding.splash.upload")
            }
            #endif

            if let preview {
                Button("Remove Image", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
                    .disabled(!mayEdit)
                    .accessibilityIdentifier("admin.branding.splash.remove")
                    .alert("Remove Splash Image?", isPresented: $confirmsRemoval) {
                        Button("Remove Splash Image", role: .destructive) { remove(preview) }
                            .accessibilityIdentifier("admin.branding.splash.remove.confirm")
                        Button("Cancel", role: .cancel) {}
                    }
            }
            Button("Refresh Preview", systemImage: "arrow.clockwise", action: refresh)
                .disabled(busy)
                .accessibilityIdentifier("admin.branding.splash.refresh")
        }
        .buttonStyle(.borderless)
        #if os(iOS)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: JellyfinSplashFormat.allCases.map(\.type), onCompletion: chooseFile)
        #endif
        .task {
            if !loaded { refresh() }
        }
        .onDisappear {
            work?.cancel()
            pending = nil
        }
    }

    private func picture(_ picture: JellyfinSplashPicture, title: LocalizedStringResource, identifier: String) -> some View {
        Image(picture.image, scale: 1, label: Text(title))
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: 260)
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityValue("\(picture.width) by \(picture.height) pixels")
            .accessibilityIdentifier(identifier)
    }

    private func refresh() {
        perform(fallback: .load) {
            preview = nil
            loaded = false
            let image = try await client.jellyfinSplashPreview(isCurrent: isCurrent)
            try checkScope()
            preview = image
            loaded = true
        }
    }

    #if os(iOS)
    private func chooseFile(_ result: Result<URL, Error>) {
        guard mayEdit else { return }
        switch result {
        case .success(let url):
            perform(fallback: .invalidFile) {
                let reader = Task.detached(priority: .userInitiated) { try JellyfinSplashUpload.readFile(url) }
                let image = try await withTaskCancellationHandler {
                    try await reader.value
                } onCancel: {
                    reader.cancel()
                }
                try checkScope()
                pending = image
            }
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { issue = .invalidFile }
        }
    }

    private func upload(_ image: JellyfinSplashUpload) {
        let previous = preview?.identity
        perform(fallback: .upload) {
            pending = nil
            preview = nil
            loaded = false
            let updated = try await client.saveJellyfinSplash(image, isCurrent: isCurrent)
            try checkScope()
            preview = updated
            loaded = true
            guard let updated, updated.hasSameDimensions(as: image.picture),
                  updated.identity != previous || updated.identity == image.picture.identity else {
                throw JellyfinSplashError.unverified
            }
            notice = "Splashscreen updated"
        }
    }
    #endif

    private func remove(_ picture: JellyfinSplashPicture) {
        perform(fallback: .remove) {
            preview = nil
            loaded = false
            let updated = try await client.removeJellyfinSplash(matching: picture, isCurrent: isCurrent)
            try checkScope()
            preview = updated
            loaded = true
            guard updated?.identity != picture.identity else { throw JellyfinSplashError.unverified }
            notice = "Splashscreen removed"
        }
    }

    private func perform(fallback: Issue, _ action: @escaping () async throws -> Void) {
        guard work == nil, !busy, isCurrent() else { return }
        busy = true
        issue = nil
        notice = nil
        work = Task {
            defer {
                work = nil
                busy = false
            }
            do {
                try await action()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                let result = Issue(error, fallback: fallback)
                if result == .permission || result == .disabled {
                    preview = nil
                    pending = nil
                }
                issue = result
            }
        }
    }

    private func checkScope() throws {
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
    }
}
