import SwiftUI
#if os(iOS)
import PhotosUI
#endif

struct TitleArtworkEditorView: View {
    let client: TitleArtworkClient
    let itemID: String
    let itemType: String
    let isCurrent: ServerAdministrationClient.CurrentScope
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
            if kidsModePolicy.enabled || !isCurrent() {
                ContentUnavailableView("Artwork Editing Unavailable", systemImage: "lock")
            } else {
                List {
                    Section {
                        NavigationLink {
                            RemoteTitleArtworkBrowser(client: client, itemID: itemID, itemType: itemType,
                                                      isCurrent: isCurrent, onApply: reloadArtwork)
                        } label: {
                            Label("Browse Remote Artwork", systemImage: "photo.on.rectangle.angled")
                        }
                        .accessibilityIdentifier("artwork.remote.browse")
                    }
                    if client.supportsLocalEditing {
                        #if os(iOS)
                        Section("Upload Artwork") {
                            Picker("Image Type", selection: $destination) {
                                ForEach(TitleArtworkClient.Kind.uploads) { kind in Text(kind.name).tag(kind) }
                            }
                            PhotosPicker(selection: $selection, matching: .images) {
                                Label(prepared == nil ? "Choose Photo" : "Choose Another Photo", systemImage: "photo.on.rectangle")
                            }
                            if let prepared {
                                Button("Upload Selected Photo", systemImage: "arrow.up.circle") {
                                    let kind = destination
                                    let format = format
                                    prepareChange {
                                        try await client.upload(itemID: itemID, type: kind, bytes: prepared, format: format, isCurrent: isCurrent)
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
            guard let selection, !kidsModePolicy.enabled, isCurrent() else { return }
            do {
                guard let input = try await selection.loadTransferable(type: Data.self) else { throw TitleArtworkError.invalidImage }
                let format = format
                let converted = try await Task.detached { try TitleArtworkClient.prepare(input, format: format) }.value
                try Task.checkCancellation()
                guard isCurrent() else { return }
                prepared = converted
            } catch where !Task.isCancelled { failure = error.localizedDescription }
            catch {}
        }
        .onChange(of: destination) { selection = nil; prepared = nil }
        #endif
        .alert("Remove Artwork?", isPresented: $confirmsRemoval, presenting: removal) { entry in
            Button("Remove", role: .destructive) {
                prepareChange { try await client.remove(itemID: itemID, entry: entry, isCurrent: isCurrent) }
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
        guard client.supportsLocalEditing, !kidsModePolicy.enabled, isCurrent() else { return }
        failure = nil
        do {
            let result = try await client.images(itemID: itemID, isCurrent: isCurrent)
            try Task.checkCancellation()
            guard isCurrent() else { return }
            images = result
        } catch where !Task.isCancelled { failure = error.localizedDescription }
        catch {}
    }

    private func prepareChange(_ operation: @escaping () async throws -> Void) {
        guard !busy, !kidsModePolicy.enabled, isCurrent() else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
                guard isCurrent() else { return }
                onChange()
                await load()
            } catch { failure = error.localizedDescription }
        }
    }

    private func reloadArtwork() {
        guard isCurrent() else { return }
        onChange()
        Task { await load() }
    }
}

struct RemoteTitleArtworkBrowser: View {
    private enum Resolution: String, CaseIterable, Identifiable {
        case any = "All Sizes", high = "1080p or Higher", medium = "720p to 1079p", low = "Below 720p"
        var id: Self { self }

        func includes(_ height: Int?) -> Bool {
            guard let height else { return self == .any }
            switch self {
            case .any: return true
            case .high: return height >= 1080
            case .medium: return (720..<1080).contains(height)
            case .low: return (1..<720).contains(height)
            }
        }
    }

    private struct LoadKey: Hashable {
        let type: TitleArtworkClient.Kind
        let revision: Int
    }

    let client: any RemoteTitleArtworkSource
    let itemID: String
    let itemType: String
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var category = TitleArtworkClient.Kind.primary
    @State private var provider: String?
    @State private var interfaceLanguageOnly = true
    @State private var resolution = Resolution.any
    @State private var choices: TitleArtworkClient.RemoteChoices?
    @State private var failure: String?
    @State private var selected: TitleArtworkClient.RemoteImage?
    @State private var applied = false
    @State private var revision = 0

    private var loadKey: LoadKey { LoadKey(type: category, revision: revision) }

    private var shown: [TitleArtworkClient.RemoteImage] {
        let interfaceLanguage = locale.language.languageCode?.identifier.lowercased() ?? "en"
        return (choices?.images ?? []).filter { entry in
            guard entry.type == category, provider == nil || entry.provider == provider,
                  resolution.includes(entry.height) else { return false }
            guard interfaceLanguageOnly, let value = entry.language?.lowercased(), !value.isEmpty else { return true }
            return value == interfaceLanguage || ["all", "none", "mul"].contains(value)
        }
    }

    var body: some View {
        List {
            if isCurrent() {
                Section {
                    Picker("Image Type", selection: $category) {
                        ForEach(client.remoteKinds(for: itemType)) { kind in Text(kind.name).tag(kind) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("artwork.remote.category")

                    Picker("Provider", selection: $provider) {
                        Text("All Providers").tag(nil as String?)
                        ForEach(choices?.providers ?? [], id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("artwork.remote.provider")

                    Picker("Resolution", selection: $resolution) {
                        ForEach(Resolution.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Interface Language Only", isOn: $interfaceLanguageOnly)
                }
                Section("Available Artwork") {
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                        Button("Retry") { revision += 1 }
                    } else if choices == nil {
                        ProgressView("Finding Artwork…")
                    } else if shown.isEmpty {
                        Text("No artwork matches these filters.").foregroundStyle(.secondary)
                    } else {
                        ForEach(shown) { image in
                            Button { selected = image } label: { artwork(image) }
                                .accessibilityIdentifier("artwork.remote.option")
                        }
                    }
                }
            }
        }
        .navigationTitle("Remote Artwork")
        .toolbar {
            Button("Refresh Artwork", systemImage: "arrow.clockwise") { revision += 1 }
                .accessibilityIdentifier("artwork.remote.refresh")
                .disabled(!isCurrent())
        }
        .task(id: loadKey) { await load(loadKey) }
        .sheet(item: $selected, onDismiss: dismissAfterApply) { image in
            RemoteTitleArtworkPreview(client: client, itemID: itemID, artwork: image, isCurrent: isCurrent) {
                applied = true
                selected = nil
            }
        }
    }

    private func artwork(_ image: TitleArtworkClient.RemoteImage) -> some View {
        HStack(spacing: 14) {
            RemoteTitleArtworkImage(client: client, artwork: image, thumbnail: true, isCurrent: isCurrent)
                .frame(width: 90, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(image.provider.isEmpty ? "Unknown Provider" : image.provider)
                if let dimensions = image.dimensions {
                    Text(dimensions).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func load(_ key: LoadKey) async {
        guard isCurrent() else { return }
        if choices?.images.first?.type != key.type {
            choices = nil
            provider = nil
        }
        failure = nil
        do {
            let remote = try await client.remoteImages(itemID: itemID, type: key.type, isCurrent: isCurrent)
            guard isCurrent(), !Task.isCancelled, loadKey == key else { return }
            choices = remote
            if let provider, !remote.providers.contains(provider) { self.provider = nil }
        } catch {
            guard isCurrent(), !Task.isCancelled, loadKey == key else { return }
            failure = error.localizedDescription
        }
    }

    private func dismissAfterApply() {
        guard applied, isCurrent() else { return }
        onApply()
        dismiss()
    }
}

private struct RemoteTitleArtworkPreview: View {
    let client: any RemoteTitleArtworkSource
    let itemID: String
    let artwork: TitleArtworkClient.RemoteImage
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                if isCurrent() {
                    Section {
                        RemoteTitleArtworkImage(client: client, artwork: artwork, thumbnail: false, isCurrent: isCurrent)
                            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 320)
                        if !artwork.provider.isEmpty { LabeledContent("Provider", value: artwork.provider) }
                        if let dimensions = artwork.dimensions { LabeledContent("Dimensions", value: dimensions) }
                        if let rating = artwork.communityRating, rating.isFinite {
                            LabeledContent("Rating", value: rating.formatted(.number.precision(.fractionLength(1))))
                        }
                        if let votes = artwork.voteCount, votes > 0 { LabeledContent("Votes", value: votes.formatted()) }
                    }
                    Section {
                        if operation != nil { ProgressView("Applying Artwork…") }
                        Button("Use Artwork", action: apply)
                            .disabled(operation != nil)
                            .accessibilityIdentifier("artwork.remote.apply")
                    }
                }
            }
            .navigationTitle("\(artwork.type.name) Artwork")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(operation != nil)
                        .accessibilityIdentifier("artwork.remote.cancel")
                }
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
        .alert("Couldn’t Apply Artwork", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func apply() {
        guard isCurrent(), operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await client.useRemoteImage(itemID: itemID, image: artwork, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                onApply()
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
    }
}

private struct RemoteTitleArtworkImage: View {
    let client: any RemoteTitleArtworkSource
    let artwork: TitleArtworkClient.RemoteImage
    let thumbnail: Bool
    let isCurrent: ServerAdministrationClient.CurrentScope
    @State private var image: CGImage?
    @State private var unavailable = false

    var body: some View {
        ZStack {
            if let image, isCurrent() {
                Image(image, scale: 1, label: Text("Artwork Preview"))
                    .resizable().scaledToFit()
                    .accessibilityIdentifier("artwork.remote.preview")
            } else if unavailable {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: artwork.id) {
            image = nil
            unavailable = false
            do {
                let result = try await client.remotePreview(for: artwork, thumbnail: thumbnail, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                image = result
            } catch where !Task.isCancelled {
                unavailable = true
            } catch {}
        }
    }
}
