import Foundation
import Observation

struct AudiobookBookmark: Codable, Equatable, Identifiable {
    let positionMs: Int64
    let label: String
    let createdAt: Date

    var id: Int64 { positionMs }
}

struct AudiobookNote: Codable, Equatable, Identifiable {
    let id: String
    let positionMs: Int64
    let body: String
    let updatedAt: Date
}

@MainActor @Observable
final class AudiobookSavedPlacesStore {
    static let production = AudiobookSavedPlacesStore()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var syncing: Set<ReaderBookmarkKey> = []
    @ObservationIgnored private var needsSync: Set<ReaderBookmarkKey> = []
    private var records: [ReaderBookmarkKey: Record] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func bookmarks(for key: ReaderBookmarkKey) -> [AudiobookBookmark] {
        record(for: key).bookmarks.sorted
    }

    func notes(for key: ReaderBookmarkKey) -> [AudiobookNote] {
        record(for: key).notes.sorted
    }

    func addBookmark(at position: Int64, label: String, for key: ReaderBookmarkKey, now: Date = .now) {
        let bookmark = AudiobookBookmark(positionMs: max(0, position), label: label, createdAt: now)
        edit(key) { $0.bookmarks.set(bookmark, id: bookmark.id, at: now) }
    }

    static func positionMilliseconds(fromSourceTime seconds: Double) -> Int64 {
        max(0, Int64(exactly: (seconds * 1_000).rounded(.down)) ?? 0)
    }

    @discardableResult
    func addBookmark(atSourceTime seconds: Double, for playback: PlaybackRequest) -> Int64? {
        guard let key = playback.savedPlacesKey else { return nil }
        let position = Self.positionMilliseconds(fromSourceTime: seconds)
        let label = Duration.milliseconds(position).formatted(.time(pattern: .hourMinuteSecond))
        addBookmark(at: position, label: label, for: key)
        synchronizePlaybackEdit(for: playback)
        return position
    }

    func removeBookmark(at position: Int64, for key: ReaderBookmarkKey, now: Date = .now) {
        edit(key) { $0.bookmarks.set(nil, id: position, at: now) }
    }

    @discardableResult
    func saveNote(_ body: String, at position: Int64, id: String? = nil, for key: ReaderBookmarkKey,
                  now: Date = .now) -> String? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let identity = id ?? UUID().uuidString
        edit(key) { record in
            let original = record.notes.values[identity]
            let note = AudiobookNote(id: identity, positionMs: original?.positionMs ?? max(0, position),
                                     body: text, updatedAt: now)
            record.notes.set(note, id: identity, at: now)
        }
        return identity
    }

    func saveNote(_ body: String, at position: Int64, id: String? = nil, for playback: PlaybackRequest) {
        guard let key = playback.savedPlacesKey, saveNote(body, at: position, id: id, for: key) != nil else { return }
        synchronizePlaybackEdit(for: playback)
    }

    private func synchronizePlaybackEdit(for playback: PlaybackRequest) {
        guard let companion = AudiobookSavedPlacesClient(playback: playback) else { return }
        Task { await synchronize(companion.key, with: companion) }
    }

    func removeNote(_ id: String, for key: ReaderBookmarkKey, now: Date = .now) {
        edit(key) { $0.notes.set(nil, id: id, at: now) }
    }

    func synchronize(_ key: ReaderBookmarkKey, with companion: AudiobookSavedPlacesClient) async {
        guard key == companion.key else { return }
        guard syncing.insert(key).inserted else {
            needsSync.insert(key)
            return
        }
        defer {
            syncing.remove(key)
            needsSync.remove(key)
        }
        repeat {
            needsSync.remove(key)
            guard let incoming = try? await companion.load(), !Task.isCancelled else { return }
            var reconciled = record(for: key)
            if let bookmarks = incoming.bookmarks { reconciled.bookmarks.merge(bookmarks) }
            if let notes = incoming.notes { reconciled.notes.merge(notes) }
            save(reconciled, for: key)
            await pushPending(reconciled, supportedBy: incoming, to: companion)
        } while needsSync.contains(key) && !Task.isCancelled
    }

    private func pushPending(_ record: Record, supportedBy snapshot: AudiobookSavedPlacesClient.Snapshot,
                             to companion: AudiobookSavedPlacesClient) async {
        let key = companion.key
        if snapshot.bookmarks != nil, !record.bookmarks.pending.isEmpty, !Task.isCancelled {
            do {
                try await companion.saveBookmarks(record.bookmarks.sorted)
                var current = self.record(for: key)
                current.bookmarks.acknowledge(record.bookmarks.pending)
                save(current, for: key)
            } catch {
                // The pending revisions stay on this profile for the next retry.
            }
        }
        if snapshot.notes != nil, !record.notes.pending.isEmpty, !Task.isCancelled {
            do {
                try await companion.saveNotes(record.notes.sorted)
                var current = self.record(for: key)
                current.notes.acknowledge(record.notes.pending)
                save(current, for: key)
            } catch {
                // A failed notes write does not discard local edits or acknowledged bookmarks.
            }
        }
    }

    private func record(for key: ReaderBookmarkKey) -> Record {
        if let record = records[key] { return record }
        guard let storage = key.storageKey(for: "audiobook-places"), let data = defaults.data(forKey: storage) else {
            return Record()
        }
        return (try? JSONDecoder().decode(Record.self, from: data)) ?? Record()
    }

    private func save(_ record: Record, for key: ReaderBookmarkKey) {
        guard let storage = key.storageKey(for: "audiobook-places"), let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: storage)
        records[key] = record
    }

    private func edit(_ key: ReaderBookmarkKey, mutate: (inout Record) -> Void) {
        var record = record(for: key)
        mutate(&record)
        save(record, for: key)
        if syncing.contains(key) { needsSync.insert(key) }
    }

    private struct Record: Codable {
        var bookmarks = Category<AudiobookBookmark>()
        var notes = Category<AudiobookNote>()
    }

    private struct Mutation: Codable, Equatable {
        let timestamp: Date
        var revision = UUID()
    }

    private struct Category<Place: SavedPlace>: Codable {
        var values: [Place.ID: Place] = [:]
        var pending: [Place.ID: Mutation] = [:]

        var sorted: [Place] {
            values.values.sorted {
                $0.positionMs == $1.positionMs ? $0.id < $1.id : $0.positionMs < $1.positionMs
            }
        }

        mutating func set(_ value: Place?, id: Place.ID, at time: Date) {
            values[id] = value
            pending[id] = Mutation(timestamp: time)
        }

        mutating func merge(_ received: [Place]) {
            var merged = Dictionary(received.map { ($0.id, $0) }, uniquingKeysWith: {
                $0.modifiedAt >= $1.modifiedAt ? $0 : $1
            })
            for (id, mutation) in pending {
                if let candidate = merged[id], candidate.modifiedAt > mutation.timestamp {
                    pending[id] = nil
                } else {
                    merged[id] = values[id]
                }
            }
            values = merged
        }

        mutating func acknowledge(_ posted: [Place.ID: Mutation]) {
            pending = pending.filter { posted[$0.key] != $0.value }
        }
    }
}

private protocol SavedPlace: Codable, Identifiable where ID: Codable & Comparable {
    var positionMs: Int64 { get }
    var modifiedAt: Date { get }
}

extension AudiobookBookmark: SavedPlace {
    fileprivate var modifiedAt: Date { createdAt }
}

extension AudiobookNote: SavedPlace {
    fileprivate var modifiedAt: Date { updatedAt }
}
