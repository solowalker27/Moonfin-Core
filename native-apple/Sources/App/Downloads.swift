#if os(iOS)
import AVFoundation
import Foundation
import Network
import SwiftUI

struct FailedDownload: Codable, Identifiable {
    let id: String
    let accountID: String
    let itemID: String
    let title: String
    let runtimeTicks: Int64?
    let mediaType: String
    let seriesID: String?
    let episodeMetadata: DownloadEpisodeMetadata?
    let mediaSourceID: String?
    let reason: String
    var quality: OfflineDownloadQuality? = nil
    var chapters: [PlaybackChapter]? = nil
    var coverArtwork: Data? = nil
    var presentationMetadata: DownloadPresentationMetadata? = nil
    var estimatedBytes: Int64? = nil
    var downloadFileItemID: String? = nil
    var jellyfinMobileSubtitlesSeparate: Bool? = nil
    var jellyfinMobileMovieAudio: JellyfinMobileMovieAudio? = nil
}

struct DownloadOriginalNoticeBatch: Codable, Hashable {
    struct Member: Codable, Hashable {
        let itemID: String
        let mediaSourceID: String?
    }

    let id: UUID
    let members: [Member]
}

struct DownloadedMedia: Codable, Identifiable {
    let id: String
    let title: String
    let fileName: String
    var accountID: String? = nil
    var itemID: String? = nil
    var positionTicks: Int64? = nil
    var runtimeTicks: Int64? = nil
    var mediaType: String? = nil
    var seriesID: String? = nil
    var automaticallyDownloaded: Bool? = nil
    var downloadedAt: Date? = nil
    var kept: Bool? = nil
    var finishedAt: Date? = nil
    var bookmarkUpdatedAt: Date? = nil
    var bookmarkCompleted: Bool? = nil
    var bookmarkPendingSync: Bool? = nil
    var mediaSourceID: String? = nil
    var episodeMetadata: DownloadEpisodeMetadata? = nil
    var offlineCaptions: [OfflineSubtitleRecord]? = nil
    var quality: OfflineDownloadQuality? = nil
    var chapters: [PlaybackChapter]? = nil
    #if os(iOS)
    var jellyfinOfflineMarkers: JellyfinOfflineMarkers? = nil
    #endif
    var presentationMetadata: DownloadPresentationMetadata? = nil
    var automaticKind: AutomaticDownloadKind? = nil
    var recoveredTerminalNotice: Bool? = nil
    var originalNoticeBatch: DownloadOriginalNoticeBatch? = nil
    var jellyfinMobileSubtitlesSeparate: Bool? = nil

    var isSmartDownload: Bool { automaticallyDownloaded == true && (automaticKind ?? .smart) == .smart }
    var isBook: Bool { mediaType == "Book" }

    func readerBookmarkKey(accountID: String) -> ReaderBookmarkKey {
        ReaderBookmarkKey(accountID: self.accountID ?? accountID, itemID: itemID ?? id)
    }

    var resumeTicks: Int64 {
        if bookmarkCompleted == true { return 0 }
        let position = max(0, positionTicks ?? 0)
        if let runtimeTicks, runtimeTicks > 0, Double(position) / Double(runtimeTicks) >= 0.95 { return 0 }
        return position
    }

    static func available(_ records: [Self], in folder: URL) -> [Self] {
        records.filter { $0.localFileSize(in: folder) != nil }
    }

    #if MOONFIN_AETHER_COMPATIBILITY
    func supportsMatroskaCompatibility(in folder: URL) -> Bool {
        itemID?.isEmpty == false && mediaSourceID?.isEmpty != true
            && ["Movie", "Episode", "Video", "MusicVideo"].contains(mediaType ?? "")
            && (quality ?? .original) == .original && folder.isFileURL
            && ["mkv", "m2ts"].contains(folder.appendingPathComponent(fileName).pathExtension.lowercased())
            && localFileSize(in: folder) != nil
    }
    #endif

    func localFileSize(in folder: URL) -> Int64? {
        guard fileName == URL(fileURLWithPath: fileName).lastPathComponent else { return nil }
        let url = folder.appendingPathComponent(fileName)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              let size = values?.fileSize, size > 0 else { return nil }
        return Int64(size)
    }
}

@MainActor @Observable
final class DownloadLibrary {
    static let production = DownloadLibrary(demo: false)
    private(set) var items: [DownloadedMedia] = []
    private(set) var transfers: [String: String] = [:]
    private var transferProgress: [String: DownloadTransferProgress] = [:]
    private(set) var wifiAvailability: DownloadNetworkPolicy.WiFiAvailability = .unknown
    var error: String?
    let folder: URL

    private struct Transfer: Codable {
        let accountID: String
        let itemID: String
        let title: String
        let runtimeTicks: Int64?
        let mediaType: String
        let seriesID: String?
        var automatic: Bool
        let episodeMetadata: DownloadEpisodeMetadata?
        let mediaSourceID: String?
        let quality: OfflineDownloadQuality?
        let chapters: [PlaybackChapter]?
        let coverArtwork: Data?
        let presentationMetadata: DownloadPresentationMetadata?
        let estimatedBytes: Int64?
        let downloadFileItemID: String?
        var automaticKind: AutomaticDownloadKind? = nil
        var originalNoticeBatch: DownloadOriginalNoticeBatch? = nil
        var jellyfinMobileSubtitlesSeparate: Bool? = nil
        var jellyfinMobileMovieAudio: JellyfinMobileMovieAudio? = nil

        var automation: AutomaticDownloadKind? { automatic ? automaticKind ?? .smart : nil }
        var id: String { "\(accountID)|\(itemID)" }
    }

    private struct PendingDownload: Codable {
        let attempt: UUID
        var transfer: Transfer
        var fileName: String?
        var recoverableNotice: Bool? = nil
    }

    private struct TerminalBatch {
        let id: UUID
        let recoverable: Bool
    }

    private struct WaitingDownload {
        let id: String
        let request: URLRequest
        let useBackgroundTransfer: Bool
        let requiresBackgroundTransfer: Bool
        let transportPreferences: DownloadTransportPreferences?
    }

    enum AutomaticEpisodeCheck: Equatable {
        case foreground, background
    }

    private let background: (any BackgroundDownloadTransport)?
    private let wifiOnly: () -> Bool
    private let storageLimit: () -> Int
    private let availableVolumeBytes: (URL) -> Int64?
    private let maximumConcurrent: () -> Int
    private let progressTime: () -> TimeInterval
    private let smartDownloadQuality: () -> OfflineDownloadQuality
    private let accountTransportPreferences: (String) -> DownloadTransportPreferences?
    private let followDownloadsEnabled: () -> Bool
    private let followKeepUnwatched: () -> Int
    private let followRemovalDelay: () -> AutoDownloadRemovalDelay
    private let followStorageAlerts: DownloadStorageAlerts?
    private let activity: DownloadActivity?
    private let terminalNotices: DownloadTerminalNotices?
    @ObservationIgnored private var terminalBatches: [String: TerminalBatch] = [:]
    @ObservationIgnored private var transferSamplers: [String: DownloadTransferProgressSampler] = [:]
    @ObservationIgnored private var transferRateExpiry: Task<Void, Never>?
    @ObservationIgnored private var wifiObservation: Task<Void, Never>?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var transferDetails: [String: Transfer] = [:]
    private var waitingDownloads: [WaitingDownload] = []
    private var drainingDownloads = false
    private var pending: [UUID: PendingDownload] = [:]
    private var backgroundAttempts: [String: UUID] = [:]
    private var foregroundAttempts: [String: UUID] = [:]
    private var restoring: Set<UUID> = []
    private var subscriptions: [SmartDownloadSubscription] = []
    private var followedSubscriptions: [AutoDownloadSubscription] = []
    private var globalSmart: [String: GlobalSmartDownloadSettings] = [:]
    @ObservationIgnored private var globalSmartScanning: Set<String> = []
    @ObservationIgnored private var globalSmartRescan: Set<String> = []
    private var findingFollowedEpisodes: Set<AutoDownloadSubscription.Identity> = []
    private var failedDownloads: [FailedDownload] = []
    private var refreshingAccounts: Set<String> = []
    private var syncingProgressAccounts: Set<String> = []
    private var checkingCaptionFiles: Set<String> = []
    private var checkedCaptionFiles: Set<String> = []
    private var repeatedRefreshAccounts: Set<String> = []
    private var playingItems: [String: String] = [:]
    private var recentWatches: [String: [String: Date]] = [:]
    private var automaticErrors: [AutomaticDownloadKind: [String: [String: String]]] = [:]
    private var automaticStorageHolds: [AutomaticDownloadKind: [String: [String: AutomaticDownloadStorageHold]]] = [:]
    private var index: URL { folder.appendingPathComponent("index.json") }
    private var subscriptionsIndex: URL { folder.appendingPathComponent("smart-downloads.json") }
    private var autoSubscriptionsIndex: URL { folder.appendingPathComponent("followed-downloads.json") }
    private var globalSmartIndex: URL { folder.appendingPathComponent("global-smart-downloads.json") }
    private var failedIndex: URL { folder.appendingPathComponent("failed-downloads.json") }
    private var pendingIndex: URL { folder.appendingPathComponent("pending-downloads.json") }

    convenience init(demo: Bool) {
        let fileManager = FileManager.default
        let parent = demo
            ? fileManager.temporaryDirectory
            : fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = parent.appendingPathComponent(demo ? "MoonfinDemo-\(UUID())" : "MoonfinDownloads", isDirectory: true)
        self.init(folder: directory, background: demo ? nil : BackgroundDownloadSession.shared,
                  wifiOnly: { UserDefaults.standard.bool(forKey: DownloadNetworkPolicy.wifiOnlyKey) },
                  wifiUpdates: demo ? nil : OfflineDownloadConnection.changes(requiredInterface: .wifi),
                  storageLimit: { UserDefaults.standard.integer(forKey: DownloadStoragePolicy.limitMBKey) },
                  maximumConcurrent: {
                      UserDefaults.standard.object(forKey: DownloadQueuePolicy.preferenceKey) as? Int ?? DownloadQueuePolicy.defaultLimit
                  },
                  smartDownloadQuality: {
                      OfflineDownloadQuality.smartDefault(UserDefaults.standard.string(forKey: OfflineDownloadQuality.smartDefaultKey))
                  },
                  availableVolumeBytes: DownloadStoragePolicy.availableVolumeBytes,
                  followDownloadsEnabled: {
                      UserDefaults.standard.object(forKey: AutoDownloadPreferences.enabledKey) as? Bool ?? true
                  },
                  followKeepUnwatched: {
                      UserDefaults.standard.object(forKey: AutoDownloadPreferences.keepUnwatchedKey) as? Int
                        ?? AutoDownloadPlanner.defaultKeepUnwatched
                  },
                  followRemovalDelay: {
                      AutoDownloadRemovalDelay.setting(UserDefaults.standard.object(forKey: AutoDownloadRemovalDelay.preferenceKey) as? Int)
                  },
                  followStorageAlerts: demo ? nil : .shared, activity: demo ? nil : .shared,
                  terminalNotices: demo ? nil : .shared,
                  accountTransportPreferences: { accountID in
                      guard !demo, DownloadTransportPreferencesByAccount.supports(accountID) else { return nil }
                      return DownloadTransportPreferencesByAccount.current(for: accountID)
                  })
    }

