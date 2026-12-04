import SwiftUI

enum TitleStudios {
    static func browseItems(from title: MediaItem) -> [MediaItem] {
        var seenNames = Set<String>()
        var seenIDs = Set<String>()
        return (title.studios ?? []).compactMap { studio in
            let name = studio.name
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seenNames.insert(name).inserted else { return nil }
            let id = studio.id.flatMap { $0.isEmpty ? nil : $0 } ?? "studio-name:\(name)"
            guard seenIDs.insert(id).inserted else { return nil }
            return MediaItem(id: id, name: name, type: "Studio")
        }
    }
}

struct TitleStudioLinks: View {
    let studios: [MediaItem]
    var showsHeading = false
    let open: (MediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeading {
                Text("Studios")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(studios) { studio in
                Button { open(studio) } label: {
                    HStack {
                        Label(studio.name, systemImage: "building.2")
                        Spacer(minLength: 12)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                #if os(tvOS)
                .buttonStyle(.card)
                #else
                .buttonStyle(.bordered)
                #endif
            }
        }
        .padding(.horizontal, CatalogLayout.inset)
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
