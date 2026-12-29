import AVFoundation
import XCTest
@testable import MoonfinNative

final class DualSubtitleTests: XCTestCase {
    // test/util/secondary_subtitle_track_selection_test.dart — use the original selected stream's
    // identity, and only remap an index when a single compatible track has that identity.
    func testRememberedJellyfinSubtitleRemapsAnExactTrackAndKeepsOffDistinct() throws {
        let original = try restoreFixtureTrack(id: 71, name: "French Dialogue")
        let reused = try restoreFixtureTrack(id: 71, name: "Other French Dialogue")
        let moved = try restoreFixtureTrack(id: 97, name: "French Dialogue")
        let duplicate = try restoreFixtureTrack(id: 103, name: "French Dialogue")
        let hearingImpaired = try restoreFixtureTrack(id: 104, name: "French Dialogue", hearingImpaired: true)
        let scope = try XCTUnwrap(JellyfinSecondarySubtitleChoices.Scope(
            request: restoreFixtureRequest(), sourceID: "edition-a"
        ))
        var choices = JellyfinSecondarySubtitleChoices(data: Data())
        XCTAssertNil(choices[scope])
        choices[scope] = .track(id: original.id, metadata: try XCTUnwrap(original.secondaryRestoreMetadata))
        var saved = JellyfinSecondarySubtitleChoices(data: choices.data)
        XCTAssertEqual(saved.restoredTrack(for: scope, in: [reused, moved, hearingImpaired]), 97)
        XCTAssertEqual(saved.restoredTrack(for: scope, in: [original, duplicate]), 71)
        XCTAssertNil(saved.restoredTrack(for: scope, in: [reused, moved, duplicate]))
        XCTAssertNil(saved.restoredTrack(for: scope, in: [reused, hearingImpaired]))
        let eligibleWithFrenchPrimary = SecondarySubtitleRules.availableTracks([reused, moved], primary: moved.id)
        XCTAssertNil(saved.restoredTrack(for: scope, in: eligibleWithFrenchPrimary))
        saved[scope] = .off
        let off = JellyfinSecondarySubtitleChoices(data: saved.data)
        XCTAssertEqual(off[scope], .off)
        XCTAssertNil(off.restoredTrack(for: scope, in: [original, moved]))
    }

    func testRememberedJellyfinSubtitleCannotCrossEditionEpisodeViewerOrServer() throws {
        let track = try restoreFixtureTrack(id: 71, name: "French Dialogue")
        let scope = try XCTUnwrap(JellyfinSecondarySubtitleChoices.Scope(
            request: restoreFixtureRequest(), sourceID: "edition-a"
        ))
        var choices = JellyfinSecondarySubtitleChoices(data: Data())
        choices[scope] = .track(id: track.id, metadata: try XCTUnwrap(track.secondaryRestoreMetadata))
        let saved = JellyfinSecondarySubtitleChoices(data: choices.data)
        let distinctScopes = [
            (restoreFixtureRequest(), "edition-b"),
            (restoreFixtureRequest(item: "another-episode"), "edition-a"),
            (restoreFixtureRequest(viewer: "different-viewer"), "edition-a"),
            (restoreFixtureRequest(port: 1235), "edition-a"),
        ]
        for (request, sourceID) in distinctScopes {
            let distinct = try XCTUnwrap(JellyfinSecondarySubtitleChoices.Scope(request: request, sourceID: sourceID))
            XCTAssertNil(saved[distinct])
            XCTAssertNil(saved.restoredTrack(for: distinct, in: [track]))
        }
        XCTAssertNil(JellyfinSecondarySubtitleChoices.Scope(request: restoreFixtureRequest(), sourceID: nil))
        XCTAssertEqual(saved.restoredTrack(for: scope, in: [track]), 71)
    }

    private func restoreFixtureTrack(id: Int, name: String, hearingImpaired: Bool = false) throws -> PlaybackSubtitleTrack {
        let streams = try JSONDecoder().decode(PlaybackSubtitleTrack.MediaStreams.self, from: Data("""
        [{"Type":"Subtitle","Index":\(id),"Codec":"srt","IsExternal":true,"Language":"fra",
          "DisplayTitle":"\(name)","IsHearingImpaired":\(hearingImpaired)}]
        """.utf8))
        return try XCTUnwrap(streams.tracks.first)
    }