    init(folder: URL, background: (any BackgroundDownloadTransport)? = nil,
         wifiOnly: @escaping () -> Bool = { false }, wifiUpdates: AsyncStream<Bool>? = nil,
         storageLimit: @escaping () -> Int = { 0 },
         maximumConcurrent: @escaping () -> Int = { DownloadQueuePolicy.defaultLimit },
         progressTime: @escaping () -> TimeInterval = { Date.now.timeIntervalSinceReferenceDate },
         smartDownloadQuality: @escaping () -> OfflineDownloadQuality = { .original },
         availableVolumeBytes: @escaping (URL) -> Int64? = { _ in nil },
         followDownloadsEnabled: @escaping () -> Bool = { true },
         followKeepUnwatched: @escaping () -> Int = { AutoDownloadPlanner.defaultKeepUnwatched },
         followRemovalDelay: @escaping () -> AutoDownloadRemovalDelay = { .never },
         followStorageAlerts: DownloadStorageAlerts? = nil, activity: DownloadActivity? = nil,
         terminalNotices: DownloadTerminalNotices? = nil,
         accountTransportPreferences: @escaping (String) -> DownloadTransportPreferences? = { _ in nil }) {
        self.folder = folder
        self.background = background
        self.wifiOnly = wifiOnly
        self.storageLimit = storageLimit
        self.availableVolumeBytes = availableVolumeBytes
        self.maximumConcurrent = maximumConcurrent
        self.progressTime = progressTime
        self.smartDownloadQuality = smartDownloadQuality
        self.accountTransportPreferences = accountTransportPreferences
        self.followDownloadsEnabled = followDownloadsEnabled
        self.followKeepUnwatched = followKeepUnwatched
        self.followRemovalDelay = followRemovalDelay
        self.followStorageAlerts = followStorageAlerts
        self.activity = activity
        self.terminalNotices = terminalNotices
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            var excluded = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try excluded.setResourceValues(values)
            if fileManager.fileExists(atPath: index.path) {
                let records = try JSONDecoder().decode([DownloadedMedia].self, from: Data(contentsOf: index))
                items = DownloadedMedia.available(records, in: folder)
            }
            if fileManager.fileExists(atPath: subscriptionsIndex.path) {
                subscriptions = try JSONDecoder().decode(
                    [SmartDownloadSubscription].self, from: Data(contentsOf: subscriptionsIndex)
                )
            }
            if fileManager.fileExists(atPath: failedIndex.path) {
                failedDownloads = try JSONDecoder().decode([FailedDownload].self, from: Data(contentsOf: failedIndex))
            }
            if background != nil, fileManager.fileExists(atPath: pendingIndex.path) {
                let records = try JSONDecoder().decode([PendingDownload].self, from: Data(contentsOf: pendingIndex))
                for record in records where backgroundAttempts[record.transfer.id] == nil {
                    pending[record.attempt] = record
                    backgroundAttempts[record.transfer.id] = record.attempt
                    restoring.insert(record.attempt)
                    begin(record.transfer)
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
        if fileManager.fileExists(atPath: autoSubscriptionsIndex.path) {
            do {
                followedSubscriptions = try JSONDecoder().decode([AutoDownloadSubscription].self,
                                                                  from: Data(contentsOf: autoSubscriptionsIndex))
            } catch {
                self.error = error.localizedDescription
            }
        }
        if fileManager.fileExists(atPath: globalSmartIndex.path) {
            do {
                globalSmart = try JSONDecoder().decode([String: GlobalSmartDownloadSettings].self,
                                                       from: Data(contentsOf: globalSmartIndex))
            } catch {
                self.error = error.localizedDescription
            }
        }
        background?.connect { [weak self] event in self?.receive(event) }
        if let wifiUpdates {
            wifiObservation = Task { [weak self] in
                for await connected in wifiUpdates {
                    self?.wifiAvailability = connected ? .available : .unavailable
                }
            }
        }
    }

    deinit {
        wifiObservation?.cancel()
        transferRateExpiry?.cancel()
    }

    func transportPreferences(for accountID: String? = nil) -> DownloadTransportPreferences {
        accountID.flatMap(accountTransportPreferences)
            ?? .init(quality: smartDownloadQuality(), wifiOnly: wifiOnly(), storageLimitMB: storageLimit())
    }

    func wifiOnlyEnabled(for accountID: String? = nil) -> Bool {
        transportPreferences(for: accountID).wifiOnly
    }

    private func networkPolicy(for accountID: String? = nil) -> DownloadNetworkPolicy {
        DownloadNetworkPolicy(wifiOnly: wifiOnlyEnabled(for: accountID), availability: wifiAvailability)
    }

    func canPrepareRemoteDownload(for accountID: String? = nil) -> Bool {
        admitsRemoteDownload(using: networkPolicy(for: accountID), automatic: false)
    }

    private func admitsRemoteDownload(using policy: DownloadNetworkPolicy, automatic: Bool) -> Bool {
        guard let rejection = policy.rejection else { return true }
        if !automatic { error = rejection }
        return false
    }

    private func admitsStorage(for transfer: Transfer, limitMB: Int) -> Bool {
        let policy = DownloadStoragePolicy(limitMB: limitMB)
        let waiting = Set(waitingDownloads.map(\.id))
        let reservations = transferDetails.values.compactMap { active in
            active.id != transfer.id && !waiting.contains(active.id) ? active.estimatedBytes : nil
        }
        let estimate = transfer.estimatedBytes ?? 0
        if policy.isLimited {
            guard policy.admits(completedBytes: completedDownloadBytes(), reservations: reservations, estimatedBytes: estimate) else {
                recordFailure(String(localized: "Storage limit reached. Free up space or increase the limit."), for: transfer)
                return false
            }
        }
        guard DownloadStoragePolicy.admitsVolume(availableBytes: availableVolumeBytes(folder),
                                                 reservations: reservations, estimatedBytes: estimate) else {
            recordFailure(String(localized: "Not enough storage on this device. Free up space and try again."), for: transfer)
            return false
        }
        return true
    }

    private func completedDownloadBytes() -> Int64 {
        items.reduce(Int64(0)) { total, item in
            let used = total.addingReportingOverflow(item.localFileSize(in: folder) ?? 0)
            return used.overflow ? Int64.max : used.partialValue
        }
    }

    private func automaticStorageHeadroom(for accountID: String) -> Int64? {
        let policy = DownloadStoragePolicy(limitMB: transportPreferences(for: accountID).storageLimitMB)
        return policy.headroom(completedBytes: policy.isLimited ? completedDownloadBytes() : 0,
                               reservations: transferDetails.values.compactMap(\.estimatedBytes),
                               availableVolumeBytes: availableVolumeBytes(folder))
    }

    func transferIDs(for accountID: String) -> [String] {
        let queued = waitingDownloads.map(\.id).filter { transferDetails[$0]?.accountID == accountID }
        let queuedIDs = Set(queued)
        let running = transferDetails.values.filter { $0.accountID == accountID && !queuedIDs.contains($0.id) }
            .map(\.id).sorted()
        return running + queued
    }

    func isQueued(_ id: String, accountID: String) -> Bool {
        transferDetails[id]?.accountID == accountID && waitingDownloads.contains { $0.id == id }
    }

    func downloadProgress(for id: String, accountID: String) -> DownloadTransferProgress? {
        guard transferDetails[id]?.accountID == accountID else { return nil }
        return transferProgress[id]
    }

    func downloadConcurrencyChanged() {
        startWaitingDownloads()
    }

    func items(for accountID: String) -> [DownloadedMedia] {
        items.filter { $0.accountID == accountID }
    }

    struct StorageSummary {
        var sizesByID: [String: Int64] = [:]
        var itemCount: Int { sizesByID.count }
        var totalBytes: Int64 { sizesByID.values.reduce(0, +) }
    }

    func storageSummary(for accountID: String) -> StorageSummary {
        items(for: accountID).reduce(into: StorageSummary()) { summary, item in
            summary.sizesByID[item.id] = item.localFileSize(in: folder)
        }
    }

    func file(for item: DownloadedMedia) -> URL {
        folder.appendingPathComponent(item.fileName)
    }

    func audiobookArtwork(for item: DownloadedMedia) -> URL? {
        guard let url = artworkFile(for: item) else { return nil }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              let size = values?.fileSize, (1...AudiobookArtwork.maximumBytes).contains(size) else { return nil }
        return url
    }

    private func artworkFile(for item: DownloadedMedia) -> URL? {
        guard item.fileName == URL(fileURLWithPath: item.fileName).lastPathComponent else { return nil }
        return file(for: item).appendingPathExtension("artwork")
    }

    func download(
        itemID: String, title: String, accountID: String, request: URLRequest,
        runtimeTicks: Int64?, mediaType: String, seriesID: String? = nil, automatic: Bool = false,
        automaticKind: AutomaticDownloadKind? = nil, episodeMetadata: DownloadEpisodeMetadata? = nil, mediaSourceID: String? = nil,
        quality: OfflineDownloadQuality = .original, useBackgroundTransfer: Bool = true,
        chapters: [PlaybackChapter] = [], coverArtwork: Data? = nil,
        presentationMetadata: DownloadPresentationMetadata? = nil, estimatedBytes: Int64? = nil,
        downloadFileItemID: String? = nil,
        requiresBackgroundTransfer: Bool = false, terminalBatch: UUID? = nil,
        originalNoticeBatch: DownloadOriginalNoticeBatch? = nil, jellyfinMobileSubtitlesSeparate: Bool = false,
        jellyfinMobileMovieAudio: JellyfinMobileMovieAudio? = nil
    ) {
        let id = "\(accountID)|\(itemID)"
        if let item = items.first(where: { $0.id == id }) {
            if !automatic && item.automaticallyDownloaded == true { setKept(true, for: item) }
            return
        }
        if var transfer = transferDetails[id] {
            if !automatic && transfer.automatic {
                transfer.automatic = false
                transfer.automaticKind = nil
                if let attempt = backgroundAttempts[id], var record = pending[attempt] {
                    record.transfer = transfer
                    do { try setPending(record) }
                    catch { self.error = error.localizedDescription; return }
                }
                transferDetails[id] = transfer
            }
            return
        }
        let isLocal = request.url?.isFileURL == true
        let preferences = accountTransportPreferences(accountID)
        let policy = DownloadNetworkPolicy(wifiOnly: preferences?.wifiOnly ?? wifiOnly(), availability: wifiAvailability)
        guard isLocal || admitsRemoteDownload(using: policy, automatic: automatic) else { return }
        let localSize = request.url.flatMap { url in
            url.isFileURL ? (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) : nil
        }
        let estimate = localSize ?? estimatedBytes

        let savedChapters = PlaybackNavigationMetadata(chapters: chapters,
            runtime: runtimeTicks.flatMap { $0 > 0 ? Double($0) / 10_000_000 : nil }).chapters
        let transfer = Transfer(accountID: accountID, itemID: itemID, title: title, runtimeTicks: runtimeTicks,
                                mediaType: mediaType, seriesID: seriesID, automatic: automatic,
                                episodeMetadata: episodeMetadata, mediaSourceID: mediaSourceID,
                                quality: quality == .original ? nil : quality,
                                chapters: savedChapters.isEmpty ? nil : savedChapters,
                                coverArtwork: AudiobookArtwork.validated(coverArtwork),
                                presentationMetadata: presentationMetadata, estimatedBytes: estimate,
                                downloadFileItemID: downloadFileItemID, automaticKind: automatic ? automaticKind : nil,
                                originalNoticeBatch: originalNoticeBatch,
                                jellyfinMobileSubtitlesSeparate: jellyfinMobileSubtitlesSeparate ? true : nil,
                                jellyfinMobileMovieAudio: jellyfinMobileMovieAudio)
        let noticeItem = DownloadTerminalNoticeItem(id: itemID, title: title, episode: episodeMetadata)
        if let batch = terminalBatch ?? terminalNotices?.begin(accountID: accountID, items: [noticeItem]) {
            terminalBatches[id] = TerminalBatch(id: batch, recoverable: terminalBatch == nil && !automatic)
        }
        begin(transfer)
        waitingDownloads.append(WaitingDownload(id: id, request: request, useBackgroundTransfer: useBackgroundTransfer,
                                                requiresBackgroundTransfer: requiresBackgroundTransfer,
                                                transportPreferences: preferences))
        startWaitingDownloads()
    }

    private func startWaitingDownloads() {
        guard !drainingDownloads else { return }
        drainingDownloads = true
        defer { drainingDownloads = false }
        let limit = DownloadQueuePolicy.effectiveLimit(maximumConcurrent())
        while !waitingDownloads.isEmpty && transferDetails.count - waitingDownloads.count < limit {
            let next = waitingDownloads.removeFirst()
            guard let transfer = transferDetails[next.id] else { continue }
            start(transfer, request: next.request, useBackgroundTransfer: next.useBackgroundTransfer,
                  requiresBackgroundTransfer: next.requiresBackgroundTransfer,
                  transportPreferences: next.transportPreferences)
        }
    }

    private func whileHoldingDownloads(_ operation: () -> Void) {
        let wasDraining = drainingDownloads
        drainingDownloads = true
        operation()
        drainingDownloads = wasDraining
        startWaitingDownloads()
    }

    private func start(_ transfer: Transfer, request: URLRequest, useBackgroundTransfer: Bool,
                       requiresBackgroundTransfer: Bool, transportPreferences: DownloadTransportPreferences?) {
        let id = transfer.id
        let isLocal = request.url?.isFileURL == true
        let policy = DownloadNetworkPolicy(wifiOnly: transportPreferences?.wifiOnly ?? wifiOnly(),
                                           availability: wifiAvailability)
        guard isLocal || admitsRemoteDownload(using: policy, automatic: transfer.automatic) else {
            end(transfer)
            return
        }
        let admittedLimit = transportPreferences?.storageLimitMB
        guard admitsStorage(for: transfer, limitMB: admittedLimit ?? storageLimit()) else {
            holdFollowingAutomaticDownloads(after: transfer, admittedLimit: admittedLimit)
            end(transfer)
            return
        }
        let request = isLocal ? request : policy.applyingRestriction(to: request)
        if !isLocal, transfer.quality == nil, useBackgroundTransfer, let background, canUseBackgroundTransfer(for: request) {
            do {
                let attempt = UUID()
                try setPending(PendingDownload(attempt: attempt, transfer: transfer,
                                               recoverableNotice: terminalBatches[id]?.recoverable == true ? true : nil))
                backgroundAttempts[id] = attempt
                background.start(request, id: attempt)
            } catch {
                recordFailure(error, for: transfer)
                end(transfer)
            }
            return
        }
        guard !requiresBackgroundTransfer else {
            end(transfer)
            return
        }
        let run = transfer.quality.flatMap { quality in
            activity?.begin(request: request, accountID: transfer.accountID, itemID: transfer.itemID,
                            title: transfer.title, type: transfer.mediaType, runtimeTicks: transfer.runtimeTicks,
                            quality: quality, policy: policy)
        }
        let attempt = UUID()
        foregroundAttempts[id] = attempt
        tasks[id] = Task {
            var hasMedia = false
            defer {
                run?.finish(hasMedia: hasMedia)
                end(transfer)
            }
            var temporaryURL: URL?
            defer {
                if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
            }
            do {
                let source: URL
                let suggestedName: String?
                if isLocal, let url = request.url {
                    source = url
                    suggestedName = url.lastPathComponent
                } else {
                    let (temporary, response) = try await MediaServer.download(run?.request ?? request) { received, expected in
                        Task { @MainActor [weak self] in
                            run?.receivedMedia()
                            guard let self, foregroundAttempts[id] == attempt else { return }
                            recordProgress(for: transfer, received: received, expected: expected)
                        }
                    }
                    source = temporary
                    temporaryURL = temporary
                    guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                        throw URLError(.badServerResponse)
                    }
                    if run != nil, let size = try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        hasMedia = size > 0
                    }
                    suggestedName = response.suggestedFilename
                }
                try Task.checkCancellation()
                let current = transferDetails[id] ?? transfer
                let name = fileName(for: UUID(), suggested: current.quality == nil ? suggestedName : "download.mp4")
                try finishDownload(current, source: source, fileName: name, copy: isLocal)
            } catch where Task.isCancelled {
                return
            } catch {
                recordFailure(error, for: transferDetails[id] ?? transfer)
            }
        }
    }

    private func holdFollowingAutomaticDownloads(after transfer: Transfer, admittedLimit: Int?) {
        let accountID = transfer.accountID
        guard let kind = transfer.automation, let seriesID = transfer.seriesID else { return }
        switch kind {
        case .smart:
            guard smartSubscription(seriesID: seriesID, accountID: accountID) != nil else { return }
        case .followedSeries:
            guard autoDownloadSubscription(seriesID: seriesID, accountID: accountID) != nil else { return }
        case .globalSmart: break
        }
        // Keep the batch in order while letting jobs with a different admitted cap recheck their own capacity.
        let later = waitingDownloads.compactMap { waiting -> Transfer? in
            guard waiting.transportPreferences?.storageLimitMB == admittedLimit,
                  let next = transferDetails[waiting.id],
                  next.accountID == accountID, next.seriesID == seriesID, next.automation == kind else { return nil }
            return next
        }
        let ids = Set(later.map(\.id))
        waitingDownloads.removeAll { ids.contains($0.id) }
        for episode in later { end(episode) }
        let alreadyHeld = storageHold(kind: kind, seriesID: seriesID, accountID: accountID)?.count ?? 0
        let hold = AutomaticDownloadStorageHold(count: 1 + later.count + alreadyHeld, firstEpisodeTitle: transfer.title)
        setStorageHold(hold, kind: kind, seriesID: seriesID, accountID: accountID)
    }

