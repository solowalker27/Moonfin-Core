import SwiftUI

enum LiveTVChannelLineup {
    static func visible(_ channels: [LiveTVItem], query: String, favoritesOnly: Bool) -> [LiveTVItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return channels.filter { channel in
            (!favoritesOnly || channel.isFavorite) && (
                text.isEmpty || channel.name.localizedStandardContains(text)
                    || channel.channelNumber?.localizedStandardContains(text) == true
            )
        }
    }

    static func carouselScheduleIDs(_ channels: [LiveTVItem], focusedChannelID: String) -> [String] {
        let center = channels.firstIndex { $0.id == focusedChannelID } ?? 0
        let start = max(0, center - 3)
        let end = min(channels.count, center + 4)
        return channels[start..<end].map(\.id)
    }
}

#if os(tvOS)
private struct TVLiveChannelCarousel<Lineup: View>: View {
    let client: LiveTVClient
    let channels: [LiveTVItem]
    let currentChannelID: String
    let select: (LiveTVItem) -> Void
    @ViewBuilder let lineup: () -> Lineup

    @FocusState private var focusedChannel: String?
    @State private var scrollChannel: String?
    @State private var schedules: [String: LiveTVOnNowSchedule] = [:]
    @State private var scheduleDate = Date.now

    private let cardWidth: CGFloat = 440

    private var initialChannelID: String? {
        channels.first { $0.id == currentChannelID }?.id ?? channels.first?.id
    }

    var body: some View {
        let channelIDs = LiveTVChannelLineup.carouselScheduleIDs(channels,
            focusedChannelID: focusedChannel ?? initialChannelID ?? "")
        VStack(spacing: 24) {
            GeometryReader { geometry in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 32) {
                        ForEach(channels) { channel in
                            card(channel)
                                .id(channel.id)
                                .focused($focusedChannel, equals: channel.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, max(32, (geometry.size.width - cardWidth) / 2))
                }
                .scrollPosition(id: $scrollChannel, anchor: .center)
                .scrollIndicators(.hidden)
            }
            .frame(height: 344)
            .onAppear { scrollChannel = initialChannelID }
            .onChange(of: focusedChannel) { _, focused in
                if let focused { scrollChannel = focused }
            }

            NavigationLink {
                lineup()
            } label: {
                Label("All Channels", systemImage: "list.bullet")
            }
            .accessibilityIdentifier("playback.channels.all")
        }
        .defaultFocus($focusedChannel, initialChannelID)
        .task(id: channelIDs) { await loadSchedules(channelIDs) }
    }

    private func card(_ channel: LiveTVItem) -> some View {
        let isCurrent = channel.id == currentChannelID
        let schedule = schedules[channel.id]
        let current = schedule?.current ?? channel.currentProgram.flatMap { $0.isAiring(at: scheduleDate) ? $0 : nil }
        return Button { select(channel) } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    AsyncImage(url: client.channelArtwork(channel)) { phase in
                        if let image = phase.image { image.resizable().scaledToFit() }
                        else { Image(systemName: "tv").imageScale(.large) }
                    }
                    .frame(width: 62, height: 50)
                    .accessibilityHidden(true)
                    Text(channel.label).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    if channel.isFavorite {
                        Image(systemName: "heart.fill").accessibilityHidden(true)
                    }
                    if isCurrent {
                        Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                    }
                }
                if let current {
                    program(current, label: "On Now")
                    if let start = current.start, let end = current.end, start < end {
                        let duration = end.timeIntervalSince(start)
                        let elapsed = min(duration, max(0, scheduleDate.timeIntervalSince(start)))
                        ProgressView(value: elapsed, total: duration)
                            .accessibilityHidden(true)
                    }
                }
                if let next = schedule?.next {
                    program(next, label: "Up Next")
                }
                if current == nil, schedule?.next == nil {
                    Text("No Program Information").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(width: cardWidth, height: 238, alignment: .topLeading)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("playback.channel.carousel." + channel.id)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func program(_ program: LiveTVProgram, label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(program.title).font(.callout).lineLimit(1)
        }
    }

    private func loadSchedules(_ channelIDs: [String]) async {
        guard !channelIDs.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            while !Task.isCancelled {
                let now = Date.now
                let programs = (try? await client.guide(channelIDs: channelIDs, in: LiveTVGuideWindow(start: now))) ?? []
                try Task.checkCancellation()
                let received = Date.now
                let loaded = channelIDs.map { id in
                    (id, LiveTVOnNowSchedule(programs: programs, channelID: id, at: received))
                }
                schedules = Dictionary(uniqueKeysWithValues: loaded)
                scheduleDate = received
                let refresh = loaded.map { $0.1.refreshDate }.min() ?? received.addingTimeInterval(60)
                try await Task.sleep(for: .seconds(max(1, refresh.timeIntervalSinceNow)))
            }
        } catch {
            // Focus changes and dismissal cancel this window's request.
        }
    }
}
#endif