    private func restoreFixtureRequest(item: String = "episode", viewer: String = "viewer", port: Int = 1234) -> PlaybackRequest {
        let url = URL(string: "http://127.0.0.1:\(port)/scope")!
        return PlaybackRequest(title: "Caption fixture", itemID: item, serverURL: url, userID: viewer,
                               authorization: "fixture", accessToken: "fixture", usesJellyfinEDL: false,
                               serverKind: .jellyfin, accountID: "jellyfin|\(url.absoluteString)|\(viewer)")
    }

    // test/playback/appletv_secondary_subtitle_controls_test.dart
    func testSecondaryAvailabilityAndLanguageRankingKeepExactSourceIndices() throws {
        let streams = try JSONDecoder().decode(PlaybackSubtitleTrack.MediaStreams.self, from: Data("""
        [
          {"Type":"Subtitle","Index":3,"Codec":"srt","IsExternal":true,"Language":"eng"},
          {"Type":"Subtitle","Index":5,"Codec":"srt","IsExternal":true,"Language":"fre"},
          {"Type":"Subtitle","Index":6,"Codec":"srt","IsExternal":true,"Language":"ja_JP"},
          {"Type":"Subtitle","Index":7,"Codec":"vtt","IsExternal":true,"Language":"jpn"},
          {"Type":"Subtitle","Index":2,"Codec":"srt","IsExternal":true,"Language":"eng"},
          {"Type":"Subtitle","Index":4,"Codec":"ass","IsExternal":true,"Language":"ja"},
          {"Type":"Subtitle","Index":10,"Codec":"srt","IsExternal":true,"Language":"cmn"},
          {"Type":"Subtitle","Index":11,"Codec":"srt","IsExternal":true,"Language":"zh"}
        ]
        """.utf8))
        func offered(enabled: Bool, active: Int? = nil, language: String = "") -> [Int] {
            SecondarySubtitleRules.offeredTracks(streams.tracks, primary: 2, secondary: active,
                                                  enabled: enabled, preferredLanguage: language).map(\.id)
        }
        XCTAssertEqual(offered(enabled: false), [])
        XCTAssertEqual(offered(enabled: false, active: 5), [3, 5, 6, 7, 10, 11])
        XCTAssertEqual(offered(enabled: true), [3, 5, 6, 7, 10, 11])
        XCTAssertEqual(offered(enabled: true, language: " JPN "), [6, 7, 3, 5, 10, 11])
        XCTAssertEqual(offered(enabled: true, language: "fra"), [5, 3, 6, 7, 10, 11])
        XCTAssertEqual(offered(enabled: true, language: "zho"), [11, 3, 5, 6, 7, 10])
        XCTAssertEqual(streams.tracks.map(\.id), [3, 5, 6, 7, 2, 4, 10, 11])
    }

    func testPreferredSecondaryLanguagePersistsOnlyForItsOwnProfile() {
        var configured = SecondarySubtitleLanguagePreferences(data: Data())
        XCTAssertEqual(configured.language(for: nil), "")
        XCTAssertEqual(configured.language(for: "jellyfin-a"), "")
        configured.setLanguage("jpn", for: "jellyfin-a")
        configured.setLanguage("fra", for: "jellyfin-b")
        var reopened = SecondarySubtitleLanguagePreferences(data: configured.data)
        XCTAssertEqual(reopened.language(for: "jellyfin-a"), "jpn")
        XCTAssertEqual(reopened.language(for: "jellyfin-b"), "fra")
        XCTAssertEqual(reopened.language(for: "other-viewer"), "")
        reopened.setLanguage("", for: "jellyfin-a")
        XCTAssertEqual(reopened.language(for: "jellyfin-a"), "")
        XCTAssertEqual(reopened.language(for: "jellyfin-b"), "fra")
    }

