import SwiftUI

struct TitleReviewsShelf: View {
    let reviews: [TitleReview]
    @State private var selected: TitleReview?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var cardWidth: CGFloat {
        #if os(tvOS)
        380
        #else
        sizeClass == .regular ? 320 : 260
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reviews")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(reviews.enumerated()), id: \.offset) { index, review in
                        Button {
                            selected = review
                        } label: {
                            reviewCard(review)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("detail.review.\(index)")
                    }
                }
                .padding(.horizontal, CatalogLayout.inset)
                .padding(.vertical, 3)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("detail.reviews")
        .sheet(item: $selected) { review in
            NavigationStack { TitleReviewReader(review: review) }
        }
    }

    private func reviewCard(_ review: TitleReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TitleReviewByline(review: review)
            Text(review.teaser)
                .font(.subheadline)
                .lineLimit(4)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(width: cardWidth, alignment: .topLeading)
        .frame(minHeight: 140, alignment: .topLeading)
        .background(.thinMaterial, in: .rect(cornerRadius: 18))
    }
}

private struct TitleReviewReader: View {
    @Environment(\.dismiss) private var dismiss
    let review: TitleReview

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TitleReviewByline(review: review)
                #if os(iOS)
                Text(review.body).textSelection(.enabled)
                if let pageURL = review.pageURL {
                    Link(destination: pageURL) {
                        Label("Read on TMDB", systemImage: "arrow.up.right")
                    }
                    .accessibilityIdentifier("detail.review.source")
                }
                #else
                Text(review.teaser)
                #endif
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        #if os(tvOS)
        .focusable()
        #endif
        .navigationTitle("Review")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        }
    }
}

private struct TitleReviewByline: View {
    let review: TitleReview

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: review.avatarURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Text(String(review.displayAuthor.prefix(1)).uppercased())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.fill.secondary)
            }
            .frame(width: 34, height: 34)
            .clipShape(.circle)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(review.displayAuthor).font(.headline).lineLimit(1)
                if review.rating != nil || review.date != nil {
                    Text(metadata).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var metadata: String {
        [
            review.rating.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) / 10" },
            review.date?.formatted(date: .abbreviated, time: .omitted)
        ].compactMap { $0 }.joined(separator: " · ")
    }
}
