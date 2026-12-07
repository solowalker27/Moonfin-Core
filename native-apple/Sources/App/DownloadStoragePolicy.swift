#if os(iOS)
import Foundation

struct DownloadStoragePolicy {
    static let limitMBKey = "downloadStorageLimitMB"
    static let mib: Int64 = 1_024 * 1_024
    static let volumeReserve = 200 * mib
    let limitMB: Int

    var isLimited: Bool { limitMB > 0 }

    static func options(including current: Int) -> [Int] {
        Set([0, 1_024, 2_048, 5_120, 10_240, 20_480, 51_200, 102_400, max(0, current)]).sorted()
    }

    private var configuredBudget: Int64 {
        let budget = Int64(limitMB).multipliedReportingOverflow(by: Self.mib)
        return budget.overflow ? Int64.max : budget.partialValue
    }

    func admits(completedBytes: Int64, reservations: [Int64], estimatedBytes: Int64) -> Bool {
        guard isLimited else { return true }
        return Self.fits(budget: configuredBudget, occupied: completedBytes,
                         reservations: reservations, estimatedBytes: estimatedBytes)
    }

    func headroom(completedBytes: Int64, reservations: [Int64], availableVolumeBytes: Int64?) -> Int64? {
        var remaining: Int64?
        if isLimited {
            remaining = Self.unreserved(budget: configuredBudget, occupied: completedBytes, reservations: reservations) ?? 0
        }
        if let availableVolumeBytes {
            let volume = Self.unreserved(budget: availableVolumeBytes, occupied: Self.volumeReserve,
                                         reservations: reservations) ?? 0
            remaining = min(remaining ?? volume, volume)
        }
        return remaining
    }

    static func admitsVolume(availableBytes: Int64?, reservations: [Int64], estimatedBytes: Int64) -> Bool {
        guard let availableBytes else { return true }
        return fits(budget: availableBytes, occupied: volumeReserve,
                    reservations: reservations, estimatedBytes: estimatedBytes)
    }

    static func availableVolumeBytes(at directory: URL) -> Int64? {
        var directory = directory
        let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        directory.removeCachedResourceValue(forKey: key)
        return (try? directory.resourceValues(forKeys: [key]))?.volumeAvailableCapacityForImportantUsage
    }

    private static func fits(budget: Int64, occupied: Int64, reservations: [Int64], estimatedBytes: Int64) -> Bool {
        guard let remaining = unreserved(budget: budget, occupied: occupied, reservations: reservations) else { return false }
        return max(0, estimatedBytes) <= remaining
    }

    private static func unreserved(budget: Int64, occupied: Int64, reservations: [Int64]) -> Int64? {
        let used = max(0, occupied)
        guard used <= budget else { return nil }
        var remaining = budget - used
        for bytes in reservations where bytes > 0 {
            guard bytes <= remaining else { return nil }
            remaining -= bytes
        }
        return remaining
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
