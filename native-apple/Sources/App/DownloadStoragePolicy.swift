#if os(iOS)
import Foundation

struct DownloadStoragePolicy {
    static let limitMBKey = "downloadStorageLimitMB"
    static let mib: Int64 = 1_024 * 1_024
    let limitMB: Int

    var isLimited: Bool { limitMB > 0 }

    static func options(including current: Int) -> [Int] {
        Set([0, 1_024, 2_048, 5_120, 10_240, 20_480, 51_200, 102_400, max(0, current)]).sorted()
    }

    func admits(completedBytes: Int64, reservations: [Int64], estimatedBytes: Int64) -> Bool {
        guard isLimited else { return true }
        let budget = Int64(limitMB).multipliedReportingOverflow(by: Self.mib)
        var remaining = budget.overflow ? Int64.max : budget.partialValue
        let used = max(0, completedBytes)
        guard used <= remaining else { return false }
        remaining -= used
        for bytes in reservations where bytes > 0 {
            guard bytes <= remaining else { return false }
            remaining -= bytes
        }
        return max(0, estimatedBytes) <= remaining
    }

    static func estimate(runtimeTicks: Int64?, sources: [MediaItem.Source], sourceID: String?,
                         quality: OfflineDownloadQuality) -> Int64 {
        let source = sources.first { $0.id == sourceID } ?? sources.first
        return estimate(runtimeTicks: runtimeTicks, sourceRuntimeTicks: source?.runtimeTicks,
                        originalBytes: source?.mediaInformation?.size ?? 0, quality: quality)
    }

    static func estimate(runtimeTicks: Int64?, sourceRuntimeTicks: Int64?, originalBytes: Int64,
                         quality: OfflineDownloadQuality) -> Int64 {
        guard let conversion = quality.conversion else { return originalBytes }
        let ticks = [runtimeTicks, sourceRuntimeTicks].compactMap { $0 }.first { $0 >= 10_000 }
        guard let ticks else { return originalBytes }
        let milliseconds = ticks / 10_000
        let bitRate = conversion.videoBitRate + conversion.audioBitRate
        let bytes = (Double(milliseconds) * Double(bitRate) / 8_000 * 1.03).rounded()
        return bytes < Double(Int64.max) ? Int64(bytes) : Int64.max
    }
}
#endif
