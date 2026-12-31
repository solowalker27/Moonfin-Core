import SwiftUI

struct JellyfinDetailSections {
    enum Section: String, CaseIterable, Identifiable {
        case cast, crew, studios, extras, collections, moreLikeThis, reviews, missingCollectionMovies

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .cast: "Cast"
            case .crew: "Directors and Writers"
            case .studios: "Studios"
            case .extras: "Extras"
            case .collections: "Collections"
            case .moreLikeThis: "More Like This"
            case .reviews: "Reviews"
            case .missingCollectionMovies: "Missing Collection Movies"
            }
        }
    }

    struct Viewer: Equatable {
        let session: ServerSession
        let revision: UUID

        @MainActor
        init?(accounts: Accounts?, session: ServerSession?, restricted: Bool) {
            #if os(iOS)
            guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
            #endif
            guard !restricted, let accounts, !accounts.kidsMode.isEnabled,
                  let session, session.kind == .jellyfin, !session.token.isEmpty, accounts.active == session else { return nil }
            self.session = session
            revision = accounts.activeProfileRevision
        }
    }

    struct Visibility {
        static let all = Visibility(hidden: [])
        fileprivate let hidden: Set<String>

        func shows(_ section: Section) -> Bool { !hidden.contains(section.rawValue) }

        func people(_ credits: [MediaItem.Person]) -> [MediaItem.Person] {
            credits.filter { credit in
                switch credit.type?.lowercased() {
                case "actor", "gueststar": shows(.cast)
                case "director", "writer": shows(.crew)
                default: true
                }
            }
        }
    }

    struct Preferences {
        static let storageKey = "jellyfinDetailSectionsByAccount"
        private var values: [String: Set<String>]

        init(data: Data = Data()) {
            values = (try? JSONDecoder().decode([String: Set<String>].self, from: data)) ?? [:]
        }

        var data: Data { (try? JSONEncoder().encode(values)) ?? Data() }

        func visibility(accountID: String) -> Visibility { Visibility(hidden: values[accountID] ?? []) }

        mutating func setVisible(_ visible: Bool, section: Section, accountID: String) {
            var hidden = values[accountID] ?? []
            if visible { hidden.remove(section.rawValue) }
            else { hidden.insert(section.rawValue) }
            values[accountID] = hidden.isEmpty ? nil : hidden
        }
    }
}

struct JellyfinDetailSectionsSettings: View {
    let owner: JellyfinDetailSections.Viewer
    let isCurrent: @MainActor () -> Bool
    @AppStorage(JellyfinDetailSections.Preferences.storageKey) private var preferencesData = Data()
    #if os(iOS)
    @State private var capableViewer: JellyfinDetailSections.Viewer?
    @State private var seerrViewer: JellyfinDetailSections.Viewer?
    #endif

    private var preference: JellyfinDetailSections.Visibility {
        JellyfinDetailSections.Preferences(data: preferencesData).visibility(accountID: owner.session.accountID)
    }

    var body: some View {
        Form {
            if isCurrent() {
                ForEach(JellyfinDetailSections.Section.allCases.filter(isAvailable)) { section in
                    Toggle(section.title, isOn: Binding(get: { preference.shows(section) }, set: { visible in
                        guard isCurrent(), isAvailable(section) else { return }
                        var settings = JellyfinDetailSections.Preferences(data: preferencesData)
                        settings.setVisible(visible, section: section, accountID: owner.session.accountID)
                        preferencesData = settings.data
                    }))
                    .accessibilityIdentifier("settings.details-sections.\(section.id)")
                }
            }
        }
        .navigationTitle("Details Sections")
        #if os(iOS)
        .task(id: owner.revision) {
            capableViewer = nil
            guard isCurrent(), await TitleReviewClient(server: MediaServer(session: owner.session)).supportsJellyfinReviews(),
                  !Task.isCancelled, isCurrent() else { return }
            capableViewer = owner
        }
        .task(id: owner.revision) {
            seerrViewer = nil
            let client = SeerrClient(server: MediaServer(session: owner.session))
            guard let _ = try? await client.confirmedJellyfinSeerrUser(isCurrent: isCurrent),
                  !Task.isCancelled, isCurrent() else { return }
            seerrViewer = owner
        }
        #endif
    }

    private func isAvailable(_ section: JellyfinDetailSections.Section) -> Bool {
        #if os(tvOS)
        switch section {
        case .cast, .crew, .studios, .extras, .moreLikeThis: true
        case .collections, .reviews, .missingCollectionMovies: false
        }
        #else
        switch section {
        case .reviews: capableViewer == owner
        case .missingCollectionMovies:
            seerrViewer == owner && !SeerrAccountState.shared.blocks(
                SeerrAccountScope(session: owner.session, companion: nil)
            )
        default: true
        }
        #endif
    }
}