    func testIPhoneFreshSecondaryPreferencesStartOffWithoutChangingExistingProfiles() {
        var preferences = IPhoneJellyfinSecondarySubtitlePreferences()
        XCTAssertTrue(preferences.settings(for: "legacy").enabled)
        XCTAssertEqual(preferences.settings(for: "legacy").language, "")

        preferences.seedFreshProfile("fresh")
        XCTAssertFalse(preferences.settings(for: "fresh").enabled)
        preferences.setLanguage("spa", for: "fresh")
        preferences.setEnabled(true, for: "fresh")
        preferences.seedFreshProfile("fresh")

        var reopened = IPhoneJellyfinSecondarySubtitlePreferences(data: preferences.data)
        XCTAssertTrue(reopened.settings(for: "fresh").enabled)
        XCTAssertEqual(reopened.settings(for: "fresh").language, "spa")
        reopened.setEnabled(false, for: "fresh")
        XCTAssertEqual(reopened.settings(for: "fresh").language, "spa")
        XCTAssertTrue(reopened.settings(for: "legacy").enabled)
        XCTAssertEqual(reopened.settings(for: "legacy").language, "")
    }

    // Translates Flutter track_picker eligibility and PlaybackManager's same-track rule.
    func testSecondaryPickerOffersOnlyDistinctSupportedTextSidecars() throws {
        let streams = try JSONDecoder().decode(PlaybackSubtitleTrack.MediaStreams.self, from: Data("""
        [
          {"Type":"Subtitle","Index":1,"Codec":"srt","IsExternal":true,"Title":"English"},
          {"Type":"Subtitle","Index":2,"Codec":"webvtt","IsExternal":true,"Title":"French"},
          {"Type":"Subtitle","Index":3,"Codec":"ass","IsExternal":true,"Title":"Styled"},
          {"Type":"Subtitle","Index":4,"Codec":"pgssub","IsExternal":true,"Title":"Image"},
          {"Type":"Subtitle","Index":5,"Codec":"srt","IsExternal":false,"Title":"Built-in"}
        ]
        """.utf8))
        XCTAssertEqual(streams.tracks.map(\.id), [1, 2, 3])
        XCTAssertEqual(SecondarySubtitleRules.availableTracks(streams.tracks, primary: nil).map(\.id), [1, 2])
        XCTAssertEqual(SecondarySubtitleRules.availableTracks(streams.tracks, primary: 1).map(\.id), [2])
    }

    // Translates Flutter's 100 ms adjustment, ±5 second limit and 0–6% stacking separation.
    func testSecondaryTimingAndStyleBounds() {
        XCTAssertEqual(SecondarySubtitleRules.delay(100), 5)
        XCTAssertEqual(SecondarySubtitleRules.delay(-100), -5)
        XCTAssertEqual(SecondarySubtitleRules.delay(.nan), 0)
        XCTAssertEqual(SecondarySubtitleRules.cueTime(mediaTime: 10, delay: 0.1), 9.9, accuracy: 0.0001)
        XCTAssertEqual(SecondarySubtitleRules.cueTime(mediaTime: 10, delay: -0.1), 10.1, accuracy: 0.0001)

        var appearance = SecondarySubtitleAppearance()
        appearance.separation = 0.50
        XCTAssertEqual(appearance.renderedSeparation, 0.06)
        XCTAssertEqual(appearance.spacing(forHeight: 1_000), 68, accuracy: 0.0001)
        appearance.separation = -0.5
        XCTAssertEqual(appearance.spacing(forHeight: 1_000), 8, accuracy: 0.0001)
        appearance.foreground = .yellow
        appearance.textSize = 26
        let reopened = SecondarySubtitleAppearance(data: appearance.data)
        let style = reopened.style(basedOn: CaptionAppearance())
        XCTAssertEqual(style.renderedTextSize, 26)
        XCTAssertEqual(style.foreground, .yellow)
    }

