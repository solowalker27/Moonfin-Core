import SwiftUI

struct NativeGameDownloadsView: View {
    let accountID: String
    @State private var entries: [NativeDownloadedGame]?
    @State private var pending: Removal?
    @State private var confirmationPresented = false
    @State private var removing = false
    @State private var failure: String?

    private let store = NativeGameDownloads.shared

    private enum Removal {
        case one(NativeDownloadedGame)
        case all

        var message: LocalizedStringKey {
            switch self {
            case .one(let entry): "Remove \(entry.title) from this device?"
            case .all: "Remove all downloaded games for this profile?"
            }
        }
    }

    var body: some View {
        GameAccess {
            Group {
                if let entries {
                    if entries.isEmpty {
                        ContentUnavailableView("No Downloaded Games", systemImage: "gamecontroller")
                    } else {
                        inventory(entries)
                    }
                } else if let failure {
                    ContentUnavailableView {
                        Label("Downloads Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Downloaded Games")
            .alert("Remove Download?", isPresented: $confirmationPresented, presenting: pending) { removal in
                Button("Remove", role: .destructive) { Task { await remove(removal) } }
                Button("Cancel", role: .cancel) {}
            } message: { removal in
                Text(removal.message)
            }
            .task(id: accountID) { await load() }
        }
    }

    private func inventory(_ entries: [NativeDownloadedGame]) -> some View {
        List {
            if let failure {
                Text(failure).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Storage Used", value: sizeLabel(entries.reduce(0) { $0 + $1.bytes }))
            }
            Section {
                ForEach(entries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title)
                            Text([entry.system, sizeLabel(entry.bytes)].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove \(entry.title)", systemImage: "trash", role: .destructive) {
                            confirm(.one(entry))
                        }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("games.download.remove.\(entry.gameID)")
                    }
                }
            }
            Section {
                Button("Remove All Downloaded Games", systemImage: "trash", role: .destructive) { confirm(.all) }
            }
        }
        .disabled(removing)
    }

    private func confirm(_ removal: Removal) {
        pending = removal
        confirmationPresented = true
    }

    private func load() async {
        failure = nil
        do {
            entries = try await store.entries(accountID: accountID)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func remove(_ removal: Removal) async {
        removing = true
        defer { removing = false }
        do {
            switch removal {
            case .one(let entry): try await store.remove(entry.id, accountID: accountID)
            case .all: try await store.removeAll(accountID: accountID)
            }
            await load()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func sizeLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
