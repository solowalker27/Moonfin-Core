import SwiftUI

struct FederatedTitleGate: ViewModifier {
    let accounts: Accounts
    let tab: FederatedSearch.DestinationTab
    @Binding var selection: FederatedSearch.TitleSelection?
    @State private var pinRequest: FederatedSearch.TitleSelection?
    @State private var openError: String?
    @State private var opening: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Switch Server", isPresented: Binding(
                get: { selection != nil },
                set: { if !$0 { selection = nil } }
            ), titleVisibility: .visible, presenting: selection) { request in
                if request.playsOnOpen {
                    Button("Play on \(request.hit.session.serverName)") { open(request) }
                } else {
                    Button("Open on \(request.hit.session.serverName)") { open(request) }
                }
            } message: { request in
                Text("Open \(request.hit.item.name) using the profile on \(request.hit.session.serverName).")
            }
            .sheet(item: $pinRequest) { request in
                AccountPINUnlockView(account: request.hit.session, accounts: accounts, authorize: {
                    try await accounts.openFederatedTitle(request, pin: $0, tab: tab)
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

    private func open(_ request: FederatedSearch.TitleSelection) {
        guard opening == nil else { return }
        opening = Task {
            defer { opening = nil }
            do {
                if try await accounts.openFederatedTitle(request, tab: tab) == .required { pinRequest = request }
            } catch where Task.isCancelled {
            } catch {
                openError = error.localizedDescription
            }
        }
    }
}