    func testAppleTVJellyfinSecondaryPalettePersistsPerViewerAndDefaultFollowsOutput() throws {
        let choices = JellyfinSecondaryCaptionColors.Choice.allCases
        XCTAssertEqual(choices.map(\.rawValue), ["matchPrimary", "white", "yellow", "green", "cyan", "blue", "magenta", "red"])
        var preferences = JellyfinSecondaryCaptionColors(data: Data(#"{"unrecognized":"future-color"}"#.utf8))
        XCTAssertEqual(preferences.choice(for: "unrecognized", legacy: .cyan), .cyan)
        XCTAssertEqual(preferences.choice(for: "first", legacy: .cyan), .cyan)
        preferences.set(.green, for: "first")
        preferences.set(.blue, for: "peer")
        let reopened = JellyfinSecondaryCaptionColors(data: preferences.data)
        XCTAssertEqual(reopened.choice(for: "first", legacy: .cyan), .green)
        XCTAssertEqual(reopened.choice(for: "peer", legacy: .cyan), .blue)
        XCTAssertEqual(reopened.choice(for: "third", legacy: nil), .matchPrimary)

        preferences.set(.matchPrimary, for: "first")
        let restored = JellyfinSecondaryCaptionColors(data: preferences.data)
        let selection = restored.choice(for: "first", legacy: .cyan)
        XCTAssertEqual(selection, .matchPrimary)
        XCTAssertEqual(restored.choice(for: "peer", legacy: .cyan), .blue)

        var legacy = SecondarySubtitleAppearance()
        legacy.foreground = .cyan
        legacy.textSize = 23
        legacy.separation = 0.04
        var primary = CaptionAppearance()
        primary.paletteForeground = .gray
        primary.paletteBackground = .black
        let matched = legacy.style(basedOn: primary, color: selection)
        XCTAssertEqual(matched.paletteForeground, .gray)
        XCTAssertEqual(matched.paletteBackground, .black)
        XCTAssertEqual(matched.textSize, 23)
        XCTAssertEqual(legacy.renderedSeparation, 0.04)
        let chosen = legacy.style(basedOn: primary, color: reopened.choice(for: "first", legacy: .cyan))
        XCTAssertEqual(chosen.paletteForeground, .green)
        XCTAssertEqual(primary.paletteForeground, .gray)
    }

    func testIPhoneJellyfinSecondaryFillPreservesLegacyUntilThisViewerChooses() {
        var legacy = SecondarySubtitleAppearance()
        legacy.foreground = .cyan
        legacy.textSize = 23
        legacy.separation = 0.04
        let legacyData = legacy.data
        var standard = CaptionAppearance()
        standard.paletteForeground = .yellow
        var hdr = CaptionAppearance()
        hdr.paletteForeground = .gray
        hdr.paletteBackground = .black

        XCTAssertNotEqual(JellyfinSecondaryCaptionColors.tvStorageKey, JellyfinSecondaryCaptionColors.iPhoneStorageKey)
        var colors = JellyfinSecondaryCaptionColors()
        XCTAssertEqual(colors.choice(for: "first", legacy: legacy.foreground), .cyan)
        XCTAssertNil(colors.savedChoice(for: "first"))
        let original = legacy.style(basedOn: standard, color: colors.savedChoice(for: "first"))
        XCTAssertEqual(original.foreground, .cyan)
        XCTAssertNil(original.paletteForeground)

        colors.set(.green, for: "first")
        var reopened = JellyfinSecondaryCaptionColors(data: colors.data)
        XCTAssertNil(reopened.savedChoice(for: "peer"))
        XCTAssertEqual(reopened.choice(for: "peer", legacy: legacy.foreground), .cyan)
        XCTAssertEqual(legacy.style(basedOn: standard, color: reopened.savedChoice(for: "first")).paletteForeground, .green)
        XCTAssertEqual(legacy.style(basedOn: hdr, color: reopened.savedChoice(for: "first")).paletteForeground, .green)
        reopened.set(.matchPrimary, for: "first")
        let inherited = JellyfinSecondaryCaptionColors(data: reopened.data).savedChoice(for: "first")
        XCTAssertEqual(inherited, .matchPrimary)
        XCTAssertEqual(legacy.style(basedOn: standard, color: inherited).paletteForeground, .yellow)
        let hdrDefault = legacy.style(basedOn: hdr, color: inherited)
        XCTAssertEqual(hdrDefault.paletteForeground, .gray)
        XCTAssertEqual(hdrDefault.paletteBackground, .black)
        XCTAssertEqual(hdrDefault.textSize, 23)
        XCTAssertEqual(legacy.renderedSeparation, 0.04)
        XCTAssertEqual(SecondarySubtitleAppearance(data: legacyData), legacy)
    }

    func testAppleTVJellyfinRelativeSecondarySizeResolvesAgainstTheActivePrimaryAndCapsTheRenderedPoints() {
        let sizes = JellyfinSecondaryCaptionSizes.self
        XCTAssertEqual(sizes.steppedAdjustment(0, increasing: true), 10)
        XCTAssertEqual(sizes.steppedAdjustment(0, increasing: false), -10)
        XCTAssertEqual(sizes.steppedAdjustment(-42.25, increasing: false), -50)
        XCTAssertEqual(sizes.steppedAdjustment(44, increasing: true), 50)
        XCTAssertEqual(sizes.steppedAdjustment(33.33, increasing: true), 43.33)
        XCTAssertEqual(sizes.resolvedSize(primary: 20, adjustment: -50), 12)
        XCTAssertEqual(sizes.resolvedSize(primary: 20, adjustment: 50), 30)
        XCTAssertEqual(sizes.resolvedSize(primary: 32, adjustment: 50), 48)
        XCTAssertEqual(sizes.resolvedSize(primary: 36, adjustment: 50), 48)
        XCTAssertEqual(sizes.resolvedSize(primary: 40, adjustment: 0), 40)
        XCTAssertEqual(sizes.resolvedSize(primary: .nan, adjustment: .infinity), 20)

        var primary = CaptionAppearance()
        primary.textSize = 20
        primary.paletteForeground = .white
        var alternate = CaptionAppearance()
        alternate.textSize = 30
        alternate.paletteForeground = .gray
        let profiles = CaptionProfiles(standard: primary.data, alternate: alternate.data, separateHDR: true)
        let secondary = SecondarySubtitleAppearance()
        let sdr = secondary.style(basedOn: profiles.appearance(isHDR: false), color: .green, sizeAdjustment: 40)
        let hdr = secondary.style(basedOn: profiles.appearance(isHDR: true), color: .green, sizeAdjustment: 40)
        XCTAssertEqual(sdr.renderedTextSize, 28, accuracy: 0.0001)
        XCTAssertEqual(hdr.renderedTextSize, 42, accuracy: 0.0001)
        XCTAssertEqual(sdr.paletteForeground, .green)
        XCTAssertEqual(hdr.paletteForeground, .green)
        XCTAssertEqual(primary.renderedTextSize, 20)
    }

    func testAppleTVJellyfinRelativeSecondarySizePreservesLegacyAbsoluteUntilTheFirstScopedEdit() {
        let sizes = JellyfinSecondaryCaptionSizes.self
        var preferences = sizes.init(data: Data(#"{"malformed":100}"#.utf8))
        var legacy = SecondarySubtitleAppearance()
        legacy.textSize = 26
        legacy.separation = 0.04
        legacy.foreground = .cyan
        let primary = CaptionAppearance()
        XCTAssertNil(preferences.adjustment(for: "first"))
        XCTAssertEqual(legacy.style(basedOn: primary, sizeAdjustment: preferences.adjustment(for: "first")).renderedTextSize, 26)
        XCTAssertEqual(sizes.legacyAdjustment(absolute: 26, primary: 20), 30, accuracy: 0.0001)
        XCTAssertEqual(sizes.legacyAdjustment(absolute: 14, primary: 48), -50)
        XCTAssertEqual(sizes.legacyAdjustment(absolute: .nan, primary: 20), 0)

        let firstEdit = sizes.steppedAdjustment(sizes.legacyAdjustment(absolute: legacy.textSize, primary: 20), increasing: true)
        preferences.setAdjustment(firstEdit, for: "first")
        preferences.setAdjustment(.infinity, for: "peer")
        let restored = sizes.init(data: preferences.data)
        XCTAssertEqual(restored.adjustment(for: "first"), 40)
        XCTAssertEqual(restored.adjustment(for: "malformed"), 50)
        XCTAssertNil(restored.adjustment(for: "peer"))
        XCTAssertEqual(legacy.style(basedOn: primary, color: .green, sizeAdjustment: restored.adjustment(for: "first")).renderedTextSize,
                       28, accuracy: 0.0001)
        XCTAssertEqual(legacy.style(basedOn: primary, sizeAdjustment: restored.adjustment(for: "peer")).renderedTextSize, 26)
        XCTAssertEqual(legacy.foreground, .cyan)
        XCTAssertEqual(legacy.renderedSeparation, 0.04)
        preferences.setAdjustment(0, for: "first")
        XCTAssertEqual(legacy.style(basedOn: primary, sizeAdjustment: preferences.adjustment(for: "first")).renderedTextSize, 20)
    }

    func testIPhoneJellyfinSecondarySizePreservesOffGridGlobalLegacyUntilThatViewerEdits() {
        var legacy = SecondarySubtitleAppearance()
        legacy.textSize = 23
        legacy.foreground = .cyan
        legacy.separation = 0.04
        let legacyData = legacy.data
        var standard = CaptionAppearance()
        standard.textSize = 20
        var hdr = CaptionAppearance()
        hdr.textSize = 30

        XCTAssertNotEqual(JellyfinSecondaryCaptionSizes.iPhoneStorageKey, JellyfinSecondaryCaptionSizes.tvStorageKey)
        var sizes = JellyfinSecondaryCaptionSizes()
        XCTAssertNil(sizes.adjustment(for: "first"))
        XCTAssertEqual(legacy.style(basedOn: standard, sizeAdjustment: sizes.adjustment(for: "first")).renderedTextSize, 23)
        let displayed = JellyfinSecondaryCaptionSizes.legacyAdjustment(absolute: legacy.textSize, primary: standard.renderedTextSize)
        XCTAssertEqual(displayed, 15, accuracy: 0.0001)
        sizes.setAdjustment(JellyfinSecondaryCaptionSizes.steppedAdjustment(displayed, increasing: true), for: "first")

        let reopened = JellyfinSecondaryCaptionSizes(data: sizes.data)
        let first = reopened.adjustment(for: "first")
        XCTAssertEqual(first, 25)
        XCTAssertNil(reopened.adjustment(for: "peer"))
        XCTAssertEqual(legacy.style(basedOn: standard, sizeAdjustment: first).renderedTextSize, 25)
        XCTAssertEqual(legacy.style(basedOn: hdr, sizeAdjustment: first).renderedTextSize, 37.5)
        XCTAssertEqual(legacy.style(basedOn: hdr, sizeAdjustment: reopened.adjustment(for: "peer")).renderedTextSize, 23)
        XCTAssertEqual(SecondarySubtitleAppearance(data: legacyData), legacy)
        XCTAssertEqual(legacy.style(basedOn: standard, sizeAdjustment: first).foreground, .cyan)
        XCTAssertEqual(legacy.renderedSeparation, 0.04)
        XCTAssertEqual(standard.renderedTextSize, 20)
    }

    func testAppleTVJellyfinSecondarySpacingNormalizesLegacyValuesInThePressedDirection() {
        let spacing = JellyfinSecondaryCaptionSpacing.self
        XCTAssertEqual(spacing.steppedOffset(from: 0.05, raising: false), 0.04)
        XCTAssertEqual(spacing.steppedOffset(from: 0.05, raising: true), 0.06)
        XCTAssertEqual(spacing.steppedOffset(from: 0.03, raising: false), 0.02)
        XCTAssertEqual(spacing.steppedOffset(from: 0.03, raising: true), 0.04)
        XCTAssertEqual(spacing.steppedOffset(from: 0.04, raising: false), 0.02)
        XCTAssertEqual(spacing.steppedOffset(from: 0.04, raising: true), 0.06)
        XCTAssertEqual(spacing.steppedOffset(from: 0, raising: false), 0)
        XCTAssertEqual(spacing.steppedOffset(from: 0.06, raising: true), 0.06)
        for raising in [false, true] {
            XCTAssertEqual(spacing.steppedOffset(from: 0.12, raising: raising), 0.06)
            XCTAssertEqual(spacing.steppedOffset(from: -0.02, raising: raising), 0)
            XCTAssertEqual(spacing.steppedOffset(from: .nan, raising: raising), 0)
        }
        XCTAssertEqual(spacing.steppedOffset(from: spacing.steppedOffset(from: 0.12, raising: false), raising: false), 0.04)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.34, raising: true), 0.36)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: .nan, raising: true), 0.04)
    }

