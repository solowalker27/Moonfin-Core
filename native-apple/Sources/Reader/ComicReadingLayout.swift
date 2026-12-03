import Foundation

enum ComicReadingLayout: String, CaseIterable {
    case single = "Single Page"
    case twoPage = "Two-Page Spread"
    case continuous = "Continuous Scroll"

    func usesSpreads(width: CGFloat, height: CGFloat) -> Bool {
        self == .twoPage && width >= 700 && width > height
    }
}

struct ComicPageSequence {
    let pageCount: Int
    let usesSpreads: Bool

    func visiblePages(at page: Int, rightToLeft: Bool) -> [Int] {
        guard (0..<pageCount).contains(page) else { return [] }
        let first = usesSpreads ? page - page % 2 : page
        guard usesSpreads && first + 1 < pageCount else { return [first] }
        return rightToLeft ? [first + 1, first] : [first, first + 1]
    }

    func page(after page: Int, moving direction: Int) -> Int? {
        guard let first = visiblePages(at: page, rightToLeft: false).first else { return nil }
        let destination = first + direction * (usesSpreads ? 2 : 1)
        return (0..<pageCount).contains(destination) ? destination : nil
    }
}
