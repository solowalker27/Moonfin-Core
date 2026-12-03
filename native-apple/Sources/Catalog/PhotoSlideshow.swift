import Foundation
import SwiftUI

struct PhotoSlideshowState {
    let count: Int
    let interval: TimeInterval
    private(set) var index: Int
    private(set) var generation = 0
    private(set) var isPlaying = false
    private(set) var deadline: Date?
    private var currentIsReady = false

    init(count: Int, interval: TimeInterval = 5, initialIndex: Int = 0) {
        self.count = max(0, count)
        self.interval = interval
        index = min(max(0, initialIndex), max(0, count - 1))
    }

    mutating func select(_ index: Int) {
        guard (0..<count).contains(index), self.index != index else { return }
        self.index = index
        generation += 1
        currentIsReady = false
        deadline = nil
    }

    mutating func ready(generation: Int, at now: Date) {
        guard generation == self.generation, !currentIsReady else { return }
        currentIsReady = true
        if isPlaying { deadline = now.addingTimeInterval(interval) }
    }

    mutating func play(at now: Date) {
        guard count > 1, !isPlaying else { return }
        if index == count - 1 { select(0) }
        isPlaying = true
        if currentIsReady { deadline = now.addingTimeInterval(interval) }
    }

    mutating func pause() {
        isPlaying = false
        deadline = nil
    }

    @discardableResult mutating func advanceIfDue(at now: Date) -> Bool {
        guard let deadline, now >= deadline else { return false }
        guard index + 1 < count else {
            pause()
            return false
        }
        select(index + 1)
        return true
    }
}

struct PhotoGalleryButton: View {
    let catalog: CatalogModel
    var photo: MediaItem? = nil
    var album: MediaItem? = nil
    @State private var showing = false

    var body: some View {
        Button(photo == nil ? "Slideshow" : "View Photo", systemImage: "photo.on.rectangle.angled") {
            showing = true
        }
        .accessibilityIdentifier(photo == nil ? "photo.slideshow" : "photo.open")
        .fullScreenCover(isPresented: $showing) {
            PhotoGalleryLoader(catalog: catalog, photo: photo, album: album)
        }
    }
}

private struct PhotoGalleryLoader: View {
    let catalog: CatalogModel
    let photo: MediaItem?
    let album: MediaItem?

    @Environment(\.dismiss) private var dismiss
    @State private var photos: [MediaItem]?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            Group {
                if let photos {
                    if photos.isEmpty {
                        ContentUnavailableView("No Photos", systemImage: "photo")
                    } else {
                        PhotoGalleryView(server: catalog.server, photos: photos, initialID: photo?.id, autoplay: photo == nil)
                    }
                } else if let error {
                    ContentUnavailableView {
                        Label("Photos Unavailable", systemImage: "photo")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                } else {
                    ProgressView("Loading Photos")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("photo.done")
                }
            }
        }
        .task(id: retry) {
            do {
                let loaded = try await catalog.photos(album: album, alongside: photo)
                try Task.checkCancellation()
                photos = loaded
            } catch where !Task.isCancelled {
                if let photo { photos = [photo] } else { self.error = error.localizedDescription }
            } catch {}
        }
    }
}

private struct PhotoGalleryView: View {
    let server: MediaServer?
    let photos: [MediaItem]
    let autoplay: Bool

    @Environment(\.scenePhase) private var scenePhase
    @State private var show: PhotoSlideshowState

    init(server: MediaServer?, photos: [MediaItem], initialID: String?, autoplay: Bool) {
        self.server = server
        self.photos = photos
        self.autoplay = autoplay
        _show = State(initialValue: PhotoSlideshowState(count: photos.count,
            initialIndex: photos.firstIndex { $0.id == initialID } ?? 0))
    }

    private var photo: MediaItem { photos[show.index] }

    var body: some View {
        VStack(spacing: 12) {
            presentation(photo, generation: show.generation)
                .id(show.generation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 32).onEnded { gesture in
                    let x = gesture.translation.width
                    guard abs(x) > abs(gesture.translation.height) else { return }
                    show.select(show.index + (x < 0 ? 1 : -1))
                })
                #endif
            if photos.count > 1 {
                HStack {
                    Button("Previous Photo", systemImage: "chevron.left") { show.select(show.index - 1) }
                        .disabled(show.index == 0)
                    Spacer()
                    Text("Photo \(show.index + 1) of \(photos.count)")
                        .font(.footnote)
                        .accessibilityIdentifier("photo.position")
                    Spacer()
                    Button("Next Photo", systemImage: "chevron.right") { show.select(show.index + 1) }
                        .disabled(show.index + 1 == photos.count)
                }
                .padding(.horizontal)
            }
        }
        .navigationTitle(photo.name)
        .toolbar {
            if photos.count > 1 {
                ToolbarItem {
                    Button(show.isPlaying ? "Pause Slideshow" : "Play Slideshow",
                           systemImage: show.isPlaying ? "pause.fill" : "play.fill") {
                        if show.isPlaying { show.pause() } else { show.play(at: .now) }
                    }
                }
            }
        }
        .onAppear { if autoplay { show.play(at: .now) } }
        .onDisappear { show.pause() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { show.pause() }
        }
        .task(id: show.deadline) {
            guard let deadline = show.deadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                try Task.checkCancellation()
                show.advanceIfDue(at: .now)
            } catch {}
        }
    }

    private func presentation(_ photo: MediaItem, generation: Int) -> some View {
        AsyncImage(url: server?.photoArtwork(for: photo)) { phase in
            switch phase {
            case .empty where server?.photoArtwork(for: photo) != nil:
                ProgressView("Loading Photo").tint(.white)
            case .success(let image):
                image.resizable().scaledToFit()
                    .accessibilityLabel(photo.name)
                    .onAppear { show.ready(generation: generation, at: .now) }
            default:
                ContentUnavailableView("Image Unavailable", systemImage: "photo")
                    .foregroundStyle(.white)
                    .onAppear { show.ready(generation: generation, at: .now) }
            }
        }
    }
}
