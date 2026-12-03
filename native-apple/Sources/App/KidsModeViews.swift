import SwiftUI

extension EnvironmentValues {
    @Entry var kidsModePolicy = KidsModePolicy(enabled: false)
}

struct KidsModeSettingsView: View {
    let accounts: Accounts
    @State private var showingExit = false

    var body: some View {
        Form {
            Button("Exit Kids Mode", systemImage: "lock.open") { showingExit = true }
                .accessibilityIdentifier("settings.kids.exit")
                .disabled(accounts.kidsMode.lockedAccountID == nil)
        }
        .navigationTitle("Kids Mode")
        .sheet(isPresented: $showingExit) { KidsModePINSheet(accounts: accounts, accountID: nil) }
    }
}

struct KidsModePINSheet: View {
    let accounts: Accounts
    let accountID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var confirmation = ""
    @State private var message: String?

    private var activating: Bool { accountID != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(activating ? "Choose a PIN" : "Kids Mode PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("kids.pin")
                    if activating {
                        SecureField("Confirm PIN", text: $confirmation)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("kids.confirmation")
                    }
                    Button(activating ? "Turn On Kids Mode" : "Exit Kids Mode", action: submit)
                        .disabled(!AccountPINKeychain.isValid(pin) || (activating && pin != confirmation))
                        .accessibilityIdentifier("kids.submit")
                } footer: {
                    if activating { Text("This PIN unlocks the full app on this device. Your server’s content restrictions still apply.") }
                }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .navigationTitle(activating ? "Kids Mode" : "Exit Kids Mode")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }

    private func submit() {
        do {
            if let accountID {
                try accounts.enableKidsMode(for: accountID, pin: pin)
                dismiss()
            } else {
                let result = try accounts.kidsMode.exit(pin: pin)
                if result == .accepted { dismiss() }
                message = result.message
                pin = ""
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

struct KidsModeLockedProfileView: View {
    let accounts: Accounts
    @State private var route: Route?

    private enum Route: String, Identifiable {
        case profile, exit
        var id: Self { self }
    }

    private var account: ServerSession? {
        accounts.saved.first { $0.accountID == accounts.kidsMode.lockedAccountID }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let account {
                    Section(account.userName) {
                        Button("Unlock Profile", systemImage: "lock.open") { route = .profile }
                    }
                } else {
                    Text("The locked profile is unavailable on this device.")
                }
                Button("Exit Kids Mode", systemImage: "lock.open") { route = .exit }
                    .disabled(accounts.kidsMode.lockedAccountID == nil)
            }
            .navigationTitle("Kids Mode")
            .sheet(item: $route) { destination in
                switch destination {
                case .profile:
                    if let account {
                        AccountPINUnlockView(account: account, accounts: accounts) { route = nil }
                    }
                case .exit:
                    KidsModePINSheet(accounts: accounts, accountID: nil)
                }
            }
        }
    }
}
