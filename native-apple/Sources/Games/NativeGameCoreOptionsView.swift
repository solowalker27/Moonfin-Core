import SwiftUI

struct NativeGameCoreOptionsView: View {
    let options: [NativeGameCoreOption]
    let saving: Bool
    let message: String?
    let apply: (String, String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(options) { option in
                        NavigationLink(value: option.id) {
                            LabeledContent(option.label, value: option.current)
                        }
                        .accessibilityValue(option.current)
                        .accessibilityIdentifier("games.coreOption.\(option.id)")
                    }
                } footer: {
                    if let message {
                        Text(message)
                    } else {
                        Text("Some changes take effect the next time you start this game.")
                    }
                }
            }
            .navigationTitle("Core Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("games.closeCoreSettings")
                }
            }
            .navigationDestination(for: String.self) { id in
                if let option = options.first(where: { $0.id == id }) { choices(for: option) }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func choices(for option: NativeGameCoreOption) -> some View {
        List(option.choices, id: \.self) { value in
            Button {
                Task {
                    await apply(option.id, value)
                    if path.last == option.id { path.removeLast() }
                }
            } label: {
                HStack {
                    Text(value)
                    Spacer()
                    if value == option.current { Image(systemName: "checkmark") }
                }
            }
            .accessibilityAddTraits(value == option.current ? .isSelected : [])
            .accessibilityIdentifier("games.coreChoice.\(value)")
            .disabled(saving)
        }
        .navigationTitle(option.label)
    }
}
