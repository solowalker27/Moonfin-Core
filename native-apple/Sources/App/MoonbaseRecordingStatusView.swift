import SwiftUI
#if os(iOS)
import UIKit
#endif

struct LiveTVSavedRecordingsView: View {
    private struct RecordingSection: Identifiable {
        let id: LiveTVRecordingShelf
        var recordings: [LiveTVItem]
    }

    private struct Collection {
        let scope: HomeLiveTV.Scope
        let revision: UUID
        var sections: [RecordingSection]
        let upcoming: [ScheduledLiveTVRecording]

        var recordingIDs: [String] { sections.flatMap { $0.recordings.map(\.id) } }

        func contains(_ recordingID: String) -> Bool {
            sections.contains { section in section.recordings.contains { $0.id == recordingID } }
        }

        mutating func replaceRecording(_ recording: LiveTVItem) {
            for index in sections.indices {
                if let row = sections[index].recordings.firstIndex(where: { $0.id == recording.id }) {
                    sections[index].recordings[row] = recording
                }
            }
        }

        func contains(_ artwork: LiveTVRecordingArtwork, in shelf: LiveTVRecordingShelf, revision: UUID?) -> Bool {
            guard revision == nil || self.revision == revision else { return false }
            return sections.first { $0.id == shelf }?.recordings.contains { $0.recordingArtwork == artwork } == true
        }
    }

    private struct RecordingSelection: Hashable {
        let requestID = UUID()
        let scope: HomeLiveTV.Scope
        let recordingID: String
    }

    private struct UpcomingSelection: Hashable {
        let requestID = UUID()
        let scope: HomeLiveTV.Scope
        let timer: ScheduledLiveTVRecording
    }

    private enum Destination {
        case recording(HomeLiveTV.Scope, LiveTVRecordingDetails)
        case upcoming(HomeLiveTV.Scope, LiveTVItem, LiveTVProgram)

        var scope: HomeLiveTV.Scope {
            switch self {
            case let .recording(scope, _), let .upcoming(scope, _, _): scope
            }
        }
    }

    let client: LiveTVClient
    var showsAllRecordings = false
    let play: ((_ item: LiveTVItem, _ resumeTicks: Int64) -> Void)?
    var watchInPlayer: LiveTVGuideRecordingWatch? = nil

    @Environment(Accounts.self) private var accounts
    @State private var collection: Collection?
    @State private var loadRevision = UUID()
    @State private var loadedError: String?
    @State private var statusRevision = UUID()
    @State private var status: MoonbaseIncompleteRecordingSnapshot?
    @State private var selection: RecordingSelection?
    @State private var upcomingSelection: UpcomingSelection?
    @State private var destination: Destination?
    @State private var selectionError: String?

    private var moonbase: MoonbaseIncompleteRecordingsClient { .init(session: client.session) }
    private var scope: HomeLiveTV.Scope? { HomeLiveTV.scope(session: client.session, accounts: accounts) }

