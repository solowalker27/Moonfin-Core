import SwiftUI

struct ReleaseCalendarSettingsView: View {
    let accountID: String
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
            }
            Section("Release Types") {
                ReleaseCalendarSourceSettings(accountID: accountID)
                Toggle("Include Specials", isOn: preference(\.showsSpecials))
            }
        }
        .navigationTitle("Calendar Settings")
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
