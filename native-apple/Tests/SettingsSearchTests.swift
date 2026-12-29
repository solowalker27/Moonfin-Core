import Foundation
import XCTest
@testable import MoonfinNative

final class SettingsSearchTests: XCTestCase {
    // lib/ui/screens/settings/panel/settings_search_index.dart
    func testSecondarySubtitleSettingsAreScopedToJellyfinPhonesAndAppleTV() {
        let revision = UUID()
        func permits(_ scope: SettingsSearchIndex.Scope) -> Bool { scope.permits(.secondarySubtitles) }
        XCTAssertTrue(permits(.init(profileRevision: revision, kind: .jellyfin, platform: .mobile, phoneSecondarySubtitles: true)))
        XCTAssertFalse(permits(.init(profileRevision: revision, kind: .jellyfin, platform: .mobile)))
        XCTAssertTrue(permits(.init(profileRevision: revision, kind: .jellyfin, platform: .tv)))
        XCTAssertFalse(permits(.init(profileRevision: revision, kind: .emby, platform: .mobile, phoneSecondarySubtitles: true)))
        XCTAssertFalse(permits(.init(profileRevision: revision, kind: .jellyfin, kidsMode: true,
                                     platform: .mobile, phoneSecondarySubtitles: true)))
    }

    func testSearchRequiresAllWordsAndRanksTitlesAheadOfBreadcrumbsAndKeywords() {
        let scope = SettingsSearchIndex.Scope(profileRevision: UUID(), demo: true, platform: .mobile)
        XCTAssertTrue(results("  \n ", scope).isEmpty)
        XCTAssertTrue(results("playback submarine", scope).isEmpty)
        XCTAssertEqual(results(" THEME ", scope).prefix(2).map(\.id), ["theme-store", "app-theme"])
        XCTAssertEqual(results("resume \n rewind", scope).first?.id, "resume-rewind")
        XCTAssertEqual(results("wi-fi downloads", scope).first?.id, "wifi-downloads")
        XCTAssertEqual(results("subtitle font", scope).first?.route, .subtitles)
        XCTAssertEqual(results("cover flow", scope).first?.route, .homeRows)
        XCTAssertEqual(results("dark mode", scope).first?.route, .appearance)
    }

    func testRoutesReflectTheCurrentPlatformProviderAndVerifiedCapabilities() {
        let revision = UUID()
        let mobile = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile,
                                              verified: [.administration, .certificate, .serverMessages, .nextUp, .nextAirDate])
        XCTAssertEqual(results("server dashboard", mobile).first?.route, .administration)
        XCTAssertEqual(results("client certificate", mobile).first?.route, .certificate)
        XCTAssertEqual(results("on launch", mobile).first?.route, .account)
        XCTAssertEqual(results("quick connect", mobile).first?.route, .quickConnect)
        XCTAssertEqual(results("EDL", mobile).first?.route, .edl)
        XCTAssertEqual(results("next air date", mobile).first?.route, .nextAirDate)
        XCTAssertEqual(results("music playback time", mobile).first?.route, .musicPlaybackTime)
        XCTAssertEqual(results("video timeline", mobile).first?.id, "video-timeline")

