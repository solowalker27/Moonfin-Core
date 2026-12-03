import SwiftUI

struct AccountPINUnlockView: View {
    let account: ServerSession
    let accounts: Accounts
    let onUnlock: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(account.userName) {
                    SecureField("Four-digit PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("profilePIN.verify")
                    Button("Unlock", systemImage: "lock.open", action: unlock)
                        .disabled(!AccountPINKeychain.isValid(pin))
                }
                if let message {
                    Text(message).foregroundStyle(.red)
                }
            }
            .navigationTitle("Unlock Profile")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }

    private func unlock() {
        defer { pin = "" }
        do {
            let outcome = try accounts.unlockSaved(account, pin: pin)
            message = outcome.message
            if outcome == .accepted { onUnlock() }
        } catch {
            message = error.localizedDescription
        }
    }
}

struct AccountPINSettingsView: View {
    let account: ServerSession
    let pins: AccountPINKeychain

    @State private var enabled: Bool?
    @State private var current = ""
    @State private var next = ""
    @State private var confirmation = ""
    @State private var message: String?

    var body: some View {
        Form {
            if let enabled {
                Section {
                    if enabled {
                        SecureField("Current PIN", text: $current)
                            .keyboardType(.numberPad)
                    }
                    SecureField("New PIN", text: $next)
                        .keyboardType(.numberPad)
                    SecureField("Confirm New PIN", text: $confirmation)
                        .keyboardType(.numberPad)
                    Button(enabled ? "Change PIN" : "Set PIN", systemImage: "lock") { save(next) }
                        .disabled(!AccountPINKeychain.isValid(next) || next != confirmation ||
                                  (enabled && !AccountPINKeychain.isValid(current)))
                    if enabled {
                        Button("Remove PIN", systemImage: "lock.open", role: .destructive) { save(nil) }
                            .disabled(!AccountPINKeychain.isValid(current))
                    }
                } footer: {
                    Text("Require a four-digit PIN to open this saved profile on this device.")
                }
            }
            if let message {
                Text(message).foregroundStyle(.red)
            }
        }
        .navigationTitle("Profile PIN")
        .onAppear(perform: refresh)
    }

    private func refresh() {
        do {
            enabled = try pins.hasPIN(for: account)
        } catch {
            enabled = nil
            message = error.localizedDescription
        }
    }

    private func save(_ pin: String?) {
        do {
            let outcome = try pins.update(pin, currentPIN: enabled == true ? current : nil, for: account)
            message = outcome.message
            current = ""
            if outcome == .accepted {
                next = ""
                confirmation = ""
                refresh()
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
