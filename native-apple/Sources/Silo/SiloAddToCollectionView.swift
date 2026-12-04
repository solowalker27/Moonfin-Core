import SwiftUI

struct SiloAddToCollectionView: View {
    let client: SiloClient
    let titleID: String
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let onAdded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var collections: [SiloCollection]?
    @State private var errorMessage: String?
    @State private var isCreating = false
    @State private var name = ""
    @State private var reload = 0
    @State private var write: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("silo.collection.error")
                }
                if isCreating {
                    createFields
                } else if let collections {
                    Button("New Collection", systemImage: "plus") {
                        name = ""
                        errorMessage = nil
                        isCreating = true
                    }
                    .accessibilityIdentifier("silo.collection.create")
                    if collections.isEmpty {
                        Text("You don’t have any editable collections yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(collections) { collection in
                            Button(collection.name) { add(to: collection) }
                                .accessibilityIdentifier("silo.collection.add.\(collection.id.providerID)")
                        }
                    }
                } else if errorMessage != nil {
                    Button("Try Again") { reload += 1 }
                } else {
                    ProgressView("Loading Collections…")
                }
            }
            .disabled(write != nil)
            .navigationTitle(isCreating ? String(localized: "New Collection") : String(localized: "Add to Collection"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("silo.collection.cancel")
                }
            }
        }
        .task(id: reload) { await load() }
        .onDisappear { write?.cancel() }
    }

    private var createFields: some View {
        Section {
            TextField("Collection Name", text: $name)
                .accessibilityIdentifier("silo.collection.create.name")
            Button("Create and Add") { createAndAdd() }
                .accessibilityIdentifier("silo.collection.create.save")
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Choose Existing Collection") {
                isCreating = false
                errorMessage = nil
            }
        }
    }

    private func load() async {
        errorMessage = nil
        do {
            collections = try await client.editableCollections(forProfile: profile)
        } catch {
            await show(error)
        }
    }

    private func add(to collection: SiloCollection) {
        submit {
            try await client.addTitle(titleID, to: collection, forProfile: profile)
        }
    }

    private func createAndAdd() {
        let requestedName = name
        submit {
            let created: SiloCollection
            do {
                created = try await client.createCollection(named: requestedName, forProfile: profile)
            } catch {
                // The server may have created the collection before the response failed.
                // Recover from the authorized listing before offering another write.
                try Task.checkCancellation()
                isCreating = false
                if let updated = try? await client.editableCollections(forProfile: profile) {
                    collections = updated
                }
                throw error
            }
            try Task.checkCancellation()
            isCreating = false
            collections = ((collections ?? []).filter { $0.id != created.id } + [created])
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            try await client.addTitle(titleID, to: created, forProfile: profile)
        }
    }

    private func submit(_ operation: @escaping () async throws -> Void) {
        guard write == nil else { return }
        errorMessage = nil
        write = Task {
            defer { write = nil }
            do {
                try await operation()
                try Task.checkCancellation()
                onAdded()
                dismiss()
            } catch {
                await show(error)
            }
        }
    }

    private func show(_ error: any Error) async {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        if onSessionError(error) { return }
        let active = await client.activeProfile
        guard !Task.isCancelled, active == profile else { return }
        errorMessage = error.localizedDescription
    }
}
