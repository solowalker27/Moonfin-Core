import SwiftUI

enum NativeHomeRowImageType: String, CaseIterable, Identifiable {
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
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    var body: some View {
        List(rows) { row in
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
        .navigationTitle("Image Type per Row")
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