    var body: some View {
        List {
            if let scope {
                if !showsAllRecordings {
                    NavigationLink {
                        LiveTVSavedRecordingsView(client: client, showsAllRecordings: true, play: play, watchInPlayer: watchInPlayer)
                    } label: {
                        Label("All Recordings", systemImage: "list.bullet")
                    }
                }
                if let collection, collection.scope == scope {
                    sections(collection)
                } else if let loadedError {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(loadedError).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await load(scope) } }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(showsAllRecordings ? Text("All Recordings") : Text("Recordings"))
        .task(id: scope) {
            if let scope, collection?.scope != scope {
                await load(scope)
            }
        }
        .task(id: statusRevision) {
            await loadIncomplete()
        }
        .task(id: selection) {
            if let selection { await open(selection) }
        }
        .task(id: upcomingSelection) {
            if let upcomingSelection { await openUpcoming(upcomingSelection) }
        }
        .navigationDestination(isPresented: Binding(
            get: { destination != nil && destination?.scope == scope },
            set: { if !$0 { destination = nil } }
        )) {
            if let destination, destination.scope == scope {
                switch destination {
                case let .recording(expected, recording):
                    LiveTVSavedRecordingDetail(client: client, scope: expected, recording: recording,
                                               play: play, watchInPlayer: watchInPlayer, onRecordingCompleted: { completed in
                        guard scope == expected, var snapshot = collection, snapshot.scope == expected else { return }
                        snapshot.replaceRecording(completed)
                        collection = snapshot
                    }) {
                        guard scope == expected else { return }
                        recordingStatusDismissed(recording.item.id)
                    }
                case let .upcoming(_, channel, program):
                    LiveTVScheduledProgramDetail(program: program, channel: channel)
                }
            }
        }
        .onChange(of: scope) { _, _ in
            selection = nil
            upcomingSelection = nil
            destination = nil
            selectionError = nil
        }
        .onDisappear {
            selection = nil
            upcomingSelection = nil
            loadRevision = UUID()
        }
        #if os(iOS)
        .refreshable {
            if let scope { await load(scope) }
        }
        #endif
        .alert("Recordings", isPresented: Binding(
            get: { selectionError != nil }, set: { if !$0 { selectionError = nil } }
        )) {
            Button("OK", role: .cancel) { selectionError = nil }
        } message: {
            Text(selectionError ?? "")
        }
    }

    @ViewBuilder
    private func sections(_ collection: Collection) -> some View {
        if collection.upcoming.isEmpty && collection.recordingIDs.isEmpty {
            ContentUnavailableView("No Recordings", systemImage: "record.circle")
        }
        if !collection.upcoming.isEmpty {
            UpcomingRecordingsSection(recordings: collection.upcoming, isOpening: selection != nil || upcomingSelection != nil) { timer in
                upcomingSelection = UpcomingSelection(scope: collection.scope, timer: timer)
            }
        }
        ForEach(collection.sections) { section in
            if !section.recordings.isEmpty {
                if section.id == .all {
                    recordingRows(section, in: collection)
                } else {
                    Section {
                        recordingRows(section, in: collection)
                    } header: {
                        Text(section.id.title)
                    }
                }
            }
        }
    }

    private func recordingRows(_ section: RecordingSection, in snapshot: Collection) -> some View {
        ForEach(section.recordings) { recording in
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    selection = RecordingSelection(scope: snapshot.scope, recordingID: recording.id)
                } label: {
                    if let artwork = recording.recordingArtwork {
                        // A server can replace backdrop index zero without changing its tag.
                        let revision = artwork.type == .backdrop ? snapshot.revision : nil
                        HStack(spacing: 12) {
                            SavedRecordingArtworkView(client: client, scope: snapshot.scope, artwork: artwork, revision: revision) {
                                scope == snapshot.scope && collection?.contains(artwork, in: section.id, revision: revision) == true
                            }
                            Text(recording.name)
                                .multilineTextAlignment(.leading)
                        }
                    } else {
                        #if os(tvOS)
                        // The focus effect grows the symbol beyond its layout frame.
                        HStack(spacing: 24) {
                            Image(systemName: "record.circle")
                            Text(recording.name)
                                .multilineTextAlignment(.leading)
                        }
                        #else
                        Label(recording.name, systemImage: "record.circle")
                        #endif
                    }
                }
                .buttonStyle(.borderless)
                #if os(tvOS)
                .accessibilityLabel(recording.name)
                #endif
                .disabled(selection != nil || upcomingSelection != nil)
                if let status {
                    MoonbaseRecordingStatusView(client: moonbase, snapshot: status, recordingID: recording.id) {
                        recordingStatusDismissed(recording.id)
                    }
                }
            }
        }
    }

    private func load(_ expected: HomeLiveTV.Scope) async {
        guard scope == expected else { return }
        let revision = UUID()
        loadRevision = revision
        loadedError = nil
        do {
            let firstShelf: LiveTVRecordingShelf = showsAllRecordings ? .all : .recent
            let first = try await client.recordings(in: firstShelf)
            guard !Task.isCancelled, scope == expected, loadRevision == revision else { return }
            var sections = [RecordingSection(id: firstShelf, recordings: first)]
            var upcoming: [ScheduledLiveTVRecording] = []
            if !showsAllRecordings {
                async let timers = upcomingTimers()
                async let series = recordingSection(in: .series)
                async let movies = recordingSection(in: .movies)
                async let sports = recordingSection(in: .sports)
                async let kids = recordingSection(in: .kids)
                let categories = await [series, movies, sports, kids]
                sections.append(contentsOf: categories)
                upcoming = await timers
            }
            guard !Task.isCancelled, scope == expected, loadRevision == revision else { return }
            collection = Collection(scope: expected, revision: revision, sections: sections, upcoming: upcoming)
            status = nil
            statusRevision = UUID()
        } catch {
            guard !Task.isCancelled, scope == expected, loadRevision == revision else { return }
            loadedError = error.localizedDescription
        }
    }

    private func recordingSection(in shelf: LiveTVRecordingShelf) async -> RecordingSection {
        let recordings = (try? await client.recordings(in: shelf)) ?? []
        return RecordingSection(id: shelf, recordings: recordings)
    }

    private func upcomingTimers() async -> [ScheduledLiveTVRecording] {
        let timers = (try? await client.timers()) ?? []
        return ScheduledLiveTVRecording.next24Hours(timers, at: .now)
    }

    private func loadIncomplete() async {
        guard play != nil, let collection, scope == collection.scope else { return }
        let revision = statusRevision
        let confirmed = try? await moonbase.load(recordingIDs: collection.recordingIDs)
        guard !Task.isCancelled, scope == collection.scope, statusRevision == revision else { return }
        status = confirmed
    }

    private func recordingStatusDismissed(_ id: String) {
        status?.remove(id)
        statusRevision = UUID()
    }

    private func open(_ target: RecordingSelection) async {
        defer {
            if selection == target { selection = nil }
        }
        func isCurrent() -> Bool {
            scope == target.scope && selection == target && collection?.contains(target.recordingID) == true
        }
        guard !Task.isCancelled, isCurrent() else { return }
        do {
            let recording = try await client.recordedItem(id: target.recordingID)
            guard !Task.isCancelled, isCurrent() else { return }
            destination = .recording(target.scope, recording)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            selectionError = error.localizedDescription
        }
    }

    private func openUpcoming(_ target: UpcomingSelection) async {
        defer {
            if upcomingSelection == target { upcomingSelection = nil }
        }
        func isCurrent() -> Bool {
            scope == target.scope && upcomingSelection == target && collection?.upcoming.contains(target.timer) == true
        }
        guard !Task.isCancelled, isCurrent() else { return }
        do {
            let detail = try await client.upcomingRecordingDetails(target.timer, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            destination = .upcoming(target.scope, detail.channel, detail.program)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            selectionError = error.localizedDescription
        }
    }
}

