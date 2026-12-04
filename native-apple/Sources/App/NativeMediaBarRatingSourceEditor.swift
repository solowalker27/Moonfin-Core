import SwiftUI

struct NativeMediaBarRatingSourceEditor: View {
    let accounts: Accounts
    let context: MoonbaseFeatureContext

    @Environment(\.dismiss) private var dismiss
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @State private var options: NativeMediaBarRatingPreferences
    @State private var saveAttempt = 0
    @State private var saving = false
    @State private var saveFailed = false

    init(accounts: Accounts, context: MoonbaseFeatureContext, options: NativeMediaBarRatingPreferences) {
        self.accounts = accounts
        self.context = context
        _options = State(initialValue: options)
    }

    private var accountMatches: Bool {
        !kidsModePolicy.enabled && accounts.active == context.session &&
            accounts.featureMoonbaseContext(for: accounts.active) == context
    }

    var body: some View {
        Form {
            if !options.sources.isEmpty {
                Section("Display Order") {
                    ForEach(options.sources) { source in
                        HStack {
                            Label { Text(source.label) } icon: { Image(systemName: source.icon) }
                            Spacer()
                            moveButton(source, offset: -1)
                                .disabled(options.sources.first == source)
                            moveButton(source, offset: 1)
                                .disabled(options.sources.last == source)
                        }
                    }
                }
            }
            Section("Available Sources") {
                ForEach(NativeMediaBarRatingSource.allCases) { source in
                    Toggle(isOn: Binding {
                        options.sources.contains(source)
                    } set: { enabled in
                        options.setEnabled(source, enabled)
                    }) { Text(source.label) }
                        .accessibilityIdentifier("settings.mediaBar.ratingSources.enable.\(source.id)")
                }
            }
            Section {
                Button(saveFailed ? "Try Again" : "Save Rating Sources") { saveAttempt += 1 }
                    .accessibilityIdentifier("settings.mediaBar.ratingSources.save")
                if saveFailed {
                    Button("Done") { dismiss() }
                }
            } footer: {
                if saveFailed {
                    Text("Your choices are saved on this device. Moonbase couldn’t accept the source changes.")
                } else if context.session.kind == .plex {
                    Text("Moonbase for Plex supplies the sources configured for this profile.")
                } else {
                    Text("Moonbase supplies the additional scores available for each title.")
                }
            }
        }
        .disabled(saving)
        .navigationTitle("Rating Sources")
        .task(id: saveAttempt) {
            if saveAttempt > 0 { await save() }
        }
        .onChange(of: accountMatches) { _, matches in if !matches { dismiss() } }
    }

    private func moveButton(_ source: NativeMediaBarRatingSource, offset: Int) -> some View {
        let earlier = offset < 0
        return Button {
            options.move(source, by: offset)
        } label: {
            Image(systemName: earlier ? "arrow.up" : "arrow.down")
            #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
            #endif
        }
        #if os(iOS)
        .buttonStyle(.borderless)
        #endif
        .accessibilityLabel(earlier ? Text("Move \(Text(source.label)) earlier") : Text("Move \(Text(source.label)) later"))
        .accessibilityIdentifier("settings.mediaBar.ratingSources.\(earlier ? "earlier" : "later").\(source.id)")
    }

    @MainActor private func save() async {
        guard accountMatches else { return }
        saving = true
        saveFailed = false
        defer { saving = false }

        let accountID = context.session.accountID
        var preferences = NativeMediaBarPreferences(data: mediaBarData)
        var current = preferences.ratingPresentation(for: accountID)
        guard current.enablesAdditionalRatings else { return }
        current.replaceSources(options.sources)
        preferences.setRatingPresentation(current, for: accountID)
        mediaBarData = preferences.data

        let client = MediaBarMDBListClient(context: context)
        if client.canPublishMediaBarSources {
            do {
                try Task.checkCancellation()
                try await client.publish(options.sources)
                guard !Task.isCancelled, accountMatches else { return }
                var latest = NativeMediaBarPreferences(data: mediaBarData)
                var ratings = latest.ratingPresentation(for: accountID)
                if ratings.sources == options.sources {
                    ratings.recordCompanionSave()
                    latest.setRatingPresentation(ratings, for: accountID)
                    mediaBarData = latest.data
                }
            } catch {
                if !Task.isCancelled, accountMatches { saveFailed = true }
                return
            }
        }
        if !Task.isCancelled, accountMatches { dismiss() }
    }
}
