import SwiftUI

struct SiloMetadataRefreshView: View {
    let client: SiloClient
    let title: SiloTitle
    let profile: SiloClient.ProfileIdentity
    let isCurrent: ServerAdministrationClient.CurrentScope
    @Environment(\.dismiss) private var dismiss
    @State private var mode = SiloClient.MetadataRefreshMode.quick
    @State private var operation: Task<Void, Never>?
    @State private var accepted = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                if isCurrent() {
                    Section {
                        Picker("Refresh Mode", selection: $mode) {
                            Text("Quick").tag(SiloClient.MetadataRefreshMode.quick)
                            Text("Complete").tag(SiloClient.MetadataRefreshMode.complete)
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("silo.metadata.refresh.mode")
                        .disabled(operation != nil || accepted)
                    } header: {
                        Text(title.title)
                    } footer: {
                        Text(mode == .quick
                             ? "Scan for new and changed files."
                             : "Ask all configured providers to refresh the title’s metadata.")
                    }

                    Section {
                        if operation != nil { ProgressView("Requesting Refresh…") }
                        Button("Queue Refresh", action: submit)
                            .accessibilityIdentifier("silo.metadata.refresh.submit")
                            .disabled(operation != nil || accepted)
                    }
                }
            }
            .navigationTitle("Refresh Metadata")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("silo.metadata.refresh.cancel")
                        .disabled(operation != nil)
                }
            }
            .alert("Refresh Requested", isPresented: $accepted) {
                Button("Done") { dismiss() }
            } message: {
                Text("Silo accepted the job. Metadata will appear as the server updates the title.")
            }
            .alert("Couldn’t Request Refresh", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) { failure = nil }
            } message: {
                Text(failure ?? "")
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    private func submit() {
        guard operation == nil, !accepted, isCurrent() else { return }
        let requestedMode = mode
        operation = Task {
            defer { operation = nil }
            do {
                try await client.queueMetadataRefresh(title, mode: requestedMode, forProfile: profile, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                accepted = true
            } catch is CancellationError {
                return
            } catch SiloClientError.invalidResponse {
                guard isCurrent(), !Task.isCancelled else { return }
                failure = "Moonfin couldn’t confirm that Silo accepted the refresh job."
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
    }
}