#if os(iOS) || os(tvOS)
private struct SavedRecordingSeriesDetails: View {
    let item: MediaItem
    let details: @MainActor (MediaItem, @escaping (MediaItem) -> Void) -> AnyView
    let isCurrent: @MainActor () -> Bool
    var close: (() -> Void)? = nil

    @State private var nextItem: MediaItem?

    var body: some View {
        // Keep child details on the DVR stack so Back still reaches the selected recording.
        details(item) { item in
            if isCurrent() { nextItem = item }
        }
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
        .navigationDestination(isPresented: Binding(
            get: { isCurrent() && nextItem != nil },
            set: { if !$0 { nextItem = nil } }
        )) {
            if isCurrent(), let nextItem {
                SavedRecordingSeriesDetails(item: nextItem, details: details, isCurrent: isCurrent,
                                            close: { self.nextItem = nil })
            }
        }
    }
}
#endif

private struct LiveTVSavedRecordingDetail: View {
    private struct PlaybackSelection: Equatable {
        let id = UUID()
        let resumes: Bool
    }

    #if os(iOS) || os(tvOS)
    private struct PlaylistSelection: Identifiable {
        let id = UUID()
        let episode: MediaItem

        func matches(_ item: MediaItem) -> Bool {
            item.id == episode.id && item.seriesID == episode.seriesID && item.seasonID == episode.seasonID
        }
    }
    #endif

    private enum UserDataSelection: Equatable {
        case favorite(Bool)
        case played(Bool)
    }

    private struct LoadedHero {
        let artwork: LiveTVRecordingArtwork
        let image: CGImage
    }

    let client: LiveTVClient
    let scope: HomeLiveTV.Scope
    let recording: LiveTVRecordingDetails
    let play: ((_ item: LiveTVItem, _ resumeTicks: Int64) -> Void)?
    let watchInPlayer: LiveTVGuideRecordingWatch?
    let onRecordingCompleted: (LiveTVItem) -> Void
    let onStatusDismissed: () -> Void

    @Environment(Accounts.self) private var accounts
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    #if os(iOS) || os(tvOS)
    @Environment(\.catalogScopedDetailDestination) private var catalogDetails
    @State private var seriesRequest: String?
    @State private var seriesDestination: MediaItem?
    #endif
    #if os(tvOS)
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @FocusState private var primaryPlaybackFocused: Bool
    @FocusState private var watchedActionFocused: Bool
    @FocusState private var seriesActionFocused: Bool
    @FocusState private var playlistActionFocused: Bool
    @State private var playlistFocusReturn: PlaylistSelection?
    @State private var restoresPlaybackFocus = false
    @State private var restoresSeriesFocus = false
    @State private var completedGrowingPlayback = false
    #endif
    @AppStorage("resumePlayback") private var resumeEnabled = true
    @State private var status: MoonbaseIncompleteRecordingSnapshot?
    @State private var confirmedRecording: LiveTVRecordingDetails?
    @State private var loadedHero: LoadedHero?
    @State private var playbackRequest: PlaybackSelection?
    @State private var userDataRequest: UserDataSelection?
    @State private var recordingPlaybackReturn: LiveTVRecordingPlaybackReturn?
    @State private var actionError: String?
    #if os(iOS) || os(tvOS)
    @State private var playlistSelection: PlaylistSelection?
    #endif

