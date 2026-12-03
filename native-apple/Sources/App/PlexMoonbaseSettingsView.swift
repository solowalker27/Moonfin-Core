import SwiftUI

struct PlexMoonbaseSettingsView: View {
    let account: ServerSession
    let accounts: Accounts
    @State private var address = ""
    @State private var error: String?
    @State private var saved = false

    private var suggested: URL? { PlexMoonbaseEndpoint.suggested(for: account.baseURL) }

    var body: some View {
        Form {
            Section {
                TextField("Companion Address", text: Binding(get: { address }, set: changeAddress))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if let suggested {
                    Button("Use Suggested Address", systemImage: "network") { changeAddress(suggested.absoluteString) }
                }
                Button("Save Address", systemImage: "checkmark", action: save)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if accounts.plexMoonbaseEndpoint(for: account) != nil {
                    Button("Remove Address", role: .destructive) { store(nil) }
                }
            } footer: {
                Text("Moonfin uses this address for Moonbase profile PINs on this Plex server. Use an HTTPS address when connecting outside your local network.")
            }
            if let error {
                Text(error).foregroundStyle(.red)
            } else if saved {
                Text("Moonbase address saved.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Moonbase Address")
        .onAppear { address = accounts.plexMoonbaseEndpoint(for: account)?.baseURL.absoluteString ?? "" }
    }

    private func changeAddress(_ value: String) {
        address = value
        error = nil
        saved = false
    }

    private func save() {
        do {
            store(try PlexMoonbaseEndpoint(address))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func store(_ endpoint: PlexMoonbaseEndpoint?) {
        do {
            try accounts.setPlexMoonbaseEndpoint(endpoint, for: account)
            address = endpoint?.baseURL.absoluteString ?? ""
            error = nil
            saved = endpoint != nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
