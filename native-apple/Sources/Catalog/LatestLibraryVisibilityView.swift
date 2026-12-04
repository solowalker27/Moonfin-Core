import SwiftUI

struct LatestLibraryVisibilityView: View {
    let client: LatestLibraryVisibilityClient
    let accounts: Accounts
    let onSaved: () async -> Void

    @State private var state: FederatedHomeLatest.Access?
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var saving = false
    @State private var attempts = 0

    private var isActive: Bool { accounts.active == client.server.session }

    var body: some View {
        Group {
            if !isActive {
                ContentUnavailableView("Profile Unavailable", systemImage: "person.crop.circle.badge.xmark")
            } else if let state {
                if state.libraries.isEmpty {
                    ContentUnavailableView("No Libraries for Recent Shelves", systemImage: "square.stack")
                } else {
                    List {
                        Section {
                            ForEach(state.libraries) { library in
                                Toggle(library.name, isOn: Binding(
                                    get: { LatestLibraryVisibilityClient.includes(library, excluded: self.state?.excluded ?? []) },
                                    set: { save($0, for: library) }
                                ))
                                .disabled(saving)
                                .accessibilityIdentifier("home.recent-library.\(library.id)")
                            }
                        } footer: {
                            Text("These settings apply to Recently Added and Recently Released for this server profile.")
                        }
                    }
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn’t Load Libraries", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") { attempts += 1 }
                }
            } else {
                ProgressView("Loading Libraries")
            }
        }
        .navigationTitle("Libraries in Recent Shelves")
        .task(id: attempts) { await load() }
        .alert("Couldn’t Save Library Visibility", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func load() async {
        guard isActive else { return }
        loadError = nil
        do {
            let result = try await client.load()
            if isActive && !Task.isCancelled { state = result }
        } catch {
            if isActive && !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private func save(_ visible: Bool, for library: MediaItem) {
        guard !saving, isActive, let state else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let excluded = try await client.setVisible(visible, for: library, whileActive: {
                    accounts.active == client.server.session
                })
                guard isActive else { return }
                await onSaved()
                if isActive { self.state = .init(libraries: state.libraries, excluded: excluded) }
            } catch {
                if isActive { saveError = error.localizedDescription }
            }
        }
    }
}
