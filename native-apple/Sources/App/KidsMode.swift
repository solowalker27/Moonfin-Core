import Foundation
import Observation

struct KidsModePolicy: Equatable, Sendable {
    enum Destination: CaseIterable {
        case home, search, settings, libraries, downloads, liveTV, administration, requests, calendar
    }

    enum DetailAction: CaseIterable {
        case play, restart, shuffle, favorite, read, download, editLibrary, markWatched, chooseVersion, systemPreview, externalLinks
    }

    static let myMediaRow = "kids:my-media"
    let enabled: Bool

    func allows(_ destination: Destination) -> Bool {
        !enabled || [.home, .search, .settings].contains(destination)
    }

    func allows(_ action: DetailAction) -> Bool {
        !enabled || [.play, .restart, .shuffle, .favorite, .read].contains(action)
    }

    func allows(_ item: MediaItem) -> Bool {
        guard enabled else { return true }
        let type = item.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let collection = item.collectionType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return collection != "livetv" && !item.isTrailer && !["livetv", "tvchannel", "livetvchannel", "program", "recording", "trailer"].contains(type)
    }

    func visibleItems(_ items: [MediaItem]) -> [MediaItem] {
        items.filter(allows)
    }

    func homeRows(_ preferredRows: [String], libraries: [MediaItem]) -> [String] {
        guard enabled else { return preferredRows }
        let visibleLibraries = visibleItems(libraries)
        let allowed = Set([HomeLayout.resume, HomeLayout.nextUp, HomeLayout.latest] +
                          visibleLibraries.map { HomeLayout.latestInLibrary($0.id) })
        var seen = Set<String>()
        let rows = preferredRows.filter { allowed.contains($0) }
            .map { $0 == HomeLayout.nextUp ? HomeLayout.resume : $0 }
            .filter { seen.insert($0).inserted }
        return visibleLibraries.isEmpty ? rows : [Self.myMediaRow] + rows
    }

    func continuing(resume: [MediaItem], nextUp: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return visibleItems(resume + nextUp).filter { seen.insert($0.id).inserted }
    }
}

enum KidsModeError: LocalizedError {
    case alreadyEnabled, invalidPIN, unavailable

    var errorDescription: String? {
        switch self {
        case .alreadyEnabled: "Exit Kids Mode with its PIN before setting another one."
        case .invalidPIN: "Use four digits from 0 to 9."
        case .unavailable: "Moonfin couldn’t access the Kids Mode lock on this device."
        }
    }
}

@MainActor @Observable
final class KidsMode {
    private enum Lock {
        case inactive, profile(String), storageUnavailable
    }

    private let keychain: AccountPINKeychain
    private var lock = Lock.inactive

    init(keychain: AccountPINKeychain = AccountPINKeychain(service: "org.moonfin.native.kids-mode"), restore: Bool = true) {
        self.keychain = keychain
        if restore {
            do {
                if let owner = try keychain.kidsLockOwner() { lock = .profile(owner) }
            } catch {
                lock = .storageUnavailable
            }
        }
    }

    var isEnabled: Bool {
        if case .inactive = lock { return false }
        return true
    }

    var lockedAccountID: String? {
        if case .profile(let owner) = lock { return owner }
        return nil
    }

    func permitsAccount(_ accountID: String) -> Bool {
        !isEnabled || lockedAccountID == accountID
    }

    func enable(for accountID: String, pin: String) throws {
        guard !isEnabled else { throw KidsModeError.alreadyEnabled }
        try keychain.setKidsLock(ownerAccountID: accountID, pin: pin)
        lock = .profile(accountID)
        #if os(tvOS)
        JellyfinTVTopShelfPublisher.shared.invalidate()
        #endif
    }

    func exit(pin: String, now: Date = .now) throws -> AccountPINOutcome {
        guard lockedAccountID != nil else { throw KidsModeError.unavailable }
        let outcome = try keychain.unlockKidsMode(pin, now: now)
        if outcome == .accepted { lock = .inactive }
        return outcome
    }
}