    private var isCurrent: Bool { HomeLiveTV.scope(session: client.session, accounts: accounts) == scope }
    private var moonbase: MoonbaseIncompleteRecordingsClient { .init(session: client.session) }
    private var currentRecording: LiveTVRecordingDetails { confirmedRecording ?? recording }
    private var displayedRecording: LiveTVRecordingDetails { displaysConfirmedRecording ? currentRecording : recording }
    private var displaysConfirmedRecording: Bool {
        #if os(tvOS)
        completedGrowingPlayback
        #else
        refreshesIPhoneJellyfinDetails
        #endif
    }
    private var canResume: Bool { resumeEnabled && currentRecording.bookmark != nil }
    private var heroArtwork: LiveTVRecordingArtwork? { isCurrent ? currentRecording.heroArtwork : nil }
    private var favorite: Bool? { currentRecording.item.userData?.isFavorite }
    private var actionPending: Bool {
        #if os(iOS) || os(tvOS)
        detailActionPending || isReturningFromGrowingPlayback || playlistSelection != nil
        #else
        detailActionPending || isReturningFromGrowingPlayback
        #endif
    }
    private var detailActionPending: Bool {
        #if os(iOS) || os(tvOS)
        playbackRequest != nil || userDataRequest != nil || seriesRequest != nil
        #else
        playbackRequest != nil || userDataRequest != nil
        #endif
    }

    private var isReturningFromGrowingPlayback: Bool {
        #if os(tvOS)
        recordingPlaybackReturn?.isReturningFromGrowingPlayback == true
        #else
        false
        #endif
    }

    private var recordingRefreshID: UUID? {
        guard let recordingPlaybackReturn, recordingPlaybackReturn.finished else { return nil }
        #if os(tvOS)
        guard !tvPlaybackIsPresented else { return nil }
        #endif
        return recordingPlaybackReturn.id
    }