    func testAppleTVJellyfinSecondarySpacingPersistsPerViewerAndKeepsLegacyFallback() {
        let spacing = JellyfinSecondaryCaptionSpacing.self
        var preferences = spacing.init()
        let legacy = 0.05
        XCTAssertEqual(preferences.offset(for: "first", legacy: legacy), legacy)
        XCTAssertEqual(preferences.offset(for: "peer", legacy: .infinity), 0)
        preferences.setOffset(spacing.steppedOffset(from: legacy, raising: true), for: "first")
        preferences.setOffset(0, for: "peer")
        preferences.setOffset(-0.5, for: "directional-test")
        preferences.setOffset(.nan, for: "unrelated")
        let restored = spacing.init(data: preferences.data)
        XCTAssertEqual(restored.offset(for: "first", legacy: legacy), 0.06)
        XCTAssertEqual(restored.offset(for: "peer", legacy: legacy), 0)
        XCTAssertEqual(restored.offset(for: "directional-test", legacy: legacy), 0)
        XCTAssertEqual(restored.offset(for: "unrelated", legacy: legacy), legacy)

        var appearance = SecondarySubtitleAppearance()
        appearance.separation = legacy
        appearance.foreground = .cyan
        appearance.textSize = 26
        XCTAssertEqual(appearance.spacing(forHeight: 1_000), 58, accuracy: 0.0001)
        XCTAssertEqual(appearance.spacing(forHeight: 1_000, adjustment: restored.offset(for: "first", legacy: legacy)),
                       68, accuracy: 0.0001)
        XCTAssertEqual(appearance.spacing(forHeight: 1_000, adjustment: restored.offset(for: "peer", legacy: legacy)),
                       8, accuracy: 0.0001)
        XCTAssertEqual(appearance.separation, legacy)
        XCTAssertEqual(appearance.foreground, .cyan)
        XCTAssertEqual(appearance.textSize, 26)
    }