        let unverified = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile)
        for query in ["server dashboard", "certificate", "server messages", "next air date", "calendar settings"] {
            XCTAssertTrue(results(query, unverified).isEmpty, query)
        }
        let television = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .tv,
                                                  verified: [.administration, .certificate])
        XCTAssertTrue(results("wifi downloads", television).isEmpty)
        XCTAssertTrue(results("client certificate", television).isEmpty)
        XCTAssertTrue(results("music playback time", television).isEmpty)
        XCTAssertTrue(results("video timeline", television).isEmpty)

        let plex = SettingsSearchIndex.Scope(profileRevision: revision, kind: .plex, platform: .mobile,
                                            verified: [.administration, .moonbaseAddress])
        XCTAssertEqual(results("moonbase address", plex).first?.route, .moonbaseAddress)
        for query in ["quick connect", "server dashboard", "remote control", "EDL", "require server password"] {
            XCTAssertTrue(results(query, plex).isEmpty, query)
        }
    }

    func testPlayerButtonsSearchOffersOnlyEligibleJellyfinPhonesAndAppleTV() {
        let revision = UUID()
        func offers(_ scope: SettingsSearchIndex.Scope) -> Bool {
            results("Player Buttons", scope).contains { $0.route == .playerButtons }
        }
        let phone = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile,
                                               phonePlayerButtons: true)
        let tablet = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile)
        let television = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .tv)
        let emby = SettingsSearchIndex.Scope(profileRevision: revision, kind: .emby, platform: .mobile,
                                               phonePlayerButtons: true)
        let demo = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, demo: true, platform: .mobile,
                                               phonePlayerButtons: true)
        let restricted = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, kidsMode: true,
                                                     platform: .mobile, phonePlayerButtons: true)
        XCTAssertTrue(offers(phone))
        XCTAssertTrue(offers(television))
        XCTAssertTrue(results("Playback Speed", phone).contains { $0.route == .playerButtons })
        XCTAssertTrue(results("Playback Information", phone).contains { $0.route == .playerButtons })
        XCTAssertTrue(results("Quality", phone).contains { $0.route == .playerButtons })
        XCTAssertTrue(results("Bitrate", phone).contains { $0.route == .playerButtons })
        XCTAssertFalse(results("Quality", tablet).contains { $0.route == .playerButtons })
        XCTAssertTrue(results("Playback Information", television).contains { $0.route == .playerButtons })
        XCTAssertFalse(offers(tablet))
        XCTAssertFalse(offers(emby))
        XCTAssertFalse(offers(demo))
        XCTAssertFalse(offers(restricted))
    }

    func testSubtitleDownloadLanguagesReflectTheExactPlatformAndProvider() {
        let revision = UUID()
        func offers(_ scope: SettingsSearchIndex.Scope) -> Bool {
            results("Subtitle Download Languages", scope).contains { $0.route == .subtitleDownloadLanguages }
        }
        let phone = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile,
                                               phoneSubtitleDownloadLanguages: true)
        let tablet = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile)
        let tv = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .tv)
        let emby = SettingsSearchIndex.Scope(profileRevision: revision, kind: .emby, platform: .mobile,
                                               phoneSubtitleDownloadLanguages: true)
        let restricted = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, kidsMode: true,
                                                     platform: .mobile, phoneSubtitleDownloadLanguages: true)
        XCTAssertTrue(offers(phone))
        XCTAssertFalse(offers(tablet))
        XCTAssertTrue(offers(tv))
        XCTAssertFalse(offers(emby))
        XCTAssertFalse(offers(restricted))
    }

    func testReplaceCreditsSearchRequiresAnEligibleJellyfinPhoneOrAppleTV() {
        let checked: Set<SettingsSearchIndex.Scope.Feature> = [.nextUp, .replaceCreditsWithNextUp]
        let phone = SettingsSearchIndex.Scope(profileRevision: UUID(), kind: .jellyfin, platform: .mobile,
                                               phoneCreditsNextUp: true, verified: checked)
        let tablet = SettingsSearchIndex.Scope(profileRevision: UUID(), kind: .jellyfin, platform: .mobile,
                                                verified: checked)
        let tv = SettingsSearchIndex.Scope(profileRevision: UUID(), kind: .jellyfin, platform: .tv,
                                            verified: checked)
        func offers(_ scope: SettingsSearchIndex.Scope) -> Bool {
            results("Replace Skip Credits with Next Up", scope).contains { $0.route == .replaceCreditsWithNextUp }
        }
        XCTAssertTrue(offers(phone))
        XCTAssertFalse(offers(tablet))
        XCTAssertTrue(offers(tv))

        var emby = phone
        emby.kind = .emby
        XCTAssertFalse(offers(emby))
        for requirement in checked {
            var unavailable = phone
            unavailable.verified.remove(requirement)
            XCTAssertFalse(offers(unavailable))
        }
    }

    func testSkipAutoHideSearchRequiresAnEligibleJellyfinPhoneOrAppleTV() {
        let revision = UUID()
        let phone = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile,
                                               phoneSkipAutoHide: true, verified: [.skipAutoHide])
        let tablet = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile,
                                                verified: [.skipAutoHide])
        let tv = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .tv,
                                            verified: [.skipAutoHide])
        func offers(_ scope: SettingsSearchIndex.Scope) -> Bool {
            results("Auto Hide Skip Button", scope).contains { $0.route == .skipAutoHide }
        }

        XCTAssertTrue(offers(phone))
        XCTAssertTrue(offers(tv))
        XCTAssertFalse(offers(tablet))
        var unavailable = phone
        unavailable.verified = []
        XCTAssertFalse(offers(unavailable))
        var otherProvider = phone
        otherProvider.kind = .emby
        XCTAssertFalse(offers(otherProvider))
    }

    func testRetiredProfilesAndLostPermissionsCannotOpenExistingSearchResults() throws {
        let revision = UUID()
        let admin = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile,
                                             verified: [.administration])
        let result = try XCTUnwrap(results("server administration", admin).first)
        let selection = SettingsSearchIndex.Selection(result: result, profileRevision: revision)
        XCTAssertTrue(admin.allows(selection))

        let sameAccountAfterRoundTrip = SettingsSearchIndex.Scope(profileRevision: UUID(), kind: .jellyfin, platform: .mobile,
                                                                 verified: [.administration])
        XCTAssertFalse(sameAccountAfterRoundTrip.allows(selection))
        let revoked = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile)
        XCTAssertFalse(revoked.allows(selection))
        let restricted = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, kidsMode: true,
                                                   platform: .mobile, verified: [.administration])
        XCTAssertFalse(restricted.allows(selection))
        XCTAssertTrue(results("home rows", restricted).isEmpty)
        XCTAssertTrue(results("playback", restricted).isEmpty)
        XCTAssertTrue(results("music playback time", restricted).isEmpty)
        XCTAssertTrue(results("video timeline", restricted).isEmpty)
    }

    private func results(_ query: String, _ scope: SettingsSearchIndex.Scope) -> [SettingsSearchIndex.Entry] {
        SettingsSearchIndex.results(matching: query, scope: scope, locale: Locale(identifier: "en_US"))
    }
}