    #if os(iOS) || os(tvOS)
    private var recordedSeriesID: String? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard client.session.kind == .jellyfin, play != nil, watchInPlayer == nil, catalogDetails != nil else { return nil }
        return currentRecording.completedSeriesID
    }
    #endif

    private var refreshesIPhoneJellyfinDetails: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && client.session.kind == .jellyfin
        #else
        false
        #endif
    }

    #if os(iOS) || os(tvOS)
    private var playlistEpisode: MediaItem? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard isCurrent, client.session.kind == .jellyfin, play != nil, watchInPlayer == nil,
              kidsModePolicy.allows(.editLibrary) else { return nil }
        return currentRecording.completedPlaylistEpisode
    }

    private func authorizesPlaylist(_ selection: PlaylistSelection) -> Bool {
        guard playlistSelection?.id == selection.id, let episode = playlistEpisode else { return false }
        return selection.matches(episode)
    }

    private func restorePlaylistFocus() {
        #if os(tvOS)
        guard let selection = playlistFocusReturn else { return }
        playlistFocusReturn = nil
        playlistActionFocused = false
        Task { @MainActor in
            await Task.yield()
            guard playlistSelection == nil, let episode = playlistEpisode, selection.matches(episode) else { return }
            playlistActionFocused = true
        }
        #endif
    }

    #endif

    private var watched: Bool? {
        #if os(tvOS)
        guard client.session.kind == .jellyfin, play != nil, watchInPlayer == nil else { return nil }
        #else
        guard refreshesIPhoneJellyfinDetails else { return nil }
        #endif
        guard kidsModePolicy.allows(.markWatched) else { return nil }
        return currentRecording.completedWatched
    }

    var body: some View {
        let artwork = heroArtwork
        List {
            if isCurrent {
                if let loadedHero, loadedHero.artwork == artwork {
                    Color.clear
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .frame(maxHeight: 300)
                        .overlay {
                            Image(decorative: loadedHero.image, scale: 1)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipShape(.rect(cornerRadius: 16))
                        .listRowBackground(Color.clear)
                        #if os(iOS)
                        .listRowSeparator(.hidden)
                        #endif
                        .accessibilityHidden(true)
                }
                if play != nil || watchInPlayer != nil {
                    Button(canResume ? "Resume" : "Play", systemImage: "play.fill") {
                        playbackRequest = PlaybackSelection(resumes: canResume)
                    }
                    .accessibilityIdentifier("dvr.recording.play")
                    #if os(tvOS)
                    .focused($primaryPlaybackFocused)
                    #endif
                    .disabled(actionPending)
                    if canResume {
                        Button("Restart", systemImage: "restart") {
                            playbackRequest = PlaybackSelection(resumes: false)
                        }
                        .accessibilityIdentifier("dvr.recording.restart")
                        .disabled(actionPending)
                    }
                }
                if play != nil {
                    if let favorite {
                        Button {
                            guard !actionPending else { return }
                            userDataRequest = .favorite(!favorite)
                        } label: {
                            Label(favorite ? "Remove from Favorites" : "Add to Favorites",
                                  systemImage: favorite ? "heart.fill" : "heart")
                        }
                        .accessibilityIdentifier("dvr.recording.favorite")
                    }
                    if let watched {
                        Button(watched ? "Mark Unwatched" : "Mark Watched",
                               systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle") {
                            guard !actionPending else { return }
                            userDataRequest = .played(!watched)
                        }
                        .accessibilityIdentifier("dvr.recording.watched")
                        #if os(tvOS)
                        // Keep the Siri Remote's selection while the exact viewer update runs.
                        .focused($watchedActionFocused)
                        #else
                        .disabled(actionPending)
                        #endif
                    }
                    if let status {
                        MoonbaseRecordingStatusView(client: moonbase, snapshot: status, recordingID: recording.item.id) {
                            self.status?.remove(recording.item.id)
                            onStatusDismissed()
                        }
                    }
                }
                metadata
                #if os(iOS) || os(tvOS)
                if let seriesID = recordedSeriesID {
                    Button("Go to Series", systemImage: "tv") {
                        if !actionPending { seriesRequest = seriesID }
                    }
                    .accessibilityIdentifier("dvr.recording.goToSeries")
                    #if os(tvOS)
                    // Keep the Siri Remote's selected row focused while the exact Series read runs.
                    .focused($seriesActionFocused)
                    #else
                    .disabled(actionPending)
                    #endif
                }
                #endif
                #if os(iOS) || os(tvOS)
                if let episode = playlistEpisode {
                    Button("Add to Playlist", systemImage: "music.note.list") {
                        guard !actionPending else { return }
                        let selection = PlaylistSelection(episode: episode)
                        #if os(tvOS)
                        playlistFocusReturn = selection
                        #endif
                        playlistSelection = selection
                    }
                    .accessibilityIdentifier("dvr.recording.playlist")
                    #if os(tvOS)
                    .focused($playlistActionFocused)
                    #else
                    .disabled(actionPending)
                    #endif
                }
                #endif
            }
        }
        .navigationTitle(displayedRecording.item.name)
        #if os(iOS) || os(tvOS)
        .sheet(item: $playlistSelection, onDismiss: restorePlaylistFocus) { selection in
            if authorizesPlaylist(selection) {
                AddToLibraryListView(client: LibraryListsClient(server: MediaServer(session: client.session)),
                                     kind: .playlist, item: selection.episode,
                                     privatePlaylistIsCurrent: { authorizesPlaylist(selection) },
                                     allowsPrivatePlaylistCreation: true,
                                     addsRecordedEpisodeToPrivatePlaylist: true)
            }
        }
        .onChange(of: isCurrent) { _, active in
            if !active { playlistSelection = nil }
        }
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: seriesRequest) {
            if let seriesRequest { await openRecordedSeries(seriesRequest) }
        }
        .navigationDestination(isPresented: Binding(
            get: { isCurrent && seriesDestination != nil },
            set: { if !$0 { seriesDestination = nil } }
        )) {
            if isCurrent, let seriesDestination, let catalogDetails {
                SavedRecordingSeriesDetails(item: seriesDestination, details: catalogDetails, isCurrent: { isCurrent },
                                            close: { self.seriesDestination = nil })
            }
        }
        #endif
        .task(id: artwork) {
            await loadHero(artwork)
        }
        .task {
            guard play != nil, isCurrent else { return }
            let confirmed = try? await moonbase.load(recordingIDs: [recording.item.id])
            guard !Task.isCancelled, isCurrent else { return }
            status = confirmed
        }
        .task(id: playbackRequest) {
            if let playbackRequest { await preparePlayback(playbackRequest) }
        }
        .task(id: userDataRequest) {
            if let userDataRequest { await updateUserData(userDataRequest) }
        }
        .task(id: recordingRefreshID) {
            if recordingRefreshID != nil, let recordingPlaybackReturn {
                await refreshAfterPlayback(recordingPlaybackReturn)
            }
        }
        #if os(tvOS)
        .task(id: seriesDestination != nil) {
            guard seriesDestination == nil, restoresSeriesFocus, isCurrent else { return }
            await Task.yield()
            guard !Task.isCancelled, seriesDestination == nil, isCurrent else { return }
            restoresSeriesFocus = false
            seriesActionFocused = true
        }
        .task(id: tvPlaybackIsPresented || isReturningFromGrowingPlayback) {
            guard !tvPlaybackIsPresented, !isReturningFromGrowingPlayback, restoresPlaybackFocus, isCurrent else { return }
            await Task.yield()
            guard !Task.isCancelled, !tvPlaybackIsPresented, !isReturningFromGrowingPlayback, isCurrent else { return }
            restoresPlaybackFocus = false
            primaryPlaybackFocused = true
        }
        #endif
        .onDisappear {
            playbackRequest = nil
            userDataRequest = nil
            #if os(iOS) || os(tvOS)
            seriesRequest = nil
            #endif
            #if os(tvOS)
            restoresPlaybackFocus = false
            #endif
        }
        .alert("Recordings", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder private var metadata: some View {
        let recording = displayedRecording
        if displaysConfirmedRecording, let episodeContext = recording.episodeContext {
            Text(episodeContext)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("dvr.recording.episodeContext")
        }
        if let title = recording.episodeTitle, !title.isEmpty, title != recording.item.name {
            Text(title).font(.headline)
        }
        if let channel = recording.channelName, !channel.isEmpty {
            Text(channel).foregroundStyle(.secondary)
        }
        if let start = recording.start {
            if let end = recording.end, start < end {
                Text(start..<end, format: .interval.day().month().hour().minute())
                    .foregroundStyle(.secondary)
            } else {
                Text(start, format: .dateTime.day().month().hour().minute())
                    .foregroundStyle(.secondary)
            }
        }
        if let ticks = recording.item.runtimeTicks, ticks > 0 {
            let runtime = Duration.seconds(Double(ticks) / 10_000_000)
            LabeledContent("Duration", value: runtime.formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                                       width: .abbreviated, maximumUnitCount: 2)))
        }
        if let overview = recording.overview, !overview.isEmpty { Text(overview) }
    }

    #if os(iOS) || os(tvOS)
    private func openRecordedSeries(_ seriesID: String) async {
        defer {
            if seriesRequest == seriesID { seriesRequest = nil }
        }
        func remainsAuthorized() -> Bool {
            isCurrent && seriesRequest == seriesID && recordedSeriesID == seriesID
        }
        do {
            let parent = try await client.completedRecordingSeries(
                recordingID: recording.item.id, seriesID: seriesID, isCurrent: remainsAuthorized
            )
            guard !Task.isCancelled, remainsAuthorized() else { return }
            #if os(tvOS)
            restoresSeriesFocus = true
            #endif
            seriesDestination = parent
        } catch where Task.isCancelled {
            return
        } catch {
            guard remainsAuthorized() else { return }
            actionError = error.localizedDescription
        }
    }
    #endif

    private func loadHero(_ artwork: LiveTVRecordingArtwork?) async {
        guard !Task.isCancelled, artwork == heroArtwork else { return }
        loadedHero = nil
        guard let artwork,
              let image = try? await client.recordingArtwork(for: artwork, maxDimension: 800, isCurrent: {
                  heroArtwork == artwork
              }), !Task.isCancelled, heroArtwork == artwork else { return }
        loadedHero = LoadedHero(artwork: artwork, image: image)
    }

    private func preparePlayback(_ request: PlaybackSelection) async {
        defer { if playbackRequest == request { playbackRequest = nil } }
        guard !Task.isCancelled, play != nil || watchInPlayer != nil, isCurrent, playbackRequest == request else { return }
        recordingPlaybackReturn = nil
        do {
            let authorized = try await client.recordedItem(id: recording.item.id)
            guard !Task.isCancelled, isCurrent, playbackRequest == request else { return }
            if watchInPlayer != nil, let access = authorized.playAccess, access != "Full" {
                throw MediaServerError.http(403)
            }
            confirmedRecording = authorized
            var item = authorized.item
            item.activeRecording = try await client.activeRecordingPlayback(for: authorized)
            guard !Task.isCancelled, isCurrent, playbackRequest == request else { return }
            let resumeTicks: Int64
            if request.resumes {
                guard resumeEnabled, let bookmark = authorized.bookmark else { return }
                resumeTicks = bookmark
            } else {
                resumeTicks = 0
            }
            #if os(tvOS)
            restoresPlaybackFocus = true
            #endif
            if let watchInPlayer {
                try await watchInPlayer(item, resumeTicks)
            } else {
                #if os(tvOS)
                if item.activeRecording != nil {
                    let recordingReturn = LiveTVRecordingPlaybackReturn(scope: scope, recordingID: item.id,
                                                                        requiresAcceptedGrowingStop: true)
                    item.recordingPlaybackReturn = recordingReturn
                    recordingPlaybackReturn = recordingReturn
                }
                #else
                if refreshesIPhoneJellyfinDetails && (watched != nil || item.activeRecording != nil) {
                    let recordingReturn = LiveTVRecordingPlaybackReturn(scope: scope, recordingID: item.id)
                    item.recordingPlaybackReturn = recordingReturn
                    recordingPlaybackReturn = recordingReturn
                }
                #endif
                play?(item, resumeTicks)
            }
        } catch {
            guard !Task.isCancelled, isCurrent, playbackRequest == request else { return }
            actionError = error.localizedDescription
        }
    }

    private func refreshAfterPlayback(_ returned: LiveTVRecordingPlaybackReturn) async {
        defer { if recordingPlaybackReturn === returned { recordingPlaybackReturn = nil } }
        func stillAuthorizes() -> Bool {
            guard isCurrent, returned.scope == scope, recordingPlaybackReturn === returned, !detailActionPending,
                  JellyfinActiveRecording.sameID(returned.recordingID, recording.item.id) else { return false }
            #if os(tvOS)
            return !tvPlaybackIsPresented && returned.acceptedGrowingStop && currentRecording.status == "InProgress"
            #else
            return refreshesIPhoneJellyfinDetails && (watched != nil || currentRecording.status == "InProgress")
            #endif
        }
        guard !Task.isCancelled, stillAuthorizes(),
              let updated = try? await client.recordedItem(id: returned.recordingID),
              !Task.isCancelled, stillAuthorizes() else { return }
        #if os(tvOS)
        guard updated.item.id == returned.recordingID, updated.playAccess == "Full",
              let type = updated.type, !type.isEmpty, type != "Recording",
              updated.status == nil || updated.status == "Completed", updated.item.timerID == nil,
              updated.mediaSourceIDs.count == 1,
              JellyfinActiveRecording.sameID(updated.mediaSourceIDs[0], returned.recordingID),
              (updated.item.runtimeTicks ?? 0) > 0 else { return }
        #endif
        confirmedRecording = updated
        #if os(tvOS)
        completedGrowingPlayback = true
        onRecordingCompleted(updated.item)
        #endif
    }

    private func updateUserData(_ request: UserDataSelection) async {
        defer { if userDataRequest == request { userDataRequest = nil } }
        func stillAuthorizes() -> Bool {
            guard isCurrent, play != nil, userDataRequest == request else { return false }
            if case .played = request { return watched != nil }
            return true
        }
        guard !Task.isCancelled, stillAuthorizes() else { return }
        do {
            let updated: LiveTVRecordingDetails
            switch request {
            case .favorite(let enabled):
                updated = try await client.updateRecordingFavorite(id: recording.item.id, enabled: enabled,
                                                                   isCurrent: stillAuthorizes)
            case .played(let enabled):
                updated = try await client.updateRecordingPlayed(id: recording.item.id, enabled: enabled,
                                                                 isCurrent: stillAuthorizes)
            }
            guard !Task.isCancelled, stillAuthorizes() else { return }
            confirmedRecording = updated
            #if os(tvOS)
            if case .played = request {
                await Task.yield()
                guard !Task.isCancelled, stillAuthorizes() else { return }
                watchedActionFocused = true
            }
            #endif
        } catch {
            guard !Task.isCancelled, stillAuthorizes() else { return }
            actionError = error.localizedDescription
        }
    }
}