    func testIPhoneJellyfinSecondarySpacingPreservesLegacyAcrossViewerEdits() {
        var legacy = SecondarySubtitleAppearance()
        legacy.separation = 0.05
        legacy.foreground = .cyan
        legacy.textSize = 23
        let legacyData = legacy.data
        XCTAssertNotEqual(JellyfinSecondaryCaptionSpacing.iPhoneStorageKey, JellyfinSecondaryCaptionSpacing.tvStorageKey)

        var spacing = JellyfinSecondaryCaptionSpacing()
        let original = spacing.offset(for: "first", legacy: legacy.separation)
        XCTAssertEqual(original, 0.05)
        XCTAssertEqual(legacy.spacing(forHeight: 800, adjustment: original), 48, accuracy: 0.0001)
        spacing.setOffset(JellyfinSecondaryCaptionSpacing.steppedOffset(from: original, raising: false), for: "first")
        var reopened = JellyfinSecondaryCaptionSpacing(data: spacing.data)
        XCTAssertEqual(reopened.offset(for: "first", legacy: legacy.separation), 0.04)
        XCTAssertEqual(reopened.offset(for: "peer", legacy: legacy.separation), 0.05)
        reopened.setOffset(0, for: "first")
        let restored = JellyfinSecondaryCaptionSpacing(data: reopened.data)
        XCTAssertEqual(restored.offset(for: "first", legacy: legacy.separation), 0)
        XCTAssertEqual(restored.offset(for: "peer", legacy: legacy.separation), 0.05)
        XCTAssertEqual(SecondarySubtitleAppearance(data: legacyData), legacy)
    }

