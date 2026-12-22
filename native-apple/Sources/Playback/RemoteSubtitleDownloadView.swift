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
}

private enum RemoteSubtitleSearchChoice: Hashable {
    case saved
    case language(String)
}

struct RemoteSubtitleDownloadView<Match: RemoteSubtitleListItem, Selection>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchChoice: RemoteSubtitleSearchChoice
    @State private var results: [Match] = []
    @State private var downloaded: Match?
    @State private var isSearching = true
    @State private var outcome: String?

    let usesJellyfinLanguagePicker: Bool
    let searchProvider: @MainActor (String) async throws -> [Match]
    let savedSearchProvider: (@MainActor () async throws -> [Match])?
    let download: @MainActor (Match) async throws -> Selection?
    let isCurrent: @MainActor () -> Bool
    let activate: @MainActor (Selection) async throws -> Bool

    init(initialLanguage: String = "eng", usesJellyfinLanguagePicker: Bool = false,
         savedSearchProvider: (@MainActor () async throws -> [Match])? = nil,
         searchProvider: @escaping @MainActor (String) async throws -> [Match],
         download: @escaping @MainActor (Match) async throws -> Selection?,
         isCurrent: @escaping @MainActor () -> Bool, activate: @escaping @MainActor (Selection) async throws -> Bool) {
        _searchChoice = State(initialValue: savedSearchProvider == nil ? .language(initialLanguage) : .saved)
        self.usesJellyfinLanguagePicker = usesJellyfinLanguagePicker
        self.savedSearchProvider = savedSearchProvider
        self.searchProvider = searchProvider
        self.download = download
        self.isCurrent = isCurrent
        self.activate = activate
    }

    var body: some View {
        NavigationStack {
            List {
                #if os(tvOS)
                jellyfinLanguagePicker
                #else
                if usesJellyfinLanguagePicker {
                    jellyfinLanguagePicker
                } else {
                    Picker("Language", selection: Binding(get: {
                        if case .language(let code) = searchChoice { return code }
                        return "eng"
                    }, set: { selectSearchChoice(.language($0)) })) {
                        ForEach(RemoteSubtitleSearchLanguages.choices.sorted {
                            languageLabel($0).localizedCompare(languageLabel($1)) == .orderedAscending
                        }, id: \.self) { code in
                            Text(languageLabel(code)).tag(code)
                        }
                    }
                    .disabled(downloaded != nil)
                }
                #endif
                if downloaded != nil {
                    ProgressView("Downloading Subtitle…")
                } else if isSearching {
                    ProgressView("Searching Subtitles…")
                } else if let outcome {
                    Text(outcome).foregroundStyle(.secondary)
                } else if results.isEmpty || !isCurrent() {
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
        .task(id: searchChoice) { await search() }
        .task(id: downloaded?.id) {
            guard let downloaded else { return }
            await install(downloaded)
        }
    }

    private var jellyfinLanguagePicker: some View {
        JellyfinRemoteSubtitleLanguagePicker(choice: searchChoice, hasSavedLanguages: savedSearchProvider != nil,
                                            select: selectSearchChoice)
            .disabled(downloaded != nil || !isCurrent())
    }

    private func languageLabel(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private func selectSearchChoice(_ choice: RemoteSubtitleSearchChoice) {
        guard choice != searchChoice else { return }
        results = []
        outcome = nil
        isSearching = true
        searchChoice = choice
    }

    private func search() async {
        guard isCurrent() else { return }
        let choice = searchChoice
        isSearching = true
        outcome = nil
        results = []
        do {
            let matches: [Match]
            switch choice {
            case .saved: matches = try await savedSearchProvider?() ?? []
            case .language(let code): matches = try await searchProvider(code)
            }
            guard !Task.isCancelled, isCurrent(), searchChoice == choice else { return }
            results = matches
        } catch {
            guard !Task.isCancelled, isCurrent(), searchChoice == choice else { return }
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

enum JellyfinSavedSubtitleSearchLanguages {
    static let storageKey = "jellyfinTVSubtitleDownloadLanguages"
    static let limit = 5

    // Keep the pinned practical ISO 639-2 catalogue in its displayed order.
    static let choices = """
        ara dan deu eng fin fra hin ita jpn kor nld nor pol por rus spa
        swe tha tur zho afr aka amh asm aze bak bel bem ben bod bos bre
        bul cat ces cha che chv cos cre crh cym div dzo ell est eus ewe
        fao fas fij fil frc ful gla gle glg grn guj hat hau haw heb hil
        hmn hrv hun hye ibo iii iku ind isl jav kal kan kas kat kau kaz
        khm kik kin kir kok kom kon kua kur lao lat lav lim lin lit ltz
        lug luo mal mar mkd mlg mlt mon mri msa mya nav nbl nde ndo nds
        nep new nno nob nya oci oji ori orm oss pan pus que roh ron run
        san sin slk slv sme sna snd som sot sqi srd srp ssw sun swa syr
        tam tat tel tgk tgl tir tsn tso tuk uig ukr urd uzb vie wol xho
        yid yor zha zul
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    // Retain the existing Jellyfin search codes for the supported bibliographic aliases.
    private static let searchAliases = [
        "zho": "chi", "ces": "cze", "nld": "dut", "fra": "fre", "deu": "ger",
        "ell": "gre", "msa": "may", "ron": "rum", "slk": "slo"
    ]

    static func selected(in stored: String) -> [String] {
        var selected: [String] = []
        for entry in stored.split(separator: ",") {
            let normalized = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let code = catalogueCode(for: normalized), !selected.contains(code) else { continue }
            selected.append(code)
            if selected.count == limit { break }
        }
        return selected
    }

    static func requestCodes(for languages: [String]) -> [String] {
        languages.map { searchAliases[$0] ?? $0 }
    }

    static func summary(for languages: [String], locale: Locale) -> String {
        guard !languages.isEmpty else { return String(localized: "Automatic", locale: locale) }
        let names = languages.map { locale.localizedString(forLanguageCode: $0) ?? $0 }
        let formatter = ListFormatter()
        formatter.locale = locale
        return formatter.string(from: names) ?? names.joined(separator: ", ")
    }

    private static func catalogueCode(for code: String) -> String? {
        if choices.contains(code) { return code }
        if let canonical = searchAliases.first(where: { $0.value == code })?.key { return canonical }
        guard let language = RemoteSubtitleDownloadClient.twoLetterLanguage(code) else { return nil }
        return choices.first { RemoteSubtitleDownloadClient.twoLetterLanguage($0) == language }
    }
}

struct SubtitleDownloadLanguagesSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    #if os(tvOS)
    @FocusState private var focusedLanguage: String?
    #endif
    @State private var draft: [String]

    let saved: [String]
    let orderedChoices: [String]
    let save: ([String]) -> Bool

    init(saved: [String], save: @escaping ([String]) -> Bool) {
        self.saved = saved
        self.save = save
        _draft = State(initialValue: saved)
        let selected = Set(saved)
        orderedChoices = saved + JellyfinSavedSubtitleSearchLanguages.choices.filter { !selected.contains($0) }
    }

    var body: some View {
        #if os(tvOS)
        HStack(alignment: .top, spacing: 48) {
            List { languageRows }
                .defaultFocus($focusedLanguage, orderedChoices.first)
                .focusSection()

            VStack(alignment: .leading, spacing: 28) {
                saveButton
                    .buttonStyle(.borderedProminent)
                clearButton
                summary
                description
            }
            .frame(width: 460, alignment: .leading)
            .focusSection()
        }
        .padding(.horizontal, 48)
        .navigationTitle("Subtitle Download Languages")
        #else
        List {
            Section {
                summary
                clearButton
            } footer: {
                description
            }
            Section("Languages") {
                languageRows
            }
        }
        .navigationTitle("Subtitle Download Languages")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { saveButton }
        }
        #endif
    }

    private var languageRows: some View {
        ForEach(orderedChoices, id: \.self) { code in
            let selected = draft.contains(code)
            Button {
                if selected { draft.removeAll { $0 == code } }
                else if draft.count < JellyfinSavedSubtitleSearchLanguages.limit { draft.append(code) }
            } label: {
                HStack {
                    Text(locale.localizedString(forLanguageCode: code) ?? code)
                    Spacer()
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!selected && draft.count >= JellyfinSavedSubtitleSearchLanguages.limit)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("settings.subtitleDownloadLanguages.choice.\(code)")
            #if os(tvOS)
            .focused($focusedLanguage, equals: code)
            #endif
        }
    }

    private var saveButton: some View {
        Button("Save") {
            if save(draft) { dismiss() }
        }
        .disabled(draft == saved)
        .accessibilityIdentifier("settings.subtitleDownloadLanguages.save")
    }

    private var clearButton: some View {
        Button("Clear") { draft = [] }
            .disabled(draft.isEmpty)
            .accessibilityIdentifier("settings.subtitleDownloadLanguages.clear")
    }

    private var summary: some View {
        Text(JellyfinSavedSubtitleSearchLanguages.summary(for: draft, locale: locale))
            .accessibilityIdentifier("settings.subtitleDownloadLanguages.summary")
    }

    private var description: some View {
        Text("Languages to search when downloading subtitles, up to 5. Auto searches one language picked from your default subtitle language or the video.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

private struct JellyfinRemoteSubtitleLanguagePicker: View {
    let choice: RemoteSubtitleSearchChoice
    let hasSavedLanguages: Bool
    let select: (RemoteSubtitleSearchChoice) -> Void
    @Environment(\.locale) private var locale
    @State private var showsChoices = false
    #if os(tvOS)
    @FocusState private var rowFocused: Bool
    @FocusState private var focusedLanguage: RemoteSubtitleSearchChoice?
    #endif

    private var choices: [RemoteSubtitleSearchChoice] {
        let orderedLanguages = RemoteSubtitleSearchLanguages.choices.sorted {
            name(.language($0)).compare(name(.language($1)), options: .caseInsensitive, locale: locale) == .orderedAscending
        }
        let available: [RemoteSubtitleSearchChoice] = (hasSavedLanguages ? [.saved] : []) + orderedLanguages.map { .language($0) }
        return [choice] + available.filter { $0 != choice }
    }

    var body: some View {
        Button { showsChoices = true } label: {
            HStack {
                Text("Language")
                Spacer()
                Text(name(choice)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Language"))
        .accessibilityValue(Text(name(choice)))
        .accessibilityIdentifier("subtitle.search.language")
        #if os(tvOS)
        .focused($rowFocused)
        #endif
        .sheet(isPresented: $showsChoices, onDismiss: restoreFocus) {
            NavigationStack {
                List(choices, id: \.self) { item in
                    let isSelected = item == choice
                    Button {
                        select(item)
                        showsChoices = false
                    } label: {
                        HStack {
                            Text(name(item))
                            Spacer()
                            if isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(identifier(for: item))
                    #if os(tvOS)
                    .focused($focusedLanguage, equals: item)
                    #endif
                }
                #if os(tvOS)
                .defaultFocus($focusedLanguage, choice)
                #endif
                .navigationTitle("Language")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showsChoices = false } }
                }
            }
        }
    }

    private func restoreFocus() {
        #if os(tvOS)
        rowFocused = true
        #endif
    }

    private func name(_ item: RemoteSubtitleSearchChoice) -> String {
        switch item {
        case .saved: String(localized: "Saved Languages", locale: locale)
        case .language(let code): locale.localizedString(forLanguageCode: code) ?? code
        }
    }

    private func identifier(for item: RemoteSubtitleSearchChoice) -> String {
        switch item {
        case .saved: "subtitle.search.language.saved"
        case .language(let code): "subtitle.search.language.\(code)"
        }
    }
}

extension RemoteSubtitleDownloadView where Match == RemoteSubtitleResult, Selection == DownloadedSubtitleSelection {
    init(jellyfinClient client: RemoteSubtitleDownloadClient, initialLanguage: String, savedLanguages: String,
         isCurrent: @escaping @MainActor () -> Bool,
         activate: @escaping @MainActor (DownloadedSubtitleSelection) async throws -> Bool) {
        let codes = JellyfinSavedSubtitleSearchLanguages.requestCodes(
            for: JellyfinSavedSubtitleSearchLanguages.selected(in: savedLanguages)
        )
        let savedSearchProvider: (@MainActor () async throws -> [RemoteSubtitleResult])?
        if codes.isEmpty {
            savedSearchProvider = nil
        } else {
            savedSearchProvider = { try await client.searchSavedLanguages(codes) }
        }
        self.init(initialLanguage: initialLanguage, usesJellyfinLanguagePicker: true,
                  savedSearchProvider: savedSearchProvider,
                  searchProvider: { try await client.search(language: $0) },
                  download: { try await client.download($0, isCurrent: isCurrent) },
                  isCurrent: isCurrent, activate: activate)
    }

    init(client: RemoteSubtitleDownloadClient, initialLanguage: String = "eng", isCurrent: @escaping @MainActor () -> Bool,
         activate: @escaping @MainActor (DownloadedSubtitleSelection) async throws -> Bool) {
        self.init(initialLanguage: initialLanguage, searchProvider: { try await client.search(language: $0) },
                  download: { try await client.download($0, isCurrent: isCurrent) },
                  isCurrent: isCurrent, activate: activate)
    }
}