private struct SavedRecordingArtworkView: View {
    private struct Selection: Hashable {
        let scope: HomeLiveTV.Scope
        let artwork: LiveTVRecordingArtwork
        let revision: UUID?
    }

    private struct LoadedArtwork {
        let selection: Selection
        let image: CGImage
    }

    let client: LiveTVClient
    let scope: HomeLiveTV.Scope
    let artwork: LiveTVRecordingArtwork
    let revision: UUID?
    let isCurrent: () -> Bool

    @State private var loaded: LoadedArtwork?

    private var selection: Selection { Selection(scope: scope, artwork: artwork, revision: revision) }

    var body: some View {
        Group {
            if let loaded, loaded.selection == selection, isCurrent() {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "record.circle")
            }
        }
        .frame(width: 64, height: 40)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: selection) {
            let expected = selection
            loaded = nil
            guard isCurrent(), let image = try? await client.recordingArtwork(for: expected.artwork, isCurrent: isCurrent),
                  !Task.isCancelled, isCurrent() else { return }
            loaded = LoadedArtwork(selection: expected, image: image)
        }
    }
}

private struct UpcomingRecordingsSection: View {
    let recordings: [ScheduledLiveTVRecording]
    let isOpening: Bool
    let open: (ScheduledLiveTVRecording) -> Void

