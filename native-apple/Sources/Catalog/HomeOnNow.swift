import SwiftUI

enum HomeOnNow {
    static let limit = 15

    struct Card: Identifiable, Hashable {
        let channel: LiveTVItem
        let program: LiveTVProgram

        var id: String { program.id }

        var airing: LiveTVGuideFocusDetails.Airing? {
            guard program.channelID == channel.id, !id.isEmpty, !channel.id.isEmpty,
                  let start = program.start, let end = program.end, start < end else { return nil }
            return .init(programID: id, channelID: channel.id, time: start..<end)
        }

        var carouselItem: MediaItem {
            MediaItem(id: id, name: program.title, type: "LiveTvProgram", overview: program.overview)
        }

        func artwork(for imageType: NativeHomeRowImageType?) -> Artwork? {
            guard let airing else { return nil }
            let types: [LiveTVClient.ArtworkImageType] = switch imageType {
            case .none, .poster: [.primary]
            case .thumb: [.thumb, .backdrop, .primary]
            case .banner: [.banner, .thumb, .backdrop, .primary]
            }
            for type in types {
                let tag = type == .backdrop ? program.backdropImageTags?.first : program.imageTags?[type.rawValue]
                if let tag, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return Artwork(programID: airing.programID, channelID: airing.channelID, time: airing.time, type: type, tag: tag)
                }
            }
            return nil
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.channel.id == rhs.channel.id && lhs.id == rhs.id && lhs.program.start == rhs.program.start
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(channel.id)
            hasher.combine(id)
            hasher.combine(program.start)
        }
    }

    struct Artwork: Hashable {
        let programID: String
        let channelID: String
        let time: Range<Date>
        let type: LiveTVClient.ArtworkImageType
        let tag: String
    }

    struct Selection: Hashable {
        let scope: HomeLiveTV.Scope
        let card: Card
    }

    enum Unavailable: Error {
        case profile, lineup, airing
    }

    static func supports(_ kind: ServerKind) -> Bool {
        kind == .jellyfin || kind == .emby
    }

    static func cards(channels: [LiveTVItem], recommendations: [LiveTVProgram], at now: Date) -> [Card] {
        let channelsByID = Dictionary(grouping: channels, by: \.id)
        let window = recommendations.prefix(limit)
        let programsByID = Dictionary(grouping: window, by: \.id)
        var seen = Set<String>()
        return window.compactMap { program in
            guard !program.id.isEmpty, program.isAiring(at: now),
                  let channelID = program.channelID, !channelID.isEmpty,
                  let matches = channelsByID[channelID], matches.count == 1, let channel = matches.first,
                  programsByID[program.id]?.allSatisfy({ $0.channelID == channelID && $0.start == program.start }) == true,
                  matchesCurrent(program, on: channel, at: now),
                  seen.insert(program.id).inserted else { return nil }
            return Card(channel: channel, program: program)
        }
    }

    @MainActor
    static func validatedChannel(
        for card: Card, authorized: () -> Bool,
        channels: () async throws -> [LiveTVItem],
        programs: (String, Date) async throws -> [LiveTVProgram],
        now: () -> Date = { .now }
    ) async throws -> LiveTVItem {
        try Task.checkCancellation()
        guard authorized() else { throw Unavailable.profile }
        guard !card.program.id.isEmpty, !card.channel.id.isEmpty, card.program.channelID == card.channel.id,
              card.program.isAiring(at: now()) else { throw Unavailable.airing }
        let lineup = try await channels()
        try Task.checkCancellation()
        guard authorized() else { throw Unavailable.profile }
        let matches = lineup.filter { $0.id == card.channel.id }
        guard matches.count == 1, let channel = matches.first else { throw Unavailable.lineup }
        let guide = try await programs(channel.id, now())
        try Task.checkCancellation()
        guard authorized() else { throw Unavailable.profile }
        let checkedAt = now()
        let schedule = LiveTVOnNowSchedule(programs: guide, channelID: channel.id, at: checkedAt)
        guard card.program.isAiring(at: checkedAt), let current = schedule.current,
              current.id == card.id, current.start == card.program.start,
              matchesCurrent(card.program, on: channel, at: checkedAt) else { throw Unavailable.airing }
        return channel
    }

    @MainActor
    static func watch(_ selection: Selection, authorized: () -> Bool, tune: (LiveTVItem, ServerSession) -> Void) async throws {
        let session = selection.scope.session
        let client = LiveTVClient(session: session)
        let channel = try await validatedChannel(for: selection.card, authorized: authorized,
            channels: client.channels, programs: client.playerGuidePrograms(channelID:at:))
        try Task.checkCancellation()
        guard authorized() else { throw Unavailable.profile }
        tune(channel, session)
    }

    private static func matchesCurrent(_ program: LiveTVProgram, on channel: LiveTVItem, at now: Date) -> Bool {
        guard let current = channel.currentProgram else { return true }
        return current.id == program.id && current.start == program.start && current.isAiring(at: now)
            && (current.channelID == nil || current.channelID == channel.id)
    }
}