    @MainActor
    func testOfflineTracksStayIndependentAndShareTheEditedMediaTimeline() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let english = try writeCaption("English", in: folder)
        let french = try writeCaption("French", in: folder)
        var request = PlaybackRequest(title: "Offline Fixture", itemID: "fixture", serverURL: nil, userID: "",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false,
                                      runtimeTicks: 180_000_000, localURL: media)
        request.offlineSubtitles = [PlaybackSubtitleTrack(id: 1, title: "English", localFile: english),
                                    PlaybackSubtitleTrack(id: 2, title: "French", localFile: french)]
        let session = NativePlayerSession(request: request, startsPaused: true, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("5 7 0")
        })
        defer { session.stop() }
        await session.start()
        session.selectExternalSubtitle(1)
        session.selectSecondaryExternalSubtitle(2)
        try await waitUntil { session.subtitleText == "English start" && session.secondarySubtitleText == "French start" }

        await session.seekFromNavigation(to: 5.5)
        XCTAssertEqual(session.subtitleText, "English after")
        XCTAssertEqual(session.secondarySubtitleText, "French after")
        let originalTime = session.navigationPosition
        let neutral = try XCTUnwrap(session.secondarySubtitlePreview)
        XCTAssertEqual(neutral.bars.first(where: \.active)?.text, "French after")
        XCTAssertEqual(neutral.start, originalTime - 5, accuracy: 0.001)

        session.setSecondarySubtitleDelay(0.1)
        let later = try XCTUnwrap(session.secondarySubtitlePreview)
        XCTAssertEqual(later.start, neutral.start, accuracy: 0.001)
        XCTAssertEqual(later.playhead, neutral.playhead, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(later.bars.last?.left), try XCTUnwrap(neutral.bars.last?.left) + 0.01, accuracy: 0.001)
        XCTAssertNil(later.bars.first(where: \.active))
        XCTAssertEqual(session.subtitleText, "English after")
        XCTAssertNil(session.secondarySubtitleText)
        await session.seekFromNavigation(to: 7.5)
        XCTAssertEqual(session.secondarySubtitleText, "French after")
        session.selectSecondaryExternalSubtitle(1)
        XCTAssertNil(session.selectedSecondaryExternalSubtitle)
        XCTAssertNil(session.secondarySubtitleText)
        XCTAssertEqual(session.subtitleText, "English after")

        session.selectSecondaryExternalSubtitle(2)
        try await waitUntil { session.secondarySubtitleText == "French after" }
        session.selectExternalSubtitle(2)
        XCTAssertNil(session.selectedSecondaryExternalSubtitle)
        XCTAssertNil(session.secondarySubtitleText)
        try await waitUntil { session.subtitleText == "French after" }
        XCTAssertNil(session.secondarySubtitlePreview)
        XCTAssertEqual(session.secondarySubtitleDelayMilliseconds, 100)
        session.setSecondarySubtitleDelay(9)
        XCTAssertEqual(session.secondarySubtitleDelayMilliseconds, 5_000)
        session.setSecondarySubtitleDelay(-9)
        XCTAssertEqual(session.secondarySubtitleDelayMilliseconds, -5_000)
        XCTAssertEqual(session.primarySubtitleDelayMilliseconds, 0)
        session.stop()
        XCTAssertNil(session.subtitleText)
        XCTAssertNil(session.secondarySubtitleText)
        XCTAssertEqual(session.secondarySubtitleDelay, 0)
    }

    private func writeCaption(_ label: String, in folder: URL) throws -> URL {
        let file = folder.appending(path: label + ".js")
        try Data("""
        {"TrackEvents":[
          {"StartPositionTicks":0,"EndPositionTicks":30000000,"Text":"\(label) start"},
          {"StartPositionTicks":70000000,"EndPositionTicks":90000000,"Text":"\(label) after"}
        ]}
        """.utf8).write(to: file)
        return file
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("The subtitle did not appear.")
    }
}