    private func canUseBackgroundTransfer(for request: URLRequest) -> Bool {
        guard let url = request.url, let origin = ServerClientCertificateOrigin(url) else { return true }
        // Background URLSession follows redirects outside the app. Keep the
        // identity and redirect checks on the scoped foreground transport.
        return (try? ServerClientCertificateStore.shared.contains(origin)) == false
    }

    private func begin(_ transfer: Transfer) {
        transfers[transfer.id] = transfer.title
        transferDetails[transfer.id] = transfer
    }

    private func end(_ transfer: Transfer) {
        finishTerminalNotice(for: transfer, result: .canceled)
        transfers[transfer.id] = nil
        transferDetails[transfer.id] = nil
        transferProgress[transfer.id] = nil
        transferSamplers[transfer.id] = nil
        stopTransferRateExpiryWhenIdle()
        foregroundAttempts[transfer.id] = nil
        tasks[transfer.id] = nil
        startWaitingDownloads()
        if transfer.originalNoticeBatch != nil {
            Task { await deliverRecoveredDownloadNotices(for: transfer.accountID) }
        }
    }

    private func receive(_ event: BackgroundDownloadEvent) {
        switch event {
        case .recovered(let nativeIDs):
            whileHoldingDownloads {
                for attempt in restoring.subtracting(nativeIDs) {
                    guard let record = pending[attempt] else { continue }
                    do {
                        guard let name = record.fileName else { throw URLError(.networkConnectionLost) }
                        try finishBackgroundDownload(record, source: nil, fileName: name)
                    } catch {
                        recordFailure(error, for: record.transfer)
                    }
                    endBackground(record)
                }
                for id in nativeIDs where pending[id] == nil { background?.cancel(id) }
                restoring.removeAll()
            }
        case .progress(let attempt, let received, let expected):
            guard let record = pending[attempt], backgroundAttempts[record.transfer.id] == attempt else { return }
            recordProgress(for: record.transfer, received: received, expected: expected)
        case .completed(let attempt, let source, let suggestedName):
            guard var record = pending[attempt], backgroundAttempts[record.transfer.id] == attempt else { return }
            do {
                let name = fileName(for: attempt, suggested: record.transfer.quality == nil ? suggestedName : "download.mp4")
                record.fileName = name
                try setPending(record)
                try finishBackgroundDownload(record, source: source, fileName: name)
            } catch {
                recordFailure(error, for: record.transfer)
            }
            endBackground(record)
        case .failed(let attempt, let error):
            guard let record = pending[attempt], backgroundAttempts[record.transfer.id] == attempt else { return }
            recordFailure(error, for: record.transfer)
            endBackground(record)
        }
    }

    private func recordProgress(for transfer: Transfer, received: Int64, expected: Int64) {
        var sampler = transferSamplers[transfer.id] ?? DownloadTransferProgressSampler()
        let update = sampler.receive(received: received, expected: expected, original: transfer.quality == nil, at: progressTime())
        transferSamplers[transfer.id] = sampler
        guard let update else { return }
        transferProgress[transfer.id] = update
        if update.bytesPerSecond != nil {
            startTransferRateExpiry()
        } else {
            stopTransferRateExpiryWhenIdle()
        }
    }

    func expireStaleTransferRates() {
        let time = progressTime()
        for (id, var sampler) in transferSamplers {
            guard let expired = sampler.expire(at: time) else { continue }
            transferSamplers[id] = sampler
            transferProgress[id] = expired
        }
        stopTransferRateExpiryWhenIdle()
    }

