#if os(iOS)
import Foundation

struct DownloadQueuePolicy {
    static let preferenceKey = "downloadConcurrentCount"
    static let defaultLimit = 2
    static let options = 1...8

    static func effectiveLimit(_ value: Int) -> Int {
        min(max(value, options.lowerBound), options.upperBound)
    }
}
#endif
