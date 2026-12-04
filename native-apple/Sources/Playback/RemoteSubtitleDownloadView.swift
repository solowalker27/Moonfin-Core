import SwiftUI

protocol RemoteSubtitleListItem: Identifiable {
    var label: String { get }
    var details: String { get }
}

private let remoteSubtitleLanguageCodes = [
    "ara", "bul", "chi", "hrv", "cze", "dan", "dut", "eng", "est", "fin", "fre", "ger", "gre", "heb", "hin", "hun",
    "ind", "ita", "jpn", "kor", "lav", "lit", "may", "nor", "pol", "por", "rum", "rus", "srp", "slo", "slv", "spa",
    "swe", "tam", "tel", "tha", "tur", "ukr", "vie"
]

struct RemoteSubtitleDownloadView<Match: RemoteSubtitleListItem, Selection>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var language = "eng"
    @State private var results: [Match] = []
    @State private var downloaded: Match?
    @State private var isSearching = true
    @State private var outcome: String?

    let searchProvider: @MainActor (String) async throws -> [Match]
    let download: @MainActor (Match) async throws -> Selection?
    let isCurrent: @MainActor () -> Bool
    let activate: @MainActor (Selection) async throws -> Bool

    var body: some View {
        NavigationStack {
            List {
                Picker("Language", selection: $language) {
                    ForEach(remoteSubtitleLanguageCodes.sorted { languageLabel($0).localizedCompare(languageLabel($1)) == .orderedAscending },
                            id: \.self) { code in
                        Text(languageLabel(code)).tag(code)
                    }
                }
                .disabled(downloaded != nil)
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

extension RemoteSubtitleDownloadView where Match == RemoteSubtitleResult, Selection == DownloadedSubtitleSelection {
    init(client: RemoteSubtitleDownloadClient, isCurrent: @escaping @MainActor () -> Bool,
         activate: @escaping @MainActor (DownloadedSubtitleSelection) -> Bool) {
        self.init(searchProvider: { try await client.search(language: $0) },
                  download: { try await client.download($0, isCurrent: isCurrent) },
                  isCurrent: isCurrent, activate: { activate($0) })
    }
}