struct HomeOnNowShelf: View {
    let cards: [HomeOnNow.Card]
    let client: LiveTVClient
    let headingIdentifier: String
    let style: NativeHomeRowsStyle
    let imageType: NativeHomeRowImageType?
    let watching: Bool
    let authorizesArtwork: (HomeOnNow.Artwork, Bool) -> Bool
    let watch: (HomeOnNow.Card) -> Void
    let showDetails: (HomeOnNow.Card) -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: LiveTVGuideFocusDetails.Airing?

    private var selectedCard: HomeOnNow.Card? {
        guard let selection, selection.time.contains(.now) else { return nil }
        return cards.first { $0.airing == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On Now")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(headingIdentifier)
                .padding(.horizontal, CatalogLayout.inset)
            if style == .carousel {
                carousel
            } else if usesModernTouchLayout {
                HomeOnNowModernRow(cards: cards, expandedID: selectedCard?.id,
                                   widthScale: style.presentation(prefersWide: false, isAudio: false).widthScale) { card, height in
                    cardButton(card, height: height)
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                        ForEach(cards) { card in
                            cardButton(card, height: 78)
                                .frame(width: CatalogLayout.wideShelfWidth(sizeClass), alignment: .leading)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, CatalogLayout.inset)
                    #if os(tvOS)
                    .padding(.vertical, 10)
                    #endif
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }
        }
        .onChange(of: cards.map(\.airing)) { _, _ in
            if selectedCard == nil { selection = nil }
        }
        .onChange(of: style) { _, _ in selection = nil }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var carousel: some View {
        let scale = style.presentation(prefersWide: false, isAudio: false).widthScale
        let height = CatalogLayout.posterWidth(sizeClass) * scale * 3 / 2
        return NativeHomeMediaRow(items: cards, style: style, prefersWide: false, identifier: headingIdentifier,
                                  media: \.carouselItem, selectedPanelID: selectedCard?.id,
                                  carouselMetadata: { $0.channel.label }, carouselDidScroll: { selection = nil }) { card, _, _ in
            cardButton(card, height: height)
        }
    }

    private func cardButton(_ card: HomeOnNow.Card, height: CGFloat) -> some View {
        let selected = selectedCard?.id == card.id
        return Button { activate(card) } label: { tile(card, height: height, selected: selected) }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            #endif
            .disabled(watching)
            .accessibilityLabel(Text("\(card.program.title), \(card.channel.label)"))
            .accessibilityHint(selectionRequiresTap && !selected ? Text("Select") : Text("Watch Live"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("home.onNow.program." + card.id)
            .contextMenu {
                Button("Details", systemImage: "info.circle") { showDetails(card) }
            }
    }

    private var usesModernTouchLayout: Bool {
        #if os(iOS)
        style == .modern
        #else
        false
        #endif
    }

    private var selectionRequiresTap: Bool {
        #if os(iOS)
        style == .carousel || usesModernTouchLayout
        #else
        false
        #endif
    }

    private func artworkIsCurrent(_ artwork: HomeOnNow.Artwork, for card: HomeOnNow.Card) -> Bool {
        let expanded = usesModernTouchLayout && selectedCard?.id == card.id
        return card.artwork(for: expanded ? .thumb : imageType) == artwork && authorizesArtwork(artwork, expanded)
    }

    private func activate(_ card: HomeOnNow.Card) {
        if selectionRequiresTap {
            guard let airing = card.airing, airing.time.contains(.now) else { return }
            if selection != airing {
                selection = airing
                return
            }
            if usesModernTouchLayout { selection = nil }
        }
        watch(card)
    }

    private func tile(_ card: HomeOnNow.Card, height: CGFloat, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let logo = client.channelArtwork(card.channel)
            let desired = usesModernTouchLayout && selected ? NativeHomeRowImageType.thumb : imageType
            Group {
                if let artwork = card.artwork(for: desired), artworkIsCurrent(artwork, for: card) {
                    HomeOnNowArtworkView(client: client, artwork: artwork, logo: logo, height: height) {
                        artworkIsCurrent(artwork, for: card)
                    }
                    .id(artwork)
                } else {
                    LiveTVChannelLogo(url: logo, height: height)
                }
            }
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 13).strokeBorder(Color.accentColor, lineWidth: 2)
                        .accessibilityHidden(true)
                }
            }
            Text(card.program.title)
                .font(.headline)
                .lineLimit(2)
            Text(card.channel.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HomeOnNowModernRow<Tile: View>: View {
    let cards: [HomeOnNow.Card]
    let expandedID: String?
    let widthScale: CGFloat
    @ViewBuilder let tile: (HomeOnNow.Card, CGFloat) -> Tile

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewportWidth: CGFloat = 0

    var body: some View {
        let posterWidth = CatalogLayout.posterWidth(sizeClass) * widthScale
        let height = posterWidth * 3 / 2
        let available = max(posterWidth, viewportWidth - 2 * CatalogLayout.inset)
        let landscapeWidth = min(height * 16 / 9, available)
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.22)
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(cards) { card in
                        tile(card, height)
                            .frame(width: card.id == expandedID ? landscapeWidth : posterWidth, alignment: .leading)
                            .id(card.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CatalogLayout.inset)
                .animation(animation, value: expandedID)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
            .onChange(of: expandedID) { _, id in
                guard let id else { return }
                withAnimation(animation) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

private struct HomeOnNowArtworkView: View {
    let client: LiveTVClient
    let artwork: HomeOnNow.Artwork
    let logo: URL?
    let height: CGFloat
    let isCurrent: () -> Bool

    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image, artwork.time.contains(.now), isCurrent() {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .background(.quaternary, in: .rect(cornerRadius: 13))
                    .clipShape(.rect(cornerRadius: 13))
                    .accessibilityHidden(true)
            } else {
                LiveTVChannelLogo(url: logo, height: height)
            }
        }
        .task {
            image = nil
            guard let loaded = try? await client.onNowArtwork(for: artwork, isCurrent: isCurrent),
                  !Task.isCancelled, artwork.time.contains(.now), isCurrent() else { return }
            image = loaded
            do { try await Task.sleep(for: .seconds(max(0, artwork.time.upperBound.timeIntervalSinceNow))) }
            catch { return }
            image = nil
        }
    }
}

struct HomeOnNowProgramDetails: View {
    let selection: HomeOnNow.Selection
    let authorized: () -> Bool
    let tune: (LiveTVItem, ServerSession) -> Void

    @State private var request: Task<Void, Never>?
    @State private var unavailable = false

    private var client: LiveTVClient { .init(session: selection.scope.session) }

    var body: some View {
        LiveTVProgramView(client: client, program: selection.card.program, tune: watch,
                          allowsRecording: false, watchInProgress: request != nil,
                          watchAccessibilityIdentifier: "home.onNow.watch")
            .onDisappear { request?.cancel() }
            .modifier(HomeOnNowUnavailableAlert(shown: $unavailable))
    }

    private func watch() {
        guard request == nil else { return }
        request = Task {
            defer { request = nil }
            do {
                try await HomeOnNow.watch(selection, authorized: authorized, tune: tune)
            } catch where Task.isCancelled {
                return
            } catch {
                unavailable = true
            }
        }
    }
}

struct HomeOnNowUnavailableAlert: ViewModifier {
    @Binding var shown: Bool

    func body(content: Content) -> some View {
        content.alert("Couldn’t Watch Live", isPresented: $shown) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The schedule or channel lineup may have changed. Check Home for the current airing.")
        }
    }
}
