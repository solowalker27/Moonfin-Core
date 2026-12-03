import Foundation
#if os(iOS)
import CoreTransferable
import UniformTypeIdentifiers
#endif

struct AudiobookCSVExport: Sendable {
    enum Scope: String {
        case all, bookmarks, notes
    }

    let filename: String
    private let rows: [Row]

    init(scope: Scope, title: String, chapters: [PlaybackChapter], bookmarks: [AudiobookBookmark],
         notes: [AudiobookNote], timestamp: Date = .now, timeZone: TimeZone = .current) {
        filename = Self.makeFilename(title: title, scope: scope, timestamp: timestamp, timeZone: timeZone)
        var rows: [Row] = []
        if scope == .all {
            rows += chapters.compactMap { chapter in
                guard let position = Int64(exactly: (chapter.start * 1_000).rounded(.down)), position >= 0 else { return nil }
                return Row(position: position, kind: .chapter, content: "")
            }
        }
        if scope != .notes {
            rows += bookmarks.map { Row(position: $0.positionMs, kind: .bookmark, content: "") }
        }
        if scope != .bookmarks {
            rows += notes.map { Row(position: $0.positionMs, kind: .note, content: $0.body) }
        }
        self.rows = rows.sorted {
            $0.position == $1.position ? $0.kind.rawValue < $1.kind.rawValue : $0.position < $1.position
        }
    }

    var data: Data {
        var content = "Timestamp,Type,Content\n"
        for row in rows {
            content += "\(Self.clock(at: row.position)),\(row.kind.name),\(Self.escape(row.content))\n"
        }
        return Data(content.utf8)
    }

    private struct Row: Sendable {
        let position: Int64
        let kind: Kind
        let content: String

        enum Kind: Int, Sendable {
            case chapter, bookmark, note

            var name: String {
                switch self {
                case .chapter: "Chapter"
                case .bookmark: "Bookmark"
                case .note: "Note"
                }
            }
        }
    }

    private static func clock(at milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds / 1_000)
        let hours = seconds / 3_600
        let minutes = seconds / 60 % 60
        let part = pad(seconds % 60)
        return hours > 0 ? "\(hours):\(pad(minutes)):\(part)" : "\(minutes):\(part)"
    }

    private static func pad(_ number: Int64) -> String {
        number < 10 ? "0\(number)" : String(number)
    }

    private static let csvPunctuation = Set("\n\r\",".utf8)

    private static func escape(_ field: String) -> String {
        // Quoting alone does not make a spreadsheet interpret formula-like cells as text.
        let significant = field.unicodeScalars.first {
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "\u{FEFF}"
        }
        let formula = significant.map { "=+-@＝＋－＠".unicodeScalars.contains($0) } ?? false
        let safe = formula ? "'" + field : field
        if safe.utf8.contains(where: csvPunctuation.contains) {
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return safe
    }

    private static func makeFilename(title: String, scope: Scope, timestamp: Date, timeZone: TimeZone) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        var clean = ""
        for scalar in title.unicodeScalars {
            if allowed.contains(scalar) {
                clean.unicodeScalars.append(scalar)
            } else if CharacterSet.whitespaces.contains(scalar) {
                clean.append("_")
            }
        }
        clean = clean.isEmpty ? "audiobook" : String(clean.prefix(120))

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return "\(clean)_\(scope.rawValue)_\(formatter.string(from: timestamp)).csv"
    }
}

#if os(iOS)
extension AudiobookCSVExport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { $0.data }
            .suggestedFileName { $0.filename }
    }
}
#endif
