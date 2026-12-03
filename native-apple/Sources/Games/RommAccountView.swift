import SwiftUI
#if os(tvOS)
import CoreImage.CIFilterBuiltins
#endif

struct RommAccountView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: RommAccountModel
    @State private var confirmsUnlink = false
    #if os(tvOS)
    @FocusState private var actionFocused: Bool
    #endif

    init(client: MoonbaseGamesClient) {
        _model = State(initialValue: RommAccountModel(client: client))
    }

    var body: some View {
        GameAccess {
            Form {
                if let account = model.account {
                    status(account)
                    if let failure = model.failure {
                        Section { Text(failure).foregroundStyle(.secondary) }
                    }
                } else if let failure = model.failure {
                    Section {
                        Text(failure)
                        Button("Try Again", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                            .disabled(model.busy)
                    }
                } else {
                    Section { ProgressView("Checking RomM") }
                }
            }
            .navigationTitle("RomM Account")
            .task { await model.refresh() }
            .task(id: scenePhase == .active ? model.account?.pending : nil) {
                guard let challenge = model.account?.pending, scenePhase == .active else { return }
                while !Task.isCancelled, model.account?.pending == challenge {
                    do {
                        try await Task.sleep(for: challenge.pollInterval)
                        await model.check(challenge)
                    } catch {
                        return
                    }
                }
            }
            .alert("Unlink RomM?", isPresented: $confirmsUnlink) {
                Button("Unlink", role: .destructive) { Task { await model.unlink() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Moonbase will use its shared RomM credentials where available.")
            }
            #if os(tvOS)
            .defaultFocus($actionFocused, true)
            .onChange(of: model.account?.linked) { _, _ in actionFocused = true }
            .onChange(of: model.account?.pending) { _, _ in actionFocused = true }
            #endif
        }
    }

    @ViewBuilder
    private func status(_ account: RommAccount) -> some View {
        if !account.available {
            Section { Text("This server doesn’t offer RomM account linking.") }
        } else if account.linked {
            Section {
                if let username = account.username, !username.isEmpty {
                    Label("Linked as \(username)", systemImage: "checkmark.circle")
                } else {
                    Label("RomM Account Linked", systemImage: "checkmark.circle")
                }
                Button("Unlink", systemImage: "link.badge.minus", role: .destructive) { confirmsUnlink = true }
                    .disabled(model.busy)
                    .accessibilityIdentifier("romm.unlink")
                    #if os(tvOS)
                    .focused($actionFocused)
                    #endif
            }
        } else if let challenge = account.pending {
            Section {
                Text(challenge.userCode)
                    .font(.largeTitle.monospaced().bold())
                    .accessibilityIdentifier("romm.code")
                #if os(tvOS)
                Text(challenge.verificationURL.absoluteString)
                RommApprovalQR(url: challenge.approvalURL)
                #else
                Link(destination: challenge.approvalURL) {
                    Label("Open RomM", systemImage: "arrow.up.right.square")
                }
                #endif
                ProgressView("Waiting for Approval")
                Button("Cancel Link", role: .cancel) { Task { await model.unlink() } }
                    .disabled(model.busy)
                    .accessibilityIdentifier("romm.cancel")
                    #if os(tvOS)
                    .focused($actionFocused)
                    #endif
            } header: {
                Text("Approve in RomM")
            } footer: {
                Text("Use this code to approve your account in RomM.")
            }
        } else {
            Section {
                if let message = linkMessage(account.error) {
                    Text(message).foregroundStyle(.secondary)
                }
                Button("Link RomM Account", systemImage: "link") { Task { await model.start() } }
                    .disabled(model.busy)
                    .accessibilityIdentifier("romm.link")
                    #if os(tvOS)
                    .focused($actionFocused)
                    #endif
            } footer: {
                Text("Use your own RomM library and permissions with this Moonfin profile.")
            }
        }
    }

    private func linkMessage(_ failure: String?) -> String? {
        switch failure {
        case "expired": "The approval code expired. Start a new link."
        case "denied": "RomM declined the link."
        case "unreachable": "Moonbase couldn’t reach RomM."
        default: nil
        }
    }
}

#if os(tvOS)
private struct RommApprovalQR: View {
    let url: URL

    var body: some View {
        let filter = CIFilter.qrCodeGenerator()
        let _ = filter.message = Data(url.absoluteString.utf8)
        if let output = filter.outputImage,
           let image = CIContext().createCGImage(output, from: output.extent) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 228, height: 228)
                .padding(12)
                .background(.white)
                .accessibilityLabel("RomM approval QR code")
        }
    }
}
#endif
