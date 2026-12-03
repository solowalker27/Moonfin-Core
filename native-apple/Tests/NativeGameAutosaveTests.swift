import XCTest
@testable import MoonfinNative

final class NativeGameAutosaveTests: XCTestCase {
    func testCloseAutosavesProgressAndPreservesTheManualCheckpointAcrossSessions() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(in: root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        let manual = Data([10, 20, 30])
        let automatic = Data([40, 50, 60])
        try await store.storeManualState(manual)
        _ = try await store.synchronize(.state)

        let outcome = await NativeGameCloseAction.close.persist(using: store) { automatic }
        XCTAssertEqual(outcome, .saved)
        _ = try await store.synchronize(.state, preserveRemoteCheckpoint: true)

        let reopened = NativeGameSaveStore(location: location, remote: remote.connection)
        let continuation = try await reopened.stateForRestoring()
        let checkpoint = try await reopened.manualCheckpoint()
        let uploaded = await remote.read(location.stateKey)
        XCTAssertEqual(continuation, automatic)
        XCTAssertEqual(checkpoint, manual)
        XCTAssertEqual(uploaded, automatic)
    }

    func testClosingFreshWithoutSavingSkipsCaptureAndAChosenSaveProtectsExistingProgress() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location(in: root), remote: remote.connection)
        let oldSave = Data([1, 2, 3])
        let freshProgress = Data([4, 5, 6])
        try await store.storeState(oldSave)
        let capture = CaptureFixture(state: freshProgress)

        let close = await NativeGameCloseAction.closeWithoutSaving.persist(using: store) { await capture.snapshot() }
        XCTAssertEqual(close, .leave)
        let count = await capture.calls
        let stillSaved = try await store.localState()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(stillSaved, oldSave)

        let save = await NativeGameCloseAction.saveAndClose.persist(using: store) { await capture.snapshot() }
        XCTAssertEqual(save, .saved)
        let state = try await store.localState()
        let checkpoint = try await store.manualCheckpoint()
        XCTAssertEqual(state, freshProgress)
        XCTAssertEqual(checkpoint, oldSave)
    }

    func testFreshAutosaveCanKeepAMoonbaseOnlySaveAsARecoverableCheckpoint() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(in: root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        let older = Data([1, 5, 9])
        let fresh = Data([2, 6, 10])
        await remote.write(location.stateKey, older)

        let outcome = await NativeGameCloseAction.saveAndClose.persist(using: store) { fresh }
        XCTAssertEqual(outcome, .saved)
        let sync = try await store.synchronize(.state, preserveRemoteCheckpoint: true)
        XCTAssertEqual(sync, .conflict)
        let checkpoint = try await store.manualCheckpoint()
        let local = try await store.localState()
        let stillRemote = await remote.read(location.stateKey)
        XCTAssertEqual(checkpoint, older)
        XCTAssertEqual(local, fresh)
        XCTAssertEqual(stillRemote, older)
    }

    func testFreshAutosaveRetainsTheLegacyMoonbaseStateWhenCreatingANewCloudSave() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = location(in: root)
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location, remote: remote.connection)
        let older = Data([11])
        let fresh = Data([22])
        await remote.write(location.legacyStateKey, older)

        let outcome = await NativeGameCloseAction.saveAndClose.persist(using: store) { fresh }
        XCTAssertEqual(outcome, .saved)
        let sync = try await store.synchronize(.state, preserveRemoteCheckpoint: true)
        XCTAssertEqual(sync, .synchronized)
        let checkpoint = try await store.manualCheckpoint()
        let currentRemote = await remote.read(location.stateKey)
        let legacyRemote = await remote.read(location.legacyStateKey)
        XCTAssertEqual(checkpoint, older)
        XCTAssertEqual(currentRemote, fresh)
        XCTAssertEqual(legacyRemote, older)
    }

    func testRequiredSaveKeepsTheSessionOpenOnFailureAndOrdinaryCloseLeaves() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = RemoteFixture()
        let store = NativeGameSaveStore(location: location(in: root), remote: remote.connection)
        let state = Data([7, 4, 1])
        try await store.storeManualState(state)

        let required = await NativeGameCloseAction.saveAndClose.persist(using: store) { throw NativeGameError.invalidSave }
        let bestEffort = await NativeGameCloseAction.close.persist(using: store) { throw NativeGameError.invalidSave }
        XCTAssertEqual(required, .stay)
        XCTAssertEqual(bestEffort, .leave)
        let intact = try await store.localState()
        XCTAssertEqual(intact, state)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func location(in root: URL) -> NativeGameSaveLocation {
        NativeGameSaveLocation(root: root, profileID: "viewer", libraryID: "retro", gameID: "fox", core: "nes")
    }

    private actor RemoteFixture {
        private var bytes: [MoonbaseGameSaveKey: Data] = [:]

        nonisolated var connection: MoonbaseGameSaveRemote {
            MoonbaseGameSaveRemote(read: { await self.read($0) }, write: { await self.write($0, $1) })
        }

        func read(_ key: MoonbaseGameSaveKey) -> Data? { bytes[key] }
        func write(_ key: MoonbaseGameSaveKey, _ data: Data) { bytes[key] = data }
    }

    private actor CaptureFixture {
        let state: Data
        private(set) var calls = 0

        init(state: Data) { self.state = state }

        func snapshot() -> Data {
            calls += 1
            return state
        }
    }
}