    private func startTransferRateExpiry() {
        guard transferRateExpiry == nil else { return }
        transferRateExpiry = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                guard let self else { return }
                expireStaleTransferRates()
            }
        }
    }

    private func stopTransferRateExpiryWhenIdle() {
        guard transferRateExpiry != nil, !transferProgress.values.contains(where: { $0.bytesPerSecond != nil }) else { return }
        transferRateExpiry?.cancel()
        transferRateExpiry = nil
    }

    private func setPending(_ record: PendingDownload, active: Bool = true) throws {
        var updated = pending
        updated[record.attempt] = active ? record : nil
        let data = try JSONEncoder().encode(Array(updated.values))
        try data.write(to: pendingIndex, options: .atomic)
        pending = updated
    }

    private func endBackground(_ record: PendingDownload, cancelTask: Bool = false) {
        do { try setPending(record, active: false) }
        catch { self.error = error.localizedDescription }
        backgroundAttempts[record.transfer.id] = nil
        if cancelTask { background?.cancel(record.attempt) }
        end(record.transfer)
    }

    private func finishBackgroundDownload(_ record: PendingDownload, source: URL?, fileName: String) throws {
        let transfer = record.transfer
        let recoveredNotice = record.recoverableNotice == true && terminalBatches[transfer.id] == nil
        try finishDownload(transfer, source: source, fileName: fileName, copy: false, recoveredNotice: recoveredNotice)
        if recoveredNotice {
            Task { await deliverRecoveredDownloadNotices(for: transfer.accountID) }
        }
    }

    private func fileName(for id: UUID, suggested: String?) -> String {
        let suffix = suggested.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
        let allowed = suffix.utf8.count <= 12 && suffix.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
        return allowed && !suffix.isEmpty ? id.uuidString + "." + suffix : id.uuidString
    }

    private func finishDownload(_ transfer: Transfer, source: URL?, fileName: String, copy: Bool,
                                recoveredNotice: Bool = false) throws {
        if items.contains(where: { $0.id == transfer.id }) { return }
        guard fileName == URL(fileURLWithPath: fileName).lastPathComponent else { throw URLError(.cannotCreateFile) }
        let item = DownloadedMedia(
            id: transfer.id, title: transfer.title, fileName: fileName, accountID: transfer.accountID,
            itemID: transfer.itemID, runtimeTicks: transfer.runtimeTicks, mediaType: transfer.mediaType,
            seriesID: transfer.seriesID, automaticallyDownloaded: transfer.automatic, downloadedAt: .now,
            mediaSourceID: transfer.mediaSourceID, episodeMetadata: transfer.episodeMetadata, quality: transfer.quality,
            chapters: transfer.chapters, presentationMetadata: transfer.presentationMetadata, automaticKind: transfer.automaticKind,
            recoveredTerminalNotice: recoveredNotice ? true : nil, originalNoticeBatch: transfer.originalNoticeBatch,
            jellyfinMobileSubtitlesSeparate: transfer.jellyfinMobileSubtitlesSeparate
        )
        let destination = file(for: item)
        let cover = artworkFile(for: item)
        if let source {
            if copy { try FileManager.default.copyItem(at: source, to: destination) }
            else { try FileManager.default.moveItem(at: source, to: destination) }
        }
        do {
            guard !DownloadedMedia.available([item], in: folder).isEmpty else { throw URLError(.cannotDecodeContentData) }
            if transfer.quality != nil {
                let file = try FileHandle(forReadingFrom: destination)
                defer { try? file.close() }
                let prefix = try file.read(upToCount: 8)
                guard prefix?.dropFirst(4) == Data("ftyp".utf8) else { throw URLError(.cannotDecodeContentData) }
            }
            if let cover, let artwork = transfer.coverArtwork {
                try? artwork.write(to: cover, options: .atomic)
            }
            try setItems(items + [item])
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let cover { try? FileManager.default.removeItem(at: cover) }
            throw error
        }
        discardFailure(transfer.id, accountID: transfer.accountID)
        finishTerminalNotice(for: transfer, result: .stored)
    }

    private func finishTerminalNotice(for transfer: Transfer, result: DownloadTerminalNotices.Result) {
        guard let batch = terminalBatches.removeValue(forKey: transfer.id) else { return }
        finishTerminalNotice(batch.id, itemID: transfer.itemID, result: result,
                             submitsCompletion: transfer.originalNoticeBatch == nil)
    }

    private func finishTerminalNotice(_ batch: UUID, itemID: String, result: DownloadTerminalNotices.Result,
                                      submitsCompletion: Bool = true) {
        guard let terminalNotices else { return }
        Task { await terminalNotices.finish(batch, itemID: itemID, result: result, submitsCompletion: submitsCompletion) }
    }

    func deliverRecoveredDownloadNotices(for accountID: String) async {
        guard let terminalNotices else { return }
        for media in items(for: accountID) where media.recoveredTerminalNotice == true {
            guard !Task.isCancelled else { return }
            // Recovered background files already use their durable attempt ID for the filename.
            let file = URL(fileURLWithPath: media.fileName).deletingPathExtension().lastPathComponent
            guard let itemID = media.itemID, let attempt = UUID(uuidString: file) else { continue }
            let item = DownloadTerminalNoticeItem(id: itemID, title: media.title, episode: media.episodeMetadata)
            let settled = await terminalNotices.deliverRecovered([item], owner: accountID, attempt: attempt) {
                guard let index = currentDownload(matching: media) else { return false }
                return items[index].recoveredTerminalNotice == true && items[index].localFileSize(in: folder) != nil
            }
            guard settled, let index = currentDownload(matching: media),
                  items[index].recoveredTerminalNotice == true else { continue }

            var next = items
            next[index].recoveredTerminalNotice = nil
            do { try setItems(next) }
            catch { return }
        }
        await deliverOriginalBatchNotices(for: accountID, using: terminalNotices)
    }

    private func deliverOriginalBatchNotices(for accountID: String, using notices: DownloadTerminalNotices) async {
        let batches = Set(items(for: accountID).compactMap(\.originalNoticeBatch))
        for batch in batches {
            guard !Task.isCancelled else { return }
            let saved = savedMembers(of: batch, owner: accountID)
            let valid = batch.members.count > 1 && Set(batch.members.map(\.itemID)).count == batch.members.count
            if valid, saved.count == batch.members.count {
                let noticeItems = saved.compactMap { item in
                    item.itemID.map { DownloadTerminalNoticeItem(id: $0, title: item.title, episode: item.episodeMetadata) }
                }
                let paths = saved.map(\.fileName)
                let settled = await notices.deliverRecovered(noticeItems, owner: accountID, attempt: batch.id) {
                    savedMembers(of: batch, owner: accountID).map(\.fileName) == paths
                }
                guard settled else { continue }
            } else if valid, batch.members.allSatisfy({ member in
                if saved.contains(where: { $0.itemID == member.itemID }) { return true }
                let active = transferDetails["\(accountID)|\(member.itemID)"]
                return active?.originalNoticeBatch == batch && active?.mediaSourceID == member.mediaSourceID
            }) {
                continue
            }

            var next = items
            for index in next.indices where next[index].accountID == accountID && next[index].originalNoticeBatch == batch {
                next[index].originalNoticeBatch = nil
            }
            do { try setItems(next) }
            catch { return }
        }
    }

    private func savedMembers(of batch: DownloadOriginalNoticeBatch, owner: String) -> [DownloadedMedia] {
        batch.members.compactMap { member in
            items.first { item in
                item.accountID == owner && item.itemID == member.itemID && item.mediaSourceID == member.mediaSourceID
                    && item.originalNoticeBatch == batch && item.localFileSize(in: folder) != nil
            }
        }
    }

    private func recordFailure(_ error: Error, for transfer: Transfer) {
        let isAutomaticEpisode = transfer.automatic && transfer.seriesID != nil
        let reason = !isAutomaticEpisode && (error as? URLError)?.code == .notConnectedToInternet
            ? "The server is unreachable. Reconnect and try again." : "The download couldn’t be saved."
        recordFailure(reason, for: transfer)
        let notice: DownloadTerminalNotices.Result = (error as? URLError)?.code == .cancelled ? .canceled : .failed(reason)
        finishTerminalNotice(for: transfer, result: notice)
    }

    private func recordFailure(_ reason: String, for transfer: Transfer) {
        if let kind = transfer.automation, let seriesID = transfer.seriesID {
            setAutomaticError(reason, kind: kind, seriesID: seriesID, accountID: transfer.accountID)
            return
        }
        error = reason
        let failure = FailedDownload(id: transfer.id, accountID: transfer.accountID, itemID: transfer.itemID,
            title: transfer.title, runtimeTicks: transfer.runtimeTicks, mediaType: transfer.mediaType,
            seriesID: transfer.seriesID, episodeMetadata: transfer.episodeMetadata,
            mediaSourceID: transfer.mediaSourceID, reason: reason, quality: transfer.quality, chapters: transfer.chapters,
            coverArtwork: transfer.coverArtwork, presentationMetadata: transfer.presentationMetadata,
            estimatedBytes: transfer.estimatedBytes, downloadFileItemID: transfer.downloadFileItemID,
            jellyfinMobileSubtitlesSeparate: transfer.jellyfinMobileSubtitlesSeparate,
            jellyfinMobileMovieAudio: transfer.jellyfinMobileMovieAudio)
        saveFailures(failedDownloads.filter { $0.id != transfer.id } + [failure])
    }

    func failed(for accountID: String) -> [FailedDownload] {
        let saved = Set(items(for: accountID).map(\.id))
        return failedDownloads.filter { $0.accountID == accountID && transfers[$0.id] == nil && !saved.contains($0.id) }
    }

    func retry(_ id: String, accountID: String, session: ServerSession?, localSource: URL? = nil,
               authorizesSelectedAudio: @escaping @MainActor () -> Bool = { false }) {
        guard let failure = failed(for: accountID).first(where: { $0.id == id }) else { return }
        if let session, session.accountID == accountID, !canPrepareRemoteDownload(for: accountID) { return }
        if let audio = failure.jellyfinMobileMovieAudio {
            guard let session, session.kind == .jellyfin, session.accountID == accountID,
                  UIDevice.current.userInterfaceIdiom == .phone, authorizesSelectedAudio(),
                  failure.itemID == audio.itemID, failure.mediaSourceID == audio.sourceID,
                  failure.quality == .mobile360p else { return }
            retryMobileMovie(failure, audio: audio, session: session, authorizes: authorizesSelectedAudio)
            return
        }
        if let session, session.accountID == accountID, session.kind == .plex {
            Task {
                do {
                    let client = PlexDownloadClient(server: MediaServer(session: session))
                    let prepared = try await client.request(itemID: failure.itemID, mediaSourceID: failure.mediaSourceID)
                    guard failed(for: accountID).contains(where: { $0.id == id }) else { return }
                    beginRetry(failure, request: prepared.request, useBackgroundTransfer: false,
                               estimatedBytes: prepared.estimatedBytes)
                } catch {
                    self.error = error.localizedDescription
                }
            }
            return
        }
        do {
            let request: URLRequest
            if let session, session.accountID == accountID {
                request = try MediaServer(session: session).downloadRequest(for: failure.itemID, mediaSourceID: failure.mediaSourceID,
                                                                            quality: failure.quality ?? .original,
                                                                            downloadFileItemID: failure.downloadFileItemID,
                                                                            jellyfinMobileSubtitlesSeparate: failure.jellyfinMobileSubtitlesSeparate == true)
            } else if session == nil, let localSource, localSource.isFileURL {
                request = URLRequest(url: localSource)
            } else { return }
            beginRetry(failure, request: request, useBackgroundTransfer: true)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func retryMobileMovie(_ failure: FailedDownload, audio: JellyfinMobileMovieAudio, session: ServerSession,
                                  authorizes: @escaping @MainActor () -> Bool) {
        func isCurrent() -> Bool {
            authorizes() && failed(for: session.accountID).contains {
                $0.id == failure.id && $0.jellyfinMobileMovieAudio == audio
            }
        }
        Task {
            let server = MediaServer(session: session)
            do {
                try await audio.authorize(using: server)
                guard !Task.isCancelled, isCurrent(), canPrepareRemoteDownload(for: session.accountID) else { return }
                let request = try server.downloadRequest(for: failure.itemID, mediaSourceID: failure.mediaSourceID,
                                                         quality: .mobile360p, jellyfinMobileMovieAudio: audio)
                beginRetry(failure, request: request, useBackgroundTransfer: true)
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                self.error = String(localized: JellyfinMobileMovieAudio.unavailable)
            }
        }
    }

    private func beginRetry(_ failure: FailedDownload, request: URLRequest, useBackgroundTransfer: Bool,
                            estimatedBytes: Int64? = nil) {
        download(itemID: failure.itemID, title: failure.title, accountID: failure.accountID, request: request,
                 runtimeTicks: failure.runtimeTicks, mediaType: failure.mediaType, seriesID: failure.seriesID,
                 episodeMetadata: failure.episodeMetadata, mediaSourceID: failure.mediaSourceID,
                 quality: failure.quality ?? .original, useBackgroundTransfer: useBackgroundTransfer,
                 chapters: failure.chapters ?? [], coverArtwork: failure.coverArtwork,
                 presentationMetadata: failure.presentationMetadata, estimatedBytes: estimatedBytes ?? failure.estimatedBytes,
                 downloadFileItemID: failure.downloadFileItemID,
                 jellyfinMobileSubtitlesSeparate: failure.jellyfinMobileSubtitlesSeparate == true && request.url?.isFileURL == false,
                 jellyfinMobileMovieAudio: failure.jellyfinMobileMovieAudio)
    }

    func discardFailure(_ id: String, accountID: String) {
        let remaining = failedDownloads.filter { $0.id != id || $0.accountID != accountID }
        if remaining.count != failedDownloads.count { saveFailures(remaining) }
    }

    private func saveFailures(_ records: [FailedDownload]) {
        do {
            try JSONEncoder().encode(records).write(to: failedIndex, options: [.atomic])
            failedDownloads = records
        } catch {
            self.error = error.localizedDescription
        }
    }

    func savePosition(_ ticks: Int64, for item: DownloadedMedia) {
        let position = max(0, ticks)
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              (items[index].positionTicks ?? 0) != position else { return }
        var updated = items
        updated[index].positionTicks = position
        updated[index].bookmarkUpdatedAt = .now
        updated[index].bookmarkCompleted = false
        updated[index].bookmarkPendingSync = position > 0 && updated[index].itemID != nil
        updated[index].finishedAt = nil
        do {
            try setItems(updated)
            if let accountID = item.accountID, let itemID = item.itemID {
                recentWatches[accountID]?[itemID] = nil
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    #if os(iOS)
    func restoreJellyfinOfflineMarkers(session: ServerSession, whileCurrent: () -> Bool) async {
        for item in items(for: session.accountID) {
            guard whileCurrent(), !Task.isCancelled else { return }
            guard let identity = JellyfinOfflineMarkers.Identity(item, owner: session, folder: folder),
                  item.jellyfinOfflineMarkers?.identity != identity,
                  let markers = try? await identity.fetch(from: session) else { continue }
            guard whileCurrent(), !Task.isCancelled else { return }
            guard let index = currentDownload(matching: item),
                  JellyfinOfflineMarkers.Identity(items[index], owner: session, folder: folder) == identity else { continue }
            var updated = items
            updated[index].jellyfinOfflineMarkers = markers
            try? setItems(updated)
        }
    }
    #endif

    func offlineSubtitles(for item: DownloadedMedia) -> [PlaybackSubtitleTrack] {
        (item.offlineCaptions ?? []).compactMap { $0.track(in: folder, beside: item) }.sorted { $0.id < $1.id }
    }

    func restoreOfflineSubtitles(session: ServerSession) async {
        guard session.kind == .jellyfin || session.kind == .emby else { return }
        let client = OfflineSubtitleClient(server: MediaServer(session: session))
        await restoreOfflineSubtitles(accountID: session.accountID) { item, stored in
            try await client.captions(for: item, localFile: file(for: item), excluding: stored)
        }
    }

    func restoreOfflineSubtitles(
        accountID: String, fetch: (DownloadedMedia, Set<Int>) async throws -> [OfflineSubtitleDownload]
    ) async {
        for item in items(for: accountID) where item.itemID != nil && !item.isBook &&
            !["Audio", "AudioBook", "Audiobook"].contains(item.mediaType ?? "") {
            guard !Task.isCancelled else { return }
            guard !checkedCaptionFiles.contains(item.fileName), checkingCaptionFiles.insert(item.fileName).inserted else { continue }
            defer { checkingCaptionFiles.remove(item.fileName) }
            do {
                let stored = Set(offlineSubtitles(for: item).map(\.id))
                let incoming = try await fetch(item, stored)
                let readable = await OfflineSubtitleDownload.readable(incoming)
                try Task.checkCancellation()
                guard let index = currentDownload(matching: item) else { continue }
                try saveOfflineSubtitles(readable, at: index)
                checkedCaptionFiles.insert(item.fileName)
            } catch where Task.isCancelled {
                return
            } catch {
                continue
            }
        }
    }

    private func saveOfflineSubtitles(_ incoming: [OfflineSubtitleDownload], at index: Int) throws {
        let item = items[index]
        let available = offlineSubtitles(for: item)
        let availableIDs = Set(available.map(\.id))
        var saved = (item.offlineCaptions ?? []).filter { availableIDs.contains($0.id) }
        var known = Set(saved.map(\.id))
        var written: [URL] = []
        do {
            for subtitle in incoming where !known.contains(subtitle.id) {
                if let source = subtitle.extractedFromMediaSourceID, source != item.mediaSourceID { continue }
                let record = OfflineSubtitleRecord(id: subtitle.id, title: subtitle.title,
                                                   format: subtitle.format == .text ? nil : subtitle.format,
                                                   extractedFromMediaSourceID: subtitle.extractedFromMediaSourceID,
                                                   embeddedPGSMetadata: subtitle.embeddedPGSMetadata,
                                                   jellyfinSecondary: subtitle.jellyfinSecondary)
                guard let destination = record.file(in: folder, beside: item) else { continue }
                try subtitle.data.write(to: destination, options: .atomic)
                known.insert(record.id)
                saved.append(record)
                written.append(destination)
            }
            if !written.isEmpty {
                var updated = items
                updated[index].offlineCaptions = saved
                try setItems(updated)
            }
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    func finishOfflinePlayback(for item: DownloadedMedia) {
        guard let accountID = item.accountID, let itemID = item.itemID else { return }
        noteWatch(itemID: itemID, accountID: accountID, pendingSync: true)
    }

    func cancelAllTransfers(for accountID: String) {
        whileHoldingDownloads {
            transferIDs(for: accountID).forEach { cancel($0) }
        }
    }

    func cancel(_ id: String, for accountID: String) {
        guard transferDetails[id]?.accountID == accountID else { return }
        cancel(id)
    }

    func cancel(_ id: String) {
        if let transfer = transferDetails[id] {
            if transfer.automation == .globalSmart {
                discardGlobalSmartReplacement(transfer.itemID, seriesID: transfer.seriesID, accountID: transfer.accountID)
            } else if transfer.automation != .followedSeries, let seriesID = transfer.seriesID {
                skipEpisode(transfer.itemID, seriesID: seriesID, accountID: transfer.accountID)
            }
            discardFailure(id, accountID: transfer.accountID)
        }
        cancelTransfer(id)
    }

    private func cancelTransfer(_ id: String) {
        if let index = waitingDownloads.firstIndex(where: { $0.id == id }), let transfer = transferDetails[id] {
            waitingDownloads.remove(at: index)
            end(transfer)
        } else if let attempt = backgroundAttempts[id], let record = pending[attempt] {
            endBackground(record, cancelTask: true)
        } else {
            tasks[id]?.cancel()
        }
    }

    func removeCompleted(_ selected: [DownloadedMedia], for accountID: String) {
        for record in selected where record.accountID == accountID {
            guard let index = currentDownload(matching: record), items[index].accountID == accountID else { continue }
            remove(items[index])
        }
    }

    func remove(_ item: DownloadedMedia) {
        if item.automaticKind != .followedSeries, item.automaticKind != .globalSmart, let itemID = item.itemID,
           let seriesID = item.seriesID, let accountID = item.accountID {
            skipEpisode(itemID, seriesID: seriesID, accountID: accountID)
        }
        let wasCurrent = currentDownload(matching: item) != nil
        removeFile(item)
        if wasCurrent, let itemID = item.itemID, let accountID = item.accountID, item.localFileSize(in: folder) == nil {
            discardGlobalSmartReplacement(itemID, seriesID: item.seriesID, accountID: accountID)
        }
    }

    func manualDownloadCompletion(itemID: String, accountID: String, file: URL, ticks: Int64) -> DownloadedMedia? {
        guard let item = items(for: accountID).first(where: { $0.itemID == itemID && self.file(for: $0) == file }),
              let runtime = item.runtimeTicks, runtime > 0, ticks >= runtime - runtime / 10 else { return nil }
        return currentManualDownload(item)
    }

    func currentManualDownload(_ expected: DownloadedMedia) -> DownloadedMedia? {
        guard let index = currentDownload(matching: expected) else { return nil }
        let item = items[index]
        guard item.accountID == expected.accountID, item.itemID == expected.itemID,
              item.mediaSourceID == expected.mediaSourceID, item.downloadedAt == expected.downloadedAt,
              item.mediaType == "Movie" || item.mediaType == "Episode",
              item.kept != true, item.automaticallyDownloaded != true, item.automaticKind == nil,
              item.localFileSize(in: folder) != nil else { return nil }
        return item
    }

    func removeWatchedManualDownloads(session: ServerSession, rule: ManualDownloadRemovalPreferences.Rule,
                                      isPlaying: (String) -> Bool, isCurrent: () -> Bool) async {
        guard session.kind == .jellyfin, rule.mode.isTimed, rule.enabledAt != nil, isCurrent() else { return }
        let owner = session.accountID
        let client = OfflineResumeReader(server: MediaServer(session: session))
        func eligible(_ candidate: DownloadedMedia) -> DownloadedMedia? {
            guard let file = currentManualDownload(candidate), file.accountID == owner, file.bookmarkPendingSync != true,
                  let itemID = file.itemID, !isPlaying(itemID), itemID != playingItems[owner], file.downloadedAt != nil,
                  !rule.keptSeries.contains(file.seriesID ?? "") else { return nil }
            return file
        }
        for candidate in items(for: owner) {
            guard !Task.isCancelled, isCurrent() else { return }
            guard eligible(candidate) != nil, let itemID = candidate.itemID,
                  let watched = try? await client.verifiedWatchedDate(for: itemID) else { continue }
            guard !Task.isCancelled, isCurrent() else { return }
            guard let file = eligible(candidate), let downloaded = file.downloadedAt,
                  rule.allowsRemoval(after: watched, downloadedAt: downloaded, now: .now) else { continue }
            removeFile(file)
        }
    }

    func setKept(_ kept: Bool, for item: DownloadedMedia) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = items
        updated[index].kept = kept
        do {
            try setItems(updated)
        } catch {
            self.error = error.localizedDescription
        }
    }

    var autoDownloadsEnabled: Bool { followDownloadsEnabled() }

    func autoDownloadSubscriptions(for accountID: String) -> [AutoDownloadSubscription] {
        followedSubscriptions.filter { $0.accountID == accountID }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func autoDownloadSubscription(seriesID: String, accountID: String) -> AutoDownloadSubscription? {
        followedSubscriptions.first { $0.seriesID == seriesID && $0.accountID == accountID }
    }

    func autoDownloadError(seriesID: String, accountID: String) -> String? {
        storageHold(kind: .followedSeries, seriesID: seriesID, accountID: accountID)?.message
            ?? automaticErrors[.followedSeries]?[accountID]?[seriesID]
    }

    func checkingFollowedEpisodes(for accountID: String) -> Bool {
        findingFollowedEpisodes.contains { $0.accountID == accountID }
    }

    func followNewEpisodes(seriesID: String, title: String, accountID: String,
                           quality: OfflineDownloadQuality, now: Date = .now) -> Bool {
        guard !seriesID.isEmpty, !accountID.isEmpty else { return false }
        if autoDownloadSubscription(seriesID: seriesID, accountID: accountID) != nil { return true }
        let new = AutoDownloadSubscription(accountID: accountID, seriesID: seriesID, title: title,
                                           quality: quality, createdAt: now)
        return saveFollowedSubscriptions(followedSubscriptions + [new])
    }

    func stopFollowingNewEpisodes(seriesID: String, accountID: String) -> Bool {
        let remaining = followedSubscriptions.filter { $0.seriesID != seriesID || $0.accountID != accountID }
        guard saveFollowedSubscriptions(remaining) else { return false }
        setAutomaticError(nil, kind: .followedSeries, seriesID: seriesID, accountID: accountID)
        setStorageHold(nil, kind: .followedSeries, seriesID: seriesID, accountID: accountID)
        return true
    }

    func hasBackgroundAutomaticDownloadWork(for accountID: String, followEnabled: Bool,
                                            smartQuality: OfflineDownloadQuality) -> Bool {
        (followEnabled && autoDownloadSubscriptions(for: accountID).contains { $0.quality == .original })
            || (smartQuality == .original && globalSmartSettings(for: accountID).isEnabled)
    }

    func canCheckAutomaticEpisodesInBackground(for accountID: String? = nil) async -> Bool {
        let interface = wifiOnlyEnabled(for: accountID) ? NWInterface.InterfaceType.wifi : nil
        var path = OfflineDownloadConnection.changes(requiredInterface: interface).makeAsyncIterator()
        guard await path.next() == true, !Task.isCancelled else { return false }
        while wifiOnlyEnabled(for: accountID) && wifiAvailability == .unknown {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return networkPolicy(for: accountID).rejection == nil
    }

    private var availableBackgroundSlots: Int {
        guard background != nil, !drainingDownloads else { return 0 }
        return max(0, DownloadQueuePolicy.effectiveLimit(maximumConcurrent()) - transferDetails.count)
    }

    func refreshFollowedEpisodes(session: ServerSession, onlySeriesID: String? = nil,
                                 mode: AutomaticEpisodeCheck = .foreground, canContinue: () -> Bool) async {
        guard session.kind == .jellyfin || session.kind == .emby, autoDownloadsEnabled, !Task.isCancelled, canContinue() else { return }
        let accountID = session.accountID
        let client = SmartDownloadClient(server: MediaServer(session: session))
        let allSubscriptions = autoDownloadSubscriptions(for: accountID)
        let subscriptions = allSubscriptions.filter {
            (onlySeriesID == nil || $0.seriesID == onlySeriesID) && (mode == .foreground || $0.quality == .original)
        }
        var checked: Set<AutoDownloadSubscription.Identity> = []
        for subscription in subscriptions {
            guard autoDownloadsEnabled, !Task.isCancelled, canContinue() else { return }
            let seriesID = subscription.seriesID
            let identity = subscription.identity
            if mode == .background {
                guard networkPolicy(for: accountID).rejection == nil,
                      canUseBackgroundTransfer(for: URLRequest(url: session.baseURL)) else { return }
                if availableBackgroundSlots == 0 {
                    guard followRemovalDelay() != .never,
                          items(for: accountID).contains(where: { ownsRemovableFollowedFile($0, for: identity) }) else { continue }
                }
            }
            guard autoDownloadSubscription(seriesID: seriesID, accountID: accountID)?.identity == identity,
                  findingFollowedEpisodes.insert(identity).inserted else { continue }
            defer { findingFollowedEpisodes.remove(identity) }
            if let restriction = networkPolicy(for: accountID).rejection {
                setAutomaticError(restriction, kind: .followedSeries, seriesID: seriesID, accountID: accountID)
                continue
            }
            do {
                let episodes = try await client.followedEpisodes(for: seriesID, wifiOnly: wifiOnlyEnabled(for: accountID))
                try Task.checkCancellation()
                guard autoDownloadsEnabled, canContinue(),
                      autoDownloadSubscription(seriesID: seriesID, accountID: accountID)?.identity == identity else { continue }
                await removeWatchedFollowedEpisodes(episodes, for: identity, canContinue: canContinue)
                try Task.checkCancellation()
                guard autoDownloadsEnabled, canContinue(),
                      autoDownloadSubscription(seriesID: seriesID, accountID: accountID)?.identity == identity else { continue }
                if mode == .background, networkPolicy(for: accountID).rejection != nil { return }
                setAutomaticError(nil, kind: .followedSeries, seriesID: seriesID, accountID: accountID)
                let saved = Set(items(for: accountID).compactMap(\.itemID))
                let inFlight = Set(transferDetails.values.filter { $0.accountID == accountID }.map(\.itemID))
                let plan = AutoDownloadPlanner.plan(episodes: episodes, followedAt: subscription.createdAt, now: .now,
                                                    downloadedIDs: saved, inFlightIDs: inFlight, keepUnwatched: followKeepUnwatched())
                let queued = enqueueAutomaticEpisodes(plan.map(\.media), seriesID: seriesID, seriesTitle: subscription.title,
                                                      quality: subscription.quality, kind: .followedSeries, client: client,
                                                      requiresBackgroundTransfer: mode == .background)
                let error = automaticErrors[.followedSeries]?[accountID]?[seriesID]
                recordFollowedCheck(for: identity, queued: queued, error: error)
                if error == nil || storageHold(kind: .followedSeries, seriesID: seriesID, accountID: accountID) != nil {
                    checked.insert(identity)
                }
            } catch where Task.isCancelled {
                return
            } catch {
                guard autoDownloadsEnabled, canContinue(),
                      autoDownloadSubscription(seriesID: seriesID, accountID: accountID)?.identity == identity else { continue }
                let message = (error as? MediaServerError)?.errorDescription
                    ?? String(localized: "Couldn’t check for new episodes. Try again.")
                setAutomaticError(nil, kind: .followedSeries, seriesID: seriesID, accountID: accountID)
                setStorageHold(nil, kind: .followedSeries, seriesID: seriesID, accountID: accountID)
                recordFollowedCheck(for: identity, queued: 0, error: message)
            }
        }

        guard onlySeriesID == nil, let followStorageAlerts, !checked.isEmpty,
              checked == Set(allSubscriptions.map(\.identity)) else { return }
        let blocked = allSubscriptions.reduce(into: 0) { count, subscription in
            count += storageHold(kind: .followedSeries, seriesID: subscription.seriesID, accountID: accountID)?.count ?? 0
        }
        await followStorageAlerts.report(accountID: accountID, blocked: blocked) {
            autoDownloadsEnabled && networkPolicy(for: accountID).rejection == nil && canContinue()
                && checked == Set(autoDownloadSubscriptions(for: accountID).map(\.identity))
        }
    }

    private func ownsRemovableFollowedFile(_ file: DownloadedMedia, for identity: AutoDownloadSubscription.Identity) -> Bool {
        file.accountID == identity.accountID && file.seriesID == identity.seriesID && file.mediaType == "Episode"
            && file.automaticallyDownloaded == true && file.automaticKind == .followedSeries
            && file.kept != true && file.bookmarkPendingSync != true && file.itemID != playingItems[identity.accountID]
    }

    private func removeWatchedFollowedEpisodes(_ episodes: [AutoDownloadEpisode], for identity: AutoDownloadSubscription.Identity,
                                               canContinue: () -> Bool) async {
        let delay = followRemovalDelay()
        guard delay != .never else { return }
        let now = Date.now
        let episodeRecords = Dictionary(grouping: episodes, by: \.id)
        for file in items(for: identity.accountID) where ownsRemovableFollowedFile(file, for: identity) {
            guard let itemID = file.itemID, let rows = episodeRecords[itemID], rows.count == 1,
                  let episode = rows.first?.media else { continue }
            let lastPlayedAt = episode.lastPlayedAt
            guard delay.allowsRemoval(played: episode.playback?.played == true, lastPlayedAt: lastPlayedAt, now: now)
            else { continue }

            await Task.yield()
            guard !Task.isCancelled, autoDownloadsEnabled, canContinue(),
                  autoDownloadSubscription(seriesID: identity.seriesID, accountID: identity.accountID)?.identity == identity else { return }
            guard let index = currentDownload(matching: file) else { continue }
            let current = items[index]
            guard current.itemID == itemID, current.downloadedAt == file.downloadedAt,
                  ownsRemovableFollowedFile(current, for: identity), current.localFileSize(in: folder) != nil,
                  followRemovalDelay().allowsRemoval(played: true, lastPlayedAt: lastPlayedAt, now: now)
            else { continue }
            removeFile(current)
        }
    }

    private func recordFollowedCheck(for identity: AutoDownloadSubscription.Identity, queued: Int, error: String?) {
        guard let index = followedSubscriptions.firstIndex(where: { $0.identity == identity }) else { return }
        var updated = followedSubscriptions
        updated[index].lastCheck = AutoDownloadCheck(checkedAt: .now, queuedCount: queued, error: error)
        _ = saveFollowedSubscriptions(updated)
    }

    private func saveFollowedSubscriptions(_ updated: [AutoDownloadSubscription]) -> Bool {
        do {
            try JSONEncoder().encode(updated).write(to: autoSubscriptionsIndex, options: .atomic)
            followedSubscriptions = updated
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func globalSmartSettings(for accountID: String) -> GlobalSmartDownloadSettings {
        globalSmart[accountID] ?? GlobalSmartDownloadSettings()
    }

    @discardableResult
    func configureGlobalSmartDownloads(enabled: Bool, keepReady: Int, accountID: String, now: Date = .now) -> Bool {
        var settings = globalSmartSettings(for: accountID)
        settings.configure(enabled: enabled, keepReady: keepReady, now: now)
        guard saveGlobalSmartSettings(settings, for: accountID) else { return false }
        if !enabled {
            automaticErrors[.globalSmart]?[accountID] = nil
            automaticStorageHolds[.globalSmart]?[accountID] = nil
        }
        return true
    }

    private func saveGlobalSmartSettings(_ settings: GlobalSmartDownloadSettings, for accountID: String) -> Bool {
        guard settings != globalSmartSettings(for: accountID) else { return true }
        var updated = globalSmart
        updated[accountID] = settings
        do {
            try JSONEncoder().encode(updated).write(to: globalSmartIndex, options: [.atomic])
            globalSmart = updated
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func discardGlobalSmartReplacement(_ itemID: String, seriesID: String?, accountID: String) {
        var settings = globalSmartSettings(for: accountID)
        guard let seriesID, var batch = settings.replacements(for: seriesID),
              batch.entries.contains(where: { $0.replacementID == itemID }) else { return }
        batch.entries.removeAll { $0.replacementID == itemID }
        settings.storeReplacements(batch, for: seriesID)
        _ = saveGlobalSmartSettings(settings, for: accountID)
    }

    func refreshGlobalSmartDownloads(session: ServerSession, mode: AutomaticEpisodeCheck = .foreground,
                                     isAuthorized: () -> Bool) async {
        let server = MediaServer(session: session)
        let watches = GlobalSmartDownloadClient(server: server)
        let episodes = SmartDownloadClient(server: server)
        let accountID = session.accountID
        await refreshGlobalSmartDownloads(session: session, mode: mode, isAuthorized: isAuthorized, history: { offset, limit in
            try await watches.history(offset: offset, limit: limit, policy: self.networkPolicy(for: accountID))
        }, episodes: { id in
            try await episodes.episodes(for: id, wifiOnly: self.wifiOnlyEnabled(for: accountID))
        })
    }

    func refreshGlobalSmartDownloads(session: ServerSession, mode: AutomaticEpisodeCheck = .foreground,
                                     isAuthorized: () -> Bool, history: GlobalSmartWatchHistory.Fetch,
                                     episodes: (String) async throws -> [SmartDownloadEpisode]) async {
        let accountID = session.accountID
        guard GlobalSmartDownloadClient.supports(session.kind), !session.token.isEmpty,
              globalSmartSettings(for: accountID).isEnabled, isAuthorized(),
              !Task.isCancelled, networkPolicy(for: accountID).rejection == nil else { return }
        if mode == .background {
            guard transportPreferences(for: accountID).quality == .original, availableBackgroundSlots > 0,
                  canUseBackgroundTransfer(for: URLRequest(url: session.baseURL)) else { return }
        }
        guard globalSmartScanning.insert(accountID).inserted else {
            if mode == .foreground { globalSmartRescan.insert(accountID) }
            return
        }
        defer {
            globalSmartScanning.remove(accountID)
            globalSmartRescan.remove(accountID)
        }

        let client = SmartDownloadClient(server: MediaServer(session: session))
        repeat {
            globalSmartRescan.remove(accountID)
            let settings = globalSmartSettings(for: accountID)
            guard let enabledAt = settings.enabledAt else { return }
            func canContinue() -> Bool {
                guard !Task.isCancelled, isAuthorized(), networkPolicy(for: accountID).rejection == nil,
                      mode == .foreground || transportPreferences(for: accountID).quality == .original else { return false }
                let current = globalSmartSettings(for: accountID)
                return current.enabledAt == enabledAt && current.keepReady == settings.keepReady
            }
            guard canContinue() else { return }

            do {
                let historyStart = settings.isRaisingKeepReady ? enabledAt : settings.processedThrough ?? enabledAt
                let watched = try await GlobalSmartWatchHistory.read(after: historyStart,
                    includeBoundary: historyStart != enabledAt) { offset, limit in
                    guard canContinue() else { throw CancellationError() }
                    return try await history(offset, limit)
                }.filter { $0.playedAt > enabledAt }
                guard canContinue() else { return }
                let pending = watched.filter(settings.accepts)
                let topUps = settings.isRaisingKeepReady ? globalReadyTopUpSeries(watched, accountID: accountID) : []
                let cleanup = globalSmartCleanupSeries(watched, accountID: accountID, enabledAt: enabledAt)
                let targets = watched.filter { watch in
                    watch.itemID != playingItems[accountID]
                        && (settings.accepts(watch) || topUps.contains(watch.seriesID) || cleanup.contains(watch.seriesID))
                }
                let watchesBySeries = Dictionary(grouping: targets, by: \.seriesID)
                let seriesIDs = targets.map(\.seriesID) + settings.replacementSeriesIDs
                var attempted: Set<String> = []
                var handled: Set<String> = []
                for seriesID in seriesIDs where attempted.insert(seriesID).inserted {
                    guard canContinue() else { return }
                    if mode == .background, availableBackgroundSlots == 0 { break }
                    if smartSubscription(seriesID: seriesID, accountID: accountID) != nil {
                        // Keep an explicit native per-series rule in charge of its own queue.
                        handled.insert(seriesID)
                        continue
                    }
                    do {
                        let show = try await episodes(seriesID)
                        guard canContinue() else { return }
                        let currentlyPlaying = playingItems[accountID]
                        let recent = watchesBySeries[seriesID, default: []].filter { $0.itemID != currentlyPlaying }
                        let finished = recent.reduce(into: [String: Date]()) { dates, completed in
                            dates[completed.itemID] = max(dates[completed.itemID] ?? .distantPast, completed.playedAt)
                        }
                        let replacementBatch = settings.replacements(for: seriesID)
                        guard replacementBatch != nil || show.contains(where: { $0.season != 0 && finished[$0.id] != nil })
                        else { continue }
                        let title = recent.first?.seriesTitle ?? replacementBatch?.title ?? String(localized: "Series")
                        if await queueGlobalSmartEpisodes(show, seriesID: seriesID, seriesTitle: title, settings: settings,
                                                          enabledAt: enabledAt, finished: finished, client: client,
                                                          mode: mode, canContinue: canContinue) {
                            handled.insert(seriesID)
                        }
                    } catch where Task.isCancelled {
                        return
                    } catch {
                        guard canContinue() else { return }
                        setAutomaticError(error.localizedDescription, kind: .globalSmart, seriesID: seriesID, accountID: accountID)
                    }
                }
                guard canContinue() else { return }
                var updated = globalSmartSettings(for: accountID)
                updated.acknowledge(pending, handledSeries: handled, playingItemID: playingItems[accountID])
                if topUps.isSubset(of: handled) { updated.markKeepReadyApplied() }
                _ = saveGlobalSmartSettings(updated, for: accountID)
            } catch {
                if !canContinue() { return }
                // The history read did not reach a safe acknowledgement point.
            }
        } while globalSmartRescan.contains(accountID)
    }

    private func globalReadyTopUpSeries(_ watched: [GlobalSmartWatch], accountID: String) -> Set<String> {
        let playing = playingItems[accountID]
        let watchedSeries = Set(watched.lazy.filter { $0.itemID != playing }.map(\.seriesID))
        return Set(items(for: accountID).compactMap { saved in
            guard let seriesID = saved.seriesID, watchedSeries.contains(seriesID),
                  saved.mediaType == "Episode" || saved.episodeMetadata != nil,
                  saved.localFileSize(in: folder) != nil else { return nil }
            return seriesID
        })
    }

    private func globalSmartCleanupSeries(_ watched: [GlobalSmartWatch], accountID: String, enabledAt: Date) -> Set<String> {
        let files = Dictionary(grouping: items(for: accountID), by: \.itemID)
        return Set(watched.compactMap { watch in
            guard files[watch.itemID]?.contains(where: {
                ownsWatchedGlobalSmartFile($0, accountID: accountID, seriesID: watch.seriesID,
                                          watchedAt: watch.playedAt, enabledAt: enabledAt)
            }) == true else { return nil }
            return watch.seriesID
        })
    }

    private func ownsWatchedGlobalSmartFile(_ file: DownloadedMedia, accountID: String, seriesID: String,
                                            watchedAt: Date, enabledAt: Date) -> Bool {
        guard file.accountID == accountID, file.seriesID == seriesID, file.mediaType == "Episode",
              file.automaticallyDownloaded == true, file.automaticKind == .globalSmart,
              file.kept != true, file.bookmarkPendingSync != true, file.itemID != playingItems[accountID],
              let downloadedAt = file.downloadedAt, watchedAt > downloadedAt, watchedAt > enabledAt else { return false }
        return file.localFileSize(in: folder) != nil
    }

    private func queueGlobalSmartEpisodes(_ episodes: [SmartDownloadEpisode], seriesID: String, seriesTitle: String,
                                          settings: GlobalSmartDownloadSettings, enabledAt: Date,
                                          finished: [String: Date], client: SmartDownloadClient,
                                          mode: AutomaticEpisodeCheck, canContinue: () -> Bool) async -> Bool {
        let accountID = client.server.session.accountID
        let episodesByID = Dictionary(grouping: episodes, by: \.id)
        let watchedFiles = items(for: accountID).compactMap { file -> (DownloadedMedia, GlobalSmartWatch)? in
            guard let id = file.itemID, let rows = episodesByID[id], rows.count == 1,
                  let episode = rows.first, episode.season != 0, episode.playback?.played == true,
                  let playedAt = episode.lastPlayedAt,
                  ownsWatchedGlobalSmartFile(file, accountID: accountID, seriesID: seriesID,
                                            watchedAt: playedAt, enabledAt: enabledAt) else { return nil }
            return (file, GlobalSmartWatch(itemID: id, seriesID: seriesID, seriesTitle: seriesTitle, playedAt: playedAt))
        }

        if !watchedFiles.isEmpty { await Task.yield() }
        guard canContinue(), smartSubscription(seriesID: seriesID, accountID: accountID) == nil,
              mode == .foreground || availableBackgroundSlots > 0 else { return false }
        let removable = watchedFiles.compactMap { file, watch -> (DownloadedMedia, GlobalSmartWatch)? in
            guard let index = currentDownload(matching: file) else { return nil }
            let current = items[index]
            guard current.itemID == watch.itemID, current.downloadedAt == file.downloadedAt,
                  ownsWatchedGlobalSmartFile(current, accountID: accountID, seriesID: seriesID,
                                            watchedAt: watch.playedAt, enabledAt: enabledAt) else { return nil }
            return (current, watch)
        }

        let downloaded = items(for: accountID).filter { $0.localFileSize(in: folder) != nil }
        let saved = downloaded.compactMap { record -> SmartDownloadRecord? in
            guard let id = record.itemID else { return nil }
            return SmartDownloadRecord(id: id, downloadedAt: record.downloadedAt, automatic: false, kept: record.kept == true)
        }
        let savedIDs = Set(saved.map(\.id))
        let inFlight = Set(transferDetails.values.filter { $0.accountID == accountID }.map(\.itemID))
        let existingBatch = globalSmartSettings(for: accountID).replacements(for: seriesID)
        let previousSources = Set(existingBatch?.entries.map(\.watchedID) ?? [])
        let playing = playingItems[accountID]
        let now = Date.now
        var replacementBatch = existingBatch ?? GlobalSmartReplacementBatch(title: seriesTitle, entries: [])
        replacementBatch.entries.removeAll { entry in
            savedIDs.contains(entry.replacementID)
                || episodesByID[entry.replacementID] == nil
                || (entry.replacementID != playing && (episodesByID[entry.replacementID]?.first?.playback?.played == true
                                                       || finished[entry.replacementID] != nil))
        }
        let retryIDs = Set(replacementBatch.entries.map(\.replacementID))
        let newlyWatched = removable.map { $0.1 }.filter { settings.accepts($0) && !previousSources.contains($0.itemID) }
            .sorted { ($0.playedAt, $0.itemID) < ($1.playedAt, $1.itemID) }
        let plan = SmartDownloadPlanner.plan(
            episodes: episodes, records: saved, inFlightIDs: inFlight.union(retryIDs), skippedIDs: [],
            keepReady: settings.keepReady, removeWatched: false, enabledAt: enabledAt,
            playingItemID: playing, finishedAt: finished, now: now,
            readyRange: GlobalSmartDownloadSettings.readyRange, minimumNewDownloads: newlyWatched.count
        )
        replacementBatch.entries += zip(newlyWatched, plan.toQueue).map { watched, replacement in
            GlobalSmartReplacementBatch.Entry(watchedID: watched.itemID, replacementID: replacement.id)
        }
        if replacementBatch != existingBatch, existingBatch != nil || !replacementBatch.entries.isEmpty {
            var updated = globalSmartSettings(for: accountID)
            updated.storeReplacements(replacementBatch, for: seriesID)
            guard saveGlobalSmartSettings(updated, for: accountID) else { return false }
        }

        // Reclaim only the revalidated files, then use the same storage and
        // FIFO admission as every other transfer, including recovered jobs.
        for (file, _) in removable { removeFile(file) }
        let retries = episodes.filter { episode in
            retryIDs.contains(episode.id) && episodesByID[episode.id]?.count == 1 && episode.season != 0
                && episode.isAvailable(at: now) && !inFlight.contains(episode.id) && episode.id != playing
        }
        let queue = (plan.toQueue + retries).sorted(by: SmartDownloadPlanner.airedBefore)
        setAutomaticError(nil, kind: .globalSmart, seriesID: seriesID, accountID: accountID)
        let admitted = enqueueAutomaticEpisodes(queue, seriesID: seriesID, seriesTitle: seriesTitle,
                                                quality: transportPreferences(for: accountID).quality, kind: .globalSmart, client: client,
                                                requiresBackgroundTransfer: mode == .background)

        // A waiting job can still encounter a lower cap at slot admission.
        let waitingForSlot = waitingDownloads.contains { waiting in
            guard let transfer = transferDetails[waiting.id] else { return false }
            return transfer.accountID == accountID && transfer.seriesID == seriesID && transfer.automation == .globalSmart
        }
        return admitted == queue.count && !waitingForSlot
            && storageHold(kind: .globalSmart, seriesID: seriesID, accountID: accountID) == nil
            && automaticErrors[.globalSmart]?[accountID]?[seriesID] == nil
    }

    func smartSubscriptions(for accountID: String) -> [SmartDownloadSubscription] {
        subscriptions.filter { $0.accountID == accountID }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func smartSubscription(seriesID: String, accountID: String) -> SmartDownloadSubscription? {
        subscriptions.first { $0.accountID == accountID && $0.seriesID == seriesID }
    }

    func smartError(seriesID: String, accountID: String) -> String? {
        automaticErrors[.smart]?[accountID]?[seriesID]
    }

    func smartStorageHold(seriesID: String, accountID: String) -> AutomaticDownloadStorageHold? {
        storageHold(kind: .smart, seriesID: seriesID, accountID: accountID)
    }

    private func storageHold(kind: AutomaticDownloadKind, seriesID: String, accountID: String) -> AutomaticDownloadStorageHold? {
        automaticStorageHolds[kind]?[accountID]?[seriesID]
    }

    private func setStorageHold(_ hold: AutomaticDownloadStorageHold?, kind: AutomaticDownloadKind,
                                seriesID: String, accountID: String) {
        guard storageHold(kind: kind, seriesID: seriesID, accountID: accountID) != hold else { return }
        automaticStorageHolds[kind, default: [:]][accountID, default: [:]][seriesID] = hold
    }

    private func setAutomaticError(_ error: String?, kind: AutomaticDownloadKind, seriesID: String, accountID: String) {
        guard automaticErrors[kind]?[accountID]?[seriesID] != error else { return }
        automaticErrors[kind, default: [:]][accountID, default: [:]][seriesID] = error
    }

    func setSmartDownloadPlayback(itemID: String?, accountID: String) {
        playingItems[accountID] = itemID
    }

    func refreshOfflinePlaybackProgress(session: ServerSession, includeSynced: Bool = true) async {
        guard session.kind == .jellyfin || session.kind == .emby else { return }
        let client = OfflineResumeReader(server: MediaServer(session: session))
        await reconcileOfflinePlayback(accountID: session.accountID, includeSynced: includeSynced,
                                       fetch: client.bookmark, push: client.upload)
    }

    func refreshOfflinePlaybackProgress(
        accountID: String, fetch: (String) async throws -> OfflineResumeBookmark?
    ) async {
        await reconcileOfflinePlayback(accountID: accountID, includeSynced: true, fetch: fetch, push: nil)
    }

    func reconcileOfflinePlayback(
        accountID: String, includeSynced: Bool,
        fetch: (String) async throws -> OfflineResumeBookmark?,
        push: ((OfflineProgressUpdate) async throws -> Void)?
    ) async {
        guard syncingProgressAccounts.insert(accountID).inserted else { return }
        defer { syncingProgressAccounts.remove(accountID) }
        for item in items(for: accountID) where !item.isBook && (includeSynced || item.bookmarkPendingSync == true) {
            guard !Task.isCancelled else { return }
            guard let itemID = item.itemID, playingItems[accountID] != itemID else { continue }
            do {
                let remote = try await fetch(itemID)
                try Task.checkCancellation()
                guard playingItems[accountID] != itemID, let current = currentDownload(matching: item) else { continue }
                let record = items[current]
                let local = OfflineResumeBookmark(ticks: record.positionTicks ?? 0, completed: record.bookmarkCompleted == true,
                                                  updatedAt: record.bookmarkUpdatedAt)
                if record.bookmarkPendingSync == true {
                    if let preferred = OfflineResumePolicy.preferredServerProgress(remote: remote, local: local) {
                        try applyRemoteBookmark(preferred, at: current, replacing: local)
                    } else if let push {
                        let update = OfflineProgressUpdate(itemID: itemID, mediaSourceID: record.mediaSourceID,
                                                           runtimeTicks: record.runtimeTicks, ticks: local.ticks,
                                                           completed: local.completed)
                        try await push(update)
                        try Task.checkCancellation()
                        guard playingItems[accountID] != itemID, let latest = currentDownload(matching: record),
                              items[latest].bookmarkUpdatedAt == local.updatedAt,
                              (items[latest].positionTicks ?? 0) == local.ticks,
                              (items[latest].bookmarkCompleted == true) == local.completed else { continue }
                        var updated = items
                        updated[latest].bookmarkPendingSync = false
                        try setItems(updated)
                    }
                } else if let remote, let imported = OfflineResumePolicy.imported(remote: remote, local: local) {
                    try applyRemoteBookmark(imported, at: current, replacing: local)
                }
            } catch where Task.isCancelled {
                return
            } catch {
                continue
            }
        }
    }

    private func currentDownload(matching item: DownloadedMedia) -> Int? {
        items.firstIndex { $0.id == item.id && $0.fileName == item.fileName }
    }

    private func applyRemoteBookmark(_ remote: OfflineResumeBookmark, at index: Int, replacing local: OfflineResumeBookmark) throws {
        var updated = items
        updated[index].positionTicks = remote.ticks
        updated[index].bookmarkCompleted = remote.completed
        updated[index].bookmarkUpdatedAt = remote.updatedAt ?? local.updatedAt
        updated[index].bookmarkPendingSync = false
        if !remote.completed { updated[index].finishedAt = nil }
        try setItems(updated)
        if !remote.completed, let accountID = updated[index].accountID, let itemID = updated[index].itemID {
            recentWatches[accountID]?[itemID] = nil
        }
    }

    func configureSmartDownloads(
        seriesID: String, title: String, accountID: String,
        keepReady: Int, removeWatched: Bool, clearSkipped: Bool
    ) -> Bool {
        var subscription = smartSubscription(seriesID: seriesID, accountID: accountID) ?? SmartDownloadSubscription(
            accountID: accountID, seriesID: seriesID, title: title, enabledAt: .now,
            keepReady: keepReady, removeWatched: removeWatched
        )
        subscription.title = title
        subscription.keepReady = keepReady
        subscription.removeWatched = removeWatched
        if clearSkipped { subscription.skippedIDs.removeAll() }
        return saveSubscriptions(replacing: subscription)
    }

    func stopSmartDownloads(seriesID: String, accountID: String) -> Bool {
        let remaining = subscriptions.filter { $0.accountID != accountID || $0.seriesID != seriesID }
        guard saveSubscriptions(remaining) else { return false }
        setAutomaticError(nil, kind: .smart, seriesID: seriesID, accountID: accountID)
        setStorageHold(nil, kind: .smart, seriesID: seriesID, accountID: accountID)
        let automatic = transferDetails.values.filter {
            $0.accountID == accountID && $0.seriesID == seriesID && $0.automation == .smart
        }
        whileHoldingDownloads {
            for transfer in automatic { cancelTransfer(transfer.id) }
        }
        return true
    }

    func refreshSmartDownloads(
        session: ServerSession, playingItemID: String? = nil, recentlyFinishedItemID: String? = nil
    ) async {
        guard session.kind == .jellyfin || session.kind == .emby else { return }
        let accountID = session.accountID
        if let recentlyFinishedItemID {
            noteWatch(itemID: recentlyFinishedItemID, accountID: accountID)
        }
        guard !Task.isCancelled, !smartSubscriptions(for: accountID).isEmpty else { return }
        guard refreshingAccounts.insert(accountID).inserted else {
            repeatedRefreshAccounts.insert(accountID)
            return
        }
        defer {
            refreshingAccounts.remove(accountID)
            repeatedRefreshAccounts.remove(accountID)
        }
        let client = SmartDownloadClient(server: MediaServer(session: session))
        repeat {
            repeatedRefreshAccounts.remove(accountID)
            for subscription in smartSubscriptions(for: accountID) {
                guard !Task.isCancelled else { return }
                do {
                    let preferences = accountTransportPreferences(accountID)
                    if preferences != nil, networkPolicy(for: accountID).rejection != nil { return }
                    let episodes = try await client.episodes(for: subscription.seriesID,
                                                             wifiOnly: preferences?.wifiOnly ?? false)
                    try Task.checkCancellation()
                    updateSmartDownloads(
                        seriesID: subscription.seriesID, accountID: accountID, episodes: episodes,
                        client: client, playingItemID: playingItemID
                    )
                } catch where Task.isCancelled {
                    return
                } catch {
                    setAutomaticError(error.localizedDescription, kind: .smart, seriesID: subscription.seriesID, accountID: accountID)
                }
            }
        } while repeatedRefreshAccounts.contains(accountID)
    }

    private func updateSmartDownloads(
        seriesID: String, accountID: String, episodes: [SmartDownloadEpisode],
        client: SmartDownloadClient, playingItemID: String?
    ) {
        guard let subscription = smartSubscription(seriesID: seriesID, accountID: accountID) else { return }
        let files = items(for: accountID)
        let records = files.compactMap { item -> SmartDownloadRecord? in
            guard let id = item.itemID else { return nil }
            return SmartDownloadRecord(
                id: id, downloadedAt: item.downloadedAt,
                automatic: item.isSmartDownload && item.seriesID == seriesID, kept: item.kept == true
            )
        }
        var watched = recentWatches[accountID, default: [:]]
        for file in files {
            if let itemID = file.itemID, let finishedAt = file.finishedAt {
                watched[itemID] = max(watched[itemID] ?? .distantPast, finishedAt)
            }
        }
        let inFlight = Set(transferDetails.values.filter { $0.accountID == accountID }.map(\.itemID))
        let plan = SmartDownloadPlanner.plan(
            episodes: episodes, records: records, inFlightIDs: inFlight, skippedIDs: subscription.skippedIDs,
            keepReady: subscription.keepReady, removeWatched: subscription.removeWatched,
            enabledAt: subscription.enabledAt, playingItemID: playingItems[accountID] ?? playingItemID,
            finishedAt: watched, now: .now
        )
        setAutomaticError(nil, kind: .smart, seriesID: seriesID, accountID: accountID)
        let removable = Set(plan.toRemove)
        for file in files where file.bookmarkPendingSync != true && file.itemID.map(removable.contains) == true {
            removeFile(file)
        }
        enqueueAutomaticEpisodes(plan.toQueue, seriesID: seriesID, seriesTitle: subscription.title,
                                 quality: transportPreferences(for: accountID).quality, kind: .smart, client: client)
    }

    @discardableResult
    private func enqueueAutomaticEpisodes(_ episodes: [SmartDownloadEpisode], seriesID: String, seriesTitle: String,
                                          quality: OfflineDownloadQuality, kind: AutomaticDownloadKind, client: SmartDownloadClient,
                                          requiresBackgroundTransfer: Bool = false) -> Int {
        let accountID = client.server.session.accountID
        let candidates: [(episode: SmartDownloadEpisode, prepared: SmartDownloadClient.PreparedDownload)] =
            episodes.compactMap { episode in
                do {
                    return (episode, try client.prepareDownload(episode, quality: quality))
                } catch {
                    let message = kind == .followedSeries
                        ? String(localized: "Couldn’t prepare an episode for download.") : error.localizedDescription
                    setAutomaticError(message, kind: kind, seriesID: seriesID, accountID: accountID)
                    return nil
                }
            }
        let headroom = candidates.isEmpty ? nil : automaticStorageHeadroom(for: accountID)
        let estimates = candidates.map { $0.prepared.estimatedBytes }
        let ready = SmartDownloadPlanner.storagePrefixCount(estimates: estimates, headroom: headroom)
        let hold = candidates.dropFirst(ready).first.map {
            AutomaticDownloadStorageHold(count: candidates.count - ready, firstEpisodeTitle: $0.episode.title)
        }
        setStorageHold(hold, kind: kind, seriesID: seriesID, accountID: accountID)
        guard ready > 0 else { return 0 }

        let count = requiresBackgroundTransfer ? min(ready, availableBackgroundSlots) : ready
        let scheduled = candidates.prefix(count)
        let noticeItems = scheduled.map { episode, _ in
            DownloadTerminalNoticeItem(id: episode.id, title: episode.title,
                                       episode: DownloadEpisodeMetadata(seriesName: seriesTitle, season: episode.season,
                                                                        episode: episode.number))
        }
        let terminalBatch = terminalNotices?.begin(accountID: accountID, items: noticeItems)
        let originalBatch: DownloadOriginalNoticeBatch? = if let terminalBatch, scheduled.count > 1,
            client.server.session.kind == .jellyfin, background != nil,
            scheduled.allSatisfy({ $0.prepared.useBackgroundTransfer && canUseBackgroundTransfer(for: $0.prepared.request) }) {
            DownloadOriginalNoticeBatch(id: terminalBatch, members: scheduled.map {
                .init(itemID: $0.episode.id, mediaSourceID: $0.prepared.mediaSourceID)
            })
        } else {
            nil
        }
        whileHoldingDownloads {
            for (episode, prepared) in scheduled {
                download(
                    itemID: episode.id, title: episode.title, accountID: accountID, request: prepared.request,
                    runtimeTicks: episode.runtimeTicks, mediaType: "Episode", seriesID: seriesID, automatic: true,
                    automaticKind: kind, episodeMetadata: DownloadEpisodeMetadata(seriesName: seriesTitle,
                                                                                  season: episode.season, episode: episode.number),
                    mediaSourceID: prepared.mediaSourceID, quality: prepared.quality, useBackgroundTransfer: prepared.useBackgroundTransfer,
                    presentationMetadata: episode.presentationMetadata, estimatedBytes: prepared.estimatedBytes,
                    requiresBackgroundTransfer: requiresBackgroundTransfer, terminalBatch: terminalBatch,
                    originalNoticeBatch: originalBatch
                )
                if let terminalBatch, terminalBatches["\(accountID)|\(episode.id)"]?.id != terminalBatch {
                    finishTerminalNotice(terminalBatch, itemID: episode.id, result: .canceled)
                }
            }
        }
        return scheduled.filter { entry in
            let id = "\(accountID)|\(entry.episode.id)"
            return transferDetails[id]?.automation == kind || items.contains { $0.id == id && $0.automaticKind == kind }
        }.count
    }

    private func noteWatch(itemID: String, accountID: String, pendingSync: Bool = false) {
        let date = Date.now
        recentWatches[accountID, default: [:]][itemID] = date
        guard let index = items.firstIndex(where: { $0.accountID == accountID && $0.itemID == itemID }) else { return }
        var updated = items
        updated[index].finishedAt = date
        updated[index].bookmarkUpdatedAt = date
        updated[index].bookmarkCompleted = true
        if pendingSync { updated[index].bookmarkPendingSync = true }
        updated[index].positionTicks = 0
        do {
            try setItems(updated)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func skipEpisode(_ itemID: String, seriesID: String, accountID: String) {
        guard var subscription = smartSubscription(seriesID: seriesID, accountID: accountID),
              subscription.skippedIDs.insert(itemID).inserted else { return }
        _ = saveSubscriptions(replacing: subscription)
    }

    private func saveSubscriptions(replacing subscription: SmartDownloadSubscription) -> Bool {
        let remaining = subscriptions.filter { $0.accountID != subscription.accountID || $0.seriesID != subscription.seriesID }
        return saveSubscriptions(remaining + [subscription])
    }

    private func saveSubscriptions(_ updated: [SmartDownloadSubscription]) -> Bool {
        do {
            try JSONEncoder().encode(updated).write(to: subscriptionsIndex, options: .atomic)
            subscriptions = updated
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func removeFile(_ item: DownloadedMedia) {
        do {
            try FileManager.default.removeItem(at: file(for: item))
            if let cover = artworkFile(for: item) { try? FileManager.default.removeItem(at: cover) }
            for caption in item.offlineCaptions ?? [] {
                if let path = caption.file(in: folder, beside: item) { try? FileManager.default.removeItem(at: path) }
            }
            checkedCaptionFiles.remove(item.fileName)
            try setItems(items.filter { $0.id != item.id })
        } catch {
            items = DownloadedMedia.available(items, in: folder)
            self.error = error.localizedDescription
        }
    }

    private func setItems(_ records: [DownloadedMedia]) throws {
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
        items = records
    }
}

struct DownloadsView: View {
    let library: DownloadLibrary
    let accountID: String
    var session: ServerSession? = nil
    let play: (DownloadedMedia) -> Void
    let playSavedShowEpisode: (DownloadedMedia) -> Void
    @State private var reading: DownloadedMedia?
    @State private var selectedFilter = DownloadCatalog.Filter.all
    @State private var sort = DownloadCatalog.Sort.size
    @State private var search = ""
    @State private var selecting = false
    @State private var selection = DownloadCatalog.Selection()
    @State private var filesForConfirmation: [DownloadedMedia] = []
    @State private var askingToDelete = false
    @State private var hasWideDownloadsViewport = false
    @Environment(\.authorizesAutoDownload) private var authorizesAutoDownload
    @Environment(Accounts.self) private var accounts: Accounts?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var showsSavedShowActions: Bool {
        let idiom = UIDevice.current.userInterfaceIdiom
        return session?.kind == .jellyfin && (idiom == .phone || idiom == .pad)
    }

    private var smartSubscriptions: [SmartDownloadSubscription] {
        library.smartSubscriptions(for: accountID)
    }

    private var followedSubscriptions: [AutoDownloadSubscription] {
        library.autoDownloadSubscriptions(for: accountID)
    }

    private var transfers: [String] {
        library.transferIDs(for: accountID)
    }

    var body: some View {
        let catalog = DownloadCatalog(items: library.items(for: accountID))
        let failures = library.failed(for: accountID)
        let filters = catalog.filters
        let filter = filters.contains(selectedFilter) ? selectedFilter : .all
        let summary = library.storageSummary(for: accountID)
        let rows = catalog.rows(in: filter, search: search, sort: sort, sizesByID: summary.sizesByID)
        let selectedFiles = selection.files(in: rows)
        let showsNavigationPane = hasWideDownloadsViewport && !dynamicTypeSize.isAccessibilitySize
            && UIDevice.current.userInterfaceIdiom == .pad && session?.kind == .jellyfin && session?.accountID == accountID
        return HStack(spacing: 0) {
            if showsNavigationPane {
                downloadsNavigationPane(filters: filters, filter: filter, summary: summary)
                    .frame(width: 250)
                Divider()
            }
            List {
                if !showsNavigationPane { downloadsOverview(summary) }
                if let session, !smartSubscriptions.isEmpty {
                    Section("Smart Downloads") {
                        ForEach(smartSubscriptions) { subscription in
                            NavigationLink {
                                SmartDownloadSettings(
                                    library: library, session: session, seriesID: subscription.seriesID, title: subscription.title
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(subscription.title)
                                    if let hold = library.smartStorageHold(seriesID: subscription.seriesID, accountID: accountID) {
                                        Text(hold.message).font(.footnote).foregroundStyle(.secondary)
                                    } else if let error = library.smartError(seriesID: subscription.seriesID, accountID: accountID) {
                                        Text(error).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityIdentifier("downloads.smart.\(subscription.seriesID)")
                        }
                    }
                }
                if let session, !followedSubscriptions.isEmpty {
                    AutoDownloadSubscriptionsSection(library: library, session: session, subscriptions: followedSubscriptions)
                }
                if !failures.isEmpty {
                    Section("Failed Downloads") {
                        ForEach(failures) { item in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.title)
                                    Text(item.reason).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Retry", systemImage: "arrow.clockwise") {
                                    let demo = session == nil ? Bundle.main.url(forResource: "Demo", withExtension: "mp4") : nil
                                    let revision = accounts?.activeProfileRevision
                                    library.retry(item.id, accountID: accountID, session: session, localSource: demo) {
                                        guard let accounts, let session, let revision else { return false }
                                        return accounts.active == session && accounts.activeProfileRevision == revision
                                            && !accounts.kidsMode.isEnabled
                                    }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("downloads.retry.\(item.itemID)")
                            }
                            .swipeActions {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    library.discardFailure(item.id, accountID: accountID)
                                }
                            }
                        }
                    }
                }
                ForEach(rows) { row in
                    completedRow(row, sizesByID: summary.sizesByID)
                }
                if rows.isEmpty && !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !catalog.items.isEmpty {
                    ContentUnavailableView.search(text: search)
                        .listRowBackground(Color.clear)
                } else if transfers.isEmpty && catalog.items.isEmpty && smartSubscriptions.isEmpty && followedSubscriptions.isEmpty && failures.isEmpty {
                    ContentUnavailableView(
                        "No Downloads", systemImage: "arrow.down.circle",
                        description: Text("Download a title to use without an internet connection.")
                    )
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("downloads.empty")
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 800 } action: {
            hasWideDownloadsViewport = $0
        }
        .toolbar {
            if !showsNavigationPane, filters.count > 1 {
                Menu {
                    Picker("Media Type", selection: Binding(get: { filter }, set: { selectedFilter = $0 })) {
                        ForEach(filters) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("Filter Downloads", systemImage: "line.3.horizontal.decrease")
                }
                .accessibilityIdentifier("downloads.filter")
            }
            if selecting {
                Button("Cancel Selection", systemImage: "xmark") { endSelection() }
                    .accessibilityIdentifier("downloads.selection.cancel")
                Button("Delete Selected", systemImage: "trash", role: .destructive) {
                    filesForConfirmation = selectedFiles
                    askingToDelete = true
                }
                .disabled(selectedFiles.isEmpty)
                .accessibilityValue(Text("\(selectedFiles.count) items selected"))
                .accessibilityIdentifier("downloads.selection.delete")
            } else {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(DownloadCatalog.Sort.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort Downloads", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityIdentifier("downloads.sort")
                if !rows.isEmpty {
                    Button("Select Items", systemImage: "checklist") { selecting = true }
                        .accessibilityIdentifier("downloads.selection.start")
                }
            }
        }
        .navigationTitle("Downloads")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Downloads")
        .onChange(of: filter) { _, _ in selection = .init() }
        .onChange(of: rows.flatMap(\.files).map(\.id)) { _, _ in selection.retainVisible(in: rows) }
        .onChange(of: accountID) { _, _ in
            askingToDelete = false
            endSelection()
        }
        .alert("Delete Selected Downloads", isPresented: $askingToDelete, presenting: filesForConfirmation) { files in
            Button("Delete", role: .destructive) {
                library.removeCompleted(files, for: accountID)
                endSelection()
            }
            Button("Cancel", role: .cancel) { filesForConfirmation = [] }
        } message: { files in
            if files.count == 1 {
                Text("Delete 1 downloaded item?")
            } else {
                Text("Delete \(files.count) downloaded items?")
            }
        }
        .fullScreenCover(item: $reading) { item in
            let key = item.readerBookmarkKey(accountID: accountID)
            NativeBookReader(title: item.title, accountID: key.accountID, itemID: key.itemID, fileURL: library.file(for: item))
        }
        .task(id: session?.accountID) {
            if let session { await library.refreshOfflinePlaybackProgress(session: session) }
        }
        .refreshable {
            if let session {
                await library.refreshOfflinePlaybackProgress(session: session)
                await library.refreshSmartDownloads(session: session)
                await library.refreshFollowedEpisodes(session: session) { authorizesAutoDownload(session) }
            }
        }
    }

    private func downloadsNavigationPane(filters: [DownloadCatalog.Filter], filter: DownloadCatalog.Filter,
                                         summary: DownloadLibrary.StorageSummary) -> some View {
        List {
            downloadsOverview(summary)
            if filters.count > 1 {
                Section("Media Type") {
                    ForEach(filters) { option in
                        Button { selectedFilter = option } label: {
                            Text(LocalizedStringKey(option.rawValue))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(filter == option ? Color.accentColor.opacity(0.16) : Color.clear)
                        .accessibilityAddTraits(filter == option ? .isSelected : [])
                        .accessibilityIdentifier("downloads.pane.filter." + option.rawValue.lowercased())
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("downloads.navigation-pane")
    }

    private func downloadsOverview(_ summary: DownloadLibrary.StorageSummary) -> some View {
        Section {
            DownloadStorageRow(summary: summary)
            NavigationLink {
                ActiveDownloadsView(library: library, accountID: accountID)
            } label: {
                Label("Active Downloads", systemImage: "arrow.down.circle")
            }
            .badge(transfers.count)
            .accessibilityIdentifier("downloads.active.open")
        }
    }

    @ViewBuilder
    private func completedRow(_ row: DownloadCatalog.Row, sizesByID: [String: Int64]) -> some View {
        if selecting {
            selectionRow(row)
        } else {
            switch row {
            case .series(let series):
                let link = NavigationLink {
                    DownloadSeriesView(library: library, accountID: accountID, series: series,
                                       showsSavedShowActions: showsSavedShowActions, play: play)
                } label: {
                    LabeledContent {
                        DownloadFileSize(bytes: row.totalBytes(sizesByID: sizesByID))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(series.title, systemImage: "tv")
                            Text(series.savedSubtitle).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("downloads.series.\(series.id)")
                if showsSavedShowActions {
                    link.contextMenu {
                        Button("Play next unwatched", systemImage: "play.fill") {
                            playNextUnwatched(in: series.id)
                        }
                    }
                } else {
                    link
                }
            case .item(let item):
                DownloadMediaRow(library: library, item: item, showSeriesName: true, bytes: sizesByID[item.id]) {
                    if item.isBook { reading = item } else { play(item) }
                }
            }
        }
    }

    private func playNextUnwatched(in seriesID: String) {
        let files = library.items(for: accountID).filter { $0.seriesID == seriesID }
        let available = DownloadedMedia.available(files, in: library.folder)
        let series = DownloadCatalog(items: available).series.first { $0.id == seriesID }
        if let episode = series?.nextUnwatchedEpisode { playSavedShowEpisode(episode) }
    }

    private func selectionRow(_ row: DownloadCatalog.Row) -> some View {
        let selected = selection.contains(row)
        let identifier = switch row {
        case .item(let item): "downloads.selection.item.\(item.itemID ?? item.id)"
        case .series(let series): "downloads.selection.series.\(series.id)"
        }
        return Button {
            selection.toggle(row)
        } label: {
            LabeledContent {
                if case .series(let series) = row {
                    Text("\(series.episodes.count) episodes")
                }
            } label: {
                Label(row.title, systemImage: selected ? "checkmark.circle.fill" : "circle")
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func endSelection() {
        selecting = false
        selection = .init()
        filesForConfirmation = []
    }
}

private struct DownloadSeriesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Accounts.self) private var accounts: Accounts?
    let library: DownloadLibrary
    let accountID: String
    let series: DownloadCatalog.Series
    let showsSavedShowActions: Bool
    let play: (DownloadedMedia) -> Void
    @State private var selectedSeason: Season?
    @State private var detailsEpisodeID: String?
    @State private var seasonRemoval: SeasonRemoval?
    @State private var confirmingSeasonRemoval = false

    private enum Season: Hashable {
        case numbered(Int)
        case unnumbered

        init(_ number: Int?) {
            self = number.map(Self.numbered) ?? .unnumbered
        }

        var title: LocalizedStringResource {
            switch self {
            case .numbered(0): LocalizedStringResource("Specials")
            case .numbered(let number): LocalizedStringResource("Season \(number.formatted())")
            case .unnumbered: LocalizedStringResource("Episodes")
            }
        }

        var sortNumber: Int {
            switch self {
            case .numbered(let number): number
            case .unnumbered: Int.max
            }
        }
    }

    private struct SeasonRemoval {
        let accountID: String
        let season: Season
        let files: [DownloadedMedia]
        let bytes: Int64
        let fallback: Season?

        var title: String { String(localized: "Delete \(String(localized: season.title))") }
        var message: String {
            let count = DownloadCatalog.Series.episodeCountLabel(files.count)
            return "\(count) • \(bytes.formatted(.byteCount(style: .file)))"
        }
    }

    private var currentSeries: DownloadCatalog.Series? {
        DownloadCatalog(items: library.items(for: accountID)).series.first { $0.id == series.id }
    }

    var body: some View {
        let current = currentSeries
        let episodesBySeason = Dictionary(grouping: current?.episodes ?? []) { Season($0.episodeMetadata?.season) }
        let seasons = episodesBySeason.keys.sorted { $0.sortNumber < $1.sortNumber }
        let season = selectedSeason.flatMap { seasons.contains($0) ? $0 : nil } ?? seasons.first
        let visibleEpisodes = season.flatMap { episodesBySeason[$0] } ?? []
        List {
            if let current, let season {
                Section {
                    LabeledContent {
                        let bytes = current.episodes.compactMap { $0.localFileSize(in: library.folder) }.reduce(0, +)
                        DownloadFileSize(bytes: bytes)
                    } label: {
                        Text(current.episodeCountLabel)
                            .accessibilityIdentifier("downloads.series.episode-count")
                    }
                    if seasons.count > 1 {
                        Picker("Season", selection: Binding(get: { season }, set: { selectedSeason = $0 })) {
                            ForEach(seasons, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("downloads.series.season")
                    }
                }
                Section {
                    ForEach(visibleEpisodes) { episode in
                        let row = DownloadMediaRow(library: library, item: episode, showSeriesName: false,
                                                   bytes: episode.localFileSize(in: library.folder)) { play(episode) }
                        if showsSavedShowActions {
                            row.contextMenu {
                                Button("Go to details", systemImage: "info.circle") { detailsEpisodeID = episode.id }
                            }
                        } else {
                            row
                        }
                    }
                }
            }
        }
        .overlay {
            if current == nil { ContentUnavailableView("No Downloaded Episodes", systemImage: "tv") }
        }
        .navigationTitle(series.title)
        .toolbar {
            if showsSavedShowActions, let season, !visibleEpisodes.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ManualDownloadSeriesKeepButton(seriesID: series.id, accountID: accountID)
                        Button(role: .destructive) {
                            requestSeasonRemoval(season, files: visibleEpisodes, seasons: seasons)
                        } label: {
                            Label("Delete \(String(localized: season.title))", systemImage: "trash")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("downloads.series.actions")
                }
            }
        }
        .alert(seasonRemoval?.title ?? String(localized: "Delete Selected Downloads"),
               isPresented: $confirmingSeasonRemoval, presenting: seasonRemoval) { removal in
            Button("Delete", role: .destructive) { removeSeason(removal) }
            Button("Cancel", role: .cancel) { seasonRemoval = nil }
        } message: { removal in
            Text(removal.message)
        }
        .navigationDestination(item: $detailsEpisodeID) { id in
            DownloadEpisodeDetailsView(library: library, accountID: accountID, episodeID: id, play: play)
        }
    }

    private func requestSeasonRemoval(_ season: Season, files: [DownloadedMedia], seasons: [Season]) {
        guard accounts?.active?.accountID == accountID, let index = seasons.firstIndex(of: season) else { return }
        let fallback = seasons.dropFirst(index + 1).first ?? seasons.prefix(index).last
        let bytes = files.compactMap { $0.localFileSize(in: library.folder) }.reduce(0, +)
        seasonRemoval = SeasonRemoval(accountID: accountID, season: season, files: files, bytes: bytes, fallback: fallback)
        confirmingSeasonRemoval = true
    }

    private func removeSeason(_ removal: SeasonRemoval) {
        seasonRemoval = nil
        guard removal.accountID == accountID, accounts?.active?.accountID == accountID,
              let current = currentSeries else { return }
        let stillInSeason = Set(current.episodes.filter { Season($0.episodeMetadata?.season) == removal.season }.map(\.id))
        library.removeCompleted(removal.files.filter { stillInSeason.contains($0.id) }, for: accountID)
        guard let remaining = currentSeries else {
            dismiss()
            return
        }
        if !remaining.episodes.contains(where: { Season($0.episodeMetadata?.season) == removal.season }) {
            selectedSeason = removal.fallback
        }
    }
}

private struct DownloadEpisodeDetailsView: View {
    let library: DownloadLibrary
    let accountID: String
    let episodeID: String
    let play: (DownloadedMedia) -> Void
    @State private var artwork: CGImage?

    private var episode: DownloadedMedia? {
        library.items(for: accountID).first { $0.id == episodeID && $0.mediaType == "Episode" }
    }

    var body: some View {
        Group {
            if let item = episode, let bytes = item.localFileSize(in: library.folder) {
                List {
                    Section {
                        if let artwork {
                            Image(artwork, scale: 1, label: Text("Preview"))
                                .resizable()
                                .scaledToFit()
                                .accessibilityIdentifier("downloads.episode-details.artwork")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            if let series = item.episodeMetadata?.seriesName { Text(series).font(.headline) }
                            if let numbering = item.episodeMetadata?.numbering {
                                Text(numbering).foregroundStyle(.secondary)
                            }
                            if let overview = item.presentationMetadata?.overview { Text(overview) }
                        }
                        let action: LocalizedStringKey = item.resumeTicks > 0 ? "Resume" : "Play"
                        Button(action, systemImage: "play.fill", action: playSavedEpisode)
                            .accessibilityIdentifier("downloads.episode-details.play")
                    }
                    Section {
                        LabeledContent("Quality", value: (item.quality ?? .original).title)
                        LabeledContent("File Size") { DownloadFileSize(bytes: bytes) }
                        if let ticks = item.runtimeTicks, ticks > 0 {
                            LabeledContent("Runtime", value: Duration.seconds(Double(ticks) / 10_000_000)
                                .formatted(.time(pattern: .hourMinuteSecond)))
                        }
                        if let year = item.presentationMetadata?.productionYear {
                            LabeledContent("Year", value: year.formatted(.number.grouping(.never)))
                        }
                        if let rating = item.presentationMetadata?.officialRating {
                            LabeledContent("Rating", value: rating)
                        }
                    }
                }
                .task(id: item.fileName) { await loadPreview(for: item) }
            } else {
                ContentUnavailableView("No Downloaded Episodes", systemImage: "tv")
            }
        }
        .navigationTitle(episode?.title ?? String(localized: "Details"))
    }

    private func playSavedEpisode() {
        guard let item = episode, item.localFileSize(in: library.folder) != nil else { return }
        play(item)
    }

    private func loadPreview(for item: DownloadedMedia) async {
        artwork = nil
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: library.file(for: item)))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)
        let duration = Double(item.runtimeTicks ?? 0) / 10_000_000
        let position = duration > 0 ? min(5, duration / 4) : 0
        let image = await PlaybackNavigationImages.local(generator, position: position)
        guard !Task.isCancelled, episode?.fileName == item.fileName else { return }
        artwork = image
    }
}

private struct DownloadMediaRow: View {
    let library: DownloadLibrary
    let item: DownloadedMedia
    let showSeriesName: Bool
    let bytes: Int64?
    let open: () -> Void

    var body: some View {
        let subtitle = item.savedSubtitle(showSeriesName: showSeriesName)
        Button(action: open) {
            LabeledContent {
                HStack {
                    DownloadFileSize(bytes: bytes)
                    if item.bookmarkCompleted == true {
                        Image(systemName: "checkmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(item.title, systemImage: item.isBook ? "book" : "play.circle")
                    if !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .accessibilityValue(item.bookmarkCompleted == true ? "Watched" : "")
        .accessibilityIdentifier("downloads.item.\(item.itemID ?? item.id)")
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { library.remove(item) }
            if item.automaticallyDownloaded == true {
                Button(item.kept == true ? "Allow Automatic Removal" : "Keep Download",
                       systemImage: item.kept == true ? "pin.slash" : "pin") {
                    library.setKept(item.kept != true, for: item)
                }
                .tint(.blue)
            }
        }
    }
}

private struct DownloadFileSize: View {
    let bytes: Int64?

    var body: some View {
        if let bytes, bytes > 0 {
            Text(bytes.formatted(.byteCount(style: .file)))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}
#endif
