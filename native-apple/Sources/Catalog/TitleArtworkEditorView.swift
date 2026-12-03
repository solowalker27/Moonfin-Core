import SwiftUI
#if os(iOS)
import PhotosUI
#endif

struct TitleArtworkEditorView: View {
    let client: TitleArtworkClient
    let itemID: String
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var images: [TitleArtworkClient.Entry]?
    @State private var failure: String?
    @State private var busy = false
    @State private var removal: TitleArtworkClient.Entry?
    @State private var confirmsRemoval = false
    #if os(iOS)
    @State private var destination = TitleArtworkClient.Kind.primary
    @State private var selection: PhotosPickerItem?
    @State private var prepared: Data?
    private var format: TitleArtworkClient.Format { destination == .logo ? .png : .jpeg }
    #endif

    var body: some View {
        NavigationStack {
            if kidsModePolicy.enabled {
                ContentUnavailableView("Artwork Editing Unavailable", systemImage: "lock")
            } else {
                List {
                    #if os(iOS)
                    Section("Upload Artwork") {
                        Picker("Image Type", selection: $destination) {
                            ForEach(TitleArtworkClient.Kind.allCases) { kind in Text(kind.name).tag(kind) }
                        }
                        PhotosPicker(selection: $selection, matching: .images) {
                            Label(prepared == nil ? "Choose Photo" : "Choose Another Photo", systemImage: "photo.on.rectangle")
                        }
                        if let prepared {
                            Button("Upload Selected Photo", systemImage: "arrow.up.circle") {
                                let kind = destination
                                let format = format
                                prepareChange {
                                    try await client.upload(itemID: itemID, type: kind, bytes: prepared, format: format)
                                    selection = nil
                                    self.prepared = nil
                                }
                            }
                        }
                    }
                    #endif
                    Section("Current Artwork") {
                        if let images, images.isEmpty {
                            ContentUnavailableView("No Artwork", systemImage: "photo")
                        } else if let images {
                            ForEach(images, content: artwork)
                        } else if failure == nil {
                            ProgressView("Loading Artwork")
                        }
                        if let failure {
                            Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                            Button("Refresh Artwork", systemImage: "arrow.clockwise") { Task { await load() } }
                        }
                    }
                }
                .disabled(busy)
                .navigationTitle("Edit Artwork")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task(id: itemID) { await load() }
        #if os(iOS)
        .task(id: selection) {
            prepared = nil
            guard let selection, !kidsModePolicy.enabled else { return }
            do {
                guard let input = try await selection.loadTransferable(type: Data.self) else { throw TitleArtworkError.invalidImage }
                let format = format
                let converted = try await Task.detached { try TitleArtworkClient.prepare(input, format: format) }.value
                try Task.checkCancellation()
                prepared = converted
            } catch where !Task.isCancelled { failure = error.localizedDescription }
            catch {}
        }
        .onChange(of: destination) { selection = nil; prepared = nil }
        #endif
        .alert("Remove Artwork?", isPresented: $confirmsRemoval, presenting: removal) { entry in
            Button("Remove", role: .destructive) {
                prepareChange { try await client.remove(itemID: itemID, entry: entry) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("Remove the \(entry.type.name.lowercased()) image from this title on the server?")
        }
    }

    private func artwork(_ entry: TitleArtworkClient.Entry) -> some View {
        HStack(spacing: 14) {
            AsyncImage(url: client.preview(itemID: itemID, entry: entry)) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
            .frame(width: 90, height: 64)
            .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(entry.type.name)
                if let width = entry.width, let height = entry.height {
                    Text("\(width) × \(height)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Remove \(entry.type.name) Artwork", systemImage: "trash", role: .destructive) {
                removal = entry
                confirmsRemoval = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private func load() async {
        guard !kidsModePolicy.enabled else { return }
        failure = nil
        do {
            let result = try await client.images(itemID: itemID)
            try Task.checkCancellation()
            images = result
        } catch where !Task.isCancelled { failure = error.localizedDescription }
        catch {}
    }

    private func prepareChange(_ operation: @escaping () async throws -> Void) {
        guard !busy, !kidsModePolicy.enabled else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
                onChange()
                await load()
            } catch { failure = error.localizedDescription }
        }
    }
}
