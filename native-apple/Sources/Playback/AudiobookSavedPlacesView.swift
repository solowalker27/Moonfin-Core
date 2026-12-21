import SwiftUI

struct AudiobookSavedPlacesView: View {
    @State private var draft: AudiobookNoteDraft?
    private let store = AudiobookSavedPlacesStore.production

    let session: NativePlayerSession
    let key: ReaderBookmarkKey
    let close: () -> Void

    var body: some View {
        List {
            Section("Bookmarks") {
                Button("Add bookmark", systemImage: "bookmark") {
                    store.addBookmark(atSourceTime: session.navigationPosition, for: session.request)
                }
                .accessibilityIdentifier("playback.audio.bookmark.add")
                ForEach(store.bookmarks(for: key)) { bookmark in
                    HStack {
                        Button {
                            jump(to: bookmark.positionMs)
                        } label: {
                            Label(bookmark.label.isEmpty ? timeLabel(bookmark.positionMs) : bookmark.label,
                                  systemImage: "bookmark.fill")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("playback.audio.bookmark.jump.\(bookmark.id)")
                        Spacer()
                        Menu {
                            Button("Remove Bookmark", systemImage: "trash", role: .destructive) {
                                store.removeBookmark(at: bookmark.positionMs, for: key)
                                synchronizeAfterEdit()
                            }
                        } label: {
                            Label("Bookmark Actions", systemImage: "ellipsis.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            }

            Section("Notes") {
                Button("Add note", systemImage: "square.and.pencil") {
                    openNote(AudiobookNoteDraft(position: currentPosition))
                }
                .accessibilityIdentifier("playback.audio.note.add")
                ForEach(store.notes(for: key)) { note in
                    HStack {
                        Button {
                            jump(to: note.positionMs)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(note.body)
                                    .lineLimit(2)
                                Text(timeLabel(note.positionMs))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("playback.audio.note.jump.\(note.id)")
                        Spacer()
                        Menu {
                            Button("Edit note", systemImage: "pencil") {
                                openNote(AudiobookNoteDraft(position: note.positionMs, noteID: note.id, body: note.body))
                            }
                            Button("Remove Note", systemImage: "trash", role: .destructive) {
                                store.removeNote(note.id, for: key)
                                synchronizeAfterEdit()
                            }
                        } label: {
                            Label("Note Actions", systemImage: "ellipsis.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle("Bookmarks and Notes")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: close)
                    .accessibilityIdentifier("playback.audio.places.done")
            }
            #if os(iOS)
            ToolbarItem(placement: .primaryAction) {
                exportMenu
            }
            #endif
        }
        .task { await synchronize() }
        .sheet(item: $draft, onDismiss: session.resumeAfterNavigation) { note in
            AudiobookNoteEditor(draft: note) { body in
                store.saveNote(body, at: note.position, id: note.noteID, for: session.request)
            }
        }
    }

    #if os(iOS)
    @ViewBuilder private var exportMenu: some View {
        let chapters = session.navigation.chapters
        let bookmarks = store.bookmarks(for: key)
        let notes = store.notes(for: key)
        if !chapters.isEmpty || !bookmarks.isEmpty || !notes.isEmpty {
            Menu {
                if !bookmarks.isEmpty {
                    exportLink(.bookmarks, chapters: chapters, bookmarks: bookmarks, notes: notes)
                }
                if !notes.isEmpty {
                    exportLink(.notes, chapters: chapters, bookmarks: bookmarks, notes: notes)
                }
                exportLink(.all, chapters: chapters, bookmarks: bookmarks, notes: notes)
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("playback.audio.export.menu")
        }
    }

    private func exportLink(_ scope: AudiobookCSVExport.Scope, chapters: [PlaybackChapter],
                            bookmarks: [AudiobookBookmark], notes: [AudiobookNote]) -> some View {
        let export = AudiobookCSVExport(scope: scope, title: session.request.title, chapters: chapters,
                                        bookmarks: bookmarks, notes: notes)
        return ShareLink(item: export, preview: SharePreview(export.filename)) {
            switch scope {
            case .all: Label("Export All", systemImage: "tablecells")
            case .bookmarks: Label("Export Bookmarks", systemImage: "tablecells")
            case .notes: Label("Export Notes", systemImage: "tablecells")
            }
        }
        .accessibilityIdentifier("playback.audio.export.\(scope.rawValue)")
    }
    #endif

    private var currentPosition: Int64 {
        AudiobookSavedPlacesStore.positionMilliseconds(fromSourceTime: session.navigationPosition)
    }

    private func timeLabel(_ milliseconds: Int64) -> String {
        Duration.milliseconds(milliseconds).formatted(.time(pattern: .hourMinuteSecond))
    }

    private func openNote(_ note: AudiobookNoteDraft) {
        session.pauseForNavigation()
        draft = note
    }

    private func jump(to position: Int64) {
        Task {
            await session.seekFromNavigation(to: Double(position) / 1_000)
            close()
        }
    }

    private func synchronizeAfterEdit() {
        Task { await synchronize() }
    }

    private func synchronize() async {
        guard let companion = AudiobookSavedPlacesClient(playback: session.request) else { return }
        await store.synchronize(key, with: companion)
    }
}

struct AudiobookNoteDraft: Identifiable {
    let id = UUID()
    let position: Int64
    var noteID: String?
    var body = ""
}

struct AudiobookNoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText: String
    let draft: AudiobookNoteDraft
    let save: (String) -> Void

    init(draft: AudiobookNoteDraft, save: @escaping (String) -> Void) {
        self.draft = draft
        self.save = save
        _bodyText = State(initialValue: draft.body)
    }

    var body: some View {
        NavigationStack {
            Form {
                #if os(tvOS)
                LabeledContent("Position") {
                    Text(Duration.milliseconds(draft.position), format: .time(pattern: .hourMinuteSecond))
                        .monospacedDigit()
                }
                .accessibilityIdentifier("playback.audio.note.position")

                TextField("Note", text: $bodyText)
                    .accessibilityIdentifier("playback.audio.note.body")
                #else
                TextEditor(text: $bodyText)
                    .frame(minHeight: 160)
                    .accessibilityLabel("Note")
                    .accessibilityIdentifier("playback.audio.note.body")
                #endif
            }
            .navigationTitle(draft.noteID == nil ? Text("Add note") : Text("Edit note"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(bodyText)
                        dismiss()
                    }
                    .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("playback.audio.note.save")
                }
            }
        }
    }
}
