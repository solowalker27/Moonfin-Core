import SwiftUI

struct PersonalRatingButton: View {
    let catalog: CatalogModel
    let item: MediaItem
    let session: ServerSession

    @AppStorage(PersonalRatingPreferences.storageKey) private var data = Data()
    @State private var editing = false
    @Environment(\.kidsModePolicy) private var kidsModePolicy

    private var style: PersonalRatingPreferences.Style {
        PersonalRatingPreferences(data: data).style(accountID: session.accountID)
    }

    private var rating: TitlePersonalRating { catalog.personalRating(for: item) }

    private var symbol: String {
        switch style {
        case .thumbs: rating.likes.map { $0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill" } ?? "hand.thumbsup"
        case .stars: rating.hasRating ? "star.fill" : "star"
        case .numeric: "number"
        }
    }

    private var accessibilityValue: String {
        if style != .thumbs, let score = rating.score {
            let scale = style == .stars ? 5 : 10
            let value = style == .stars ? score / 2 : score
            return "\(value.formatted()) out of \(scale)"
        }
        return rating.likes.map { $0 ? "Liked" : "Disliked" } ?? "Unrated"
    }

    var body: some View {
        Button("Rate Title", systemImage: symbol) { editing = true }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .accessibilityValue(accessibilityValue)
            .accessibilityIdentifier("detail.personal-rating")
            .sheet(isPresented: $editing) {
                if !kidsModePolicy.enabled {
                    PersonalRatingEditor(catalog: catalog, item: item, style: style)
                }
            }
            .onChange(of: kidsModePolicy.enabled) { _, enabled in
                if enabled { editing = false }
            }
    }
}

private struct PersonalRatingEditor: View {
    let catalog: CatalogModel
    let item: MediaItem
    let style: PersonalRatingPreferences.Style

    @Environment(\.dismiss) private var dismiss
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var draft = 0.0
    @State private var ready = false
    @State private var saving = false
    @State private var loadError: String?
    @State private var saveError: String?

    private var rating: TitlePersonalRating { catalog.personalRating(for: item) }

    var body: some View {
        NavigationStack {
            Group {
                if let loadError {
                    ContentUnavailableView("Personal Ratings Unavailable", systemImage: "star.slash", description: Text(loadError))
                } else if ready {
                    Form {
                        if style == .thumbs {
                            Section {
                                ratingButton("Like", image: "hand.thumbsup", selected: rating.likes == true, change: .thumb(true))
                                ratingButton("Dislike", image: "hand.thumbsdown", selected: rating.likes == false, change: .thumb(false))
                            }
                        } else {
                            Section {
                                #if os(tvOS)
                                HStack {
                                    Button("Decrease Rating", systemImage: "minus.circle") {
                                        draft = max(0, draft - 1)
                                    }
                                    .disabled(draft <= 0)
                                    Spacer()
                                    if style == .stars {
                                        Label("\((draft / 2).formatted()) out of 5 stars", systemImage: "star")
                                    } else {
                                        Text("\(draft.formatted()) out of 10")
                                    }
                                    Spacer()
                                    Button("Increase Rating", systemImage: "plus.circle") {
                                        draft = min(10, draft + 1)
                                    }
                                    .disabled(draft >= 10)
                                }
                                #else
                                Stepper(value: $draft, in: TitlePersonalRating.scoreRange, step: 1) {
                                    if style == .stars {
                                        Label("\((draft / 2).formatted()) out of 5 stars", systemImage: "star")
                                    } else {
                                        Text("\(draft.formatted()) out of 10")
                                    }
                                }
                                #endif
                                Button("Save Rating") { submit(.score(draft)) }
                                    .disabled(rating.score == draft)
                            }
                        }
                        if rating.hasRating {
                            Section {
                                Button("Clear Rating", role: .destructive) { submit(.clear) }
                            }
                        }
                    }
                    .disabled(saving)
                } else {
                    ProgressView("Loading Rating")
                }
            }
            .navigationTitle("Your Rating")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .task { await prepare() }
        .alert("Couldn’t Save Rating", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func ratingButton(_ title: LocalizedStringKey, image: String, selected: Bool,
                              change: TitlePersonalRating.Change) -> some View {
        Button { submit(change) } label: {
            HStack {
                Label(title, systemImage: selected ? "\(image).fill" : image)
                Spacer()
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func prepare() async {
        do {
            try await catalog.loadPersonalRatings()
            guard !Task.isCancelled, !kidsModePolicy.enabled else { return }
            draft = rating.score ?? 0
            ready = true
        } catch where Task.isCancelled {
        } catch MediaServerError.http(404) {
            loadError = "This server doesn’t provide personal ratings."
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func submit(_ change: TitlePersonalRating.Change) {
        guard !saving, !kidsModePolicy.enabled else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await catalog.updatePersonalRating(for: item, change: change)
                dismiss()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}
