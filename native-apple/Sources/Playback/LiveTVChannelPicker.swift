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
}

struct LiveTVChannelPicker: View {
    let client: LiveTVClient
    let currentChannelID: String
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
                    lineup(LiveTVChannelLineup.visible(channels, query: query, favoritesOnly: favoritesOnly))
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
                    Button("Close") { dismiss() }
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
            Button {
                if channel.id == currentChannelID {
                    dismiss()
                } else {
                    onSelected(channel)
                }
            } label: {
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
