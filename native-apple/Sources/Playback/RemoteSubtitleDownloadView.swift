import SwiftUI

protocol RemoteSubtitleListItem: Identifiable {
    var label: String { get }
    var details: String { get }
}

enum RemoteSubtitleSearchLanguages {
    static let choices = [
        "ara", "bul", "chi", "hrv", "cze", "dan", "dut", "eng", "est", "fin", "fre", "ger", "gre", "heb", "hin", "hun",
        "ind", "ita", "jpn", "kor", "lav", "lit", "may", "nor", "pol", "por", "rum", "rus", "srp", "slo", "slv", "spa",
        "swe", "tam", "tel", "tha", "tur", "ukr", "vie"
    ]

    #if os(tvOS)
    static func initialLanguage(preferred: String?, subtitleLanguages: [String], audioLanguages: [String]) -> String {
        preferred.flatMap(supportedCode) ?? subtitleLanguages.lazy.compactMap(supportedCode).first
            ?? audioLanguages.lazy.compactMap(supportedCode).first ?? "eng"
    }

    private static func supportedCode(for language: String) -> String? {
        let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard !["", "auto", "none", "und", "mul", "mis", "zxx"].contains(normalized) else { return nil }
        if choices.contains(normalized) { return normalized }
        guard let canonical = RemoteSubtitleDownloadClient.twoLetterLanguage(normalized) else { return nil }
        return choices.first { RemoteSubtitleDownloadClient.twoLetterLanguage($0) == canonical }
    }
    #endif
}

struct RemoteSubtitleDownloadView<Match: RemoteSubtitleListItem, Selection>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var language: String
    @State private var results: [Match] = []
    @State private var downloaded: Match?
    @State private var isSearching = true
    @State private var outcome: String?

    let searchProvider: @MainActor (String) async throws -> [Match]
    let download: @MainActor (Match) async throws -> Selection?
    let isCurrent: @MainActor () -> Bool
    let activate: @MainActor (Selection) async throws -> Bool

    init(initialLanguage: String = "eng", searchProvider: @escaping @MainActor (String) async throws -> [Match],
         download: @escaping @MainActor (Match) async throws -> Selection?,
         isCurrent: @escaping @MainActor () -> Bool, activate: @escaping @MainActor (Selection) async throws -> Bool) {
        _language = State(initialValue: initialLanguage)
        self.searchProvider = searchProvider
        self.download = download
        self.isCurrent = isCurrent
        self.activate = activate
    }

    var body: some View {
        NavigationStack {
            List {
                #if os(tvOS)
                TVRemoteSubtitleLanguagePicker(language: language) { code in
                    guard code != language else { return }
                    results = []
                    outcome = nil
                    isSearching = true
                    language = code
                }
                .disabled(downloaded != nil)
                #else
                Picker("Language", selection: $language) {
                    ForEach(RemoteSubtitleSearchLanguages.choices.sorted { languageLabel($0).localizedCompare(languageLabel($1)) == .orderedAscending },
                            id: \.self) { code in
                        Text(languageLabel(code)).tag(code)
                    }
                }
                .disabled(downloaded != nil)
                #endif
                if downloaded != nil {
                    ProgressView("Downloading Subtitle…")
                } else if isSearching {
                    ProgressView("Searching Subtitles…")
                } else if let outcome {
                    Text(outcome).foregroundStyle(.secondary)
                } else if results.isEmpty {
                    Text("No Subtitles Found").foregroundStyle(.secondary)
                } else {
                    ForEach(results) { result in
                        Button { downloaded = result } label: {
                            VStack(alignment: .leading) {
                                Text(result.label)
                                if !result.details.isEmpty { Text(result.details).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Download Subtitles")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .task(id: language) { await search() }
        .task(id: downloaded?.id) {
            guard let downloaded else { return }
            await install(downloaded)
        }
    }

    private func languageLabel(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private func search() async {
        guard isCurrent() else { return }
        isSearching = true
        outcome = nil
        results = []
        do {
            let matches = try await searchProvider(language)
            guard !Task.isCancelled, isCurrent() else { return }
            results = matches
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            outcome = (error as? LocalizedError)?.errorDescription ?? String(localized: "The subtitle search failed.")
        }
        isSearching = false
    }

    private func install(_ result: Match) async {
        outcome = nil
        do {
            let track = try await download(result)
            guard !Task.isCancelled, isCurrent() else { return }
            if let track, try await activate(track) { dismiss() }
            else { outcome = String(localized: "The subtitle hasn’t appeared in this version yet.") }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            outcome = (error as? LocalizedError)?.errorDescription ?? String(localized: "The subtitle download failed.")
        }
        downloaded = nil
    }
}

#if os(tvOS)
private struct TVRemoteSubtitleLanguagePicker: View {
    let language: String
    let select: (String) -> Void
    @Environment(\.locale) private var locale
    @State private var showsChoices = false
    @FocusState private var rowFocused: Bool
    @FocusState private var focusedLanguage: String?

    private var choices: [String] {
        let remaining = RemoteSubtitleSearchLanguages.choices.filter { $0 != language }.sorted {
            name($0).compare(name($1), options: .caseInsensitive, locale: locale) == .orderedAscending
        }
        return [language] + remaining
    }

    var body: some View {
        Button { showsChoices = true } label: {
            HStack {
                Text("Language")
                Spacer()
                Text(name(language)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Language"))
        .accessibilityValue(Text(name(language)))
        .accessibilityIdentifier("subtitle.search.language")
        .focused($rowFocused)
        .sheet(isPresented: $showsChoices, onDismiss: { rowFocused = true }) {
            NavigationStack {
                List(choices, id: \.self) { code in
                    let isSelected = code == language
                    Button {
                        select(code)
                        showsChoices = false
                    } label: {
                        HStack {
                            Text(name(code))
                            Spacer()
                            if isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("subtitle.search.language.\(code)")
                    .focused($focusedLanguage, equals: code)
                }
                .defaultFocus($focusedLanguage, language)
                .navigationTitle("Language")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showsChoices = false } }
                }
            }
        }
    }

    private func name(_ code: String) -> String {
        locale.localizedString(forLanguageCode: code) ?? code
    }
}
#endif

extension RemoteSubtitleDownloadView where Match == RemoteSubtitleResult, Selection == DownloadedSubtitleSelection {
    init(client: RemoteSubtitleDownloadClient, isCurrent: @escaping @MainActor () -> Bool,
         activate: @escaping @MainActor (DownloadedSubtitleSelection) -> Bool) {
        self.init(searchProvider: { try await client.search(language: $0) },
                  download: { try await client.download($0, isCurrent: isCurrent) },
                  isCurrent: isCurrent, activate: { activate($0) })
    }
}
