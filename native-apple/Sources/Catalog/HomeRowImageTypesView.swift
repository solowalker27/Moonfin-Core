import SwiftUI

enum NativeHomeRowImageType: String, CaseIterable, Identifiable, Codable, Sendable {
    case poster, thumb, banner

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .poster: "Poster"
        case .thumb: "Thumbnail"
        case .banner: "Banner"
        }
    }

    var aspectRatio: CGFloat {
        switch self {
        case .poster: 2.0 / 3
        case .thumb: 16.0 / 9
        case .banner: 1000.0 / 185
        }
    }
}

struct HomeRowImageTypesView: View {
    let rows: [HomeLayoutEditor.Row]
    let accountID: String
    let allowsSync: Bool
    let retrySync: () -> Void
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    private var layout: HomeLayout { HomeLayout(data: layoutData) }

    var body: some View {
        List {
            if allowsSync || layout.syncsRowImages(accountID: accountID) {
                Section {
                    Toggle("Sync With Moonbase", isOn: syncEnabled)
                        .accessibilityIdentifier("home.imageTypes.sync")
                    if !layout.pendingMoonbaseRowImages(accountID: accountID).isEmpty {
                        Button("Retry Moonbase Sync", action: retrySync)
                            .accessibilityIdentifier("home.imageTypes.retry")
                            .disabled(!allowsSync)
                    }
                } footer: {
                    Text("Syncs supported Home rows with Moonbase. Individual library rows use this device’s settings.")
                }
            }
            ForEach(rows) { row in
                Picker(row.title, selection: imageType(for: row.id)) {
                    Text("Default").tag(NativeHomeRowImageType?.none)
                    ForEach(NativeHomeRowImageType.allCases) { type in
                        Text(type.title).tag(Optional(type))
                    }
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
                .accessibilityIdentifier("home.imageTypes.row.\(row.id)")
            }
        }
        .navigationTitle("Image Type per Row")
        .onAppear { if layout.syncsRowImages(accountID: accountID) { retrySync() } }
    }

    private var syncEnabled: Binding<Bool> {
        Binding(get: { layout.syncsRowImages(accountID: accountID) }, set: { enabled in
            var current = HomeLayout(data: layoutData)
            current.setSyncsRowImages(enabled, accountID: accountID)
            layoutData = current.data
        })
    }

    private func imageType(for row: String) -> Binding<NativeHomeRowImageType?> {
        Binding(get: {
            HomeLayout(data: layoutData).imageType(row: row, accountID: accountID)
        }, set: { type in
            var layout = HomeLayout(data: layoutData)
            layout.setImageType(type, row: row, accountID: accountID)
            layoutData = layout.data
        })
    }
}
