import SwiftUI

struct ReleaseCalendarSettingsView: View {
    let accountID: String
    var seerrClient: SeerrClient? = nil
    var supportsReminders = false
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var allowsSeerrRequests = false
    @AppStorage("calendarDisplay") private var display = ReleaseCalendarDisplay.agenda
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()

    var body: some View {
        Form {
            Section("Navigation") {
                Toggle("Show Calendar in Navigation", isOn: preference(\.showsNavigation))
                    .accessibilityIdentifier("calendar.preferences.navigation")
            }
            Section("Display") {
                Picker("Week Starts On", selection: preference(\.weekStart)) {
                    ForEach(ReleaseCalendarWeekStart.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("calendar.preferences.week")
                Toggle("Show Episode Badges", isOn: preference(\.showsBadges))
                    .accessibilityIdentifier("calendar.preferences.badges")
                Picker("Color By", selection: preference(\.colorMode)) {
                    Text("Release Type").tag(ReleaseCalendarColorMode.type)
                    Text("Status").tag(ReleaseCalendarColorMode.status)
                }
                .accessibilityIdentifier("calendar.preferences.color")
                if display == .countdown {
                    Picker("Countdown Artwork", selection: preference(\.countdownArtwork)) {
                        Text("Poster").tag(ReleaseCalendarArtworkStyle.poster)
                        Text("Thumbnail").tag(ReleaseCalendarArtworkStyle.thumb)
                    }
                    .accessibilityIdentifier("calendar.preferences.artwork")
                }
            }
            Section("Release Types") {
                ReleaseCalendarSourceSettings(accountID: accountID)
                Toggle("Include Specials", isOn: preference(\.showsSpecials))
            }
            Section("Actions") {
                Picker("Selecting a Release", selection: preference(\.selectionAction)) {
                    Text("Open Details").tag(ReleaseCalendarSelectionAction.details)
                    Text("Play").tag(ReleaseCalendarSelectionAction.play)
                }
                .accessibilityIdentifier("calendar.preferences.selection")
                #if os(iOS)
                if supportsReminders && kidsModePolicy.allows(.calendar) {
                    Toggle("Reminders", isOn: preference(\.offersReminders))
                        .accessibilityIdentifier("calendar.preferences.reminders")
                }
                #endif
                if allowsSeerrRequests && kidsModePolicy.allows(.requests) {
                    Toggle("Show Seerr Request Button", isOn: preference(\.offersRequests))
                }
            }
        }
        .navigationTitle("Calendar Settings")
        .task(id: kidsModePolicy.enabled) {
            guard kidsModePolicy.allows(.requests), let seerrClient else { return }
            let status = try? await seerrClient.establishAccount()
            guard !Task.isCancelled else { return }
            allowsSeerrRequests = status?.enabled == true && status?.authenticated == true
        }
    }

    private func preference<Value>(_ keyPath: WritableKeyPath<ReleaseCalendarPreferences.Options, Value>) -> Binding<Value> {
        Binding(get: { ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)[keyPath: keyPath] },
                set: { value in
                    var preferences = ReleaseCalendarPreferences(data: preferenceData)
                    var options = preferences.options(accountID: accountID)
                    options[keyPath: keyPath] = value
                    preferences.save(options, accountID: accountID)
                    preferenceData = preferences.data
                })
    }
}

struct ReleaseCalendarSourceSettings: View {
    let accountID: String
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    private var options: ReleaseCalendarPreferences.Options {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)
    }

    var body: some View {
        Toggle("Episodes", isOn: source(\.showsEpisodes))
        Toggle("Movies", isOn: source(\.showsMovies))
        if options.showsMovies {
            ForEach([ReleaseCalendarEntry.Release.cinema, .digital, .physical]) { type in
                Toggle(type.title, isOn: movieFormat(type))
                    .accessibilityIdentifier("calendar.preferences.release.\(type.rawValue)")
            }
        }
    }

    private func source(_ keyPath: WritableKeyPath<ReleaseCalendarPreferences.Options, Bool>) -> Binding<Bool> {
        Binding(get: { options[keyPath: keyPath] }, set: { enabled in
            var preferences = ReleaseCalendarPreferences(data: preferenceData)
            var options = preferences.options(accountID: accountID)
            options[keyPath: keyPath] = enabled
            preferences.save(options, accountID: accountID)
            preferenceData = preferences.data
        })
    }

    private func movieFormat(_ type: ReleaseCalendarEntry.Release) -> Binding<Bool> {
        Binding(get: { HomeLayout(data: layoutData).releaseCalendar(accountID: accountID).releases.contains(type) },
                set: { enabled in
                    var layout = HomeLayout(data: layoutData)
                    var preferences = layout.releaseCalendar(accountID: accountID)
                    if enabled { preferences.releases.insert(type) } else { preferences.releases.remove(type) }
                    layout.setReleaseCalendar(preferences, accountID: accountID)
                    layoutData = layout.data
                })
    }
}
