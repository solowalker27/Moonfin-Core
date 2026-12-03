import AVKit
import SwiftUI

struct NativePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var session: NativePlayerSession
    @State private var showsNavigation = false
    let onFinish: () -> Void
    let onReplay: (() -> Void)?

    init(
        request: PlaybackRequest,
        onFinish: @escaping () -> Void = {},
        onPosition: ((Int64) -> Void)? = nil,
        onReplay: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil
    ) {
        _session = State(initialValue: NativePlayerSession(request: request, onPosition: onPosition, onActivity: onActivity))
        self.onFinish = onFinish
        self.onReplay = onReplay
    }

    var body: some View {
        let offersNavigation = session.offersNavigation
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: session.player)
                .ignoresSafeArea()
                .allowsHitTesting(!session.isFinished && session.prompt == nil)
                .accessibilityIdentifier("playback-screen")

            if session.isLoading {
                ProgressView("Preparing \(session.request.title)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if session.isFinished {
                VStack(spacing: 16) {
                    Text(session.request.title).font(.headline)
                    Button("Play Again", systemImage: "arrow.counterclockwise") {
                        if let onReplay {
                            onReplay()
                        } else {
                            Task { await session.replay() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            }
        }
        .overlay(alignment: .topLeading) {
            HStack {
                if offersNavigation {
                    Button("Playback Timeline", systemImage: "film.stack") {
                        session.pauseForNavigation()
                        showsNavigation = true
                    }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.timeline.open")
                }
                if session.request.isAudio {
                    Text(session.request.title)
                        .font(.headline)
                }
            }
            .padding()
        }
        .overlay(alignment: .topTrailing) {
            Button("Close Player", systemImage: "xmark") {
                close()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback-close")
            .padding()
        }
        .overlay(alignment: .bottomTrailing) {
            if let marker = session.marker {
                Button(marker.title, systemImage: "forward.end") {
                    Task { await session.skipMarker() }
                }
                .buttonStyle(.glass)
                .padding(.horizontal)
                .padding(.bottom, 64)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showsNavigation, onDismiss: session.resumeAfterNavigation) {
            PlaybackNavigationView(session: session)
        }
        .task { await session.start() }
        .onDisappear { session.stop() }
        .onChange(of: session.isFinished) { _, finished in
            if finished { onFinish() }
        }
        .alert(
            session.prompt?.title ?? "",
            isPresented: Binding(get: { session.prompt != nil }, set: { _ in }),
            presenting: session.prompt
        ) { prompt in
            switch prompt {
            case .edit:
                Button("Play Without Edits") {
                    Task { await session.playWithoutEdits() }
                }
            case .playback(_, let canTranscode):
                if canTranscode {
                    Button("Try Server Transcoding") {
                        Task { await session.start(transcode: true) }
                    }
                }
            }
            Button("Close Player", role: .cancel) { close() }
        } message: { prompt in
            Text(prompt.message)
        }
    }

    private func close() {
        session.stop()
        dismiss()
    }
}
