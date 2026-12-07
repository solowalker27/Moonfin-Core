import SwiftUI

struct AccountPINUnlockView: View {
    let account: ServerSession
    let accounts: Accounts
    var credentialsAreFresh = false
    var authorize: ((String) async throws -> AccountPINOutcome)?
    let onUnlock: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section(account.userName) {
                    SecureField("Four-digit PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("profilePIN.verify")
                    Button("Unlock", systemImage: "lock.open", action: unlock)
                        .disabled(!AccountPINKeychain.isValid(pin) || operation != nil)
                }
                if operation != nil { ProgressView("Checking PIN…") }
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
        .onDisappear { operation?.cancel() }
    }

    private func unlock() {
        guard operation == nil else { return }
        let entered = pin
        pin = ""
        message = nil
        operation = Task {
            defer { operation = nil }
            do {
                let outcome: AccountPINOutcome
                if let authorize {
                    outcome = try await authorize(entered)
                } else {
                    outcome = try await accounts.unlockSaved(account, pin: entered, credentialsAreFresh: credentialsAreFresh)
                }
                message = outcome.message
                if outcome == .accepted { onUnlock() }
            } catch where Task.isCancelled || error is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

struct AccountPasswordUnlockView: View {
    let account: ServerSession
    let accounts: Accounts
    let onUnlock: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var pin = ""
    @State private var renewal: Accounts.Renewal?
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if renewal == nil {
                        SecureField("Server Password", text: $password)
                            .textContentType(.password)
                            .accessibilityIdentifier("login.reauthenticate.password")
                    } else {
                        SecureField("Four-digit PIN", text: $pin)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("login.reauthenticate.pin")
                    }
                    Button(renewal == nil ? "Sign In" : "Unlock Profile", systemImage: "lock.open", action: signIn)
                        .disabled(operation != nil || (renewal != nil && !AccountPINKeychain.isValid(pin)))
                        .accessibilityIdentifier("login.reauthenticate.submit")
                } header: {
                    Text(account.userName)
                } footer: {
                    Text(account.serverName)
                }
                if operation != nil { ProgressView("Authenticating…") }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .navigationTitle("Sign In Again")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .onDisappear { operation?.cancel() }
    }

    private func signIn() {
        guard operation == nil else { return }
        let enteredPassword = password
        let enteredPIN = pin.isEmpty ? nil : pin
        password = ""
        pin = ""
        message = nil
        operation = Task {
            defer { operation = nil }
            do {
                let fresh: Accounts.Renewal
                if let renewal {
                    fresh = renewal
                } else {
                    fresh = try await accounts.renewSaved(account, password: enteredPassword)
                }
                let outcome = try await accounts.unlockRenewed(fresh, replacing: account, pin: enteredPIN)
                if outcome == .accepted { onUnlock() }
                else {
                    renewal = fresh
                    message = outcome.message
                }
            } catch where Task.isCancelled || error is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

struct AccountPINSettingsView: View {
    let account: ServerSession
    let accounts: Accounts

    @State private var enabled: Bool?
    @State private var current = ""
    @State private var next = ""
    @State private var confirmation = ""
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    private var gate: MoonbaseAccountPIN { accounts.moonbasePIN(for: account) }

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
                    Text("Require a four-digit PIN to open this saved profile. Moonbase keeps the PIN in sync across devices when it’s available.")
                }
                .disabled(operation != nil)
            }
            if operation != nil || (enabled == nil && message == nil) { ProgressView("Checking PIN…") }
            if let message {
                Text(message).foregroundStyle(.red)
            }
        }
        .navigationTitle("Profile PIN")
        .task(id: account) { await refresh() }
        .onDisappear { operation?.cancel() }
    }

    private func refresh() async {
        do {
            enabled = try await gate.isRequired()
        } catch where Task.isCancelled || error is CancellationError {
            return
        } catch {
            enabled = nil
            message = error.localizedDescription
        }
    }

    private func save(_ pin: String?) {
        guard operation == nil else { return }
        let currentPIN = enabled == true ? current : nil
        current = ""
        message = nil
        operation = Task {
            defer { operation = nil }
            do {
                let outcome = try await gate.update(pin, currentPIN: currentPIN)
                message = outcome.message
                if outcome == .accepted {
                    #if os(iOS)
                    accounts.profilePINPolicyChanged(for: account)
                    #endif
                    enabled = pin != nil
                    next = ""
                    confirmation = ""
                }
            } catch where Task.isCancelled || error is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