    var body: some View {
        Section("Scheduled in Next 24 Hours") {
            ForEach(recordings, id: \.id) { timer in
                if timer.upcomingAiring != nil {
                    Button { open(timer) } label: { title(timer) }
                        .disabled(isOpening)
                        .accessibilityIdentifier("dvr.upcoming." + timer.id)
                } else {
                    title(timer)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("dvr.upcoming." + timer.id)
                }
            }
        }
    }

    private func title(_ timer: ScheduledLiveTVRecording) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if let title = timer.upcomingTitle { Text(title) }
                else { Text("Scheduled Recording") }
                if let start = timer.start {
                    Text(start, format: .dateTime.weekday(.abbreviated).hour().minute())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: timer.isRecording ? "record.circle" : "calendar.badge.clock")
                .foregroundStyle(timer.isRecording ? Color.red : Color.accentColor)
        }
    }
}

struct MoonbaseRecordingDetailStatus: View {
    let client: MoonbaseIncompleteRecordingsClient
    let recordingID: String

    @State private var snapshot: MoonbaseIncompleteRecordingSnapshot?

    var body: some View {
        Group {
            if let snapshot {
                MoonbaseRecordingStatusView(client: client, snapshot: snapshot, recordingID: recordingID) {
                    self.snapshot?.remove(recordingID)
                }
            }
        }
        .task(id: recordingID) {
            snapshot = nil
            if let value = try? await client.load(recordingIDs: [recordingID]), !Task.isCancelled {
                snapshot = value
            }
        }
    }
}

