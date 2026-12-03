import Foundation
import SwiftUI
import AVKit

struct TrailerChoice: Identifiable {
    let id: String
    let title: String
    let isSubtitled: Bool
    var item: MediaItem? = nil
    var url: URL? = nil

    enum RemotePresentation: Equatable {
        case inline
        case external(canPlayInline: Bool)
    }

    func remotePresentation(prefersExternal: Bool) -> RemotePresentation? {
        guard item == nil, let url else { return nil }
        let directMedia = ["mp4", "mov", "m4v", "m3u8"].contains(url.pathExtension.lowercased())
        return directMedia && !prefersExternal ? .inline : .external(canPlayInline: directMedia)
    }

    static func make(local: [MediaItem], remote: [MediaItem.RemoteTrailer]) -> [Self] {
        var seen = Set<String>()
        let files = local.compactMap { item -> Self? in
            let id = "local:" + item.id
            guard seen.insert(id).inserted else { return nil }
            let label = name(item.name, fallback: "Trailer")
            return Self(id: id, title: label.title, isSubtitled: label.subtitled, item: item)
        }
        let links = remote.compactMap { entry -> Self? in
            guard let value = entry.address?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, let sourceURL = parts.url else { return nil }
            let video = youtubeID(parts)
            let id = video.map { "youtube:" + $0 } ?? sourceURL.absoluteString
            guard seen.insert(id).inserted else { return nil }
            let url = video.flatMap { URL(string: "https://www.youtube.com/watch?v=" + $0) } ?? sourceURL
            let label = name(entry.name, fallback: "Online Trailer")
            return Self(id: id, title: label.title, isSubtitled: label.subtitled, url: url)
        }
        return files + links
    }

    private static func name(_ value: String?, fallback: String) -> (title: String, subtitled: Bool) {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = "[subtitled]"
        let subtitled = trimmed.lowercased().hasSuffix(suffix)
        let title = subtitled ? String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        return (title.isEmpty ? fallback : title, subtitled)
    }

    static func youtubeID(_ components: URLComponents) -> String? {
        let host = components.host?.lowercased()
        let path = components.path.split(separator: "/")
        var candidate: String?
        switch host {
        case "youtu.be":
            candidate = path.count == 1 ? String(path[0]) : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "www.youtube-nocookie.com":
            if path == ["watch"] {
                candidate = components.queryItems?.first { $0.name == "v" }?.value
            } else if path.count == 2, ["embed", "shorts", "live"].contains(String(path[0])) {
                candidate = String(path[1])
            }
        default: return nil
        }
        guard let candidate, candidate.count == 11,
              candidate.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return candidate
    }
}

struct TrailerChooserButton: View {
    let choices: [TrailerChoice]
    let play: (MediaItem) -> Void
    var prefersExternal = false

    @Environment(\.openURL) private var openURL
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var showing = false
    @State private var selection: TrailerChoice?
    @State private var remote: TrailerChoice?
    @State private var error = false

    var body: some View {
        Button("Trailers", systemImage: "film") { showing = true }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("detail.trailer-chooser")
            .sheet(isPresented: $showing, onDismiss: openSelection) {
                NavigationStack {
                    List(choices) { choice in
                        Button {
                            selection = choice
                            showing = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(choice.title, systemImage: choice.item != nil ? "play.circle" : "arrow.up.right.square")
                                if choice.isSubtitled {
                                    Text("Subtitled").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .navigationTitle("Trailers")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { showing = false } }
                    }
                }
            }
            .fullScreenCover(item: $remote) { choice in
                if let url = choice.url { RemoteTrailerPlayer(title: choice.title, url: url) }
            }
            .alert("Can’t Open Trailer", isPresented: $error) {
                Button("OK", role: .cancel) {}
            }
    }

    private func openSelection() {
        guard let choice = selection else { return }
        selection = nil
        guard kidsModePolicy.allows(.externalLinks) else { return }
        if let item = choice.item {
            play(item)
            return
        }
        guard let url = choice.url, let presentation = choice.remotePresentation(prefersExternal: prefersExternal) else { return }
        switch presentation {
        case .inline:
            remote = choice
        case .external(let canPlayInline):
            openURL(url) { accepted in
                guard !accepted else { return }
                if canPlayInline { remote = choice } else { error = true }
            }
        }
    }
}

private struct RemoteTrailerPlayer: View {
    let title: String
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()

    var body: some View {
        NavigationStack {
            VideoPlayer(player: player)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "xmark") { dismiss() } }
                }
                .task {
                    player.replaceCurrentItem(with: AVPlayerItem(url: url))
                    player.play()
                }
                .onDisappear {
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                }
                #if os(tvOS)
                .onExitCommand { dismiss() }
                #endif
        }
    }
}
