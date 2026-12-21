#if os(iOS)
import Foundation
import UserNotifications
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadTerminalNoticeTests: XCTestCase {
    // lib/data/services/download_service.dart:1241,1283–1297,3103–3167.
    func testFastEpisodesReportOneBatchOnlyAfterBothMembersAreSaved() async throws {
        let fixture = Fixture(owner: "owner")
        let episodes = [item("one", series: "Synthetic Series", number: 1),
                        item("two", series: "Synthetic Series", number: 2)]
        let batch = try XCTUnwrap(fixture.notices.begin(accountID: "owner", items: episodes))
        await fixture.notices.finish(batch, itemID: "one", result: .stored)
        XCTAssertTrue(fixture.requests.isEmpty)
        await fixture.notices.finish(batch, itemID: "one", result: .stored)
        XCTAssertTrue(fixture.requests.isEmpty)
        await fixture.notices.finish(batch, itemID: "two", result: .stored)

        let request = try XCTUnwrap(fixture.requests.first)
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertEqual(request.content.title, "Downloads complete")
        XCTAssertEqual(request.content.body, "Synthetic Series: 2 episodes")
        XCTAssertTrue(DownloadTerminalNoticeRequest.matches(request.identifier, accountID: "owner"))
        XCTAssertFalse(DownloadTerminalNoticeRequest.matches(request.identifier, accountID: "other"))
        XCTAssertFalse(request.identifier.contains("Synthetic Series"))
        XCTAssertTrue(request.content.userInfo.isEmpty)
    }

    // lib/data/services/download_notification_service.dart:111–151 and
    // lib/data/services/download_service.dart:2937–3006.
    func testFailureUsesAReadableTitleWithoutAFalseCompletionAndCancellationStaysSilent() async throws {
        let fixture = Fixture(owner: "owner")
        let batch = try XCTUnwrap(fixture.notices.begin(accountID: "owner",
            items: [item("failed", series: "Fixture", number: 1), item("succeeded")]))
        await fixture.notices.finish(batch, itemID: "failed", result: .failed("The network connection was lost."))
        await fixture.notices.finish(batch, itemID: "succeeded", result: .stored)
        XCTAssertEqual(fixture.requests.map(\.content.title), ["Download failed"])
        XCTAssertEqual(fixture.requests.map(\.content.body), ["Fixture S1E1: The network connection was lost."])

        let canceled = try XCTUnwrap(fixture.notices.begin(accountID: "owner", items: [item("canceled")]))
        await fixture.notices.finish(canceled, itemID: "canceled", result: .canceled)
        await fixture.notices.finish(canceled, itemID: "canceled", result: .failed("Canceled"))
        XCTAssertEqual(fixture.requests.count, 1)

        let mixed = try XCTUnwrap(fixture.notices.begin(accountID: "owner", items: [item("movie"), item("other")]))
        await fixture.notices.finish(mixed, itemID: "movie", result: .stored)
        await fixture.notices.finish(mixed, itemID: "other", result: .stored)
        XCTAssertEqual(fixture.requests.last?.content.body, "2 items saved for offline")
    }

    func testDeniedNotDeterminedAndClosedProfilesDoNotPostOrClaimPermission() async throws {
        let fixture = Fixture(owner: "active")
        for status in [UNAuthorizationStatus.notDetermined, .denied] {
            fixture.status = status
            let batch = try XCTUnwrap(fixture.notices.begin(accountID: "active", items: [item("one")]))
            await fixture.notices.finish(batch, itemID: "one", result: .stored)
        }
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertNil(fixture.notices.begin(accountID: "locked-account", items: [item("foreign")]))
        XCTAssertEqual(fixture.authorizationChecks, 2)

        fixture.status = .authorized
        let batch = try XCTUnwrap(fixture.notices.begin(accountID: "active", items: [item("same")]))
        fixture.owner = "foreign"
        await fixture.notices.finish(batch, itemID: "same", result: .stored)
        XCTAssertEqual(fixture.authorizationChecks, 2)
        XCTAssertTrue(fixture.requests.isEmpty)

        let mostRecent = try XCTUnwrap(fixture.notices.begin(accountID: "foreign", items: [item("same")]))
        await fixture.notices.finish(mostRecent, itemID: "same", result: .stored)
        let request = try XCTUnwrap(fixture.requests.first)
        XCTAssertEqual(request.content.title, "Download complete")
        XCTAssertEqual(request.content.body, "Same saved for offline")
        XCTAssertTrue(DownloadTerminalNoticeRequest.matches(request.identifier, accountID: "foreign"))
    }

    func testClosingDuringSubmissionWithdrawsTheLateNoticeAndOnlyRemovesThatProfilesPriorReceipts() async throws {
        let fixture = Fixture(owner: "old")
        let old = try XCTUnwrap(fixture.notices.begin(accountID: "old", items: [item("prior")]))
        await fixture.notices.finish(old, itemID: "prior", result: .stored)
        let previous = try XCTUnwrap(fixture.requests.first?.identifier)
        let savedFromPriorLaunch = DownloadTerminalNoticeRequest.identifier(for: "old")
        let unrelated = DownloadTerminalNoticeRequest.identifier(for: "different")
        fixture.existing = [previous, savedFromPriorLaunch, unrelated, "org.moonfin.native.download-storage.unrelated"]
        fixture.holdSubmission = true
        let pending = try XCTUnwrap(fixture.notices.begin(accountID: "old", items: [item("pending")]))
        let task = Task { await fixture.notices.finish(pending, itemID: "pending", result: .stored) }
        await until { fixture.waiting != nil }
        let inFlight = try XCTUnwrap(fixture.requests.last?.identifier)
        fixture.owner = "new"
        await fixture.notices.closeProfile("old")
        fixture.release()
        await task.value

        let removed = Set(fixture.removals.flatMap { $0 })
        XCTAssertTrue(removed.contains(previous))
        XCTAssertTrue(removed.contains(savedFromPriorLaunch))
        XCTAssertTrue(removed.contains(inFlight))
        XCTAssertFalse(removed.contains(unrelated))
        XCTAssertFalse(removed.contains("org.moonfin.native.download-storage.unrelated"))

        let sameID = try XCTUnwrap(fixture.notices.begin(accountID: "new", items: [item("pending")]))
        fixture.holdSubmission = false
        await fixture.notices.finish(sameID, itemID: "pending", result: .stored)
        XCTAssertTrue(DownloadTerminalNoticeRequest.matches(try XCTUnwrap(fixture.requests.last?.identifier), accountID: "new"))
    }

    func testOpeningAnotherProfileAfterRelaunchPrunesOnlyOldTransferNotices() async {
        let fixture = Fixture(owner: "current")
        let old = DownloadTerminalNoticeRequest.identifier(for: "previous")
        let current = DownloadTerminalNoticeRequest.identifier(for: "current")
        let storage = "org.moonfin.native.download-storage.unrelated"
        fixture.existing = [old, current, storage]
        await fixture.notices.openProfile("current")
        XCTAssertEqual(fixture.removals, [[old]])
    }

    func testNativeDownloadNotifiesAfterDurableSaveAndLeavesCanceledJobsSilent() async throws {
        let fixture = Fixture(owner: "owner")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = CapturingBackground()
        let library = DownloadLibrary(folder: folder, background: transport, terminalNotices: fixture.notices)
        fixture.onSubmit = { request in
            XCTAssertEqual(library.items(for: "owner").map(\.itemID), ["saved"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "index.json").path))
            if request.content.title == "Download failed" {
                XCTAssertEqual(library.failed(for: "owner").map(\.itemID), ["failed"])
            }
        }

        func start(_ id: String) throws -> UUID {
            let request = URLRequest(url: URL(string: "http://127.0.0.1:49220/Items/\(id)/Download")!)
            library.download(itemID: id, title: id.capitalized, accountID: "owner", request: request,
                             runtimeTicks: nil, mediaType: "Movie")
            return try XCTUnwrap(transport.started.last)
        }

        let saved = try start("saved")
        let syntheticMedia = folder.appending(path: "completed-fixture.tmp")
        try Data(repeating: 0x55, count: 50).write(to: syntheticMedia)
        transport.emit(.completed(saved, syntheticMedia, suggestedName: "fixture.mp4"))
        await until { fixture.requests.count == 1 }

        let failed = try start("failed")
        transport.emit(.failed(failed, URLError(.networkConnectionLost)))
        await until { fixture.requests.count == 2 }

        let canceled = try start("canceled")
        library.cancel("owner|canceled", for: "owner")
        transport.emit(.failed(canceled, URLError(.cancelled)))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(fixture.requests.map(\.content.title), ["Download complete", "Download failed"])
        XCTAssertEqual(library.failed(for: "owner").map(\.itemID), ["failed"])
    }

    func testNativeBatchDoesNotPostUntilTheLastFileHasAnIndexEntry() async throws {
        let fixture = Fixture(owner: "owner")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = CapturingBackground()
        let library = DownloadLibrary(folder: folder, background: transport, terminalNotices: fixture.notices)
        let batch = try XCTUnwrap(fixture.notices.begin(accountID: "owner",
            items: [item("one", series: "Fixture", number: 1), item("two", series: "Fixture", number: 2)]))
        for (number, id) in [(1, "one"), (2, "two")] {
            let request = URLRequest(url: URL(string: "http://127.0.0.1:49220/Items/\(id)/Download")!)
            library.download(itemID: id, title: id, accountID: "owner", request: request, runtimeTicks: nil,
                             mediaType: "Episode", seriesID: "fixture",
                             episodeMetadata: .init(seriesName: "Fixture", season: 1, episode: number),
                             terminalBatch: batch)
        }
        XCTAssertEqual(transport.started.count, 2)
        for (offset, attempt) in transport.started.enumerated() {
            let syntheticMedia = folder.appending(path: "episode-\(offset).tmp")
            try Data(repeating: 0x55, count: 50).write(to: syntheticMedia)
            transport.emit(.completed(attempt, syntheticMedia, suggestedName: "episode.mp4"))
            if offset == 0 {
                await until { library.items(for: "owner").count == 1 }
                for _ in 0..<15 { await Task.yield() }
                XCTAssertTrue(fixture.requests.isEmpty)
            }
        }
        await until { fixture.requests.count == 1 }
        XCTAssertEqual(library.items(for: "owner").count, 2)
        XCTAssertEqual(fixture.requests.first?.content.body, "Fixture: 2 episodes")
    }

    // Flutter reconciles the persisted offline row with the native task before
    // finalizing an unattended transfer (download_service.dart:4155).
    func testRecoveredStandaloneOriginalOnlyNotifiesAfterTheBackgroundCallbackSavesIt() async throws {
        let folder = recoveryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let startingProfile = Fixture(owner: "owner")
        let attempt = try queueForRecovery(in: folder, fixture: startingProfile)
        XCTAssertTrue(startingProfile.requests.isEmpty)

        let reopenedProfile = Fixture(owner: "owner")
        let system = CapturingBackground(recovered: [attempt])
        let recovered = DownloadLibrary(folder: folder, background: system, terminalNotices: reopenedProfile.notices)
        let temporary = folder.appending(path: "session-delivered.mp4")
        try Data(repeating: 9, count: 50).write(to: temporary)
        reopenedProfile.onSubmit = { _ in
            let index = folder.appending(path: "index.json")
            let saved = try? JSONDecoder().decode([DownloadedMedia].self, from: Data(contentsOf: index))
            XCTAssertEqual(saved?.map(\.itemID), ["recovered"])
            XCTAssertEqual(recovered.items(for: "owner").count, 1)
        }

        system.emit(.completed(attempt, temporary, suggestedName: "fixture.mp4"))
        await until { reopenedProfile.requests.count == 1 }
        let notice = try XCTUnwrap(reopenedProfile.requests.first)
        XCTAssertEqual(notice.content.body, "Recovered Film saved for offline")
        XCTAssertTrue(DownloadTerminalNoticeRequest.matches(notice.identifier, accountID: "owner"))
        system.emit(.completed(attempt, temporary, suggestedName: "fixture.mp4"))
        let reopened = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: reopenedProfile.notices)
        XCTAssertEqual(reopened.items(for: "owner").count, 1)
        for _ in 0..<18 { await Task.yield() }
        XCTAssertEqual(reopenedProfile.requests.count, 1)
    }

    func testRecoveredStagedOriginalCanNotifyWithoutALiveSessionTask() async throws {
        let folder = recoveryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let startingProfile = Fixture(owner: "owner")
        let attempt = try queueForRecovery(in: folder, fixture: startingProfile)
        let file = "\(attempt.uuidString).mp4"
        try stageFileNamed(file, in: folder)

        let reopenedProfile = Fixture(owner: "owner")
        let reopened = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: reopenedProfile.notices)
        XCTAssertEqual(reopened.items(for: "owner").map(\.fileName), [file])
        await until { reopenedProfile.requests.count == 1 }
        XCTAssertEqual(reopenedProfile.requests.first?.content.title, "Download complete")
    }

    func testRecoveredNoticeWaitsForItsAuthenticatedOwnerAndSurvivesASecondRelaunch() async throws {
        let folder = recoveryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let startingProfile = Fixture(owner: "owner")
        let attempt = try queueForRecovery(in: folder, fixture: startingProfile)
        let locked = Fixture(owner: nil)
        let system = CapturingBackground(recovered: [attempt])
        let backgroundLibrary = DownloadLibrary(folder: folder, background: system, terminalNotices: locked.notices)
        let temporary = folder.appending(path: "received.mp4")
        try Data(repeating: 9, count: 50).write(to: temporary)
        system.emit(.completed(attempt, temporary, suggestedName: "fixture.mp4"))
        XCTAssertEqual(backgroundLibrary.items(for: "owner").count, 1)
        await backgroundLibrary.deliverRecoveredDownloadNotices(for: "owner")
        XCTAssertEqual(locked.authorizationChecks, 0)

        let restored = Fixture(owner: "other")
        let library = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: restored.notices)
        await library.deliverRecoveredDownloadNotices(for: "other")
        await library.deliverRecoveredDownloadNotices(for: "owner")
        XCTAssertEqual(restored.authorizationChecks, 0)
        XCTAssertTrue(restored.requests.isEmpty)

        restored.owner = "owner"
        restored.holdSubmission = true
        let delivery = Task { await library.deliverRecoveredDownloadNotices(for: "owner") }
        await until { restored.waiting != nil }
        await library.deliverRecoveredDownloadNotices(for: "owner")
        let reopened = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: restored.notices)
        await reopened.deliverRecoveredDownloadNotices(for: "owner")
        restored.release()
        await delivery.value
        XCTAssertEqual(restored.requests.map(\.content.body), ["Recovered Film saved for offline"])
        XCTAssertEqual(restored.authorizationChecks, 1)
    }

    func testNoticeCenterReceiptForTheExactAttemptSuppressesRecoveredRedelivery() async throws {
        let folder = recoveryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let starting = Fixture(owner: "owner")
        let attempt = try queueForRecovery(in: folder, fixture: starting)
        try stageFileNamed("\(attempt.uuidString).mp4", in: folder)

        let restored = Fixture(owner: "owner")
        restored.existing = [
            DownloadTerminalNoticeRequest.identifier(for: "other", attempt: attempt),
            DownloadTerminalNoticeRequest.identifier(for: "owner", attempt: attempt),
        ]
        let library = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: restored.notices)
        await until { library.items(for: "owner").first?.recoveredTerminalNotice == nil }
        XCTAssertEqual(library.items(for: "owner").map(\.itemID), ["recovered"])
        XCTAssertTrue(restored.requests.isEmpty)
        XCTAssertEqual(restored.authorizationChecks, 1)
    }

    func testRecoveredNoticeHonorsDeniedOrUnrequestedPermission() async throws {
        for status in [UNAuthorizationStatus.notDetermined, .denied] {
            let folder = recoveryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let startingProfile = Fixture(owner: "owner")
            let attempt = try queueForRecovery(in: folder, fixture: startingProfile)
            try stageFileNamed("\(attempt.uuidString).mp4", in: folder)

            let restored = Fixture(owner: "owner")
            restored.status = status
            let library = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: restored.notices)
            await library.deliverRecoveredDownloadNotices(for: "owner")
            XCTAssertEqual(library.items(for: "owner").count, 1)
            XCTAssertEqual(restored.authorizationChecks, 1)
            XCTAssertTrue(restored.requests.isEmpty)

            restored.status = .authorized
            let reopened = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: restored.notices)
            await reopened.deliverRecoveredDownloadNotices(for: "owner")
            XCTAssertEqual(restored.authorizationChecks, 1)
            XCTAssertTrue(restored.requests.isEmpty)
        }
    }

    func testRecoveryLeavesLegacyUnenrolledAutomaticAndGroupedTransfersSilent() async throws {
        for mode in ["legacy", "unenrolled", "automatic", "grouped"] {
            let folder = recoveryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let starting = Fixture(owner: mode == "unenrolled" ? nil : "owner")
            let batch = mode == "grouped" ? starting.notices.begin(accountID: "owner", items: [item("recovered"), item("other")]) : nil
            let attempt = try queueForRecovery(in: folder, fixture: starting, automatic: mode == "automatic", batch: batch)
            try stageFileNamed("\(attempt.uuidString).mp4", in: folder, removeNoticeEligibility: mode == "legacy")
            let restored = Fixture(owner: "owner")
            let library = DownloadLibrary(folder: folder, background: CapturingBackground(), terminalNotices: restored.notices)
            await library.deliverRecoveredDownloadNotices(for: "owner")
            XCTAssertEqual(library.items(for: "owner").map(\.itemID), ["recovered"], mode)
            XCTAssertEqual(restored.authorizationChecks, 0, mode)
            XCTAssertTrue(restored.requests.isEmpty, mode)
        }
    }

    func testRecoveredFailuresAndCanceledTransfersDoNotNotify() async throws {
        for canceled in [false, true] {
            let folder = recoveryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let starting = Fixture(owner: "owner")
            let attempt = try queueForRecovery(in: folder, fixture: starting)
            let restored = Fixture(owner: "owner")
            let system = CapturingBackground(recovered: [attempt])
            let library = DownloadLibrary(folder: folder, background: system, terminalNotices: restored.notices)
            if canceled { library.cancel("owner|recovered", for: "owner") }
            system.emit(.failed(attempt, URLError(canceled ? .cancelled : .networkConnectionLost)))
            await library.deliverRecoveredDownloadNotices(for: "owner")
            XCTAssertTrue(library.items(for: "owner").isEmpty)
            XCTAssertEqual(library.failed(for: "owner").count, canceled ? 0 : 1)
            XCTAssertEqual(restored.authorizationChecks, 0)
            XCTAssertTrue(restored.requests.isEmpty)
        }
    }

    private func recoveryFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    private func queueForRecovery(in folder: URL, fixture: Fixture, automatic: Bool = false,
                                  batch: UUID? = nil) throws -> UUID {
        let transport = CapturingBackground()
        let opening = DownloadLibrary(folder: folder, background: transport, terminalNotices: fixture.notices)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:49220/Items/recovered/Download")!)
        opening.download(itemID: "recovered", title: "Recovered Film", accountID: "owner", request: request,
                         runtimeTicks: nil, mediaType: "Movie", automatic: automatic, terminalBatch: batch)
        return try XCTUnwrap(transport.started.first)
    }

    private func stageFileNamed(_ file: String, in folder: URL, removeNoticeEligibility: Bool = false) throws {
        let pending = folder.appending(path: "pending-downloads.json")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: pending)) as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        rows[0]["fileName"] = file
        if removeNoticeEligibility { rows[0]["recoverableNotice"] = nil }
        try JSONSerialization.data(withJSONObject: rows).write(to: pending, options: .atomic)
        try Data(repeating: 9, count: 50).write(to: folder.appending(path: file))
    }

    private func item(_ id: String, series: String? = nil, number: Int? = nil) -> DownloadTerminalNoticeItem {
        .init(id: id, title: id.capitalized, episode: series.map { .init(seriesName: $0, season: 1, episode: number) })
    }

    private func until(_ predicate: () -> Bool) async {
        for _ in 0..<250 where !predicate() { await Task.yield() }
        XCTAssertTrue(predicate())
    }

    @MainActor
    private final class Fixture {
        var owner: String?
        var requests: [UNNotificationRequest] = []
        var removals: [[String]] = []
        var existing: [String] = []
        var onSubmit: ((UNNotificationRequest) -> Void)?
        var status: UNAuthorizationStatus = .authorized
        var authorizationChecks = 0
        var holdSubmission = false
        var waiting: CheckedContinuation<Void, Never>?
        lazy var notices = DownloadTerminalNotices(
            activeAccount: { [unowned self] in owner },
            authorization: { [unowned self] in authorizationChecks += 1; return status },
            post: { [unowned self] request in
                requests.append(request)
                onSubmit?(request)
                if holdSubmission { await withCheckedContinuation { waiting = $0 } }
            },
            existing: { [unowned self] in existing },
            remove: { [unowned self] ids in removals.append(ids) }
        )

        init(owner: String?) { self.owner = owner }

        func release() {
            let continuation = waiting
            waiting = nil
            continuation?.resume()
        }
    }

    private final class CapturingBackground: BackgroundDownloadTransport {
        var started: [UUID] = []
        let recovered: Set<UUID>
        private var receive: ((BackgroundDownloadEvent) -> Void)?
        init(recovered: Set<UUID> = []) { self.recovered = recovered }
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {
            self.receive = receive
            receive(.recovered(recovered))
        }
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) {}
        func emit(_ event: BackgroundDownloadEvent) { receive?(event) }
    }
}
#endif