struct LiveTVChannelPicker: View {
    let client: LiveTVClient
    let currentChannelID: String
    #if os(tvOS)
    var closeOverlay: (() -> Void)? = nil
    #endif
    let onSelected: (LiveTVItem) -> Void

    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @FocusState private var focusedChannel: String?
    #endif
    @State private var channels: [LiveTVItem]?
    @State private var favoritesOnly = false
    @State private var query = ""
    @State private var reloadID = UUID()
    @State private var loadError: String?
    @State private var favoriteError: String?
    @State private var favoriteTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if let channels {
                    #if os(tvOS)
                    if channels.count > 1 {
                        TVLiveChannelCarousel(client: client, channels: channels,
                                              currentChannelID: currentChannelID, select: select) {
                            lineup(LiveTVChannelLineup.visible(channels, query: query, favoritesOnly: favoritesOnly))
                                .navigationTitle("All Channels")
                        }
                    } else {
                        lineup(LiveTVChannelLineup.visible(channels, query: query, favoritesOnly: favoritesOnly))
                    }
                    #else
                    lineup(LiveTVChannelLineup.visible(channels, query: query, favoritesOnly: favoritesOnly))
                    #endif
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Channels Unavailable", systemImage: "tv")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try Again") { reloadID = UUID() }
                    }
                } else {
                    ProgressView("Loading Channels")
                }
            }
            .navigationTitle("Channels")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close)
                        .accessibilityIdentifier("playback.channels.close")
                }
            }
            .task(id: reloadID) { await load() }
            .onDisappear { favoriteTask?.cancel() }
            .alert("Channel Favorites", isPresented: Binding(
                get: { favoriteError != nil }, set: { if !$0 { favoriteError = nil } }
            )) {
                Button("OK", role: .cancel) { favoriteError = nil }
            } message: { Text(favoriteError ?? "") }
        }
    }

    private func lineup(_ visible: [LiveTVItem]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button("Favorites Only", systemImage: favoritesOnly ? "heart.fill" : "heart") {
                    favoritesOnly.toggle()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("playback.channels.favoritesOnly")
                .accessibilityValue(favoritesOnly ? "On" : "Off")
                .accessibilityAddTraits(favoritesOnly ? .isSelected : [])
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            List {
                if visible.isEmpty {
                    ContentUnavailableView(favoritesOnly ? "No Favorite Channels" : "No Channels", systemImage: "tv")
                }
                ForEach(visible, content: row)
            }
        }
        .searchable(text: $query, prompt: "Channel name or number")
        #if os(tvOS)
        .defaultFocus($focusedChannel, currentChannelID)
        #endif
    }

    private func row(_ channel: LiveTVItem) -> some View {
        HStack {
            Button(action: { select(channel) }) {
                HStack {
                    Image(systemName: channel.id == currentChannelID ? "checkmark.circle.fill" : "tv")
                        .foregroundStyle(channel.id == currentChannelID ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(channel.label).font(.headline)
                        if let program = channel.currentProgram {
                            Text(program.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("playback.channel." + channel.id)
            .accessibilityAddTraits(channel.id == currentChannelID ? .isSelected : [])
            #if os(tvOS)
            .focused($focusedChannel, equals: channel.id)
            #endif

            Spacer()

            Button(channel.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                   systemImage: channel.isFavorite ? "heart.fill" : "heart") {
                changeFavorite(channel)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(favoriteTask != nil)
            .accessibilityIdentifier("playback.channel.favorite." + channel.id)
            .accessibilityValue(channel.isFavorite ? "Favorite" : "Not a favorite")
        }
    }

    private func close() {
        #if os(tvOS)
        if let closeOverlay {
            closeOverlay()
            return
        }
        #endif
        dismiss()
    }

    private func select(_ channel: LiveTVItem) {
        if channel.id == currentChannelID {
            close()
        } else {
            onSelected(channel)
        }
    }

    private func load() async {
        loadError = nil
        do {
            let entries = try await client.channels()
            try Task.checkCancellation()
            var seen = Set<String>()
            channels = entries.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        } catch where Task.isCancelled {
            return
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func changeFavorite(_ channel: LiveTVItem) {
        guard favoriteTask == nil else { return }
        let enabled = !channel.isFavorite
        favoriteTask = Task {
            defer { favoriteTask = nil }
            do {
                try await client.setChannelFavorite(channel.id, enabled: enabled)
                try Task.checkCancellation()
                if let index = channels?.firstIndex(where: { $0.id == channel.id }) {
                    var userData = channels?[index].userData ?? MediaItem.UserData()
                    userData.isFavorite = enabled
                    channels?[index].userData = userData
                }
            } catch where Task.isCancelled {
                return
            } catch {
                favoriteError = error.localizedDescription
            }
        }
    }
}
