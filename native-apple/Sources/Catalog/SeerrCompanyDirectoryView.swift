import SwiftUI

struct SeerrCompanyDirectoryView: View {
    let kind: SeerrCompanyKind
    let navigation: SeerrTitleNavigation

    var body: some View {
        List(kind.companies) { company in
            NavigationLink {
                SeerrPagedTitlesView(title: company.name, navigation: navigation, kind: kind.mediaKind,
                                     moreIdentifier: "seerr.company.more") { page in
                    .companyBrowse(kind: kind, providerID: company.providerID, page: page)
                }
            } label: {
                HStack(spacing: 14) {
                    AsyncImage(url: company.logoURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else {
                            Image(systemName: kind.symbol)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: CatalogLayout.gridMinimum * 0.40, height: CatalogLayout.gridMinimum * 0.23)
                    .accessibilityHidden(true)
                    Text(company.name)
                }
            }
            .accessibilityIdentifier("seerr.company.\(company.id)")
        }
        .navigationTitle(kind.title)
    }
}
