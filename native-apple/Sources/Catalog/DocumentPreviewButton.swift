#if os(iOS)
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct DocumentPreviewButton: View {
    let server: MediaServer
    let item: MediaItem

    @State private var previewURL: URL?
    @State private var opening: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Button {
            guard opening == nil else { return }
            opening = Task { await open() }
        } label: {
            if opening != nil {
                ProgressView().accessibilityLabel("Loading Preview")
            } else {
                Label("Preview", systemImage: "doc.text.magnifyingglass")
            }
        }
        .buttonStyle(.bordered)
        .disabled(opening != nil)
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { oldURL, _ in
            if let oldURL { try? FileManager.default.removeItem(at: oldURL.deletingLastPathComponent()) }
        }
        .onDisappear { opening?.cancel() }
        .alert("Preview Unavailable", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func open() async {
        defer { opening = nil }
        do {
            let request = try server.downloadRequest(for: item.id)
            let (temporary, response) = try await MediaServer.download(request)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else { throw MediaServerError.invalidResponse }
            guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
            let suggestedExtension = (response.suggestedFilename as NSString?)?.pathExtension ?? ""
            let possibleTypes = [UTType(filenameExtension: suggestedExtension), response.mimeType.flatMap { UTType(mimeType: $0) }]
            let supported = possibleTypes.compactMap { $0 }.first { type in
                type.conforms(to: .pdf) || type.conforms(to: .image) || type.conforms(to: .plainText)
            }
            guard let fileExtension = supported?.preferredFilenameExtension else {
                error = "Moonfin can preview PDF, image, and plain-text files here."
                return
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let safeName = item.name.replacingOccurrences(of: "/", with: "–")
                .replacingOccurrences(of: ":", with: "–").prefix(80)
            let destination = folder.appendingPathComponent(String(safeName)).appendingPathExtension(fileExtension)
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
                previewURL = destination
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
#endif
