import SwiftUI

struct TitleMetadataEditorView: View {
    let client: ServerAdministrationClient
    let itemID: String
    var expectedType: String? = nil
    var isCurrent: ServerAdministrationClient.CurrentScope = { true }
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var draft: TitleMetadataDraft?
    @State private var error: String?
    @State private var saveError: String?
    @State private var loading = true
    @State private var saving = false
    @State private var retry = 0
    @State private var confirmingDiscard = false
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if !isCurrent() {
                    ContentUnavailableView("Metadata Unavailable", systemImage: "square.and.pencil")
                } else if let draft {
                    editor(draft)
                        .disabled(saving)
                } else if loading {
                    ProgressView("Loading Metadata")
                } else {
                    ContentUnavailableView {
                        Label("Metadata Unavailable", systemImage: "square.and.pencil")
                    } description: {
                        Text(error ?? "This title’s metadata can’t be edited.")
                    } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                }
            }
            .navigationTitle("Edit Metadata")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close)
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save", action: save)
                        .disabled(!isCurrent() || saving || draft?.hasChanges != true)
                        .accessibilityIdentifier("metadata.save")
                }
            }
            .task(id: retry) { await load() }
        }
        .interactiveDismissDisabled(draft?.hasChanges == true || saving)
        #if os(tvOS)
        .onExitCommand { if !saving { close() } }
        #endif
        .onDisappear { saveTask?.cancel() }
        .alert("Discard Changes?", isPresented: $confirmingDiscard) {
            Button("Keep Editing", role: .cancel) {}
            Button("Discard Changes", role: .destructive) { dismiss() }
        } message: {
            Text("Your edits haven’t been saved.")
        }
        .alert("Couldn’t Save Metadata", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func editor(_ metadata: TitleMetadataDraft) -> some View {
        Form {
            Section("Title") {
                ForEach([TitleMetadataDraft.Field.title, .originalTitle, .sortTitle, .originalLanguage,
                         .overview, .tagline], content: textField)
            }
            Section("Release") {
                ForEach([TitleMetadataDraft.Field.productionYear, .premiereDate], content: textField)
                if metadata.itemType == "Series" { textField(.endDate) }
                textField(.productionLocations)
            }
            if ["Audio", "Season", "Episode"].contains(metadata.itemType) {
                Section("Placement") {
                    if metadata.itemType == "Audio" { textField(.album) }
                    if metadata.itemType != "Audio" { textField(.seriesName) }
                    textField(.indexNumber)
                    textField(.parentIndexNumber)
                }
            }
            Section("Ratings") {
                ForEach([TitleMetadataDraft.Field.officialRating, .customRating, .communityRating, .criticRating],
                        content: textField)
            }
            Section("Classification") {
                textField(.genres)
                textField(.tags)
            }
            if !metadata.providers.isEmpty {
                Section("External IDs") {
                    ForEach(metadata.providers) { provider in
                        TextField(provider.name, text: Binding(
                            get: { draft?.providerIDs[provider.id] ?? "" },
                            set: { draft?.providerIDs[provider.id] = $0 }
                        ))
                        .accessibilityIdentifier("metadata.provider.\(provider.id)")
                    }
                }
            }
            Section("Metadata Settings") {
                textField(.metadataLanguage)
                textField(.metadataCountry)
                Toggle("Lock Metadata", isOn: Binding(
                    get: { draft?.locked ?? false },
                    set: { draft?.locked = $0 }
                ))
            }
        }
    }

    @ViewBuilder private func textField(_ field: TitleMetadataDraft.Field) -> some View {
        let value = Binding<String>(
            get: { draft?[field] ?? "" },
            set: { draft?[field] = $0 }
        )
        let prompt = field.prompt.map { Text($0) }
        VStack(alignment: .leading, spacing: 5) {
            Text(field.label).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            #if os(iOS)
            TextField(field.label, text: value, prompt: prompt, axis: field.acceptsMultipleLines ? .vertical : .horizontal)
                .lineLimit(field.acceptsMultipleLines ? 3...8 : 1...1)
                .accessibilityIdentifier("metadata.field.\(field.rawValue)")
            #else
            if field.isList {
                TitleMetadataListField(label: field.label, value: value)
            } else {
                TextField(field.label, text: value, prompt: prompt)
                    .accessibilityIdentifier("metadata.field.\(field.rawValue)")
            }
            #endif
        }
    }

    private func load() async {
        guard isCurrent(), kidsModePolicy.allows(.editLibrary) else {
            loading = false
            return
        }
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await client.loadTitleMetadata(id: itemID, expectedType: expectedType, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            draft = result
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        guard isCurrent(), kidsModePolicy.allows(.editLibrary), !saving, let draft, draft.hasChanges else { return }
        saving = true
        saveTask = Task {
            defer { saving = false }
            do {
                try await client.saveTitleMetadata(draft, expectedType: expectedType, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                onSaved()
                dismiss()
            } catch where Task.isCancelled {
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    private func close() {
        if draft?.hasChanges == true {
            confirmingDiscard = true
        } else {
            dismiss()
        }
    }
}

#if os(tvOS)
private struct TitleMetadataListField: View {
    let label: String
    @Binding var value: String
    @State private var pending = ""

    private var entries: [String] { value.components(separatedBy: .newlines).filter { !$0.isEmpty } }
    private var newEntry: String { pending.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
            Button {
                var updated = entries
                updated.remove(at: index)
                value = updated.joined(separator: "\n")
            } label: {
                Label(entry, systemImage: "minus.circle")
            }
            .accessibilityLabel("Remove \(entry)")
        }
        TextField(label, text: $pending)
        Button("Add", systemImage: "plus") {
            value = (entries + [newEntry]).joined(separator: "\n")
            pending = ""
        }
        .disabled(newEntry.isEmpty || entries.contains(newEntry))
    }
}
#endif