private struct MoonbaseRecordingStatusView: View {
    let client: MoonbaseIncompleteRecordingsClient
    let snapshot: MoonbaseIncompleteRecordingSnapshot
    let recordingID: String
    let onDismissed: () -> Void

    @State private var confirming = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        if let recording = snapshot.status(for: recordingID) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Incomplete", systemImage: "scissors")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("dvr.incomplete.badge." + recording.id)
                    Text(detail(recording))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if snapshot.canManage {
                    Menu {
                        Button("Keep as Complete", systemImage: "checkmark.circle") { confirming = true }
                    } label: {
                        Label("Recording Options", systemImage: "ellipsis.circle")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(operation != nil)
                    .accessibilityIdentifier("dvr.incomplete.options." + recording.id)
                }
            }
            .confirmationDialog("Mark this recording complete for everyone on the server?", isPresented: $confirming,
                                titleVisibility: .visible) {
                Button("Confirm") { keepAsComplete() }
            }
            .alert("Recording", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
            .onDisappear { operation?.cancel() }
        }
    }

    private func detail(_ recording: MoonbaseIncompleteRecording) -> String {
        var parts = ["\(recording.recordedMinutes) of \(recording.expectedMinutes) min"]
        switch recording.completeShowing {
        case .scheduled:
            if let scheduled = recording.scheduledStart {
                parts.append("Complete showing scheduled \(scheduled.formatted(date: .abbreviated, time: .shortened))")
                if let channel = recording.channelName, !channel.isEmpty { parts.append(channel) }
            }
        case .recorded:
            if let recorded = recording.recordedAt {
                parts.append("Complete copy recorded \(recorded.formatted(date: .abbreviated, time: .shortened))")
            }
        case .notFound:
            parts.append("No complete showing found")
        case .none:
            break
        }
        return parts.joined(separator: " · ")
    }

    private func keepAsComplete() {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await client.keepAsComplete(recordingID, from: snapshot)
                if !Task.isCancelled { onDismissed() }
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
