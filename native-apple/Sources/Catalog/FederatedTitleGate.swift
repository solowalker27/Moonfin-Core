import SwiftUI

struct FederatedTitleGate: ViewModifier {
    let accounts: Accounts
    let tab: FederatedSearch.DestinationTab
    @Binding var selection: FederatedSearch.Hit?
    @State private var pinRequest: FederatedSearch.Hit?
    @State private var openError: String?
    @State private var opening: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Switch Server", isPresented: Binding(
                get: { selection != nil },
                set: { if !$0 { selection = nil } }
            ), titleVisibility: .visible, presenting: selection) { hit in
                Button("Open on \(hit.session.serverName)") { open(hit) }
            } message: { hit in
                Text("Open \(hit.item.name) using the profile on \(hit.session.serverName).")
            }
            .sheet(item: $pinRequest) { hit in
                AccountPINUnlockView(account: hit.session, accounts: accounts, authorize: {
                    try await accounts.openFederatedSearchHit(hit, pin: $0, tab: tab)
                }) {
                    pinRequest = nil
                }
            }
            .alert("Couldn’t Open Title", isPresented: Binding(
                get: { openError != nil },
                set: { if !$0 { openError = nil } }
            )) {
                Button("OK", role: .cancel) { openError = nil }
            } message: {
                Text(openError ?? "")
            }
            .onDisappear { opening?.cancel() }
    }

    private func open(_ hit: FederatedSearch.Hit) {
        guard opening == nil else { return }
        opening = Task {
            defer { opening = nil }
            do {
                if try await accounts.openFederatedSearchHit(hit, tab: tab) == .required { pinRequest = hit }
            } catch where Task.isCancelled {
            } catch {
                openError = error.localizedDescription
            }
        }
    }
}
