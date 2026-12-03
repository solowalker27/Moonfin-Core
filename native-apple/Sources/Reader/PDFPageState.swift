#if os(iOS)
import Foundation
import PDFKit

struct PDFPageState {
    let pageCount: Int
    private(set) var index: Int

    private static let prefix = "pdf-page:"

    init(pageCount: Int, bookmark: ReaderBookmark?) {
        self.pageCount = pageCount
        if let section = bookmark?.section, section.hasPrefix(Self.prefix),
           let savedPage = Int(section.dropFirst(Self.prefix.count)) {
            index = max(0, min(savedPage, pageCount - 1))
        } else {
            index = 0
        }
    }

    var bookmark: ReaderBookmark { ReaderBookmark(section: Self.prefix + String(index), scrollFraction: 0) }

    @discardableResult mutating func select(_ target: Int) -> Bool {
        guard pageCount > 0 else { return false }
        let destination = min(pageCount - 1, max(0, target))
        guard index != destination else { return false }
        index = destination
        return true
    }

    static func hasPDFHeader(_ prefix: Data) -> Bool {
        prefix.starts(with: "%PDF-".utf8)
    }
}

struct PDFOutlineEntry: Equatable {
    let title: String
    let page: Int
    let depth: Int

    static func entries(in document: PDFDocument) -> [PDFOutlineEntry] {
        guard let root = document.outlineRoot else { return [] }
        var entries: [PDFOutlineEntry] = []
        var remaining = 2_000
        func appendChildren(of parent: PDFOutline, depth: Int) {
            guard depth < 24 else { return }
            for index in 0..<parent.numberOfChildren {
                guard remaining > 0 else { return }
                remaining -= 1
                guard let outline = parent.child(at: index) else { continue }
                if let page = outline.destination?.page ?? (outline.action as? PDFActionGoTo)?.destination.page,
                   let label = outline.label, !label.isEmpty {
                    let pageIndex = document.index(for: page)
                    if document.pageCount > pageIndex && pageIndex >= 0 {
                        entries.append(PDFOutlineEntry(title: label, page: pageIndex, depth: depth))
                    }
                }
                appendChildren(of: outline, depth: depth + 1)
            }
        }
        appendChildren(of: root, depth: 0)
        return entries
    }
}
#endif
