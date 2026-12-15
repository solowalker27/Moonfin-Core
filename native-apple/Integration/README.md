# Live Jellyfin playback

Run the opt-in XCTest suite on an iPhone simulator with Docker, FFmpeg, Python 3, and the full Xcode installation available. The runner builds the Jellyfin EDL plugin from a local checkout and starts Jellyfin 12.4 on a Docker-assigned loopback port. It creates two synthetic H.264/AAC movies and a temporary test account, then stops the server when the suite ends.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  python3 native-apple/Integration/run-live-jellyfin.py SIMULATOR_ID \
  --plugin-source ../jellyfin-edl
```

Use `xcrun simctl list devices available` to find the iPhone simulator identifier. The plugin checkout must target Jellyfin 12 and support the default `edl/<media stem>.edl` layout.

The suite verifies authenticated catalog search and detail loading, direct playback with a real version-specific plugin export, cut and mute behavior in AVPlayer, a stop position persisted by Jellyfin, forced HLS transcoding, external SRT delivery during direct playback, embedded and dual external captions through an EDL skip, a downloaded caption rendered from disk, and ordinary playback for a title without an EDL. The server's minimum resume duration is lowered for the synthetic clips so Jellyfin persists their positions.

Run `--playback-automation` separately to verify local Playback settings for two users on the same disposable Jellyfin server. The runner creates two synthetic profiles and seeds an episode bookmark for each. The signed test changes Settings on the first profile, verifies independent defaults on the second, and checks the saved behavior during actual episode playback after relaunch.

Run `--resume-rewind` separately to verify the signed iPhone catalog flow. The disposable server stores an 18-second bookmark on the edited movie. The test selects five seconds of rewind in Settings, taps Resume, and checks the opening position reported to Jellyfin at the end of the 12–14-second cut.

Pass `--smart-downloads` to add a synthetic two-episode TV series. Its tests verify system-managed episode downloads, a playable H.264 MP4 from the Mobile preset, replacement, newer bookmark import, and outbound progress and completion from a reopened library.

Pass `--library-lists` to create and edit a private playlist on the disposable server. The test checks ordering, removal of the selected entry, and continued access to its original media.

Pass `--sync-play` to use two authenticated device sessions to create and join a group, start shared AVPlayer playback, pause, seek, resume and stop on both sessions. The tests also cover queue edits, repeat and shuffle, correcting a forced playback gap, and reconnecting a client.

Run `--native-remux` separately to verify HEVC stream copy with Dolby Digital Plus 5.1 and AAC 7.1, HEVC copy while converting DTS to AAC, and the MP4 Direct Play and H.264 conversion EDL regressions. Pass `--profile7-source /path/to/synthetic-profile7.mkv` to include a synthetic HEVC Main 10 MKV with a Profile 7 enhancement layer. The server verifies the media range and the fixture’s EDL export. A simulator without HDR may select Jellyfin’s SDR fallback. The physical iPhone test requires HEVC video and audio stream copy.

Pass `--aether-compatibility` to prepare the opt-in signed iPhone build and add a Matroska title to the live server. The test resolves the authenticated direct stream, decodes video, pauses and seeks, and checks that Jellyfin stores the final source position. The EDL suite runs in the same build.

Pass `--remote-subtitles` to install a synthetic subtitle provider alongside the EDL plugin. Its signed iPhone test asks stock Jellyfin to save the caption, waits for the chosen source to publish its track, then confirms the edited AVPlayer item renders it without replacement.

The standard test scheme skips the live suites unless the environment is configured. The runner passes the generated credentials to a separate test launch and prints the XCTest result bundle path.

## Simulator background services

The optional [simslim test profile](simslim-test-profile.json) preserves iCloud and Keychain services, system search and file picker Recents, push, Music, universal links, and remote and controller input. Other allowlisted background services are disabled. Verify the exact simulator by UDID before testing.

On a newly created or erased iOS 27 or tvOS 27 test simulator, install the profile before its first boot.

```sh
device=SIMULATOR_UDID
profile=native-apple/Integration/simslim-test-profile.json
simslim on "$device" --profile "$profile" --preserve-boot-state
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
simslim verify "$device" --profile "$profile"
```

For an already booted simulator, wait for the current test to finish and run `simslim on "$device" --no-reboot --profile "$profile"`, followed by the same verification. Repeat setup after erasing or recreating a device. For tests that require a disabled service, check the category with `simslim profiles` and check the feature with `simslim doctor "$device" --requires FEATURE_ID`. Use `simslim off "$device"` to restore the device before running a stock-service comparison.

## Cinema Mode

Run `python3 native-apple/Integration/run-cinema-mode-fixture.py jellyfin` for Jellyfin or substitute `emby` for Emby. Pass its printed loopback address to `CinemaModeUITests` as `TEST_RUNNER_MOONFIN_CINEMA_FIXTURE_URL`. Set `TEST_RUNNER_MOONFIN_CINEMA_FIXTURE_PROVIDER=emby` for the Emby login flow. The signed iPhone cases check the authenticated intros route, independent pre-roll and feature reports, the selected media version, and bypassing Cinema Mode when resuming a bookmark.

For stock Plex, use a disposable unclaimed Plex Media Server on loopback. Enable Cinema Trailers for the Movies library and set its server pre-roll to a local synthetic MP4. Set `MOONFIN_LIVE_PLEX_CINEMA_URL` and `MOONFIN_LIVE_PLEX_CINEMA_ITEM` in the test environment and run `PlexCinemaPrerollTests`. This verifies that AVPlayer opens the pre-roll first and that Plex ends its reporting session before starting the selected feature part. The accompanying request fixture verifies Plex token and client identity forwarding.

## Live Plex playback

Use a disposable, unclaimed Plex Media Server with a local Movies library named `Moonfin Plex Fixtures`. Put a generated H.264/AAC MP4 three minutes long in that library, titled `Moonfin Plex Fixture`. The test uses a loopback URL and reads the server without an account token. A fresh server may need to download its official codecs before it can produce HLS.

Set `MOONFIN_LIVE_PLEX_URL` to that fixture's loopback address in the Xcode test environment and run `LivePlexPlaybackTests`. The suite checks libraries, item details and search, direct playback at a resume position, timeline persistence, and universal HLS playback. Plex cloud PIN and authenticated server discovery use separate fixture tests.

The direct-play and universal HLS tests passed on an iPhone 18 Pro simulator against unclaimed ARM64 Plex Media Server 1.43.6.11212.

## Plex indexed Video Timeline

Run the generator with a cached official Plex Media Server image, Docker, FFmpeg and an available iPhone simulator. Use a new empty directory for each run.

```sh
stock_scratch=$(mktemp -d)
MOONFIN_STOCK_PLEX_TIMELINE_DIRECT=YES python3 native-apple/Integration/run-plex-indexed-timeline-fixture.py "$stock_scratch" SIMULATOR_ID
```

Add the printed `MOONFIN_STOCK_PLEX_TIMELINE_URL` and `MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR` variables to both Xcode test targets. Set `MOONFIN_STOCK_PLEX_TIMELINE_DIRECT=YES` for both targets. First run `PlexTests/testSeedDisposableStockPlexTimelineProfile`, then run `PlexTests/testStockPlexTimelineSeeksToExactOriginalTimesAcrossBothFiles` and `NativeMediaTrackUITests/testStockPlexTimelineShowsTheExactPartPreviewAndSeeksAcrossTheTitle` on the same simulator. `PlexMultipartTests/testIndexedPlexPreviewRejectsUnauthorizedAndRedirectedImages` uses the same fixture. Omit `MOONFIN_STOCK_PLEX_TIMELINE_DIRECT` from both commands to use generated MKV files and a capped HLS session.

The test uses different image colors in each file. It checks the per-profile Trick Play switch on Direct Play, renders the exact target file’s preview during forward and backward drags, and verifies source-time navigation across both files. The hosted tests check exact media identity and file-local offsets, plus rejection of unauthorized images and redirects. Stop the fixture to release its own server and network. The generator archives the Plex logs and captured images in the chosen directory.

For Plex Filmstrip add `MOONFIN_STOCK_PLEX_TIMELINE_FILMSTRIP=YES` to the fixture and both Xcode test targets. Seed the disposable profile, then run `PlexTests/testStockPlexFilmstripReadsOnlyUniqueAuthorizedIndexedFiles` and `NativeMediaTrackUITests/testStockPlexFilmstripShowsExactAdjacentFilePreviews`. The test sets a 60-second forward skip and holds each drag around the split. It checks both files' pixels in the same strip and matches the two index requests on the original timeline. The hosted test also checks deduplication, the batch bound and the active-profile fence.

For Plex Full Screen add `MOONFIN_STOCK_PLEX_TIMELINE_FULL_SCREEN=YES` to the fixture and both Xcode test targets. Seed the disposable profile, then run `NativeMediaTrackUITests/testStockPlexFullScreenPreviewFitsAboveThePictureAndBelowNativeTransport`. The signed test holds a cross-file drag in both directions, checks the fitted stock image and its black letterbox, and checks that AVKit’s Play control and Moonfin’s Close control stay visible. Releasing the drag removes the preview and keeps the original title clock.

For Plex Pause While Scrubbing use `MOONFIN_STOCK_PLEX_TIMELINE_SCRUB_PAUSE=on` or `off` in the fixture and both Xcode test targets. Seed the disposable profile and run `NativeMediaTrackUITests/testStockPlexPauseWhileScrubbingPreservesTheOriginalTransportState`. The generated video has a small moving marker away from the thumbnail. The test samples that marker while the drag is held, checks both settings, and verifies that releasing a cross-file seek resumes playing video and keeps previously paused video paused.

For Plex Preview Size, Distance From Seekbar, and Follow Scrub Position, add `MOONFIN_STOCK_PLEX_TIMELINE_COMPACT_LAYOUT=YES` to the test environment and run `NativeMediaTrackUITests/testStockPlexCompactPreviewLayoutPersistsAndRendersInThePlayer` after seeding a fresh fixture profile. The test changes all three options, switches through Full Screen, relaunches, and measures the actual centered stock preview on both sides of the file boundary. Run again with `MOONFIN_STOCK_PLEX_TIMELINE_FILMSTRIP=YES` in the fixture and both test targets to verify Filmstrip geometry and adjacent file thumbnails. Each run checks that the already-paused title stays paused after each seek.

## Remote playback device Search

Run `python3 native-apple/Integration/run-remote-control-fixture.py --search` and set `TEST_RUNNER_MOONFIN_REMOTE_SEARCH_FIXTURE_URL` to the printed loopback address for `RemoteControlUITests/testRemoteSearchUsesTheKeyboardAndTargetsOnlyTheExplicitlySelectedDevice`. The fixture offers a Moonfin receiver for live replacements, a standard receiver for explicit Send, and a receiver with only one required capability.

## Remote subtitle download

Run `python3 native-apple/Integration/run-remote-subtitle-fixture.py jellyfin` for Jellyfin, or substitute `emby` for Emby. Pass the printed loopback address to `RemoteSubtitleDownloadUITests` as `TEST_RUNNER_MOONFIN_REMOTE_SUBTITLE_FIXTURE_URL`. For Emby, set `TEST_RUNNER_MOONFIN_REMOTE_SUBTITLE_FIXTURE_PROVIDER=emby`. Pass `--deny` to the fixture and set `TEST_RUNNER_MOONFIN_REMOTE_SUBTITLE_FIXTURE_DENIED=1` to check the denied policy. The signed iPhone test selects a version, downloads through the authenticated provider route, waits for the subtitle on that version, and renders the cue during the existing playback session. The Jellyfin fixture also requires the selected version’s edit list.

Run `RemoteSubtitleDownloadUITests/testPrimaryTextTimingChangesWithoutLeavingThePlayingVersion` on the Jellyfin fixture to verify the signed iPhone delay controls, cue preview, and continuous playback of the selected version. `PrimarySubtitleDelayTests` exercises both timing directions on a paused AVPlayer item across an EDL cut and checks that the secondary caption stays in place.

For Plex, run `python3 native-apple/Integration/run-plex-remote-subtitle-fixture.py` and set `MOONFIN_PLEX_REMOTE_SUBTITLE_FIXTURE_URL` in the app-hosted XCTest environment for `PlexRemoteSubtitleDownloadTests`. The signed test checks Plex authorization, saves a search result, and uses the matching text track on the active part of a split movie without replacing its player item or playback session. The stock Plex run depends on its subtitle service. [Plex On-Demand Subtitle Search](https://support.plex.tv/articles/subtitle-search/)

## Plex Premiere local captions

Run `python3 native-apple/Integration/run-plex-preplay-caption-fixture.py` and assign its address to `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_URL`. Set `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_SEED=1` for `PlexTests/testSeedTheSyntheticPlexHomeActivityProfile`, then run `NativeMediaTrackUITests/testPlexPremiereAppliesOnlyTheSelectedEditionsLocalCaptionAndOff` with `TEST_RUNNER_MOONFIN_PLEX_PREPLAY_CAPTIONS=1` on the same signed simulator. Use a separate fresh fixture with that flag for `PlexBurnedSubtitleSwitchTests/testPremierePlexOffClearsTheRealNativeEmbeddedSubtitleGroup`. The fixture checks the exact media version, authenticated text sidecar, untouched Plex track preferences and source-time resume.

Run the same fixture with `--audio`, seed the disposable Plex profile as above, and set `TEST_RUNNER_MOONFIN_PLEX_PREPLAY_AUDIO=1`. `NativeMediaTrackUITests/testPlexPremiereAppliesTheSelectedEditionsActualAudioAndKeepsTheLocalCaption` and `PlexBurnedSubtitleSwitchTests/testPremierePlexStartsTheActualJapaneseAudioWithLocalCaptionAtOriginalResumeTime` verify the actual audio option on the original file, an independent text caption, and source-time resume. The `testPremierePlexHLS…` hosted cases verify an exact audio-only part update, same-file contention, read-only recovery, the verified encoder and cleanup after refusal.

Use the same fixture with `--audio --embedded` and `TEST_RUNNER_MOONFIN_PLEX_PREPLAY_EMBEDDED=1` for `NativeMediaTrackUITests/testPlexPremiereRendersTheSelectedEmbeddedCaptionWithTheExactAudioAndResume`. The signed test recognizes the rendered French caption on the original video, confirms its selected Japanese audio and playback position, and checks that the fixture saw no sidecar or preference requests.

Run the signed `PlexBurnedSubtitleSwitchTests` cases `testPremierePlexHLSBurnsTheExactEmbeddedCaptionAndPreservesOrSetsTheRequestedAudio`, `testPremierePlexHLSVerifiesALostCaptionReceiptWithoutRepeatingTheUpdate`, and `testPremierePlexHLSRejectsUnexpectedAudioOrAnEncoderWithoutVerifiedBurnIn` for the Premiere HLS path. The hosted fixtures translate the embedded transcode selection in `packages/server_plex/test/plex_playback_api_test.dart` and exercise a caption-only or combined single-file update, exact saved preferences and encoder decisions, read-only recovery and cleanup after refusal.

Run `python3 native-apple/Integration/run-plex-preplay-caption-fixture.py --server-subrip` and use the same disposable profile seed. Set `TEST_RUNNER_MOONFIN_PLEX_PREPLAY_SUBRIP=1` for `NativeMediaTrackUITests/testPlexPremiereOffersTranscodingBeforeASelectedMKVCaptionSavesPreferences`. The native picker marks embedded MKV SubRip and PGS choices as requiring Plex Transcoding. Select PGS and close the prompt to verify that opening and closing it leaves server preferences untouched. The signed hosted `testPremierePlexPGSUsesExactSinglePartBurnInAndPreservesSavedAudio` checks the exact subtitle-only update and encoder against the saved audio. The corresponding hosted MKV cases exercise the requested transcode and an existing bitrate cap, exact saved audio, and refusal of stale or split parts.

Run `python3 native-apple/Integration/run-plex-preplay-caption-fixture.py --split-audio` and use the same disposable profile seed. Set `TEST_RUNNER_MOONFIN_PLEX_PREPLAY_SPLIT_AUDIO=1` for `NativeMediaTrackUITests/testPlexPremiereChoosesLocalAudioOnTheResumedSplitFile`. The signed test chooses Japanese using Premiere and verifies that only the resumed second file is requested at the original title position. `PlexMultipartTests` also checks uniquely available languages, refreshed file identities, per-file stream IDs and one logical title session.

Run the signed `PlexMultipartTests` capped HLS cases for a selected audio language on split Plex originals. They verify the active file’s exact subtitle-preserving preference update, readback after an uncertain response, a distinct encoder for each reached file, and unchanged settings on unreached files. The encoder tests reject changed saved preferences, a wrong active file, or a missing title or version ID.

Run the `PlexMultipartTests` cases named `testPremiereFindsUniqueEmbeddedTextAcrossSplitOriginalsWithoutRequiringAudio`, `testPremiereSplitCaptionResolvesEachLocalTrackAndKeepsOptionalExplicitAudio` and `testPremiereSplitCaptionClearsLocalSubtitlesAndRejectsUnverifiedFilesOrUncappedBurn` for split-file local captions. They cover unambiguous embedded text by language and forced status, file-specific track IDs, Automatic audio, explicit audio, Off, stale tracks and uncapped forced playback refusal before a preference write. Signed Premiere UI against a disposable stock Plex library also verified reordered English/French MP4 text streams after a 79-second bookmark in file two and during natural rollover after a 63-second bookmark. It rendered the French cue in each reached file while leaving both files’ saved tracks unchanged.

The split Direct Play sidecar cases match only an unambiguous provider-relative SRT by known language and forced status across the exact files in a native-playable Plex edition. They verify the active file’s own stream ID, authenticated reads, part-relative cue offsets, and recovery for stale routes and uncapped forced transcoding. The disposable stock fixture has normal and forced French sidecars in both originals, with different cues and route IDs for each file. Selected reads are bounded and refuse redirects.

The capped split SRT cases exercise the same chosen sidecar under a configured Plex bitrate limit. They verify the exact active HLS file, saved audio or an explicit audio-only update, and suppression of server subtitle delivery while retaining stored subtitle choices. Stock Plex can still report the saved subtitle as selected in the decision with an explicit `ignore` action. Signed stock playback reads each file’s authenticated SRT separately and verifies a caption-free encoded frame and the rendered local cue on the original clock. When an embedded choice shares the sidecar’s display title, Premiere labels the external choice with its SRT format. The signed full-player check verifies that AVKit’s automatic startup selection leaves the requested sidecar visible and that the Moonfin subtitle menu can still turn it off.

Split MKV versions can also offer the same external SRT language and forced setting on both files. Premiere identifies the external SRT separately from embedded text and requires a configured Plex streaming limit. The signed stock fixture checks the actual local captions after a nonzero resume and rollover, preserved saved tracks, the original title clock, and encoder release.

The `PlexMultipartTests` capped split-file text cases exercise Premiere’s existing MOV_TEXT/tx3g choices when a configured bitrate already uses HLS. They verify a subtitle-only update to the reached file, the combined update when audio and text are explicitly chosen, confirmed readback after a lost response, exact retained audio and burned video decisions, and cleanup of a mismatched encoder. The disposable stock fixture reorders audio and subtitles in the second MP4 and checks the actual encoded French cue against its expected waveform during resume and rollover. An independent stock Plex 1.43.6 probe produced a blank frame seven seconds into one long synthetic MOV_TEXT cue despite a matching burn decision. The signed encoded-frame check uses independently verified shorter cues.

The split-MKV SubRip cases verify Premiere’s shared `Plex Transcoding` choice for unambiguous embedded tracks by language and forced status. The MKV menu offers Automatic and the matching SubRip choices, with Off available when a bitrate limit is configured. An uncapped Play gives the streaming-quality recovery before it contacts the playback server. With a cap set, signed iPhone playback against disposable stock Plex verifies exact selected file and rendition, a subtitle-only update with unchanged audio, the actual rendered cue at resume and after natural rollover, and a single original-title Stop.

The split-MKV PGS cases offer Premiere’s existing Plex Transcoding choice when the same bitmap language and forced status are unique in each file. They check the exact reached rendition and file, subtitle-only write and saved audio, and the actual decoded bitmap at its authored position. Stock Plex 1.43.6 drew the selected French cue in both originals, including after a nonzero title resume. The verified HLS path needs a configured Plex bitrate limit.

The capped split-file Off cases verify one authenticated `subtitleStreamID=0&allParts=0` update per reached file, confirmed readback, retained audio and inactive-file preferences, and an encoder decision without burned or separately delivered subtitles. A file already confirmed Off needs no repeat write. Stock MP4 and MKV encode generated solid frames with no subtitle pixels at resume and rollover. With a bitrate limit configured, Premiere offers Off on the split MKV menu.

## Plex server-rendered subtitle switching

Use a disposable Plex Movies library named `Moonfin Plex Subtitles` with a title named `Moonfin Subtitle Fixture`. Give its video embedded English and French subtitles. Run `LivePlexSubtitleTests/testPlexSwitchesEmbeddedSubtitlesAndKeepsPausedEditedPlaybackPosition` with `TEST_RUNNER_MOONFIN_LIVE_PLEX_SUBTITLES_URL` set to the loopback address and `TEST_RUNNER_MOONFIN_RUN_LIVE_PLEX_BURNED_SWITCH=1`.

The test changes the rendered track during HLS playback and turns it off. It checks the paused source position, the injected edit timeline, and one logical Plex playback session across all encoder releases. The subtitle selector uses the active media part and shows embedded tracks that the app can request from Plex.

## Picture in Picture

Run `MoonfinNativeUITests/PictureInPictureUITests` with `TEST_RUNNER_MOONFIN_RUN_PICTURE_IN_PICTURE_UI=1` on an iPhone or iPad where AVKit reports Picture in Picture support. The test opens the system floating player from a local video and restores the inline view. Simulator runtimes that do not advertise the capability skip this scenario.

## Aether compatibility playback

Prepare the optional iPhone and iPad project with `python3 native-apple/Integration/prepare-aether-build.py`. Run `python3 native-apple/Integration/run-aether-compatibility-fixture.py` and set `TEST_RUNNER_MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL` to the printed loopback address for `AetherCompatibilityTests` and `AetherCompatibilityUITests` in the generated project. The fixture uses FFmpeg to create a Matroska clip from the demo video and verifies selection of the original provider playback session, pause and seek, and native playback for a version with cuts and mutes.

## Live TV time shifting

Live TV Timeline appears when AVPlayer reports a contiguous seekable range of at least one minute. Rewind, forward, and Go Live use that range on the player's media clock. Go Live seeks within the latest playable segment and resumes a paused player.

The server and tuner determine how much history is available. Streams without a DVR range, including those that retain only a short playback buffer, use the standard live player controls. Time shifting consumes the existing stream and requires a compatible HLS delivery with retained segments.

Run `python3 native-apple/Integration/run-live-hls-fixture.py` to serve generated 80-second and 10-second rolling HLS windows on loopback. Set `TEST_RUNNER_MOONFIN_LIVE_HLS_FIXTURE_URL` to the printed address when running `MoonfinNativeTests/LiveHLSRewindTests`. The tests exercise actual AVPlayer seeking and resumption without requiring a physical tuner.

Run `MoonfinNativeTests/LiveHLSRecoveryTests` with the same fixture to exercise 503 segment failures, retained DVR delay after retuning, and tuner release when the retry budget runs out or the viewer closes playback. The player waits for a live stream to advance, tries to resume inside the existing window, then retunes with fresh provider sessions as needed.

## Episodes during playback

Run `python3 native-apple/Integration/run-episode-browser-fixture.py` and set `TEST_RUNNER_MOONFIN_EPISODE_BROWSER_FIXTURE_URL` to its printed loopback address. Start a second instance with `--deny-seasons` and set `TEST_RUNNER_MOONFIN_EPISODE_BROWSER_DENIED_INDEX_FIXTURE_URL` to the second address. Run `PlaybackEpisodeBrowserUITests` on an iPhone simulator to exercise authorization, season switching, real playback, exact resume, provider denial and Stop ordering.

Start the fixture with `--track-carry` and a separate instance with `--track-defaults`. Set `TEST_RUNNER_MOONFIN_EPISODE_TRACK_CARRY_FIXTURE_URL` and `TEST_RUNNER_MOONFIN_EPISODE_TRACK_DEFAULT_FIXTURE_URL` to their printed addresses. The signed episode tests check genuine alternate audio, a different incoming default, authorized full and forced subtitle identities, explicit Off, and Stop-before-Start at the new episode’s saved position.

Run `python3 native-apple/Integration/run-plex-episode-browser-fixture.py` and set `MOONFIN_PLEX_EPISODE_BROWSER_FIXTURE_URL` in the signed `MoonfinNativeTests` test environment for `PlexEpisodeBrowserTests`. The strict fixture checks the authorized Plex profile, a denied episode, Stop before a fresh media plan, and the incoming part’s saved position and default tracks.

Run `python3 native-apple/Integration/run-live-plex-episode-browser.py` with the locally available stock Plex Docker image and set `MOONFIN_STOCK_PLEX_EPISODE_BROWSER_URL` for the same suite. The runner creates a temporary two-season library, seeds a 65-second bookmark, and serves the disposable server through a loopback proxy that checks the synthetic profile credential. Pass `--image` to select a different locally available stock image.

For Plex Direct Play audio carryover, append `--carry-audio` and use the printed loopback address as `MOONFIN_STOCK_PLEX_EPISODE_AUDIO_URL`. Run `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesCarryTheSelectedAudioIntoTheNewPart` with a fresh fixture. For the signed UI check, start a separate fresh fixture, run `PlexEpisodeBrowserTests/testSeedStockPlexEpisodeAudioProfile`, then run `PlaybackEpisodeBrowserUITests/testStockPlexEpisodePickerCarriesTheExplicitAudioToTheReorderedDirectFile` on the same simulator. The cases open two real Plex files with different track orders, verify the replacement at the 65-second bookmark, and check the old session's Stop and zero saved-track updates. The hosted test compares the AVPlayer output tone with the separately decoded PCM from the exact selected stock file. Use `--ambiguous-audio` and `MOONFIN_STOCK_PLEX_EPISODE_AMBIGUOUS_AUDIO_URL` with `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesKeepTheIncomingDefaultForAmbiguousAudio` to verify the incoming default when two options match.

For Plex Direct Play primary Subtitles Off, use `--subtitle-off` and set `MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_OFF_URL` in the signed test environment. Use a fresh fixture for each run. `PlexEpisodeBrowserTests/testStockPlexDirectEpisodeRendersItsSavedDefaultAtTheOriginalBookmark` confirms that a fresh episode renders the stock default SRT at 65 seconds. `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesCarryExplicitPrimaryOffWithTheChosenAudio` verifies the explicitly changed setting, the real alternate audio, the saved position and zero client track preference writes. For the UI run, seed with `PlexEpisodeBrowserTests/testSeedStockPlexEpisodeAudioProfile`, then run `PlaybackEpisodeBrowserUITests/testStockPlexEpisodePickerKeepsExplicitPrimarySubtitlesOff` on the same simulator. The fixture verifies that the app requests the original file’s selected caption and skips the destination’s caption after explicit Off.

For Plex Direct Play explicit SRT carryover, use the stock runner with `--carry-subtitles chosen` and set `MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_CARRY_URL`. Use a fresh fixture for each test. Run `PlexEpisodeBrowserTests/testStockPlexDirectEpisodeRendersItsEnglishDefaultWithFullAndForcedJapaneseOptions` to confirm the destination’s saved English caption. Run `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesCarryTheChosenSRTAndSkipTheForcedOption` to check the visible Japanese full cue, exact new file’s caption route, original bookmark and audio. For the signed picker, seed with `PlexEpisodeBrowserTests/testSeedStockPlexEpisodeAudioProfile` and run `PlaybackEpisodeBrowserUITests/testStockPlexEpisodePickerRendersTheChosenSRTOnTheReplacementFile` on the same simulator.

Use a separate stock runner with `--carry-subtitles ambiguous` and `MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_AMBIGUOUS_URL` for `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesKeepDefaultForAmbiguousSRT`. Use `--carry-subtitles unavailable` and `MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_UNAVAILABLE_URL` for `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesRestoreDefaultWhenChosenSRTFailsToLoad`. The fixtures check that ambiguous choices keep the saved English captions and that a failed authenticated exact caption request restores the same default. Each signed case verifies zero client track preference writes.

For Plex Direct Play embedded MOV_TEXT captions, use `--carry-embedded chosen` with `MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL`. The stock fixture creates two exact MP4 renditions, saves the authored English native default on each part, and reorders the full French caption. Start a fresh fixture for each signed test. `PlexEpisodeBrowserTests/testStockPlexDirectEpisodeRendersItsDefaultEmbeddedCaptionAtTheOriginalBookmark` checks the exact replacement file’s stock-saved full English track at the original 65-second bookmark. AVFoundation also offers a forced-only English option for the same MOV_TEXT track. `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesCarryTheChosenNativeEmbeddedCaption` checks the successor’s authored French native text, decoded alternate audio, exact file, original bookmark and zero saved preference updates. For the signed picker, seed with `PlexEpisodeBrowserTests/testSeedStockPlexEpisodeAudioProfile` and run `PlaybackEpisodeBrowserUITests/testStockPlexEpisodePickerRendersTheChosenNativeEmbeddedCaptionOnTheReplacementFile` on the same simulator. The UI check reads the actual AVKit caption pixels with Vision.

Use a separate fixture with `--carry-embedded ambiguous` and `MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_AMBIGUOUS_URL` for `PlexEpisodeBrowserTests/testStockPlexDirectEpisodesKeepDefaultForAmbiguousNativeEmbeddedCaptions`. Stock Plex offers two indistinguishable full French choices on the replacement, and the signed player follows its automatic English forced-only option.

For the manual Plex Episodes audio choice under a 4 Mbps cap, use a fresh `run-live-plex-episode-browser.py --next-up held --next-up-capped held --next-up-subtitle-default --capped-next-up-audio-carry chosen --manual-capped-episode-audio --capped-artifacts <empty-directory>` fixture for each run. Export the printed URL as `MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EPISODE_AUDIO_URL` in the signed test targets. Run `PlexEpisodeBrowserTests/testSeedStockPlexEpisodeAudioProfile` before `PlaybackEpisodeBrowserUITests/testStockPlexCappedEpisodePickerCarriesExplicitAudioAfterConfirmedOldStop`. The signed picker checks that tapping the current episode or dismissing the picker leaves the old playback session in place, that the old logical Stop and exact encoder absence precede the one audio-only file update, and that the selected episode starts at its 65-second bookmark. The stock samples decode the selected Japanese audio and the signed picture renders the incoming episode’s saved English SRT.

Use `--capped-next-up-audio-carry ambiguous` for `testStockPlexCappedEpisodePickerKeepsSavedAudioForAmbiguousChoices` and the original fixture for `testStockPlexCappedEpisodePickerKeepsSavedAudioWhenNoChoiceWasMade`. Use `--capped-next-up-audio-carry preference-rejected` for `testStockPlexCappedEpisodePickerReportsRefusedAudioWithoutOpeningAnEncoder`. Use `--next-up-capped rejected` for `testStockPlexCappedEpisodePickerDoesNotOpenAfterRefusedOldEncoderRelease` and `--next-up rejected` for `testStockPlexCappedEpisodePickerDoesNotOpenAfterRefusedOldTimelineStop`. The refusal tests distinguish a fresh saved-track readback after an audio write request from the earlier Stop and release failures that prevent any successor decision or write.

Use the same fresh capped manual fixture for explicit primary Subtitle Off. Seed the profile then run `PlaybackEpisodeBrowserUITests/testStockPlexCappedEpisodePickerKeepsPrimarySubtitlesOffAndPreservesTheSavedTrackForReopen`. It checks the original saved cue, explicit Off, current-row and cancel behavior, the scoped Stop and encoder absence, and the selected title’s 65-second bookmark. The successor presents neither the compatible SRT nor a native closed caption. Its ordinary Details open renders the saved English cue again. The stock PCM retains the exact title’s saved audio, and no subtitle preference changes occur.

Use a separate fixture for `testStockPlexCappedEpisodePickerCarriesPrimarySubtitlesOffWithExplicitAudio` to check simultaneous audio carry. That choice uses the existing guarded audio-only update. On another fresh fixture, run `PlexEpisodeBrowserTests/testStockPlexCappedManualOffDisablesTheNativeLegibleChoiceAtTheSavedBookmark` to confirm the real AVFoundation legible group has no selected option after playback at the 65-second bookmark and automatic selection is restored at teardown.

For a named full Plex SRT carried through the manual capped picker, add `--next-up-subtitles chosen` to the fresh capped manual fixture. Seed the profile and run `PlaybackEpisodeBrowserUITests/testStockPlexCappedEpisodePickerRendersTheNamedSRTAndPreservesItsSavedCaption`. The picked title resumes at 65 seconds after the original logical Stop and exact encoder absence. It requests and renders the uniquely matched full Japanese sidecar, leaves the forced decoy unfetched and renders saved English on an independent ordinary open. Its existing explicit audio choice uses only the verified audio preference update.

Use `--next-up-subtitles ambiguous` for `testStockPlexCappedEpisodePickerKeepsTheSavedSRTWhenNamedFullCaptionsAreAmbiguous` and `--next-up-subtitles unavailable` for `testStockPlexCappedEpisodePickerRestoresTheSavedSRTWhenTheChosenSidecarIsUnavailable`, each on a fresh fixture with saved English audio and captions. The ambiguous version requests only saved English. The unavailable choice attempts the single authorized full sidecar and falls back to saved English. On a separate `chosen` fixture, `PlexEpisodeBrowserTests/testStockPlexCappedManualNamedSRTDisablesNativeLegibleSelectionAtTheSavedBookmark` confirms the true AVFoundation legible option remains empty while Moonfin displays the named SRT at the 65-second bookmark.

For a full embedded MOV_TEXT burn carried through the manual capped picker, run a fresh `run-live-plex-episode-browser.py --next-up held --next-up-capped held --capped-next-up-embedded-carry chosen --manual-capped-episode-embedded --capped-artifacts <empty-directory>`. Export the printed URL as `MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL` and seed the signed profile. `testStockPlexCappedEpisodePickerBurnsTheExactFullEmbeddedChoiceAndPreservesItForReopen` checks the selected original burn, one accepted logical Stop and scoped encoder absence, one verified subtitle-only update on the exact selected file, and real burned pixels from the authorized 65-second bookmark. Its fresh ordinary Details open renders the persisted French cue and retains the saved audio.

Use `--capped-next-up-embedded-carry ambiguous`, `forced` or `preference-rejected` on fresh fixtures for `testStockPlexCappedEpisodePickerKeepsSavedSRTForAmbiguousFullEmbeddedChoices`, `testStockPlexCappedEpisodePickerKeepsSavedSRTForForcedOnlyEmbeddedChoices` or `testStockPlexCappedEpisodePickerKeepsTheSavedSRTForReopenAfterARefusedEmbeddedChoice`. The first two keep the successor’s separately saved SRT. The refusal verifies the saved caption and audio readback before any new encoder decision and shows the saved caption on an ordinary open. Use the chosen fixture again for `testStockPlexCappedEpisodePickerKeepsTheSavedCaptionWhenNoChoiceWasMade`.

For the crowded application-owned toolbar, set `MOONFIN_STOCK_PLEX_EPISODE_TOOLBAR_TIMELINE=YES` in both signed test targets before seeding the fresh `--carry-embedded chosen` stock fixture. The profile enables the optional Video Timeline and the fixture supplies audio, captions, playback information, and a queue. Run `PlaybackEpisodeBrowserUITests/testStockPlexPortraitEpisodeToolbarKeepsAirPlayAndSpeedSeparate` on the iPhone 17e and iPhone Air. `testStockPlexEpisodeAirPlayTapDoesNotOpenSpeed` taps the native AirPlay button at the formerly overlapping point. `testStockPlexEpisodeSpeedAndOneTapPlayerChrome` checks the actual Speed selection, idle hiding, one-tap reveal, and one-tap Close in a fresh signed fixture. `testStockPlexLandscapeEpisodeToolbarKeepsAirPlayAndSpeedSeparate` measures the same controls after rotating the iPhone. Each geometry test retains a screenshot and records the native hit frames.

To reproduce the optional timeline with both crowded toolbar rows, run `PlaybackEpisodeBrowserUITests/testStockPlexPortraitTimelineLeavesTheEpisodeAudioMenuVisibleAndUsable` on iPhone Air and iPhone 17e with the same profile seed. The signed test measures the timeline material and Audio Track target, verifies the actual icon pixels, opens and selects Japanese, and checks that the timeline and both sets of controls hide and return together. The existing `PlaybackChromeUITests/testSupplementalVideoTimelineSeeksAndSharesNativeChromeAcrossOrientations` verifies slider seeking and native transport in portrait and landscape.

Omit the timeline flag for `PlaybackEpisodeBrowserUITests/testStockPlexPlaybackOffersOneAirPlayAndCloseWithNativeTransport` and `testStockPlexSystemCloseReturnsToOriginalDetails`. They check the single system-owned actions, native AirPlay's touch target, and the actual Details return after one reveal. In the capped stock indexed fixture, set `MOONFIN_STOCK_PLEX_TIMELINE_HIDE_OVERLAY=YES` for the hosted seed and run `testStockPlexCappedHLSKeepsOneSystemRouteAndClose` with the same stock endpoint and inspector. `testJellyfinSystemCloseReportsOneStopForTheCurrentEpisode` uses the authenticated `--track-carry` Jellyfin fixture and checks the one Stop after the native Close tap.

Run the signed stock Jellyfin episode test with the local EDL installation and generated TV library.

```sh
python3 native-apple/Integration/run-live-jellyfin.py <iphone-udid> --episode-browser --plugin-source <jellyfin-edl>
```


## Plex Home activity playback

Run `python3 native-apple/Integration/run-plex-home-activity-fixture.py` and pass its URL as `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_URL`. Set `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_SEED=1` and run `PlexTests/testSeedTheSyntheticPlexHomeActivityProfile` on a signed simulator, then run `NativeMediaBarUITests/testPlexHomeActivityOpensDetailsOrPlaysExactAuthorizedParts` on that simulator. The test exercises the Details default, Play immediately, the Open Details action, and playback through the signed-in Plex profile. The fixture checks exact media parts, the saved movie position, the first episode position, the authorized episode queue, and denial before opening media.

## Federated Home activity playback

Run `python3 native-apple/Integration/run-federated-activity-playback-fixture.py` and pass its URL as `TEST_RUNNER_MOONFIN_FEDERATED_FIXTURE_URL`. Set `TEST_RUNNER_MOONFIN_FEDERATED_ACTIVITY_PLAYBACK=1` and run `FederatedSearchUITests/testFederatedHomeActivityPlaysOnlyTheConfirmedServerTitle` on a clean signed iPhone simulator. Two authenticated profiles each list the same movie ID with different resume points. The fixture checks the exact selected server and timeline, cancellation before PIN authorization, and server denial before opening the Next Up episode.

Start the fixture with `--paging` and add `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_PAGING=1` to the seed and `NativeMediaBarUITests/testCombinedPlexHomePagesBothShelvesForItsAuthorizedProfile` runs. The signed test starts with separate rows, enables the combined shelf, and opens a newly loaded episode through the same Plex profile. Hidden titles and a duplicate across the two activity rows exercise pagination against the raw row counts.

## Explicit Next Up

Use `python3 native-apple/Integration/run-next-up-fixture.py --hold-stop` and a second instance without the flag. Pass the printed loopback addresses to the signed iPhone UI tests as `TEST_RUNNER_MOONFIN_NEXT_UP_HELD_FIXTURE_URL` and `TEST_RUNNER_MOONFIN_NEXT_UP_DISMISS_FIXTURE_URL`. The fixtures use actual video, a source-matched Jellyfin EDL cut, and separate playback sessions. The tests exercise the off timeout, explicit selection after the edited end, the old Stop receipt, and dismissal with autoplay off.

For configurable countdown tests, start three independent fixtures. Pass the address with `--hold-stop` as `TEST_RUNNER_MOONFIN_NEXT_UP_TIMER_HELD_FIXTURE_URL`. Pass two normal addresses as `TEST_RUNNER_MOONFIN_NEXT_UP_TIMER_OFF_FIXTURE_URL` and `TEST_RUNNER_MOONFIN_NEXT_UP_TIMER_DISMISS_FIXTURE_URL` for autoplay-off expiry and manual dismissal.

The display cases use `--preview-windows` to generate source-clock chapter jumps around the one-second and half-second windows. Pass the edited held fixture as `TEST_RUNNER_MOONFIN_NEXT_UP_EXTENDED_FIXTURE_URL`. For Minimal and Disabled, add `--unedited` and pass the independent addresses as `TEST_RUNNER_MOONFIN_NEXT_UP_MINIMAL_FIXTURE_URL`, `TEST_RUNNER_MOONFIN_NEXT_UP_DISABLED_FIXTURE_URL` (with `--hold-stop`), and `TEST_RUNNER_MOONFIN_NEXT_UP_DISABLED_OFF_FIXTURE_URL`.

For timers that begin during the edited preview, start four independent fixtures with `--preview-windows`. Add `--hold-stop` for `TEST_RUNNER_MOONFIN_NEXT_UP_PREVIEW_TIMER_FIXTURE_URL` and `TEST_RUNNER_MOONFIN_NEXT_UP_PREVIEW_EOF_TIMER_FIXTURE_URL`. Pass the regular address as `TEST_RUNNER_MOONFIN_NEXT_UP_PREVIEW_CLOSE_FIXTURE_URL` to verify that autoplay-off completes and closes paused playback. Add `--reject-stop` for `TEST_RUNNER_MOONFIN_NEXT_UP_PREVIEW_REJECTED_STOP_FIXTURE_URL` to verify that a failed Stop prevents a new session.

For Plex Next Up, use a fresh `run-live-plex-episode-browser.py --next-up normal` fixture for each deadline or dismissal test. Set `MOONFIN_STOCK_PLEX_NEXT_UP_URL` in both signed test targets and run `PlexEpisodeBrowserTests/testSeedStockPlexEpisodeAudioProfile` before `PlaybackEpisodeBrowserUITests/testStockPlexCountdownStartsBeforeEOFAndKeepsOneDeadline` or `testStockPlexDismissingNextUpKeepsTheCurrentEpisodeAndCancelsItsClock`. The real opening episode resumes at its stock 70-second bookmark, plays into the preview at half speed and reaches its original 86-second end. The fixture records the first visible countdown, original Stop and successor file on one monotonic clock.

Use independent `--next-up held` fixtures and `MOONFIN_STOCK_PLEX_NEXT_UP_HELD_URL` for `testStockPlexExpiredPreviewWaitsForTheConfirmedOldStop` and `testStockPlexPlayNextConfirmsStopWithoutWaitingForTheCountdown`. `--next-up rejected` with `MOONFIN_STOCK_PLEX_NEXT_UP_REJECTED_URL` exercises `testStockPlexRejectedPreviewStopLeavesTheSuccessorUnopened`. The authenticated loopback fixture controls only its own old Stop receipt and traces server-accepted order. `PlexMultipartTests/testPlexReportsRejectedStopAfterReleasingTheActiveHLSEncoder` checks that rejected Plex reporting still releases the exact encoder. `testPlexNextUpChecksTheSameListedDirectFileBeforeResolvingMedia` checks the read-only successor file identity before opening playback.

Run `run-live-plex-episode-browser.py --next-up held --next-up-audio chosen` on a fresh fixture for `testStockPlexNextUpCarriesChosenAudioIntoTheReorderedDirectEpisode`, `testStockPlexNextUpDecodedAudioUsesTheFreshReorderedTrack`, or `testStockPlexNextUpDecodedAudioKeepsTheDefaultWhenAudioWasNotSelected`. Export `MOONFIN_STOCK_PLEX_NEXT_UP_AUDIO_URL` to the applicable signed test targets. Run `testSeedStockPlexEpisodeAudioProfile` first for the UI case. Use an independent fixture with `--next-up-audio ambiguous` and `MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_AUDIO_URL` for the corresponding ambiguous tests. The 96-second opener starts from its stock 70-second bookmark. The successor swaps audio positions and the fixture records the exact old Stop acceptance, next file, and zero-clock start. The hosted checks measure AVPlayer audio and verify zero Plex preference updates.

For primary Subtitle Off, start a fresh `run-live-plex-episode-browser.py --next-up held --next-up-audio chosen --next-up-subtitle-default` fixture for each target. Export `MOONFIN_STOCK_PLEX_NEXT_UP_SUBTITLE_OFF_URL` and run the stock profile seed before either UI case. `testStockPlexNextUpKeepsExplicitPrimarySubtitlesOffAndCarriesAudio` requires the displayed original English cue to disappear and verifies the exact successor starts from zero with Japanese audio and zero requests for the successor’s SRT. `testStockPlexNextUpRendersTheSuccessorsSavedDefaultWhenSubtitlesAreUntouched` requires the same fixture to deliver and render that successor caption. `testStockPlexNextUpKeepsPrimarySubtitlesOffAndDecodesTheChosenAudio` verifies actual AVPlayer audio and the exact subtitle request list. `testStockPlexNextUpKeepsPrimarySubtitlesOffWithoutChangingSavedAudio` verifies the same Off behavior with the fresh episode’s saved audio.

For named Plex SRT, add `--next-up-subtitles chosen` to a fresh `--next-up held --next-up-audio chosen` fixture and export `MOONFIN_STOCK_PLEX_NEXT_UP_SRT_URL`. Run the stock profile seed before the signed `testStockPlexNextUpRendersTheChosenSRTAndSkipsTheForcedOption`, or run `testStockPlexNextUpDeliversTheChosenSRTAndDecodesTheChosenAudio` separately with a fresh fixture. Use `--next-up-subtitles ambiguous` and `MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_SRT_URL` to check indistinguishable full choices. Use `--next-up-subtitles unavailable` and `MOONFIN_STOCK_PLEX_NEXT_UP_UNAVAILABLE_SRT_URL` to verify the fresh saved English caption renders after an approved chosen sidecar fails. The cases retain the exact old Stop, zero-clock replacement, genuine cue and caption request assertions, and verify zero saved Plex track preference writes.

For embedded Plex MOV_TEXT, use a fresh `run-live-plex-episode-browser.py --next-up held --next-up-audio chosen --next-up-embedded chosen` fixture and `MOONFIN_STOCK_PLEX_NEXT_UP_EMBEDDED_URL`. The authored 180-second original resumes at 62 seconds. Run the stock profile seed before `testStockPlexNextUpRendersTheChosenNativeEmbeddedCaption`; the separate `testStockPlexNextUpRendersTheFreshNamedEmbeddedCaption` samples actual caption and PCM output from the authorized fresh file. Use `--next-up-embedded ambiguous` with `MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_EMBEDDED_URL`, or `--next-up-embedded forced` with `MOONFIN_STOCK_PLEX_NEXT_UP_FORCED_EMBEDDED_URL`, to verify the actual authored saved full cue. Each case verifies the original confirmed Stop, the zero-clock fresh file and zero Plex preference writes.

Run `python3 native-apple/Integration/run-plex-encoder-release-fixture.py` and pass its printed `MOONFIN_PLEX_ENCODER_RELEASE_FIXTURE_URL` to `PlexEpisodeBrowserTests/testCappedPlexEncoderReleaseRechecksOnlyARealActivePlaylistAfterOneStop`. The signed hosted test covers an immediate absence or one bounded read of the same authorized playlist after a real HLS response, with one timeline Stop and one encoder Stop. An ongoing playlist, unauthorized response, or other failure keeps the successor unopened.

For capped Plex Next Up, start a fresh `run-live-plex-episode-browser.py --next-up held --next-up-capped held --next-up-subtitle-default` fixture and set `MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_URL`. Seed the stock profile, then run `PlaybackEpisodeBrowserUITests/testStockPlexCappedNextUpWaitsForTimelineStopAndExactEncoderRelease`. The iPhone test uses the 4 Mbps cap and a 70-second bookmark. It holds the timeline and encoder acknowledgments separately, checks the old encoder's exact authorized child playlist, verifies the fresh stock decision and source-zero playback, and samples the successor's real video frame. Add `--capped-artifacts <empty-directory>` to retain the actual first media segment and source subtitle text. The successor's saved non-first Japanese audio decodes to its authored tone. The app does not write Plex track preferences.

For release rejection, use `--next-up normal --next-up-capped rejected --next-up-subtitle-default` and `MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_RELEASE_REJECTED_URL`, then run `testStockPlexCappedNextUpLeavesTheSuccessorUnopenedWhenTheEncoderReleaseIsRejected` on a fresh seeded profile. The old timeline stops once, and the next episode never opens.

Run `testStockPlexOrdinaryCappedEpisodeRendersTheExactSavedCaption` with the same profile and fixture to check the saved SRT during ordinary capped playback. This case verifies the visible authored cue and switches it off from Moonfin’s subtitle menu. The capped Next Up case also verifies the rendered saved caption on the authorized next file. Both use the exact stock sidecar and keep the saved audio and source clock.

For in-player audio switching, use a fresh stock fixture with `--next-up normal --next-up-capped held --next-up-subtitle-default --capped-audio-switch applied --capped-artifacts <empty-directory>`. Pass the printed fixture URL as `MOONFIN_STOCK_PLEX_CAPPED_AUDIO_SWITCH_URL` in both signed targets, run the stock profile seed, then run `testStockPlexOrdinaryCappedAudioCanSwitchTheExactFileAndKeepItsCaption`. It opens the second episode at a 4 Mbps cap, verifies the saved Japanese audio and SRT, pauses at a nonzero position, and selects English from the Audio menu. The stock receipt records only one authenticated audio-only write on that exact part, a different verified encoder, the old encoder release, and one original timeline Stop when the user closes playback. The test retains the saved caption, pause state and source time. The exported transport samples contain the actual Japanese and English audio at the authored 990 and 490 Hz tones. Use `--capped-audio-switch rejected` and `MOONFIN_STOCK_PLEX_CAPPED_AUDIO_SWITCH_REJECTED_URL` for `testStockPlexOrdinaryCappedAudioRefusalKeepsTheActiveStream` on a separate fixture. The refusal leaves the original encoder active with its audio, caption and advancing timeline. Hosted transport tests cover a lost write receipt, an already saved track, a changed caption and an unverified encoder.

For a carried audio choice under a Plex bitrate cap, run a fresh `run-live-plex-episode-browser.py --next-up held --next-up-capped held --next-up-subtitle-default --capped-next-up-audio-carry chosen --capped-artifacts <empty-directory>` fixture and pass its URL as `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_URL` in both signed test targets. Seed the profile and run `testStockPlexCappedNextUpCarriesExplicitAudioAfterTheExactEncoderEnds`. The opening episode changes from English to Japanese. After the one confirmed old Stop and exact encoder absence, Next Up saves the one freshly matched successor audio stream on the selected part with `allParts=0`. It verifies the readback and the capped encoder before opening the new file at zero. The stock HLS samples capture the actual Japanese audio on both episodes. The successor renders its own saved SRT.

Use a separate fixture with `--capped-next-up-audio-carry ambiguous` and `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AMBIGUOUS_AUDIO_URL` for `testStockPlexCappedNextUpAmbiguousAudioKeepsTheSavedAudioAndCaption`. The two indistinguishable Japanese tracks leave the fresh saved English audio and SRT in use. For `testStockPlexCappedNextUpFailedEncoderReleaseNeverWritesSuccessorAudio`, retain the `chosen` fixture mode, set `--next-up-capped rejected` and export `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_RELEASE_REJECTED_URL`. Use `--capped-next-up-audio-carry preference-rejected` with `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_PREFERENCE_REJECTED_URL` for `testStockPlexCappedNextUpRefusedPreferenceShowsAnErrorWithoutStartingTheSuccessor`. The refusal case verifies the original saved setting through a fresh receipt and shows the playback error after the single refused preference request.

Use another fresh `--capped-next-up-audio-carry chosen` fixture with `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_URL` for `testStockPlexCappedNextUpCarriesLocalSubtitleOffAndLeavesTheSavedCaptionForReopen`. The old player renders its authored SRT before selecting Off, then retains Off through its explicit audio change. The successor must wait for the same accepted Stop and exact old encoder absence, start at zero with the matched audio, and leave the compatible saved sidecar unfetched. The native menu and rendered pixels verify Off. The test then opens that file again through ordinary Details playback and verifies the authorized saved cue renders. The only saved preference writes are for the explicitly selected and carried audio. `testStockPlexCappedNextUpOffDisablesTheNativeLegibleChoice` uses the ordinary `MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_URL` fixture for the exact AVPlayer caption group, selected option and automatic selection policy check.

For named capped SRT, use a fresh `run-live-plex-episode-browser.py --next-up held --next-up-capped held --next-up-subtitle-default --next-up-subtitles chosen --capped-next-up-audio-carry chosen` fixture and seed the stock profile with `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_NAMED_SRT_URL`. `testStockPlexCappedNextUpRendersTheNamedSRTAndPreservesTheSavedCaptionForReopen` renders the original explicit full Japanese cue and the fresh full Japanese cue from the verified successor. The forced track remains unfetched. Ordinary Details playback renders the saved English cue again. Use `--next-up-subtitles ambiguous` and `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AMBIGUOUS_SRT_URL` for `testStockPlexCappedNextUpUsesTheSavedSRTWhenNamedFullCaptionsAreAmbiguous`. Both cases retain the confirmed Stop and encoder absence, exact capped audio, and source-zero transition. Only the independently selected audio can update Plex’s saved preference. With another fresh chosen fixture, `testStockPlexCappedAudioReplacementRetainsAnAlreadySelectedNamedSRT` selects the named SRT before changing audio and verifies the same caption on the replacement encoder at the original clock.

For capped Next Up with a full embedded MOV_TEXT caption, use a fresh `run-live-plex-episode-browser.py --next-up held --next-up-capped held --capped-next-up-embedded-carry chosen` fixture. Seed the profile with `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_URL`. The signed tests prove the original burn at its bookmark, the exact old Stop and encoder absence, the fresh selected-only part update and readback, and the actual successor cue with retained audio. Ordinary Details playback renders the newly saved embedded choice. Run a separate chosen fixture when checking the untouched saved SRT. Use the `ambiguous`, `forced`, or `preference-rejected` mode with `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_AMBIGUOUS_URL`, `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_FORCED_URL`, or `MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_REFUSED_URL`, respectively. These cases keep the saved SRT. A refusal leaves the automatic transition closed and checks the saved caption through a fresh read. Ordinary Details playback can open the file again.

## Upcoming Episode during playback

Run `python3 native-apple/Integration/run-player-upcoming-air-date-fixture.py` and pass its URL as `TEST_RUNNER_MOONFIN_PLAYER_UPCOMING_FIXTURE_URL` to the Upcoming Episode cases in `PlaybackEpisodeBrowserUITests`. The runner has exhausted, held response, held selection, eligible and denied modes, plus a separate Emby option. The tests use real AVPlayer media and the authorized parent and Sonarr routes.

Run the same fixture with `--mode reminders` for `MOONFIN_PLAYER_UPCOMING_REMINDERS_URL` and with `--mode reminders-tmdb --emby` for `MOONFIN_PLAYER_UPCOMING_REMINDERS_EMBY_URL`. Use `--mode reminders-disabled` for `MOONFIN_PLAYER_UPCOMING_REMINDERS_DISABLED_URL` and `--mode reminders-held` for `MOONFIN_PLAYER_UPCOMING_REMINDERS_HELD_URL`. Prefix each variable with `TEST_RUNNER_` when launching Xcode tests. The authenticated fixture checks the parent series TVDB key, the exact create and delete requests, capability gates, and a pending reminder read after playback closes.

## Plex and Emby playback markers

Run `python3 native-apple/Integration/run-provider-marker-fixture.py --provider plex` and an independent instance with `--provider emby`. Additional Emby instances with `--deny-markers` and `--flat-markers` exercise denied and item-level chapters. Set their printed `MOONFIN_PROVIDER_MARKER_*_URL` variables in the `MoonfinNativeTests` environment for `ProviderPlaybackMarkerTests`.

Shared Intro and Credits preferences are available under Settings, Playback, and Skip Segments. The native player and Silo read the original Silo preference key. `SharedPlaybackMarkerPolicyTests` uses the same Plex and Emby fixtures to verify disabled and omitted modes, automatic seeks, rewind rearming, and source-scoped completion. `PlaybackMarkerSettingsUITests` checks the two independent mode selections and persistence.

The signed tests seek across Plex parts on the whole-title clock, distinguish partial and terminal credits, and use the resolved Emby version’s chapters. The Emby fixture also supports `PlaybackEpisodeBrowserUITests/testEmbyOffersTheNativeIntroButtonAndSeeksToItsAuthorizedChapter` using `TEST_RUNNER_MOONFIN_PROVIDER_MARKER_EMBY_URL`. Start a separate fixture instance for the UI run so each run gets its own report timeline.

## Silo contract fixtures

Run `python3 native-apple/Integration/run-silo-watch-together-playback-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ROOM_TRANSPORT_FIXTURE_URL` to the printed address for `SiloPlaybackUITests/testSiloWatchTogetherHostPausesSeeksAndResumesTheRoomPlayer`. The signed iPhone UI pauses the room, previews and submits one seek in its available source window, and resumes from the acknowledged paused position.

Run `python3 native-apple/Integration/run-silo-watch-together-playback-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ROOM_STOP_FIXTURE_URL` to the printed address for `SiloPlaybackUITests/testSiloWatchTogetherHostStopsPlaybackAndReturnsToTheSameLobby`. The signed iPhone host stops playback, closes its stream, and returns to the same room with the staged edition available to replay.

Run `python3 native-apple/Integration/run-silo-watch-together-suggestions-fixture.py --port 0` with a fresh server and set `TEST_RUNNER_MOONFIN_SILO_CREATE_VOTE_ROOM_FIXTURE_URL` for `SiloPlaybackUITests/testSiloWatchTogetherCreatesVoteRoomAndConfirmsGuestVoteMembership`. The signed iPhone host creates a vote room and suggests a movie, then a separately authenticated guest votes and removes the vote. The fixture holds both replies to check that the button displays the last authenticated membership until the server confirms the change.

Run `python3 native-apple/Integration/run-silo-watch-together-playback-fixture.py --port 0` with `TEST_RUNNER_MOONFIN_SILO_ROOM_CAPTION_UI_FIXTURE_URL` for `SiloPlaybackUITests/testSiloWatchTogetherShowsPersonalCaptionsOnTheSourceClockAndTurnsThemOff`. The signed room UI renders an authorized WebVTT track against an HLS source offset and clears it with Off.

Run `python3 native-apple/Integration/run-silo-watch-together-pair-fixture.py --port 0` with `TEST_RUNNER_MOONFIN_SILO_ROOM_CAPTION_PAIR_FIXTURE_URL` for `SiloPlaybackTests/testStockSiloRoomCaptionsArePersonalAndLateTextFromARetiredLeaseIsNeverShown`. The two viewers select distinct authorized tracks. The fixture rejects unrelated or retired caption URLs and checks that caption selection changes neither room transport nor saved preferences.

Run `python3 native-apple/Integration/run-silo-watch-together-reconnect-fixture.py --port 0` with a fresh server for each case. Set `TEST_RUNNER_MOONFIN_SILO_ROOM_RECONNECT_FIXTURE_URL` for `SiloPlaybackTests/testStockSiloHostRecoversItsExactActiveLeaseAfterSocketExpiry`, `testStockSiloHostDoesNotReattachAfterTheSelectionChangesDuringRecovery`, or `testStockSiloHostDoesNotReattachAfterMembershipIsDeniedDuringRecovery`. The host receives the stock lifetime close frame, pauses its player and proves the original room membership before requesting a replacement ticket. The fixture holds the recovered transport command to verify the same host media session resumes only after the server confirms it. The `testStockSiloGuest…` cases use the same fixture and environment variable. They verify the guest’s existing session when the attachment is retained or cleared. The host keeps playing, and the fixture rejects member-history reads during recovery. Separate cases cover a changed edition, changed member role, a different current attachment, and leaving while disconnected.

Run `python3 native-apple/Integration/run-silo-watch-together-end-fixture.py --port 0` with a fresh server for each case and set `TEST_RUNNER_MOONFIN_SILO_ROOM_NATURAL_END_FIXTURE_URL`. `SiloPlaybackTests/testStockSiloStagesTheNextOrdinaryEpisodeOnlyAfterNaturalRoomEnd` uses two real HLS players, waits for media completion and an acknowledged lobby return, and checks that the host stages the next regular episode after closing its previous playback session. The same fixture covers manual Stop, an ambiguous lobby return before EOF, and the end of a movie.

Run `python3 native-apple/Integration/run-silo-watch-together-resume-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ROOM_RESUME_UI_FIXTURE_URL` for `SiloPlaybackUITests/testSiloWatchTogetherOffersExactSharedResumeAndExplicitStartFromBeginning`. The signed iPhone stages an exact edition, reads history for the current room and opens each confirmation.

Run `python3 native-apple/Integration/run-silo-watch-together-pair-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ROOM_RESUME_PAIR_FIXTURE_URL` for `SiloPlaybackTests/testStockSiloHostsResumeExactFreshMemberPositionBeforeEitherViewerAdvances`. An outdated history result cannot start the room. The fixture then checks the stock bodyless Start, a single host seek after its exact session attaches, and synchronized readiness and playback from the confirmed source position using two native players. Reuse the pair fixture with a fresh server for `SiloPlaybackTests/testStockSiloDoesNotSendResumeOutsideTheConfirmedEdition`, which checks that a history point outside the selected stream issues no seek or premature host readiness.

Run `python3 native-apple/Integration/run-silo-watch-together-remove-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_REMOVE_SUGGESTION_FIXTURE_URL` for `SiloPlaybackUITests/testSiloWatchTogetherHostConfirmsRemovalAndReconcilesAnUncertainReply`. The host cancels the first confirmation and confirms the exact proposal on the second attempt. The fixture commits the removal before returning an error and initially declines reading the updated list. A fresh authenticated list reconciles the result and the guest retains their vote on another proposal.

Run `python3 native-apple/Integration/run-silo-watch-together-pick-fixture.py --port 0` with a fresh server for each case, and set `TEST_RUNNER_MOONFIN_SILO_PICK_SUGGESTION_FIXTURE_URL` for `SiloPlaybackUITests/testSiloWatchTogetherPicksSuggestionWithoutAutoplay` and `SiloPlaybackUITests/testSiloWatchTogetherPicksSuggestionWhenStagingIsDenied`. The host chooses a specific edition and the guest retains their existing vote. The fixture checks the mode change and edition staging in the same room, including a rejected stage after the mode change.

Run `python3 native-apple/Integration/run-silo-watch-together-suggestions-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ROOM_SUGGESTIONS_FIXTURE_URL` to its address for `SiloPlaybackUITests/testSiloWatchTogetherHostSuggestsOneCanonicalMovieAndGuestReceivesRoomUpdates`. The host rejoins an existing vote lobby, searches its authorized movie catalogue, and retries a declined proposal with the same ID. A separately authenticated guest reads the same room’s paginated suggestions and receives later updates over the room socket.

Run `python3 native-apple/Integration/run-silo-watch-together-policy-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_GUEST_POLICY_FIXTURE_URL` to its address for `SiloPlaybackUITests/testSiloWatchTogetherHostChoosesGuestPlaybackPolicyAndGuestsCannotEdit`. The signed iPhone host toggles guest play and pause in the room. The fixture checks the exact authorized policy updates and the guest’s settings omit the host control. The two-player fixture adds a newer competing snapshot, checks transport authorization after grant and revocation, and observes the same playback sessions.

Run `python3 native-apple/Integration/run-silo-watch-together-pair-fixture.py --port 0` with a fresh server and set `TEST_RUNNER_MOONFIN_SILO_ROOM_REANCHOR_FIXTURE_URL` to its address for `SiloPlaybackTests/testStockSiloKeepsLateJoinAndCrossWindowSeekOnTheSameProfileSessions`. The guest joins at a nonzero source anchor. Both players keep their original HLS windows after a refused seek, then play the same new source position under their existing sessions and independently marked HLS transports.

Run `python3 native-apple/Integration/run-silo-watch-together-pair-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ROOM_PAIR_FIXTURE_URL` to the printed address for `SiloPlaybackTests/testStockSiloHostAndGuestAdvanceAndPauseOnTheSameSourceClock`. The signed iPhone host runs two independent native AVPlayers and authorized profiles against different HLS windows of one synthetic source. The fixture checks host-only Start, each member’s fixed-file session and attachment, source-time readiness, the host’s pause/seek/resume, guest play/pause permission, and separate lease cleanup. The fixture holds each command until the test confirms the local request left both players’ transport unchanged. The same pair stops to the lobby, holds each prior lease release independently, and verifies replay of the retained edition in a new revision. An old revision’s command is ignored even when addressed to the new session. Run `SiloPlaybackTests/testStockSiloHostStagesSuggestionAndBothParticipantsReplayItsEdition` with the same environment variable and a fresh fixture to exercise explicit Start and replay after the host stages a vote-lobby suggestion.

Run `python3 native-apple/Integration/run-silo-watch-together-playback-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_WATCH_TOGETHER_PLAYBACK_FIXTURE_URL` to the printed address for `SiloPlaybackUITests/testSiloWatchTogetherHostStartsFixedHLSAndAcknowledgesTheAuthoritativeSourceClock`. A disposable room negotiates fixed-file HLS, a profile-bound attachment, a source seek with a positive timeline offset, readiness and an authoritative play command. The fixture checks actual segment requests, source-time advancement, release of the accepted session, and host-only room start.

Run `python3 native-apple/Integration/run-silo-watch-together-stage-fixture.py --port 0` and use its printed address for `TEST_RUNNER_MOONFIN_SILO_WATCH_TOGETHER_STAGE_FIXTURE_URL` in `SiloPlaybackUITests/testSiloWatchTogetherStagesTheConfirmedEditionAndAcknowledgesSameRoomReadiness`. The disposable fixture checks a freshly authorized edition, the same-room readiness frame and snapshot echo for host and guest, rejection of stale editions, and zero playback-start requests.

Run `python3 native-apple/Integration/run-silo-watch-together-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_WATCH_TOGETHER_FIXTURE_URL` to the printed address for `SiloPlaybackUITests/testSiloWatchTogetherConnectsAuthoritativeMembersAndDistinguishesEndFromLeave`. The disposable server verifies the active profile and PIN on HTTP, one-use proof on the room socket, authoritative membership snapshots, a confirmed host DELETE, and a guest's normal socket departure.

Run `python3 native-apple/Integration/run-silo-identify-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_IDENTIFY_FIXTURE_URL` to the printed address for `SiloPlaybackUITests/testSiloIdentifyConfirmsExactProviderIDsAndFollowsOnlyAnAuthorizedReplacement`. The fixture verifies primary-profile scope, exact source provider IDs, no apply after cancellation, stale results or denied permission, and authorized readback of the acknowledged replacement ID before opening it.

Run `python3 native-apple/Integration/run-silo-season-identify-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_SEASON_IDENTIFY_FIXTURE_URL` to the printed loopback address for `SiloPlaybackUITests/testSiloIdentifySeriesFromSeasonRechecksTheExactParentAndKeepsSeasonOpen` and `testSiloSeasonIdentifySeriesIsHiddenForANonAdministrator`. The fixture checks the exact season row and parent series, no write after the season or privileges change, and authorized replacement readback while the original Season page stays open.

Run `python3 native-apple/Integration/run-silo-refresh-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_REFRESH_FIXTURE_URL` to the printed address for `SiloPlaybackUITests/testSiloRefreshQueuesOnlyTheConfirmedModeWithFreshAdministratorAndTitle`. The fixture verifies Quick and Complete payloads for the primary PIN-protected profile, zero writes on cancellation or stale authority or title, and a queued-job acknowledgment only for the documented HTTP 202.

Run `python3 native-apple/Integration/run-silo-artwork-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_ARTWORK_FIXTURE_URL` to its printed address for `SiloPlaybackUITests/testSiloPrimaryAdministratorAppliesOnlyFreshCanonicalArtwork`. The disposable fixture verifies the primary profile’s PIN scope, a paginated exact provider choice, credential-free preview, and zero writes after cancellation, artwork replacement, role revocation, or a canonical title-type change.

Run `python3 native-apple/Integration/run-silo-fixture.py` to serve the local account and MP4 playback fixture. Set `TEST_RUNNER_MOONFIN_SILO_FIXTURE_URL` to the printed address when running `MoonfinNativeUITests/SiloPlaybackUITests`. The scenarios cover password and household PIN sign-in, device approval, byte-range playback, progress reporting, and switching quality at the current source position.

Pass `--subtitles` and use the same environment variable for `SiloPlaybackUITests/testSelectsSiloSidecarsOnTheSourceClockAndAcrossPlansAndProfiles`. The signed in-player test verifies that the PIN-protected profile can select a text sidecar, that a quality replan retains the requested caption on the source timeline, that Off clears it, and that switching profiles opens the newly authorized file and its captions. `SiloPlaybackSubtitleTests` checks the published URL scope and rejects responses from a retired plan or profile.

To verify the iPhone playback controls, run the fixture with `--subtitles --media` and a looped MP4 of at least 60 seconds. Pass its address as `TEST_RUNNER_MOONFIN_SILO_CHROME_FIXTURE_URL` to `SiloPlaybackUITests/testSiloVideoChromeHidesWhilePlayingAndStaysAvailableWhenPaused`. This test verifies that the controls disappear during playback, return with the native transport on one tap, and stay available on pause. Tapping Close returns to the title and reports Stop on the existing session.

Pass `--remote-subtitles` and run `SiloPlaybackUITests/testDownloadsRemoteSiloCaptionForTheEffectiveFileAndActivatesItDuringPlayback` to verify remote search, a single save, and activation as a native caption. The fixture resolves an alternate file, returns overlapping provider result IDs and a differently numbered sidecar, and verifies that the saved subtitle ID is the one shown by the active player. `SiloRemoteSubtitleTests` covers bounded polling, source and profile changes, and preserving the current quality ceiling.

Run `python3 native-apple/Integration/run-silo-embedded-subtitle-fixture.py` and set `TEST_RUNNER_MOONFIN_SILO_EMBEDDED_FIXTURE_URL` to its printed URL for `SiloPlaybackUITests/testReplansSiloEmbeddedCaptionsAndOffOnTheCurrentHLSClock`. The fixture uses FFmpeg HLS to exercise switching between two server-extracted text tracks and turning them off in the same session. It checks the effective file, original source position, exact subtitle requests and HLS media across each change.

Run `python3 native-apple/Integration/run-silo-embedded-subtitle-fixture.py --delay-test --port 0` and set `TEST_RUNNER_MOONFIN_SILO_SUBTITLE_DELAY_URL` for `SiloPlaybackUITests/testSiloSubtitleDelayUsesTheSourceClockAndSurvivesASameItemReplan`. The signed iPhone pauses in an offset HLS plan and moves the actual captions and cue ruler by ±100 ms. It changes to a second text track on the same source clock, then turns captions Off. The fixture verifies zero preference mutations, and the signed bitmap fixture verifies the timing action stays unavailable for burned captions.

Run `python3 native-apple/Integration/run-silo-chapter-fixture.py` and pass the printed loopback URL as `TEST_RUNNER_MOONFIN_SILO_CHAPTERS_FIXTURE_URL` for `SiloPlaybackUITests/testSiloChapterJumpsFollowTheEffectiveFileAndSourceClock`. The signed iPhone plays an offset HLS stream, verifies source-time seeking with the native chapter list, and switches the effective edition through the quality menu. It checks that the old edition’s chapters retire, the new edition seeks on its own HLS offset, and a chapter before the current seekable window is disabled.

Use `run-silo-chapter-fixture.py --apple-tv` and the printed URL as `TEST_RUNNER_MOONFIN_SILO_TV_CHAPTER_FIXTURE_URL`. Set `TEST_RUNNER_MOONFIN_SILO_TV_CHAPTER_SEED=1` and run `MoonfinNativeTVTests/SiloTVChapterFixtureTests/testSeedAppleTVSiloChapterAccount` and `MoonfinNativeTVUITests/SiloPlaybackUITests/testAppleTVChaptersFocusCancelAndSeekOnTheEffectiveFileClock` on one disposable signed Apple TV simulator with parallel testing disabled. The Siri Remote opens Chapters on the active HLS rendition, checks current focus and Back, then verifies an exact source-time jump through the fixture’s playback receipt.

Run the chapter fixture with `--storyboards` and pass its printed address as `TEST_RUNNER_MOONFIN_SILO_STORYBOARD_FIXTURE_URL` for `SiloPlaybackUITests/testSiloStoryboardScrubsAndRenewsOnlyTheActiveFileBeforeAnExplicitJump`. A signed iPhone verifies the actual JPEG tile colors when moving the native Seek Preview slider, renews a short-lived signature, and waits for Jump before changing playback. After an HLS quality replan, only the new effective file’s tiles are shown. The fixture rejects account/profile headers sent to the artwork URL.

Run the chapter fixture with `--storyboards --capture-device <booted iPhone simulator UDID>` and the selected Xcode in `DEVELOPER_DIR`, then pass the printed address as `TEST_RUNNER_MOONFIN_SILO_INLINE_STORYBOARD_FIXTURE_URL` for `SiloPlaybackUITests/testSiloInlineStoryboardDrawsWhileHeldAndDiscardsItOnReleaseAndEditionChange`. The fixture captures two frames during a held drag. The test measures the actual tile pixels and verifies that the changing HLS picture freezes during the hold, resumes before seek telemetry is acknowledged, and stays paused if the user previously paused it. The temporary hold sends no viewer pause to Silo. Release removes the thumbnail, and an edition switch retires the previous tile.

Use a separate fresh address from the same fixture as `TEST_RUNNER_MOONFIN_SILO_SCRUB_PREFERENCE_FIXTURE_URL` for `SiloPlaybackUITests/testSiloPauseWhileScrubbingOffKeepsMovingPreviewAndIsProfileLocal`. Both held frames must contain the authorized tile while the HLS picture continues advancing with Pause While Scrubbing off. The second profile starts with the default On, and the setting remains Off when the first profile returns.

Use a fresh address from the capture fixture as `TEST_RUNNER_MOONFIN_SILO_STORYBOARD_LAYOUT_FIXTURE_URL` for `SiloPlaybackUITests/testSiloStoryboardLayoutChangesTheSignedThumbnailBounds`. The test changes Preview Size, Distance From Seekbar and Follow Scrub Position, then measures the actual storyboard pixels on the signed player. The tile enlarges, moves away from the seekbar and stays centered under a drag toward its right edge.

Run the chapter fixture with `--storyboards --filmstrip --capture-device <booted iPhone simulator UDID>` and use its printed address as `TEST_RUNNER_MOONFIN_SILO_STORYBOARD_STRIP_FIXTURE_URL` for `SiloPlaybackUITests/testSiloStoryboardFilmstripUsesAdjacentTilesAndRetiresThePreviousEdition`. The test selects Filmstrip, measures three distinct real tiles across two signed sheets, checks release removes the row, and verifies that a quality replan shows only the alternate edition’s tiles.

Use a fresh address from `--storyboards --capture-device <booted iPhone simulator UDID>` as `TEST_RUNNER_MOONFIN_SILO_STORYBOARD_FULL_FIXTURE_URL` for `SiloPlaybackUITests/testSiloStoryboardFullScreenUsesThePictureBoundsAndClearsOnReleaseAndEditionChange`. Signed device captures measure the selected sprite across the full width of the native picture and verify its aspect fit. Release restores the regular picture and native transport. The replacement edition shows only its authorized full preview and retains a deliberate user pause after release.

Run `--storyboards --capture-without-artwork --capture-device <booted iPhone simulator UDID>` and use its printed address as `TEST_RUNNER_MOONFIN_SILO_STORYBOARD_DISABLED_FIXTURE_URL` for `SiloPlaybackUITests/testSiloTrickPlayDisabledKeepsPlaybackMovingAndCommitsTheSourceSeek`. The fixture captures the held HLS picture on a test cue independent of artwork. The test switches profiles and back, confirms the video keeps moving, compares the source-clock seek with Silo’s pending receipt, and checks that the chapter sheet still offers a jump. The entire flow must make zero storyboard manifest or sprite requests.

Run the chapter fixture with `--local-reanchor` and use `TEST_RUNNER_MOONFIN_SILO_LOCAL_REANCHOR_FIXTURE_URL` for `SiloPlaybackUITests/testSiloChapterReanchorsTheSameSessionAndRetainsTheOldVideoOnFailedMedia`. The signed iPhone jumps outside a non-seekable HLS window using the same Silo playback session, preserves the exact track choices, pause and local subtitle delay, and keeps the validated video after a second replacement cannot load.

For Apple TV, use `--tv-local-reanchor` and pass the fixture address as `TEST_RUNNER_MOONFIN_SILO_TV_REANCHOR_FIXTURE_URL`. On the same signed simulator, seed via `MoonfinNativeTVTests/SiloTVChapterFixtureTests/testSeedAppleTVSiloChapterAccount` with `TEST_RUNNER_MOONFIN_SILO_TV_CHAPTER_SEED=1`, then run `MoonfinNativeTVUITests/SiloPlaybackUITests/testAppleTVChapterReanchorsAnAuthorizedHLSWindowAndKeepsItAfterRejection` with parallel testing disabled. The fixture checks the same Silo session and exact tracks across two seek requests. It verifies Back, a validated paused replacement at 70 seconds, and a server rejection whose current transport stays available for the in-window jump.


Run `python3 native-apple/Integration/run-silo-audio-fixture.py` and set `TEST_RUNNER_MOONFIN_SILO_AUDIO_FIXTURE_URL` to its printed address for `SiloPlaybackUITests/testSwitchesAuthorizedSiloHLSTonesAndKeepsBothKindsOfCaption`. The fixture generates two AAC HLS renditions. XCTest decodes the fragments AVPlayer requested and measures 440 Hz and 880 Hz. The native player keeps the server-selected embedded caption and a downloaded sidecar selected across separate audio changes on the same source timeline.

Run `python3 native-apple/Integration/run-silo-series-audio-preference-fixture.py --port 0` and set `TEST_RUNNER_MOONFIN_SILO_SERIES_AUDIO_PREFERENCE_URL` for `SiloPlaybackUITests/testSiloRemembersExactSeriesAudioAcrossAReorderedEpisode`. A failed audio replan leaves the preference alone. The signed iPhone picks French from the authorized effective file, writes the scoped signature once, then plays the French HLS tone when that track moves from index 1 to index 0 in the next episode. The next start leaves track negotiation to Silo. Hosted tests also check an already-saved preference, mismatched series or profile, and a retired plan.

Run `python3 native-apple/Integration/run-silo-preplay-fixture.py` and set `TEST_RUNNER_MOONFIN_SILO_PREPLAY_FIXTURE_URL` to its printed address for `SiloPlaybackUITests/testPreplaySelectsTracksForTheExtendedSiloEditionAndCanStartWithSubtitlesOff`. The test chooses scoped tracks before playback, decodes the selected HLS audio, checks the authenticated caption and source-time stop, and verifies that choosing Off starts without a caption or a preference write.

Run `python3 native-apple/Integration/run-silo-bitmap-subtitle-fixture.py` and set `TEST_RUNNER_MOONFIN_SILO_BITMAP_FIXTURE_URL` to its printed URL for `SiloPlaybackUITests/testRendersSiloBitmapInTheVideoAndTurnsItOffOnTheSameManifest`. FFmpeg creates a Matroska source with embedded PGS and two AAC tracks, then creates plain and burned HLS video from the same selected audio track. The signed iPhone test checks visible subtitle pixels, decodes audio from the fragments AVPlayer requested, and verifies that Off reloads the same manifest and keeps the original source position.

Run `python3 native-apple/Integration/run-silo-credential-renewal-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_RENEWAL_FIXTURE_URL` to run `SiloPlaybackUITests/testRenewsSiloHLSCredentialsAndKeepsPausedSourcePositionAndTracks`. Start a fresh fixture for each run. The fixture expires an active HLS lease and rejects the original credentials. The signed test verifies refresh and one same-session replan while paused, then checks actual playback with the renewed lease, waveform, PGS pixels and source position. `SiloPlaybackCredentialRenewalTests` covers unchanged credentials, signed proxy and direct routes, and closed or changed profile scopes.

Run `python3 native-apple/Integration/run-silo-version-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_VERSION_FIXTURE_URL` to run `SiloPlaybackUITests/testSelectsSiloEditionAndKeepsItsExactFileThroughLeaseRenewal`. The signed iPhone loads an authorized alternate edition in the native title picker and verifies that the advertised fixed-file capability holds the chosen file through actual HLS lease renewal with its audio and PGS caption. `SiloVersionSelectionTests` also exercises automatic, default and legacy fallback, same-edition audio, caption and quality actions, and cleanup after an unexpected file.

Run `python3 native-apple/Integration/run-silo-extras-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_EXTRAS_FIXTURE_URL` to run `SiloPlaybackUITests/testPlaysSiloLocalTrailerAndFeatureWithoutChangingParentWatchStateOrEdition`. The signed iPhone plays the trailer and special feature from the authenticated parent’s advertised files. It checks real AVPlayer media and separate Stop requests, then resumes the originally chosen parent edition at its saved position. `SiloLocalExtrasTests` covers categories, malformed or unauthorized entries, and rejection and cleanup of a plan for a different file.

Run `python3 native-apple/Integration/run-silo-people-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_PEOPLE_FIXTURE_URL` to run `SiloPlaybackUITests/testOpensSiloCastAndLoadsOwnedFilmographyPages`. The signed iPhone opens a credited person from an authorized title, reads their biography and birthplace, confirms the native IMDb and TMDB links, and opens a title from the profile-scoped filmography’s next page. `SiloPeopleTests` covers provider link validation, billing order, cast and crew deduplication, verified identities, and cancellation when a profile changes during a page request.

Run `python3 native-apple/Integration/run-silo-people-search-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_PEOPLE_SEARCH_FIXTURE_URL` to run `SiloPlaybackUITests/testSearchesSiloPeopleWithoutLosingTitlesAndOpensTheExistingPersonPage`. The signed iPhone switches between Titles and People, keeps the original title result when the People route is unavailable, and opens the matching native person page after a newer query replaces a held response. `SiloPeopleSearchTests` exercises capability scope, legacy and denied routes, limits and cancellation after query or profile changes.

Run `python3 native-apple/Integration/run-silo-people-search-fixture.py --person-requests` and set `TEST_RUNNER_MOONFIN_SILO_PERSON_REQUESTS_URL` for `SiloPlaybackUITests/testSiloPersonOpensAuthorizedRequestsSearchWithExplicitTypedResults`. The signed iPhone opens a specific person from two with the same name, then uses that name to search Requests. It opens a series whose title and TMDB number are shared by a movie, and verifies that revoking Requests leaves the person’s normal links available.

Run `python3 native-apple/Integration/run-silo-requests-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_REQUESTS_FIXTURE_URL` to run `SiloPlaybackUITests/testSiloRequestsSearchOpensTypedDetailsAndRechecksAccess`. Start a fresh fixture for each run. The signed iPhone opens Requests for the authenticated Silo profile, searches across two pages, and opens the exact series when a movie has the same TMDB number. The fixture revokes access and verifies the next title read stops at the capability check. `SiloRequestsTests` also covers excluded library titles, duplicate and malformed rows, and discarded responses after profile changes.

Run `python3 native-apple/Integration/run-silo-requests-fixture.py --discover` and set `TEST_RUNNER_MOONFIN_SILO_REQUESTS_DISCOVER_URL` for `SiloPlaybackUITests/testSiloRequestsDiscoverPagesMoviesAndSeriesAndOpensTheExactTitle`. On the signed iPhone, Discover follows different movie and series page sequences, opens the series when both types share a TMDB number, then switches to Popular. The fixture revokes access before another title opens. `SiloRequestsTests` also checks explicit terminal markers, repeated pages, and duplicate and linked library titles.

Run `python3 native-apple/Integration/run-silo-requests-fixture.py --watchlist` and set `TEST_RUNNER_MOONFIN_SILO_REQUESTS_WATCHLIST_URL` for `SiloPlaybackUITests/testSiloRequestsWatchlistReopensCurrentTitlesAndUsesTypedDetails`. The signed iPhone opens the current Watchlist, selects an exact series with a same-named movie, and reopens Watchlist after the fixture changes its titles. The fixture revokes access before a third open and verifies that the app sends no list request or mutations. `SiloRequestsTests` also checks typed deduplication and the rejection of a late Watchlist response after changing profiles.

Run `python3 native-apple/Integration/run-silo-requests-fixture.py --watchlist-edit --discover --lose-response` and set `TEST_RUNNER_MOONFIN_SILO_WATCHLIST_EDIT_URL` for `SiloPlaybackUITests/testSiloWatchlistAddsAndConfirmsRemovalOfTheExactSeries`. The signed iPhone adds the typed series, declines the first removal confirmation, and removes it on the second confirmation. The fixture interrupts both stored responses and verifies a matching membership readback for each write. The same-number movie remains in Watchlist. `SiloRequestsTests` also checks revoked access, mismatched and unverified details, and read-only reconciliation while a write remains uncertain.

Run `python3 native-apple/Integration/run-silo-requests-fixture.py --library-handoff` and set `TEST_RUNNER_MOONFIN_SILO_REQUESTS_LIBRARY_URL` for `SiloPlaybackUITests/testSiloRequestsOpensAndPlaysTheExactLinkedLibraryMovie`. The signed iPhone opens the exact available library item from Requests, chooses its native version, and streams the fixture MP4 only after Play. Revoking Requests blocks a later handoff. `SiloRequestsTests` checks movie and series links, changed links, mismatched identities and retired profiles.

For the verification gate, add `--hold-library-verification` and set `TEST_RUNNER_MOONFIN_SILO_REQUESTS_LIBRARY_FENCE_URL` for `SiloPlaybackUITests/testSiloLinkedLibraryPlayWaitsForTheVerifiedCatalogDetail`. The signed iPhone shows the linked title while the catalog verification is held, with Play disabled and zero playback requests. The hosted profile test switches the actual client to another profile before Play and verifies the old authorization cannot start a stream.

Run a fresh `python3 native-apple/Integration/run-silo-requests-fixture.py --movie-submission --lose-response` instance and set `TEST_RUNNER_MOONFIN_SILO_MOVIE_REQUEST_URL` to its printed address for `SiloPlaybackUITests/testSiloMovieRequestConfirmsExplicitlyAndReconcilesTheLostResponse`. The signed iPhone cancels the first confirmation, confirms the movie once, and reads its Pending state after the fixture interrupts the stored request’s response. `SiloRequestsTests` also checks fresh requestability, concurrent confirmation, definitive provider rejection, foreign ownership on a conflict, and an unresolved response.

Run a fresh `python3 native-apple/Integration/run-silo-requests-fixture.py --series-submission --lose-response` instance and set `TEST_RUNNER_MOONFIN_SILO_SERIES_REQUEST_URL` to its printed address for `SiloPlaybackUITests/testSiloSeriesRequestsOnlyTheConfirmedEligibleSeasonsAndReconcilesResponse`. The signed iPhone checks ownership and existing requests in the native picker, cancels one selection, and confirms exactly seasons 2 and 5. It reads Pending after the fixture interrupts the stored response. `SiloRequestsTests` verifies exact sparse season numbers, fresh eligibility, disjoint later requests, and the requirement to reconcile the full viewer-owned season set.

Run `python3 native-apple/Integration/run-silo-requests-fixture.py --history` and set `TEST_RUNNER_MOONFIN_SILO_REQUEST_HISTORY_URL` to its printed address for `SiloPlaybackUITests/testSiloMyRequestsRestoresDurableStatusAndRetainsAuthorizedTypedHistory`. The signed iPhone reads My Requests across two cursor pages, opens read-only details for the matching series, and reloads the current state after reopening history. The fixture revokes access before the next title opens. `SiloRequestsTests` checks duplicate records, cursor loops, stale identities, and canceled history reads after a profile switch.

Run a fresh `python3 native-apple/Integration/run-silo-requests-fixture.py --cancel-request --lose-response` instance and set `TEST_RUNNER_MOONFIN_SILO_CANCEL_REQUEST_URL` to its printed address for `SiloPlaybackUITests/testSiloCancelsOnlyTheConfirmedOwnedRequestAndReconcilesLostResponse`. The signed iPhone keeps the request on the first confirmation, then explicitly cancels it with a single write. The fixture interrupts the stored cancellation’s response and verifies the authenticated account and exact record on readback. `SiloRequestsTests` also verifies revoked access, foreign ownership, changed identity or status, and a read-only follow-up after an unresolved response.

Run `python3 native-apple/Integration/run-silo-similar-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_SIMILAR_FIXTURE_URL` to run `SiloPlaybackUITests/testOpensSiloRelatedTitlesAndHidesUnavailableOrEmptyRecommendations`. The signed iPhone opens a movie and a series through the authenticated More Like This shelf. It checks that unavailable and exhausted recommendations leave the selected title detail usable. `SiloSimilarTests` verifies the exact provider path and limits, supported and unique cards, plus cancellation after leaving a title or changing profiles.

Run `python3 native-apple/Integration/run-silo-collections-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_COLLECTIONS_FIXTURE_URL` to run `SiloPlaybackUITests/testBrowsesSiloPersonalAndLibraryCollectionsWithSeparateMemberCursors`. The signed iPhone opens personal and curated library collections that share the same provider ID. It follows the correct member cursors, drops repeated results and opens the corresponding authorized title details. `SiloCollectionBrowsingTests` covers provider identity, opaque cursors, and canceled requests during a profile change.

Run `python3 native-apple/Integration/run-silo-collection-edit-fixture.py` and use its printed URL for `TEST_RUNNER_MOONFIN_SILO_COLLECTION_EDIT_FIXTURE_URL` to run `SiloPlaybackUITests/testAddsSiloTitleToExistingAndNewAuthorizedCollections`. The signed iPhone verifies canceling a draft, the server refusing a change, adding to a personal manual collection, and creating a collection once before adding and reading back the title. `SiloCollectionMutationTests` checks exact profile ownership and request paths, cancellation, and handling an ambiguous create response.

`python3 native-apple/Integration/run-silo-collection-removal-fixture.py` starts the fixture for `SiloPlaybackUITests/testRemovesSiloMemberOnlyAfterConfirmationAndRefreshesItsCollection`. Set `TEST_RUNNER_MOONFIN_SILO_COLLECTION_REMOVAL_FIXTURE_URL` to the printed URL. The signed iPhone confirms that Cancel sends no write and server refusal keeps the paged shelf intact. Successful removal reloads only the open collection. The title remains in a shared collection and in a library collection with the same provider ID.

`python3 native-apple/Integration/run-silo-home-collections-fixture.py` starts the fixture for `SiloPlaybackUITests/testEnablesSiloHomeCollectionsAndOpensExactPersonalAndCuratedTitles`. Use the printed URL for `TEST_RUNNER_MOONFIN_SILO_HOME_COLLECTIONS_FIXTURE_URL`. The signed iPhone enables the optional shelf, opens personal and visible-library collections that share a provider ID, and disables the shelf again. The fixture rejects hidden-library collection requests and makes one visible source unavailable. `SiloHomeCollectionTests` verifies account-local visibility, partial results, and late profile or task cancellation.

`python3 native-apple/Integration/run-silo-title-membership-fixture.py` starts the fixture for `SiloPlaybackUITests/testOpensConfirmedSiloTitleMembershipAndKeepsUnavailableTitleUsable`. Set `TEST_RUNNER_MOONFIN_SILO_TITLE_MEMBERSHIP_FIXTURE_URL` to the printed URL. The signed test opens an authorized personal collection from a title and checks that an unavailable membership lookup leaves title details usable. `SiloTitleMembershipTests` verifies confirmed matches, creator and library scope checks, the exact title query, and cancellation after title or profile changes.

`python3 native-apple/Integration/run-silo-home-dismissals-fixture.py` starts the fixture for `SiloPlaybackUITests/testDismissesExactSiloHomeCardsAfterAStaleResponseAndPreservesOtherShelves`. Set `TEST_RUNNER_MOONFIN_SILO_HOME_DISMISSALS_FIXTURE_URL` to the printed URL. The signed test verifies that a stale Continue Watching dismissal refreshes the progress cards before a second explicit action. It then hides a Next Up episode using its series ID and checks that unrelated progress and curated shelves remain. `SiloHomeDismissalTests` covers exact arguments, timestamp lookup and validation, and cancellation after a profile change.

Run `python3 native-apple/Integration/run-silo-home-activity-fixture.py --media /path/to/synthetic.mp4` for `SiloPlaybackUITests/testSiloHomeDefaultActionPlaysOnlyTheAuthorizedActivityEpisode`. Use a synthetic MP4 at least one minute long and set `TEST_RUNNER_MOONFIN_SILO_HOME_ACTIVITY_FIXTURE_URL` to the printed address. The signed test checks Details as the default, the profile’s Play immediately choice, its Open Details action, the latest authorized resume point, an unstarted Next Up episode, and a denied title.

`python3 native-apple/Integration/run-silo-series-play-fixture.py` starts the fixture for `SiloPlaybackUITests/testPlaysTheAuthorizedSiloSeriesEpisodeAndItsFirstEpisodeFromTheBeginning`. Set `TEST_RUNNER_MOONFIN_SILO_SERIES_PLAY_FIXTURE_URL` to the printed URL. The signed iPhone resumes the advertised episode at its saved position and starts the first episode at zero. Both sessions fetch video and report an advanced playback position before Stop. `SiloSeriesPlaybackTests` verifies watch state, exact series and episode identities, denial, and profile changes.

Run `python3 native-apple/Integration/run-silo-series-play-fixture.py --season-action` and set `TEST_RUNNER_MOONFIN_SILO_SEASON_PRIMARY_PLAY_URL` for `SiloPlaybackUITests/testSiloSeasonResumesItsExactEpisodeAndReplaysFromZeroWhenComplete`. The signed iPhone resumes the first unwatched episode at its saved source time, then replays the first episode from zero after the season completes. The fixture denies a later canonical season read and verifies no further playback start. `SiloSeasonQueueTests` also covers unwatched seasons, foreign seasons and denied episode details.

`python3 native-apple/Integration/run-silo-season-queue-fixture.py` starts the fixture for `SiloPlaybackUITests/testSiloSeasonPlaybackAdvancesAtEndAndStopsAtCloseOrDeniedEpisode`. Set `TEST_RUNNER_MOONFIN_SILO_SEASON_QUEUE_FIXTURE_URL` to the printed URL. The signed test plays the bundled video and verifies the first episode’s final source position, the next session’s zero start, and no advancement after Close or provider denial. Run a second instance with a different port and set `TEST_RUNNER_MOONFIN_SILO_SEASON_QUEUE_DISABLED_FIXTURE_URL` for `testDisablingSiloEpisodeAutoplayStopsAtNaturalEnd`.

Run `python3 native-apple/Integration/run-silo-season-queue-fixture.py --port 0 --hold-first-stop` for `SiloPlaybackUITests/testSiloZeroTimeoutHoldsTheFinishedEpisodeUntilPlayNext`. Set `TEST_RUNNER_MOONFIN_SILO_ZERO_NEXT_UP_FIXTURE_URL` to the printed URL. The fixture holds the current episode’s Stop response and checks that signed playback requests the successor only after the response is released. Run a separate instance with `--port 0` for `testSiloWaitForPlayNextSettingPersistsWithAutoplayOffAndDoneStopsOnlyTheCurrentEpisode` and set `TEST_RUNNER_MOONFIN_SILO_WAIT_FOR_NEXT_UP_FIXTURE_URL` to that URL.

Run the same season-queue fixture with `--port 0 --hold-first-stop` for `SiloPlaybackUITests/testSiloTimedNextUpAutoplayWaitsForTheOldStopBeforeStartingTheSuccessor` and set `TEST_RUNNER_MOONFIN_SILO_TIMED_NEXT_UP_AUTOPLAY_FIXTURE_URL`. For `testSiloTimedNextUpPersistsAndExpiresWithoutStartingWhenAutoplayIsOff`, run a separate instance with `--port 0` and set `TEST_RUNNER_MOONFIN_SILO_TIMED_NEXT_UP_NO_AUTOPLAY_FIXTURE_URL`. The tests set a real profile countdown, verify ordered session handoff after expiration, and check that Done or expiry with autoplay off reports the completed episode and returns to the title.

Generate a 27-second copy of the bundled clip for the Silo pre-end fixture:

```sh
ffmpeg -nostdin -v error -stream_loop 1 -i native-apple/Resources/Demo.mp4 -t 27 -c copy -movflags +faststart /tmp/moonfin-silo-next-up-preview.mp4
python3 native-apple/Integration/run-silo-season-queue-fixture.py --port 0 --media /tmp/moonfin-silo-next-up-preview.mp4
```

Use the printed URL for `TEST_RUNNER_MOONFIN_SILO_EXTENDED_NEXT_UP_FIXTURE_URL` or a separate instance for `TEST_RUNNER_MOONFIN_SILO_MINIMAL_NEXT_UP_FIXTURE_URL`. The signed tests slow actual playback to observe the one-second and half-second source-time previews, then verify Disabled and early Close. Run another instance with `--hold-first-stop` and use its URL for `TEST_RUNNER_MOONFIN_SILO_PLAY_FROM_PREVIEW_FIXTURE_URL` to verify Play Next from the preview and ordered handoff at the completed source position.

For signed Silo Still Watching tests, create a nine-second clip and run separate authenticated five-episode fixtures.

```sh
ffmpeg -nostdin -v error -i native-apple/Resources/Demo.mp4 -t 9 -c copy -movflags +faststart /tmp/moonfin-silo-still-watching.mp4
python3 native-apple/Integration/run-silo-still-watching-fixture.py --media /tmp/moonfin-silo-still-watching.mp4 --hold-second-stop
```

Use the printed URL for `TEST_RUNNER_MOONFIN_SILO_STILL_WATCHING_TIMER_FIXTURE_URL`. Run another instance without the hold flag for `TEST_RUNNER_MOONFIN_SILO_STILL_WATCHING_PREVIEW_FIXTURE_URL`. The signed tests verify the two-episode threshold, the original source position while paused, ordered Continue after Stop, the counter reset, and Done without a successor plan.

`python3 native-apple/Integration/run-silo-cross-season-fixture.py` starts the signed fixture for `SiloPlaybackUITests/testSiloAutoplayCrossesOnlyTheNearestAuthorizedSeason`. Set `TEST_RUNNER_MOONFIN_SILO_CROSS_SEASON_FIXTURE_URL` to the printed URL. The fixture checks the finale’s source-clock stop before the next season’s zero-position media start, stopping when the nearest season is empty or denied, and closing before the finale ends.

Use the Silo episode-browser fixture with a longer copy of the bundled video.

```sh
ffmpeg -nostdin -v error -stream_loop 6 -i native-apple/Resources/Demo.mp4 -c copy -movflags +faststart /tmp/moonfin-episode-browser.mp4
python3 native-apple/Integration/run-silo-episode-browser-fixture.py --media /tmp/moonfin-episode-browser.mp4
```

Set `TEST_RUNNER_MOONFIN_SILO_EPISODE_BROWSER_FIXTURE_URL` to the printed URL for `SiloPlaybackUITests/testSiloEpisodeBrowserKeepsPlayingAndResumesTheAuthorizedPick`. It checks browsing during playback, the current season through a seasons outage, pre-handoff denial, the selected episode’s saved source position, and plan denial after the ordered stop.

Use the same looped MP4 with `python3 native-apple/Integration/run-silo-track-preferences-fixture.py --media /tmp/moonfin-episode-browser.mp4`. Set `TEST_RUNNER_MOONFIN_SILO_TRACK_PREFERENCES_FIXTURE_URL` for `SiloPlaybackUITests/testRemembersNumberedSiloSeriesSubtitlesAndOffAcrossAuthorizedEpisodes`. The fixture verifies the three authenticated series preference writes for a numbered subtitle and Off, real playback across different effective files, and no repeated writes from playback startup or downloaded captions.

Use the looped MP4 with `python3 native-apple/Integration/run-silo-marker-fixture.py --media /tmp/moonfin-episode-browser.mp4`. Set `TEST_RUNNER_MOONFIN_SILO_MARKER_FIXTURE_URL` for `SiloPlaybackUITests/testSiloMarkerSkipsUseTheEffectiveFileAndSourceTimeline`. The signed playback uses a requested file and a distinct effective file, two intro prompts, an automatic recap skip, and a disabled preview. The fixture checks each actual seek on the source clock.

Use the looped MP4 with `python3 native-apple/Integration/run-silo-credit-fixture.py --media /tmp/moonfin-episode-browser.mp4`. Set `TEST_RUNNER_MOONFIN_SILO_CREDIT_FIXTURE_URL` for `SiloPlaybackUITests/testSiloCreditSkipsCompleteOnlyTheAuthorizedTitleAndAdvanceAfterStop`. The signed fixture verifies a real credit seek and accepted progress before recording watched state, denied progress and watched requests, the terminal movie exit, and explicit Next Up after the exact episode’s confirmed stop.

Run `MoonfinNativeUITests/SiloCuratedHomeUITests` with the same fixture to verify discovering and enabling a server-curated section for the signed-in profile.

## Custom Home rows fixture

Run `python3 native-apple/Integration/run-home-custom-rows-fixture.py` and set `TEST_RUNNER_MOONFIN_HOME_CUSTOM_ROWS_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/HomeCustomRowsUITests`. The signed-in test adds a named playlist in Edit Home and opens the movie shown in its new row.

## Screensaver artwork fixture

Run `python3 native-apple/Integration/run-screensaver-artwork-fixture.py` and set `TEST_RUNNER_MOONFIN_SCREENSAVER_ARTWORK_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/ScreensaverArtworkUITests`. The fixture checks that a signed-in Preview requests a backdrop from the selected library.

## Download completion and failure notifications

Run `python3 native-apple/Integration/run-terminal-download-notice-fixture.py` and set `TEST_RUNNER_MOONFIN_TERMINAL_NOTICE_FIXTURE_URL` for `DownloadTerminalNoticeUITests` and `LiveDownloadTerminalNoticeTests`. On a task-owned signed iPhone, the UI grants permission and exercises a successful save, a failure, and cancellation. The hosted test checks actual delivered requests.

The hosted recovery test queues a manual original, reopens the library with a real background `URLSession`, and checks that its completion request follows the saved file and index. The recovery tests also cover staged files, owner authentication after relaunch, and single delivery.

## Download activity fixtures

Run `python3 native-apple/Integration/run-download-activity-fixture.py` and set `TEST_RUNNER_MOONFIN_DOWNLOAD_ACTIVITY_FIXTURE_URL` for `MoonfinNativeUITests/DownloadActivityUITests`. To verify real dashboard and concurrent bookmark behavior, run `run-download-activity-stock-contract.py --server jellyfin` or `--server emby` with Docker and FFmpeg. The runner also supports signed simulator execution with `--signed-device`, `--products` and `--result-bundle`.

## Download device storage fixture

Run `python3 native-apple/Integration/run-download-volume-fixture.py` and pass its loopback URL as `TEST_RUNNER_MOONFIN_DOWNLOAD_VOLUME_FIXTURE_URL` to `MoonfinNativeUITests/DownloadVolumeStorageUITests`. The fixture advertises an oversized file, verifies the visible refusal, and serves a separate small file for offline playback. The signed iOS product bundles the [Apple disk-space reason](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) for this local check.

## Global Smart Downloads fixture

Run `python3 native-apple/Integration/run-global-smart-download-fixture.py --provider jellyfin` or use `emby`. Set `TEST_RUNNER_MOONFIN_GLOBAL_SMART_FIXTURE_URL` to the printed loopback address for `MoonfinNativeUITests/GlobalSmartDownloadUITests`. The fixture verifies that an own-user watch after enablement starts the expected next episode and preserves the history watermark on relaunch.

## Followed-episode event fixture

Run `python3 native-apple/Integration/run-followed-events-fixture.py jellyfin` or use `emby`. Set `TEST_RUNNER_MOONFIN_FOLLOWED_EVENTS_FIXTURE_URL` to the printed loopback URL for `MoonfinNativeUITests/AutoDownloadSubscriptionsUITests`. The fixture counts authenticated session connections and checks that a burst triggers one authorized followed-episode download.

## Auto-download background refresh

Run `AutoDownloadBackgroundRefreshTests` and `AutoDownloadBackgroundFollowTests` for the scheduler, expiration and authorized Original-transfer contract. Signed simulator tests also check the app bundle and persisted opt-in. Observe system-granted launches separately on a device. [Apple background task documentation](https://developer.apple.com/documentation/uikit/using-background-tasks-to-update-your-app)

## Auto-download newly added episodes fixture

Run `python3 native-apple/Integration/run-auto-download-fixture.py` and pass its loopback URL as `TEST_RUNNER_MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL` to `MoonfinNativeUITests/AutoDownloadSubscriptionsUITests`. The signed fixture follows a series, adds eligible episodes after relaunch, and verifies that stopping the subscription keeps saved files and prevents new transfers.

## Smart Downloads storage ordering fixture

Run `python3 native-apple/Integration/run-smart-budget-fixture.py` and pass its URL as `TEST_RUNNER_MOONFIN_SMART_BUDGET_FIXTURE_URL` to `MoonfinNativeUITests/SmartDownloadStorageUITests`. The fixture holds two ordered episodes under the initial storage limit, then verifies the transfer order after the limit changes.

## Smart Downloads default quality fixture

Run `python3 native-apple/Integration/run-smart-quality-fixture.py` and pass its loopback URL as `TEST_RUNNER_MOONFIN_SMART_QUALITY_FIXTURE_URL` to `MoonfinNativeUITests/SmartDownloadQualityUITests`. The live Jellyfin suite with `--smart-downloads` also verifies a Mobile MP4 and subsequent Original delivery.

## Download transfer queue fixture

Run `python3 native-apple/Integration/run-download-queue-fixture.py` and pass its loopback URL as `TEST_RUNNER_MOONFIN_DOWNLOAD_QUEUE_FIXTURE_URL` to `MoonfinNativeUITests/DownloadQueueUITests`. The fixture holds one authenticated transfer while the signed app shows and cancels the second before making a media request.

## Jellyfin original-edition download fixture

After building the signed iPhone tests, run `python3 native-apple/Integration/run-download-edition-fixture.py --device SIMULATOR_ID --xctestrun TEST_PRODUCT --result RESULT.xcresult` with Docker and FFmpeg. The runner starts disposable Jellyfin 12.4 and checks that choosing the alternate version downloads its exact bytes and caption, keeps the catalog identity, and opens offline.

## Plex original-file contract fixture

Run `python3 native-apple/Integration/run-plex-download-fixture.py` to serve a permission-granted Plex response and a bundled MP4 on loopback. Set `TEST_RUNNER_MOONFIN_PLEX_DOWNLOAD_FIXTURE_URL` to the printed address for `LivePlexPlaybackTests/testPermittedLoopbackPlexProfileDownloadsAndPlaysTheSelectedVersion`. The fixture serves the selected edition only when the authenticated request includes Plex’s download flag.

## Multi-server search fixture

Run `python3 native-apple/Integration/run-federated-search-fixture.py` and set `TEST_RUNNER_MOONFIN_FEDERATED_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/FederatedSearchUITests`. Two loopback server paths require independent credentials and return the same item ID. The UI tests verify both results in Search and merged Movies, then exercise the server-backed PIN before opening the selected title.

Pass `--jellyfin-search-groups` to the same fixture and set `TEST_RUNNER_MOONFIN_JELLYFIN_SEARCH_GROUPS_FIXTURE=1` to run the Jellyfin global Search tests. The fixture checks the untyped page, selective refills, and existing scoped requests. The signed iPhone opens a recovered movie, keeps guide programs and results from successful requests, and discards old results after query and profile changes.

Pass `--requests-first-search` to this fixture and set `TEST_RUNNER_MOONFIN_REQUESTS_FIRST_SEARCH_FIXTURE=1` for the Discover Search tests. They check the native navigation push and Back, late and stale request responses, manual category selection, signed-out visibility, and typed request details without creating any requests.

Pass `--combined-home-activity` to the same fixture and set `TEST_RUNNER_MOONFIN_COMBINED_HOME_ACTIVITY_FIXTURE=1` for the Home activity tests. They cover merging and restoring the two shelves, a failed Resume read, deduplication, and the native PIN gate for a title whose ID appears on two servers.

Pass `--home-activity-paging` to the same fixture with `TEST_RUNNER_MOONFIN_HOME_ACTIVITY_PAGING_FIXTURE=1` for native combined Home paging. The signed iPhone checks the two raw offsets, a retry after one response fails, stable shelf order, exact episode navigation, and restoring the separate shelves while a page is held.

Pass `--home-next-up-cutoff` with `TEST_RUNNER_MOONFIN_HOME_NEXT_UP_CUTOFF_FIXTURE=1` to verify the authenticated Jellyfin cutoff in Home and its combined pages. The existing-profile test uses the same fixture and simulator across builds. Run the previous signed build with `TEST_RUNNER_MOONFIN_HOME_NEXT_UP_CUTOFF_SEED_LEGACY=1` to save the fixture profile, then run the current build on that simulator without the seed flag. The fresh-profile test checks the 365-day default, No limit, and cancellation of a held page after changing the cutoff.

Run `python3 native-apple/Integration/run-media-bar-activation-fixture.py --home-activity` for the Home card playback test. Set `TEST_RUNNER_MOONFIN_MEDIA_BAR_ACTIVATION_FIXTURE_URL` to the printed URL and `TEST_RUNNER_MOONFIN_HOME_ACTIVITY_ACTION_FIXTURE=1`. The signed walkthrough opens Details by default, exercises Play immediately on separate and merged activity rows, and checks the three authenticated playback start positions.

Run `python3 native-apple/Integration/run-plex-smart-search-fixture.py` with separate Plex and Moonbase loopback origins. Pass its printed addresses to the signed tests with the `TEST_RUNNER_` prefix. Run `PlexSmartSearchProfileFixtureTests` once on the test simulator with `TEST_RUNNER_MOONFIN_PLEX_SMART_SEED_DEVICE=1`, then run `PlexSmartSearchUITests` on the same simulator. The hosted `PlexSmartSearchTests` also verify the exact companion and server token, and reject a held answer after moving to a replacement companion.

The same fixture covers delayed People results and Live TV searches. It releases the People response after Movies is selected and verifies that the app preserves the selected category after People appears.

## Seerr discovery fixture

Run `python3 native-apple/Integration/run-seerr-discovery-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_DISCOVERY_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/SeerrDiscoveryUITests`. The tests enter Discover through the signed-in Libraries tab, page through the watchlist, add and remove a movie, and filter by genre.

Run `python3 native-apple/Integration/run-seerr-recent-discover-fixture.py --discover-shelves` for the signed Discover Shelves walkthroughs. Set `TEST_RUNNER_MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL` to the printed URL and `TEST_RUNNER_MOONFIN_SEERR_DISCOVER_SHELVES_FIXTURE=1`. The fixture checks local shelf ordering and visibility, retry, scoped requests, exact title navigation, and retirement of a held account response.

Pass `--popular-upcoming-shelves` to the recent Discover fixture and set `TEST_RUNNER_MOONFIN_SEERR_POPULAR_UPCOMING_SHELVES_FIXTURE=1` alongside the Discover Shelves environment to exercise the four typed preview sources. The signed iPhone opens a movie and series sharing a TMDb number, then checks that hiding an Upcoming shelf prevents another read.

Pass `--category-shelves` and set `TEST_RUNNER_MOONFIN_SEERR_CATEGORY_SHELVES_FIXTURE=1` alongside the Discover Shelves environment to exercise Movie Genres, Studios, Series Genres, and Networks. The walkthrough checks an independent genre retry, exact filtered paging and typed title navigation, and the effect of hiding a genre shelf.

Pass `--inline-managed-shelves` and set `TEST_RUNNER_MOONFIN_SEERR_INLINE_MANAGED_SHELVES_FIXTURE=1` alongside the Discover Shelves environment to exercise inline server shelves. The walkthroughs check independent settings and page retries, server order, typed paging, and retirement of a held result after a profile switch.

Pass `--discover-shortcuts` and set `TEST_RUNNER_MOONFIN_SEERR_SHORTCUTS_FIXTURE=1` alongside the Discover Shelves environment to verify Seerr Browse. The signed iPhone tests cover movie and series browsing, filter changes, paging, Requests, permission-gated Issues, shared Trending reads, and hiding the row.

Run `python3 native-apple/Integration/run-seerr-details-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_DETAILS_FIXTURE_URL` when running `MoonfinNativeUITests/SeerrDetailsUITests`. The signed-in fixture covers regional provider information, a cast member's filmography, and paged recommendations.

Run `python3 native-apple/Integration/run-seerr-shelves-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_SHELVES_FIXTURE_URL` when running `MoonfinNativeUITests/SeerrManagedShelvesUITests`. The test browses an administrator-defined shelf over two pages, verifies the blocklist, and pins the shelf to Home.

Run `python3 native-apple/Integration/run-seerr-request-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_REQUEST_FIXTURE_URL` to the printed URL for `MoonfinNativeUITests/SeerrRequestCreationUITests`. The signed iPhone fixture checks request permissions and quotas, then submits one eligible season to the configured 4K backend.

Run `python3 native-apple/Integration/run-seerr-request-management-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL` for `MoonfinNativeUITests/SeerrRequestManagementUITests`. The signed fixture covers owner cancellation, paging and server-backed filters, and the manager’s approve, decline and retry actions, and separate HD and 4K progress that refreshes in a request’s details.

Run `python3 native-apple/Integration/run-seerr-notifications-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_NOTIFICATIONS_FIXTURE_URL` to the printed loopback URL for `MoonfinNativeUITests/SeerrNotificationsUITests`. Run each case separately with a fresh fixture and a fresh iPhone simulator for the iOS permission prompt. `testFirstEnabledSeerrPreferenceDeliversAndOpensASystemNotification` grants permission and opens the reported title from Notification Center. `testSavesActiveProfileNotificationsAndOpensOnlyAuthorizedForegroundRoutes` declines permission and checks that the companion still saves preferences, opens authorized in-app routes, and cancels its stream after a profile change.

Run `python3 native-apple/Integration/run-seerr-request-action-notifications-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_REQUEST_ACTION_NOTIFICATIONS_FIXTURE_URL` for `SeerrNotificationsUITests/testNotificationCenterDecidesOnlyCurrentAuthorizedPendingRequests`. The signed iPhone test uses Notification Center’s View action to approve and decline synthetic requests while Moonfin is already running and the device is unlocked. The fixture checks fresh manager and request authorization, changed accounts, duplicate decisions, and provider denial.

Run `python3 native-apple/Integration/run-emby-seerr-notifications-fixture.py` and set `TEST_RUNNER_MOONFIN_EMBY_SEERR_NOTIFICATIONS_FIXTURE_URL` for `SeerrNotificationsUITests/testEmbyRelaysSeerrEventsWithoutOptingIntoRemoteControl`. Use a fresh iPhone simulator with remote control off. The loopback fixture verifies the authenticated Emby session WebSocket through a proxy prefix, profile-scoped notification preferences and routes, and reconnects. The same socket accepts remote commands after enabling Receive Remote Control.

Run `python3 native-apple/Integration/run-plex-seerr-notifications-fixture.py` and prefix its three printed environment variables with `TEST_RUNNER_` for `PlexCompanionNotificationIntegrationTests`. The signed iPhone host checks the distinct Plex media server and companion origins, resource-token authentication, actual SSE delivery, typed Seerr routing, notification and preference isolation across companion changes, and entitlement loss.

Run `python3 native-apple/Integration/run-seerr-library-item-notifications-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_LIBRARY_ITEM_FIXTURE_URL` for `SeerrNotificationsUITests/testLibraryItemNotificationsOpenOnlyVisibleTitlesInAppAndFromNotificationCenter`. Use a disposable signed iPhone simulator. The fixture covers a library title opened from the app or Notification Center, active Jellyfin profile credentials, and rejected metadata for missing, mismatched, or unsupported titles. The signed `PlexCompanionNotificationIntegrationTests` also verifies the native Plex title lookup uses the media server.

Run `python3 native-apple/Integration/run-seerr-sign-out-fixture.py` and set `TEST_RUNNER_MOONFIN_SEERR_SIGN_OUT_FIXTURE_URL` for `SeerrNotificationsUITests/testSeerrAccountSignOutKeepsMediaProfilesAndRequiresExplicitSignIn`. The signed iPhone uses synthetic saved profiles to verify rejected and successful Seerr sign-out, retained media access, stale notification routing, and explicit sign-in. With a separate fresh Plex notification fixture, `PlexCompanionNotificationIntegrationTests/testExplicitPlexSignOutPreventsAutomaticRelinkAndKeepsOtherCompanionSignedIn` tests the exact companion scope and explicit Plex relinking.

## Release calendar progress fixture

Run `python3 native-apple/Integration/run-release-calendar-fixture.py` and set `TEST_RUNNER_MOONFIN_RELEASE_CALENDAR_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/ReleaseCalendarProgressUITests`. The signed-in fixture opens Calendar with Seerr Discover disabled, exercises My Shows and verifies that Spoiler Safe hides title and plot in both the agenda and episode details.

Run `python3 native-apple/Integration/run-calendar-countdown-fixture.py` and set `TEST_RUNNER_MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL` for `MoonfinNativeUITests/ReleaseCalendarCountdownUITests`. The fixture verifies the cross-month release window, Countdown navigation, and the featured event’s details. Use the same fixture for `MoonfinNativeUITests/HomeReleaseCalendarUITests` to enable Upcoming TV Shows on Home and open an episode.

## Administrator Media Overview fixture

Run `python3 native-apple/Integration/run-admin-media-summary-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_MEDIA_SUMMARY_FIXTURE_URL` to the printed URL. The signed iPhone cases check a real zero, one missing count, a partial fallback failure, and a held response after switching to a regular viewer. Start a fresh fixture for each case to keep the recorded reads independent.

Run `python3 native-apple/Integration/run-admin-library-analytics-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL` to the loopback address for `AdministrationMediaSummaryUITests/testContentAnalyticsShowsCountsBeforeInsightsAndStopsOnRevokedAccess`. The iPhone shows each library’s counts and then loads insights for the selected library. The fixture revokes administrator access while a page is in flight, verifies that no later page goes out, and then verifies a fresh retry. `ServerAdministrationTests` checks the Jellyfin and Emby inventory routes, exact fields and query scope, malformed counts, and incomplete or retired pages.

Pass `--codec-drilldown` to that fixture for `AdministrationMediaSummaryUITests/testContentAnalyticsCodecListsAuthorizedItemsAndOpensExactMetadataEditor`. It verifies that a video-codec row reuses the completed library pages, an item that changes codec or moves pages cannot open the editor from a stale result, and a refreshed result opens the exact title’s existing editor. The fixture records read-only requests for each editor handoff.

Pass `--technical-drilldown` for `AdministrationMediaSummaryUITests/testContentAnalyticsKeepsIdenticalAudioAndContainerKeysInTheirOwnDimensions`. The fixture presents AAC as an audio codec and a container on different titles, each with its own editor handoff. It also changes the matching dimension on the signed iPhone and verifies that the original selection is rejected.

Pass `--all-libraries` for `AdministrationMediaSummaryUITests/testContentAnalyticsAllLibrariesPublishesOnlyCompleteAuthorizedTechnicalTotals`. The signed iPhone combines technical counts from two libraries and counts an item returned by both libraries once. Separate tracks on the same item still count. The fixture verifies that incomplete pages and revoked access withhold the entire report.

Pass `--aggregate-drilldown` for `AdministrationMediaSummaryUITests/testContentAnalyticsAllLibrariesOpensDistinctTitlesThroughVerifiedOrigins`. The signed iPhone lists each matching title once, verifies its original library before opening the editor, and requires an explicit refresh after a move to a different library. The fixture records read-only editor requests.

Pass `--genre-rating-drilldown` for `AdministrationMediaSummaryUITests/testContentAnalyticsGenreAndRatingKeepEqualLabelsInTheirOwnDimensions`. The signed iPhone opens distinct Genre and Rating matches for the same label, rejects stale matches and revoked access, and returns from the metadata editor to the selected dimension.

Pass `--year-runtime-drilldown` for `AdministrationMediaSummaryUITests/testContentAnalyticsYearWindowsAndRuntimeGroupsKeepTheirExactValues`. It verifies the oldest folded release-year window, the under-an-hour runtime group, and read-only metadata handoffs guarded by the selected years or runtime buckets. Hosted tests verify every minute cutoff and retain the exact window across refresh.

Pass `--contributor-drilldown` for `AdministrationMediaSummaryUITests/testContentAnalyticsContributorNamesStayScopedToArtistsAndAuthors`. It verifies artist and author name matching in separate authorized libraries, stale credits and revoked access, and read-only editor handoffs. Both providers’ hosted tests check the scoped Music and Books fields.

Pass `--media-type-drilldown` for `AdministrationMediaSummaryUITests/testContentAnalyticsMediaTypeCountsOpenExactRowsAndRecognizedZero`. It verifies identically named Music entries stay scoped to their selected types, Camera Roll photos with a verified zero show an empty list, and a Video rechecks its exact page before opening the editor. The fixture records read-only editor requests.

Pass `--aggregate-media-types` for `AdministrationMediaSummaryUITests/testContentAnalyticsAggregateCountsRetainExactOriginsAndDashboardRoutes`. It verifies the All Libraries sum and unique typed titles across overlapping library folders. It checks retained Music and field-free Archive origins, administrator revocation, the existing metadata editor, and unfiltered dashboard links that preserve server-wide counts.

Pass `--row-artwork` for `AdministrationMediaSummaryUITests/testAnalyticsRendersScopedOwnAndParentArtworkWithoutChangingEditorIdentity`. The fixture serves real PNGs for an episode’s own image, its series, and a song’s album. It holds the image for the episode from the second page across administrator revocation, checks the placeholder for malformed artwork fields, and verifies the existing metadata editor against the exact episode and page.

## Administrator Backups fixture

Run `python3 native-apple/Integration/run-admin-general-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_GENERAL_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testGeneralSettingsSavesOnlyAuthorizedProviderFieldsOverFreshConfiguration`. Run a fresh `--emby` fixture for the provider variant. The fixtures verify the explicit Save, the server language options and unavailable-cultures fallback, Jellyfin Quick Connect or Emby banner behavior, preservation of concurrent configuration, and revoked administrator access.

Run `python3 native-apple/Integration/run-admin-encoding-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_ENCODING_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinVideoEncodingSavesOnlyExplicitFieldsOverFreshConfiguration`. The Jellyfin fixture checks explicit Save, the preset and thread-count values, CRF clamping, preservation of unknown and concurrent settings, and revoked administrator access. Run the test with a fresh `--emby` fixture to check that Jellyfin-specific settings are unavailable on Emby.

Run the encoding fixture with `--emby` for `AdministrationMediaSummaryUITests/testEmbyTranscodingSavesProviderFieldsAndRetainsUnknownChoices`. It verifies explicit saves of Emby’s named encoding configuration, a fractional downmix boost, retention and replacement of an unknown resolution, unrelated hardware configuration, and revoked administrator access. Run the same test with a fresh Jellyfin fixture to check that only Jellyfin’s fields appear.

Run the encoding fixture with `--hardware` for `AdministrationMediaSummaryUITests/testJellyfinHardwareAccelerationSavesOnlyTheSelectedModeAndCodecs`. The test checks the VA-API, Quick Sync and NVENC controls, explicit saves of the selected hardware and codecs, preservation of hidden and unknown values, and revoked administrator access. Run with a fresh `--emby` fixture for provider isolation.

Run the encoding fixture with `--tone-mapping` for `AdministrationMediaSummaryUITests/testJellyfinToneMappingSavesOnlyControlsForTheSelectedBackend`. The test stages a QSV VPP edit, changes to VideoToolbox, and saves the selected backend and its tone mapping options. It checks that the hidden VPP value and concurrent settings are preserved and revoked access blocks a later Save.

Run the encoding fixture with `--audio` for `AdministrationMediaSummaryUITests/testJellyfinAudioSavesExactFieldsAndHonorsProviderCapabilities`. The test checks exact VBR, downmix, audio seek and muxing values, retained unknown and concurrent settings, and revoked access. Run with `--legacy-audio` to verify the Audio section remains available when the server omits the [Jellyfin 12 audio seek field](https://github.com/jellyfin/jellyfin/releases/tag/v12.0), or with `--emby` to verify the existing Emby downmix control.

Run the encoding fixture with `--streaming` for `AdministrationMediaSummaryUITests/testJellyfinStreamingSavesBooleanAndBoundedTimingFields`. It checks the three Streaming switches, exact integer fallback and clamping, preservation of concurrent and unrelated settings, and revoked administrator access. Run the same test on a fresh `--emby` fixture to check the two shared flags and provider isolation.

Run the encoding fixture with `--paths` for `AdministrationMediaSummaryUITests/testJellyfinTranscodingPathsUseServerFoldersAndSaveExplicitly`. It checks the read-only FFmpeg path, the server folder browser’s writable temporary folder and readable font folder, an explicit Save that preserves concurrent settings, and revoked administrator access. Run the same test with a fresh `--emby` fixture for provider isolation.

Run the encoding fixture with `--emby-temp` for `AdministrationMediaSummaryUITests/testEmbyTranscodingUsesItsWritableTemporaryFolder`. It covers Emby’s directory-type check followed by its writable probe, rejection of a read-only folder, an explicit Save preserving concurrent encoder settings, and denied folder discovery after administrator revocation. The client sends IsFile:false with ValidateWriteable:false for the type check and omits IsFile when probing writability.

Run the encoding fixture with `--emby-tonemap` or `--emby-hardware-tonemap` for `AdministrationMediaSummaryUITests/testEmbyToneMappingUsesAdvertisedControlsAndExplicitPremiereChoice`. The cases exercise the advertised software or hardware toggle, an inactive Premiere prompt, a single explicit configuration Save, and revoked administrator access. Run the same test with the default Jellyfin fixture for provider isolation.

Run the encoding fixture with `--emby-acceleration` for `AdministrationMediaSummaryUITests/testEmbyHardwareAccelerationStagesModesAndSavesTheCoupledCodecList`. It checks Premiere confirmation before switching on from Off, hardware-only defaults when saving Advanced, clearing its coupled list when saving Automatic, and revoked administrator access. Run the same test with the Jellyfin `--hardware` fixture for provider isolation.

Run the encoding fixture with `--emby-advanced-codecs` for `AdministrationMediaSummaryUITests/testEmbyAdvancedCodecsEditOnlyTheSelectedHardwareGroups`. The signed test edits one encoder and moves a decoder within its media type, preserves separate groups and unknown saved codec data, then checks that a concurrent list update blocks Save. Run with the Jellyfin `--hardware` fixture for provider isolation.

Run `python3 native-apple/Integration/run-admin-livetv-tuner-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_TUNER_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinTunerAdministrationCreatesAndEditsOnlyAdvertisedM3U`. The fixture verifies the listed tuner types, explicit M3U creation and editing, retention of concurrent fields, the selected tuner identity, and administrator revocation before Save. Run the case with a fresh `--emby` fixture for provider isolation.

Run the same tuner fixture for `AdministrationMediaSummaryUITests/testJellyfinTunerRemovalConfirmsTheExactRowAndRejectsRevokedAccess`. The test checks that canceling sends no tuner request, confirmation removes only the selected tuner after a fresh administrator and identity check, and revocation after opening the confirmation blocks removal.

Run the tuner fixture with `--file-picker` and set `TEST_RUNNER_MOONFIN_ADMIN_TUNER_FILE_FIXTURE_URL` to its loopback URL for `AdministrationMediaSummaryUITests/testJellyfinM3UTunerFilePickerStagesAReadableLocalPlaylistUntilSave`. It covers local playlist recognition, rejected validation, cancel preserving the existing URL, explicit tuner Save, and revocation while choosing a file.

Run `python3 native-apple/Integration/run-admin-livetv-hdhomerun-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_HDHR_FIXTURE_URL` to its loopback URL for `AdministrationMediaSummaryUITests/testJellyfinHDHomeRunCreatesEditsAndReadsBackOnlyItsAuthorizedTuner`. It covers the advertised HDHomeRun editor, exact add and edit payloads, confirmed inventory, preservation of concurrent fields, and a denied administrator save.

Run `python3 native-apple/Integration/run-admin-livetv-tuner-discover-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_DISCOVER_FIXTURE_URL` to its loopback URL for `AdministrationMediaSummaryUITests/testJellyfinDiscoveryStagesOnlyACurrentUnconfiguredTunerUntilExplicitSave`. It covers the empty discovery state, configured and ambiguous devices, cancellation, a disappeared tuner, one explicit Add following fresh identity checks, and exclusion of the now-configured tuner.

Run `python3 native-apple/Integration/run-admin-emby-tuner-inventory-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_TUNER_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyTunerInventoryShowsConfiguredRowsAndOnlyReadsAdvertisedTypesOnRequest`. The fixture verifies the named configuration read, empty inventory after refresh, server-advertised types on navigation, sanitized source text, denied access, and zero tuner writes.

Run `python3 native-apple/Integration/run-admin-emby-m3u-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_M3U_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyM3UStagesAndSavesOnlyTheSelectedTunerWithFreshAuthorization`. The fixture verifies the server-advertised native M3U editor, cancel, explicit creation and editing, exact saved identity, preservation of neighboring tuner settings, and denied administrator access.

Run `python3 native-apple/Integration/run-admin-emby-hdhomerun-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_HDHR_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyHDHomeRunCreatesAndRetargetsOnlyTheConfirmedTuner`. The fixture verifies rejected addresses and cancel, explicit add and edit, the exact selected tuner and its different hardware after changing its address, preservation of adjacent settings and tuners, and revoked access.

Run `python3 native-apple/Integration/run-admin-emby-tuner-discover-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_TUNER_DISCOVER_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyDiscoveryStagesOnlyNewHardwareAndRequiresASeparateAuthorizedAdd`. The fixture exercises the unfiltered Emby discovery route, suppression of previously configured hardware and addresses, cancel, an exact explicit Add, a concurrent addition of the staged hardware, and revoked access.

Run `python3 native-apple/Integration/run-admin-emby-hdhomerun-removal-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_HDHR_REMOVAL_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyHDHomeRunRemovalConfirmsHardwareIdentityAndNeverRepeatsARequest`. The test covers cancel, the exact HDHomeRun configuration and same-name peer, one confirmed readback after an uncertain response, replacement hardware before confirmation, and revoked access.

Run `python3 native-apple/Integration/run-admin-emby-m3u-removal-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_M3U_REMOVAL_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyM3URemovalConfirmsTheExactRowAndNeverRepeatsARequest`. It covers explicit cancel or delete, a same-name peer, the exact Emby tuner ID, one confirmed inventory readback, changed source identity, and revoked administrator access.

Run `python3 native-apple/Integration/run-admin-emby-m3u-picker-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_M3U_PICKER_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyM3UPickerStagesOnlyAReadOnlyValidatedServerFileUntilSave`. The case covers drives, typed directory and file rows, parent navigation, rejected and accepted read-only validation, cancel preserving a typed URL, explicit tuner Save, and revoked access during selection.

Run `python3 native-apple/Integration/run-admin-emby-xmltv-removal-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_XMLTV_REMOVAL_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyXMLTVRemovalUsesTheSelectedSourceAndNeverRepeatsAnUncertainWrite`. It covers explicit cancel and removal, exact selected XMLTV identity, same-label and Emby Guide Data peers, one reconciliation read after an uncertain response, hidden source changes, an unverified display-only XMLTV source, and revoked access.

Run `python3 native-apple/Integration/run-admin-emby-xmltv-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_XMLTV_FIXTURE_URL` to its loopback URL for `AdministrationMediaSummaryUITests/testEmbyXMLTVExplicitlyCreatesAndEditsOnlyTheConfirmedGuideProvider`. It verifies the advertised XMLTV form, explicit Save and cancel, selected provider identity, fresh category and source edits, preserved concurrent mappings and tuner settings, and revoked access.

Run `python3 native-apple/Integration/run-admin-emby-guide-inventory-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_GUIDE_INVENTORY_FIXTURE_URL` to its loopback URL for `AdministrationMediaSummaryUITests/testEmbyGuideInventoryReadsConfiguredAndAdvertisedSourcesWithoutWrites`. The test verifies configured and advertised types, sanitized locations, empty responses, revoked access, and zero writes. Use a fresh fixture with `--jellyfin` for the same selector’s provider isolation case.

Run `python3 native-apple/Integration/run-admin-livetv-recording-defaults-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_RECORDING_DEFAULTS_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinRecordingDefaultsSaveOnlyTheExactGuideAndFractionalPaddingEdits`. The case verifies a stored legacy guide horizon, Automatic, advertised Wake Server, fractional-minute padding, and explicit Save preserving concurrent configuration.

Run the same fixture with `--emby` for `AdministrationMediaSummaryUITests/testEmbyRecordingDefaultsConfirmOmittedAutomaticAndExactFractionalPadding`. The test verifies the Emby recording settings entry, explicit Save, preservation of concurrent settings and tuner rows, the authenticated readback that omits Automatic GuideDays, and role loss. The Jellyfin selector still tests the separation of provider entries when invoked with the Emby fixture.

Run `python3 native-apple/Integration/run-admin-livetv-recording-folders-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_RECORDING_FOLDERS_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinRecordingFoldersRequireARealWritableDirectoryAndExplicitSave`. It checks distinct recording destinations, two-phase directory and write validation, cancel and explicit Save, untouched concurrent settings, and revoked access.

Jellyfin checks the entry type when `IsFile` is supplied and runs its write probe when `IsFile` is omitted. Recording destinations use both checks. [Jellyfin Environment Controller](https://github.com/jellyfin/jellyfin/blob/master/Jellyfin.Api/Controllers/EnvironmentController.cs)

Run `python3 native-apple/Integration/run-admin-livetv-guide-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_GUIDE_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinXMLTVGuideDataUsesServerDefaultsAndPreservesExistingMappings`. The fixture verifies server defaults, an explicit XMLTV save, exact validated updates that retain concurrent mappings, and revoked administrator access. Run with a fresh `--emby` fixture for provider isolation.

Run `python3 native-apple/Integration/run-admin-livetv-schedules-direct-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_SCHEDULES_DIRECT_FIXTURE_URL` to its loopback URL for `AdministrationMediaSummaryUITests/testJellyfinSchedulesDirectShowsCountriesAndReadsOnlyTheSavedProviderLineups`. The fixture provides a regional country catalogue, a saved provider without a login, and a separate saved provider with verified available lineups. It checks the exact provider/country/postal query and revoked administrator access with zero writes. Lineup responses come from the fixture.

Run `python3 native-apple/Integration/run-admin-livetv-mapping-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_MAPPING_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinXMLTVMappingConfirmsTheExactProviderAndPair`. The fixture covers competing XMLTV guides, cancel, the exact provider and channel pair, the confirmed mapping result, and revoked access after staging.

Run `python3 native-apple/Integration/run-admin-livetv-file-picker-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_GUIDE_FILE_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinXMLTVServerFilePickerStagesOnlyAValidatedReadableFile`. The fixture covers drives, nested folders and parent navigation, rejected and readable file validation, staging until XMLTV Save, cancellation and revoked access.

Run `python3 native-apple/Integration/run-admin-livetv-guide-removal-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_GUIDE_REMOVAL_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinXMLTVRemovalConfirmsExactProviderAndRequiresReadback`. It covers cancellation, exact removal of one of two XMLTV providers, stale source and administrator checks, and a required refresh after an unconfirmed response.

Run `python3 native-apple/Integration/run-admin-livetv-guide-refresh-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_GUIDE_REFRESH_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinGuideRefreshShowsServerProgressAndStartsOnlyTheExactVisibleTask`. The fixture verifies server-reported running progress, the exact visible RefreshGuide task, one explicit start, and blocked refresh after administrator revocation.

Run `python3 native-apple/Integration/run-admin-emby-guide-refresh-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_EMBY_GUIDE_REFRESH_FIXTURE_URL` to its loopback Emby URL for `AdministrationMediaSummaryUITests/testEmbyGuideRefreshReconcilesOneUncertainStartAndRevokesAdministratorAccess`. The fixture verifies Emby’s exact visible task, server-reported progress, a single status check after an uncertain start, manual reconciliation, and blocked refresh after administrator revocation.

Run `python3 native-apple/Integration/run-admin-existing-library-folder-fixture.py --provider emby` or `--provider jellyfin` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_FOLDER_FIXTURE_URL`. Set `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_FOLDER_PROVIDER` to the same provider for `AdministrationMediaSummaryUITests/testExistingLibraryAddsOnlyTheConfirmedServerFolderAndReadsBackOnce`. The fixture checks browsing and confirmation cancellation, the exact existing library and folder request, one fresh inventory after an uncertain result, alphabetical readback, preserved peer and options, and revocation.

Run `python3 native-apple/Integration/run-admin-remove-library-folder-fixture.py --provider emby` or `--provider jellyfin` and set `TEST_RUNNER_MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_FIXTURE_URL` to its loopback URL and `TEST_RUNNER_MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_PROVIDER` to the provider. `AdministrationMediaSummaryUITests/testExistingLibraryRemovesOnlyTheConfirmedFolderAndKeepsTheLibrary` verifies scoped cancellation, exact bodyless deletion, one status read after an uncertain response, preserved peers and library options, and administrator revocation. Set `TEST_RUNNER_MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_LAST=1` with a fresh fixture started with `--last` to verify the final folder confirmation and retained empty library.

Run `python3 native-apple/Integration/run-admin-library-scanning-options-fixture.py --provider emby` or `--provider jellyfin` and pass the loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_SCANNING_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_SCANNING_PROVIDER`. `AdministrationMediaSummaryUITests/testLibraryScanningOptionsSaveExplicitlyAndPreserveTheFreshLibraryOptions` verifies local discard, a stored 17-day interval, explicit monitor and interval saves, refreshed nested paths and unknown options, an uncertain acknowledgement, a stale target and revoked administration.

Run `python3 native-apple/Integration/run-admin-library-chapter-images-fixture.py --provider emby` or `--provider jellyfin` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_CHAPTER_IMAGES_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_CHAPTER_IMAGES_PROVIDER`. `AdministrationMediaSummaryUITests/testLibraryChapterImagesSaveIndependentlyAndRequireFreshOptions` verifies independent chapter-image choices, content-type eligibility, local discard, a fresh library options merge, exact readback after an uncertain acknowledgement, and stale or revoked access.

Run `python3 native-apple/Integration/run-admin-library-trickplay-fixture.py --provider jellyfin` or `--provider emby` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_TRICKPLAY_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_TRICKPLAY_PROVIDER`. `AdministrationMediaSummaryUITests/testJellyfinLibraryTrickplaySavesExactAdvertisedSettings` verifies the three independent Jellyfin choices, explicit Save and Discard, a fresh library options merge and readback, stale and revoked access, and the absence of Jellyfin controls on Emby.

Run `python3 native-apple/Integration/run-admin-library-emby-thumbnails-fixture.py --provider emby` or `--provider jellyfin` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_EMBY_THUMBNAILS_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_EMBY_THUMBNAILS_PROVIDER`. `AdministrationMediaSummaryUITests/testEmbyLibraryPreviewThumbnailsKeepLegacyCadenceUntilExplicitSave` verifies the legacy cadence, both stock presets, media-folder storage, explicit Save and Discard, fresh option merge and readback, stale and revoked access, and the absence of Emby controls on Jellyfin.

Run `python3 native-apple/Integration/run-admin-library-metadata-fixture.py --provider emby` or `--provider jellyfin` and pass the loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_METADATA_FIXTURE_URL` and the provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_METADATA_PROVIDER`. `AdministrationMediaSummaryUITests/testLibraryMetadataChoicesSaveExplicitlyAndPreserveFreshLibraryOptions` verifies the authorized culture and country choices, discard and explicit Save, a preserved legacy code and updated folder options, Default, one readback after an uncertain response, stale selections and revoked administrator access.

Run `python3 native-apple/Integration/run-admin-library-metadata-fetchers-fixture.py --provider jellyfin` or `--provider emby` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_METADATA_FETCHERS_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_METADATA_FETCHERS_PROVIDER`. `AdministrationMediaSummaryUITests/testMovieLibraryMetadataFetchersSaveOnlyAdvertisedProviderChanges` verifies authorized Movie downloaders, read-only inherited defaults, explicit Save and Discard for stored settings, exact raw order and sibling preservation, stale catalog and revoked access, and a single readback after an uncertain acknowledgement.

Run `python3 native-apple/Integration/run-admin-library-metadata-order-fixture.py --provider jellyfin` or `--provider emby` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_METADATA_ORDER_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_METADATA_ORDER_PROVIDER`. `AdministrationMediaSummaryUITests/testMovieLibraryMetadataOrderPreservesOpaqueSlotsAndExplicitSave` verifies locally moving a disabled downloader, Discard, exact empty and partial order writes, opaque placeholder preservation, stale order or catalog refusal, revoked access, and one readback after an uncertain acknowledgement.

Run `python3 native-apple/Integration/run-admin-library-series-providers-fixture.py --provider jellyfin` or `--provider emby` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_SERIES_PROVIDERS_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_SERIES_PROVIDERS_PROVIDER`. `AdministrationMediaSummaryUITests/testSeriesMetadataDownloadersOnlyEditStoredSeriesRow` verifies read-only inherited Series defaults for TV Shows libraries, explicit enablement and order saves, preservation of Season and Episode rows, fresh shared options, and stale or revoked access.

Run `python3 native-apple/Integration/run-admin-library-tv-child-providers-fixture.py --provider jellyfin` or `--provider emby` and pass its loopback URL through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_TV_CHILD_PROVIDERS_FIXTURE_URL` and its provider through `TEST_RUNNER_MOONFIN_ADMIN_LIBRARY_TV_CHILD_PROVIDERS_PROVIDER`. `AdministrationMediaSummaryUITests/testSeasonAndEpisodeMetadataDownloadersKeepDraftsInTheirSelectedScope` verifies exact offered content types, single-choice Jellyfin Season, read-only inherited defaults, draft isolation, independent saves, preserved sibling rows, fresh options and stale or revoked access.

Run `python3 native-apple/Integration/run-admin-branding-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_BRANDING_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testBrandingRequiresExplicitSavesAndPreservesFreshConfiguration`. Start a fresh fixture with `--emby` for the same case on Emby. The fixture verifies distinct saves for Jellyfin’s splash setting and web-client text, fresh server configuration, and a revoked administrator before the next write.

Run `python3 native-apple/Integration/run-admin-splash-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_SPLASH_FIXTURE_URL` to the printed loopback URL for `AdministrationMediaSummaryUITests/testJellyfinSplashRendersImportsAndRemovesOnlyTheConfirmedImage`. Open Files once on the disposable iPhone or iPad simulator and seed the named PNG with the command below. The fixture verifies decoded server previews, locally staged Files selection, a revoked administrator before upload, the exact base64 image and MIME, confirmed removal, and refusal to follow a redirect.

```sh
python3 native-apple/Integration/seed-admin-splash-fixture.py "$DISPOSABLE_MOONFIN_SIMULATOR" native-apple/Integration/run-admin-splash-fixture.py
```

Run `python3 native-apple/Integration/run-admin-backups-fixture.py` and set `TEST_RUNNER_MOONFIN_ADMIN_BACKUPS_FIXTURE_URL` to the printed URL for `MoonfinNativeUITests/AdministrationBackupsUITests`. Start with a clean iPhone simulator and a fresh fixture for each case. The fixture records authorized Jellyfin list and manifest reads, serves absent and deleted archives, and can hold a manifest while the app leaves the administrator profile.

Pass `--create` and set `TEST_RUNNER_MOONFIN_ADMIN_BACKUP_CREATE=1` for the backup creation test. The disposable fixture checks the mandatory database, optional contents, cancellation before submission, the scheduled task warning, a retry after a server refusal, and a delayed response followed by an updated inventory.

Pass `--restore` and set `TEST_RUNNER_MOONFIN_ADMIN_BACKUP_RESTORE=1` for the synthetic restore test. The fixture checks cancellation, the exact server-listed archive path, a missing archive, and a 204 acceptance followed by a simulated offline and responding server. Recovery polls use the public status endpoint without an authorization token.

## Emby Administrator Backups fixture

Run `python3 native-apple/Integration/run-emby-backups-fixture.py` and set `TEST_RUNNER_MOONFIN_EMBY_BACKUPS_FIXTURE_URL` to the printed proxy URL. Start a fresh fixture for each Emby case in `AdministrationBackupsUITests`. The read-only fixture checks the full and database backups, plugin availability, retry after a server error, and cancellation when the viewer replaces the administrator profile.

For `testEmbyConfirmsOneBackupTaskAndReportsThePluginResult`, start the fixture with `--creation` and also set `TEST_RUNNER_MOONFIN_EMBY_BACKUP_CREATE=1`. The fixture exposes a synthetic backup task and returns its failure or success after the corresponding test control. It records the exact task ID, authenticated profile, and body length of each start request.

For the Emby restore cases in `AdministrationBackupsUITests`, start a fresh fixture with `--restore` and also set `TEST_RUNNER_MOONFIN_EMBY_BACKUP_RESTORE=1`. The fixture records the exact archive selector and server ID choice. It supplies a plugin refusal, an accepted response, and a replaced current full archive.

## Moonbase server messages fixture

Run `python3 native-apple/Integration/run-server-messages-fixture.py` and set `TEST_RUNNER_MOONFIN_SERVER_MESSAGES_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/ServerMessagesUITests`. The fixture authenticates a Jellyfin profile, serves a popup and an inbox-only message, and sends a new broadcast over the settings event stream after the app relaunches.

## Native remote control fixture

Run `python3 native-apple/Integration/run-remote-control-fixture.py` and set `TEST_RUNNER_MOONFIN_REMOTE_CONTROL_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/RemoteControlUITests`. The signed UI discovers an authorized Jellyfin receiver and verifies its received Pause, Resume and navigation commands.

Run `python3 native-apple/Integration/run-remote-receiver-fixture.py` and set `TEST_RUNNER_MOONFIN_REMOTE_RECEIVER_FIXTURE_URL` when running `MoonfinNativeUITests/RemoteReceiverUITests`. The signed-in receiver displays a message and starts and stops AVPlayer from the authenticated server WebSocket. Other cases verify Home and Search navigation, tagged query updates, and player volume and mute reporting.

The audio screensaver case uses the same fixture with a fresh launch, streams synthetic audio, waits for the one-minute idle delay, and verifies that dismissing the screensaver leaves playback active.

## Moonbase Watch Party rooms fixture

Run `python3 native-apple/Integration/run-watch-party-fixture.py` and set `TEST_RUNNER_MOONFIN_WATCH_PARTY_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/MoonbaseWatchPartyUITests`. The fixture checks joining a PIN-protected room, receiving a member update, and leaving with the membership token.

For synchronized Jellyfin playback, run `python3 native-apple/Integration/run-watch-party-playback-fixture.py` and set `TEST_RUNNER_MOONFIN_WATCH_PARTY_PLAYBACK_URL` to the printed URL for the same XCTest class. The fixture sends a timed Play only after the native client attaches its resolved server play session, requests the MP4 stream, and reports ready.

Pass `--provider emby` to the same runner and set `TEST_RUNNER_MOONFIN_EMBY_WATCH_PARTY_URL` to the printed address for the equivalent Emby fixture. It verifies the Emby URL prefix and use of the ID from that provider’s PlaybackInfo response.

Run `python3 native-apple/Integration/run-watch-party-host-fixture.py` and set `TEST_RUNNER_MOONFIN_WATCH_PARTY_HOST_URL` to the printed URL for `MoonfinNativeUITests/MoonbaseWatchPartyHostUITests`. The fixture verifies Create, Stage, Start and provider-authorized pause from the actual native player.

For voting, run `python3 native-apple/Integration/run-watch-party-voting-fixture.py` and use `TEST_RUNNER_MOONFIN_WATCH_PARTY_VOTING_URL` for the same XCTest class. The signed-in fixture covers adding a suggestion, casting a vote, receiving a live public tally, and withdrawing the private vote.

For party chat and reactions, run `python3 native-apple/Integration/run-watch-party-conversation-fixture.py` and set `TEST_RUNNER_MOONFIN_WATCH_PARTY_CONVERSATION_URL` to the printed address. The signed-in UI test receives the protected room’s history, sends a message, and displays a reaction delivered over the room poll. The pinned Plex companion test also exchanges chat and reactions between its two authenticated members.

### Plex synchronized playback fixture

Use a disposable checkout of [Moonbase for Plex at ae1fde4](https://github.com/Moonfin-Client/Plugin/tree/ae1fde43697524b181e25409bd57732f0dff5692/Go) and a Go version that supports its module. Run the fixture from the Moonfin repository root with `moonbase_checkout` set to that checkout’s absolute path.

```sh
mkdir -p "$moonbase_checkout/Go/cmd/plexfixture"
cp native-apple/Integration/plex-watch-party-fixture.go "$moonbase_checkout/Go/cmd/plexfixture/main.go"
go -C "$moonbase_checkout/Go" run ./cmd/plexfixture "$PWD/native-apple/Resources/Demo.mp4"
```

Set the two printed `TEST_RUNNER_MOONFIN_PLEX_PARTY_*` values in the environment for `MoonfinNativeTests/LivePlexWatchPartyTests`. The fixture runs Moonbase’s Plex authentication and room engine against loopback Plex metadata, media, and timeline responses with distinct per-user credentials. The test verifies that the host and guest attach their actual native Plex playback sessions, report ready, start the same video, and pause together. The fixture requires no Plex account.

## Title metadata editor fixture

Run `python3 native-apple/Integration/run-title-metadata-fixture.py` and set `TEST_RUNNER_MOONFIN_METADATA_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/TitleMetadataEditorUITests`. The signed-in fixture exercises editing a Jellyfin title through Details and confirms that the update preserves other server fields and refetches the title.

The same metadata fixture exercises listing existing artwork, confirming removal of the selected image, and refreshing the list after the server accepts the deletion.

For remote artwork, run `python3 native-apple/Integration/run-remote-artwork-fixture.py --provider Jellyfin` or `--provider Emby`. Set `TEST_RUNNER_MOONFIN_REMOTE_ARTWORK_FIXTURE_URL` to the printed URL and `TEST_RUNNER_MOONFIN_REMOTE_ARTWORK_PROVIDER` to the matching provider. The corresponding case in `TitleMetadataEditorUITests` browses artwork, applies the exact selected category and image, and checks that previews at a separate origin receive no media-server authorization or cookies.

For Plex, run `python3 native-apple/Integration/run-plex-artwork-fixture.py` and set `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_URL` to the printed address. Enable `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_SEED=1` for `PlexTests/testSeedTheSyntheticPlexHomeActivityProfile`, then set `TEST_RUNNER_MOONFIN_PLEX_ARTWORK=1` for `TitleMetadataEditorUITests/testPlexOwnerPreviewsAndAppliesOnlyTheFreshArtworkKey` on the same simulator. The fixture checks the owner’s opaque local artwork preview, stale and revoked-owner rejection, credential-free public previews, and the exact accepted Plex artwork key.

## Moonbase Games fixture

Run `python3 native-apple/Integration/run-moonbase-games-fixture.py` and set `TEST_RUNNER_MOONFIN_GAMES_FIXTURE_URL` to the printed URL when running `MoonfinNativeUITests/MoonbaseGamesUITests`. The signed UI test opens Games from Settings, browses a system and its titles, validates game metadata, and links and unlinks a fixture RomM account.

Run the signed iPhone gameplay tests with a local Moonbase Games server and a temporary simulator framework built from the repository’s Libretro test core.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  python3 native-apple/Integration/run-native-game-fixtures.py SIMULATOR_ID
```

The tests cover authenticated ROM downloads, redirect rejection, frame and controller input delivery, Play, Pause, Resume, Save State, Load State, Continue, Start Fresh, exit autosave, manual checkpoint recovery, device-scoped core settings across relaunch, reuse and removal in Downloaded Games, and battery save synchronization on close. They use synthetic game bytes.

For an iPhone device build, populate `ios/game_host/cores` with `ios/game_host/build_cores.sh`. The native tvOS target uses the frameworks in `tvos/Frameworks/Cores`. Xcode embeds the available supported cores with their matching notices from `assets/licenses/cores`. Games remain browsable when their core is unavailable.

Moonbase saves use a read-before-upload comparison against the last synchronized data. The server currently accepts writes without version preconditions, so simultaneous writes from two devices can still race.

The gameplay fixture also serves synthetic firmware and ZIP-delivered disc tracks. Moonfin stages BIOS files in the Libretro system directory, prepares archived PlayStation CUE tracks and M3U playlists, and switches discs in-session on cores that advertise disk control.

## Chaptered music playback

Run `python3 native-apple/Integration/run-audiobook-chapters-fixture.py jellyfin --chaptered-music` and set `TEST_RUNNER_MOONFIN_CHAPTERED_MUSIC_URL` to the printed address. Run `AudiobookNowPlayingUITests/testChapteredTrackFromAnExplicitMusicLibraryKeepsTheMusicTransport` to verify a chaptered recording with a Music library ancestor keeps its Music time display and normal speed. Run with `emby` and set `TEST_RUNNER_MOONFIN_CHAPTERED_MUSIC_PROVIDER=emby` for the Emby route.

The existing audiobook Now Playing test can run with `--saved-places` for an explicit book and with `--legacy-audio --saved-places` for chaptered audio with album tags and no Music library ancestor. Both use the printed `TEST_RUNNER_MOONFIN_AUDIOBOOK_FIXTURE_URL`.

## Native audio and subtitle tracks

Run `python3 native-apple/Integration/run-native-track-fixture.py` and set `TEST_RUNNER_MOONFIN_NATIVE_TRACK_FIXTURE_URL` to the printed loopback address for `NativeMediaTrackTests` and `NativeMediaTrackUITests`. The fixture generates two AAC audio tracks and two embedded text captions. The tests select actual AVPlayer options and verify that changing captions preserves the current EDL cut and mute timeline.

## Music playback time

Run `python3 native-apple/Integration/run-audiobook-chapters-fixture.py jellyfin --music` and set `TEST_RUNNER_MOONFIN_MUSIC_TIME_FIXTURE_URL` to the printed loopback address. The signed iPhone test `MoonfinNativeUITests/AudiobookNowPlayingUITests/testMusicTimeDisplayChangesTheTrailingLabelOnTheActualPlayer` plays a synthetic track, changes the music time display in Settings, and checks the estimated finish after selecting 2× playback speed.

Run `python3 native-apple/Integration/run-music-time-sync-fixture.py` and set `TEST_RUNNER_MOONFIN_MUSIC_TIME_SYNC_URL` to the printed loopback address for `MoonbaseHomeSettingsUITests/testMusicTimeSyncImportsAndPublishesOnlyAfterExplicitConfirmation`. The fixture imports the mobile setting, detects a changed revision, and accepts a confirmed retry containing only `musicPlaybackTimeDisplay`.

The Moonbase profile write accepts that field without a revision precondition, so a simultaneous edit to Music Playback Time between the final check and the save can still be overwritten.

Run `python3 native-apple/Integration/run-video-time-sync-fixture.py` and set `TEST_RUNNER_MOONFIN_VIDEO_TIME_SYNC_URL` to the printed loopback address for `MoonbaseHomeSettingsUITests/testVideoTimelineSyncImportsLabelsAndPublishesOnlyConfirmedDifferences`. The fixture verifies import, a revision conflict, a confirmation showing the changed label, and an exact partial update. The same revision window applies to Video Timeline labels.

Run `python3 native-apple/Integration/run-home-row-edit-fixture.py` and set `TEST_RUNNER_MOONFIN_HOME_ROW_EDIT_URL` to its printed loopback address for `MoonbaseHomeSettingsUITests/testLinkedRowEditConfirmsExactReadbackAndUnlinkedEditsStayLocal`. The signed iPhone verifies explicit approval, a changed linked row, revoked authorization, and one successful update followed by a lost readback. An authorized retry preserves the exact position and unrelated rows, while an unlinked edit remains local.

Run `python3 native-apple/Integration/run-home-row-peer-edit-fixture.py` with `TEST_RUNNER_MOONFIN_HOME_ROW_PEER_URL` for `MoonbaseHomeSettingsUITests/testSyncAdoptsAnOwnedPeerEditAndKeepsTheLocalOverride`. The signed iPhone checks a mismatched server reply, an authorized peer edit of the same row, the new list request, preservation of a local override, and zero writes.

## Jellyfin Playback Info fixture

Run `python3 native-apple/Integration/run-native-track-fixture.py --playback-information` and set `TEST_RUNNER_MOONFIN_NATIVE_TRACK_FIXTURE_URL` to its printed URL and `TEST_RUNNER_MOONFIN_PLAYBACK_INFO_FIXTURE=1`. Run `MoonfinNativeUITests/NativeMediaTrackUITests/testPlaybackInfoDistinguishesTheJellyfinServerStreamFromOfferedCodecs` on a fresh iPhone simulator. The fixture delivers a copied HLS stream through a Jellyfin prepared-stream route with multiple offered codecs. The test checks the honest method and codec labels and observes zero session inventory requests.

Run the same script with `--playback-information-progressive` and set `TEST_RUNNER_MOONFIN_PLAYBACK_INFO_PROGRESSIVE_FIXTURE=1` to exercise `NativeMediaTrackUITests/testPlaybackInfoShowsMixedDeliveredTracksWithoutListingJellyfinSessions`. The fixture copies HEVC and converts 5.1 TrueHD to stereo AAC. The signed app distinguishes the delivered formats from the server's requested processing.

## Native streaming quality

Run `python3 native-apple/Integration/run-emby-quality-fixture.py` and set `TEST_RUNNER_MOONFIN_EMBY_QUALITY_FIXTURE_URL` to its loopback address for `StreamingQualityUITests`. The fixture opens a video through the Emby sign-in flow, changes the bitrate to 2 Mbps over HLS, and returns to Automatic.

The live Jellyfin runner also tests moving to HLS while paused in an EDL mute and returning to Automatic while playing. It checks that each provider session stops before its replacement starts, the transcoder is released, and the edit still applies at the original source position.

## Achievement recap

Run `python3 native-apple/Integration/run-achievement-recap-fixture.py` and pass its printed URL as `TEST_RUNNER_MOONFIN_ACHIEVEMENT_RECAP_FIXTURE_URL` to `MoonfinNativeUITests/AchievementRecapUITests`. The signed iPhone test checks the authorized month, week and year reads, their statistics and top lists, and ignores a late Week response after the Year result.

For group membership, run the same fixture with `--friends groupadd` and set `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_GROUPADD_FIXTURE_URL` for `AchievementFriendsUITests/testGroupMemberConfirmsAddingAnAcceptedFriendAndKeepsTheSameHistory`. Use a fresh fixture with `--friends groupaddlost` and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_GROUPADDLOST_FIXTURE_URL` for `testUncertainGroupMemberAdditionChecksParticipantsWithoutASecondPost`. Use `--friends groupremove` with `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_GROUPREMOVE_FIXTURE_URL` for `testGroupOwnerConfirmsRemovingAnotherAdminAndKeepsTheSameHistory`. Use `--friends groupdissolve` with `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_GROUPDISSOLVE_FIXTURE_URL` for `testGroupDissolutionIsExplicitAndLostResponseExitsOnlyAfterReadback`. Use `--friends groupleave` with `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_GROUPLEAVE_FIXTURE_URL` for `testGroupOwnerConfirmsLeavingAndTheRemainingFixtureMemberKeepsTheRoom`. Use `--friends groupleavelost` with `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_GROUPLEAVELOST_FIXTURE_URL` for `testLeavingATwoPersonGroupWarnsAboutDissolutionAndRechecksAfterLostReceipt`.

Run the same fixture with `--friends photos` and set `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_PHOTOS_FIXTURE_URL` for `AchievementFriendsUITests/testOpensOnlyApprovedGroupPhotosWithAnAccessibleViewerAndRejectsUnsafeResponses`. It verifies an approved captioned photo and refusals for redirected, oversized, and incorrectly declared responses. Use `--friends photoanimation` and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_PHOTOANIMATION_FIXTURE_URL` for `testAnimatesAuthorizedGIFAndWebPOnlyWhileTheViewerIsActive`. That test observes GIF and WebP frames, background return, dismissal, and rejection of redirected or mismatched files.

Use a fresh `--friends photos` fixture and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_PHOTOZOOM_FIXTURE_URL` for `AchievementFriendsUITests/testPinchesAndPansTheAuthorizedPhotoWithoutRefetchingUntilForegroundReturn`. On a signed iPhone simulator the test pinches and pans the already authorized image, then returns from the background and verifies that only the foreground authorization causes another photo request.

For composition, run the fixture with `--friends photosend` and set `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_PHOTOSEND_FIXTURE_URL` for `AchievementFriendsUITests/testComposesOnlyTheConfirmedFixturePhotoAndPublishesTheExactCaptionReceipt`. Before running, generate the fixture PNG and add it only to the disposable simulator used by the signed test.

Use a fresh `--friends photosend` fixture, the same synthetic PNG, and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_EMOJI_FIXTURE_URL` for `AchievementFriendsUITests/testChoosesAToneVariantAndDeletesItInThePhotoCaptionWithoutSending`. The signed test selects caption text, replaces it with a skin-tone emoji, verifies Recent, deletes one composed character and keeps the staged attachment without sending it.

Use `--friends directblocklost` and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_DIRECTBLOCK_FIXTURE_URL` for `AchievementFriendsUITests/testBlocksOnlyTheSelectedDirectParticipantAfterCheckingTheLostReceipt`. The fixture checks for zero writes on cancel, one exact block, and read-only recovery after losing the response. The signed test verifies that the affected preview is masked and the same group remains available.

```sh
python3 -c 'import pathlib,runpy,sys; pathlib.Path(sys.argv[2]).write_bytes(runpy.run_path(sys.argv[1])["PHOTO_COMPOSE_PNG"])' native-apple/Integration/run-achievement-recap-fixture.py /private/tmp/moonfin-compose.png
xcrun simctl addmedia "$DISPOSABLE_MOONFIN_SIMULATOR" /private/tmp/moonfin-compose.png
```

The Files picker uses the same `--friends photosend` fixture on a separate instance. Pass its address as `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_PHOTOFILES_FIXTURE_URL` for `testSelectsOnlyTheNamedFilesImageAndKeepsItLocalUntilConfirmed`. On the disposable iPhone simulator, open Files once to initialize local storage. Before running the test, seed the named image.

```sh
python3 native-apple/Integration/seed-friends-files-fixture.py "$DISPOSABLE_MOONFIN_SIMULATOR" native-apple/Integration/run-achievement-recap-fixture.py
```

Run the fixture with `--friends messageedit` and set `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_MESSAGEEDIT_FIXTURE_URL` for `AchievementFriendsUITests/testEditsOnlyTheCurrentSendersRecentMessageAndKeepsItsAttachment`. It verifies the sender’s eligible message, zero writes on cancel, the exact edited caption, and retention of the original attachment. Use `--friends messagedelete` with `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_MESSAGEDELETE_FIXTURE_URL` for `testDeletesOnlyTheChosenOwnMessageAndItsPhotoAfterAConfirmedLostReceipt`. The fixture drops the response after deleting the exact selected own message, then verifies scoped history and no repeated write. Use `--friends messagereceipts` with `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_MESSAGERECEIPTS_FIXTURE_URL` for `testShowsSentAndSeenOnlyForMyMessagesWithoutReadingHistoryAgain`. It verifies both receipt formats in the existing history response. Use `--friends messagepoll` and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_MESSAGEPOLL_FIXTURE_URL` for `testRefreshesExplicitHistoryAndPausesWhileHiddenOrClosed`. It verifies authorized foreground updates and no background or unopened history reads. Use `--friends messageclear` and `TEST_RUNNER_MOONFIN_ACHIEVEMENT_FRIENDS_MESSAGECLEAR_FIXTURE_URL` for `testClearsEveryoneMessagesAndPhotosOnlyFromOpenHistoryAfterConfirmation`. It confirms the consequence on a disposable room and verifies that clearing did not repeat after the fixture dropped its response.

For `MoonfinNativeUITests/AchievementStatsUITests`, start independent fixtures with `--stats ready`, `--stats privacy`, `--stats empty`, and `--stats held`. Pass the printed variables with the `TEST_RUNNER_` prefix. The tests check the individual records, hourly chart, permitted aggregates, optional and missing routes, and reopening while a previous record response is held.

For `MoonfinNativeUITests/AchievementShopUITests`, use separate `--shop ready` and `--shop missing` fixtures and prefix their printed variables with `TEST_RUNNER_`. The first serves a disposable score bank and holds one exact power-up purchase until released. The second proves that a missing catalog keeps the loadout available.

Use `--shop activation` for the signed Loadout activation test. The disposable fixture holds the bodyless XP Boost request, provides a short server-timed effect, and primes Double Credit until the next watch. It verifies cancellation, stock, score bank, expiry without polling, and the automatic Streak Freeze behavior.

For `MoonfinNativeUITests/AchievementQuestUITests`, start three independent fixtures with `--quests ready`, `--quests held`, and `--quests disabled`. Pass their printed variables to Xcode with the `TEST_RUNNER_` prefix. The tests check the daily and weekly rows, delayed responses after reopening Achievements, and the absence of quest requests when the server disables them.

For the confirmed Quest reroll UI tests, start disposable fixtures with `--quests reroll` and `--quests reroll404`. Neither mode reaches a real server. The first fixture holds the daily POST for assertions, returns a replacement daily list, and refuses a weekly POST with HTTP 429. The second returns HTTP 404 while preserving the loaded quests.

## Native localization catalog

Run `python3 native-apple/Integration/update-native-localizations.py` after changing SwiftUI labels or updating Flutter translations. The script imports exact English literal matches into the native string catalog. Pass `--check` to verify the checked-in catalog.

## DVR series recording

Run `python3 native-apple/Integration/run-dvr-series-fixture.py jellyfin` and `python3 native-apple/Integration/run-dvr-series-fixture.py emby` separately. Set `TEST_RUNNER_MOONFIN_JELLYFIN_DVR_URL` and `TEST_RUNNER_MOONFIN_EMBY_DVR_URL` to the printed loopback URLs for `LiveTVSeriesRecordingUITests`. The fixtures cover series-specific episode choices, authenticated full-rule updates based on the latest server state, and existing recording and cancellation routes.

To verify persistence against a disposable Jellyfin 12.4 server, run the following after generating the native project. Docker must be running.

```sh
TMPDIR=/private/tmp python3 native-apple/Integration/run-live-jellyfin-dvr.py SIMULATOR_ID --result-bundle /private/tmp/MoonfinDVR.xcresult
```

The runner seeds a future XMLTV series and a local M3U tuner, signs in through the iPhone app’s DVR client, and compares the saved rule to its original server response. It shuts down Jellyfin before any scheduled program airs.

## Record while watching Live TV

Run `python3 native-apple/Integration/run-live-player-dvr-fixture.py jellyfin` and `python3 native-apple/Integration/run-live-player-dvr-fixture.py emby`. Set `TEST_RUNNER_MOONFIN_JELLYFIN_PLAYER_DVR_URL` and `TEST_RUNNER_MOONFIN_EMBY_PLAYER_DVR_URL` to their loopback URLs when running `LiveTVPlaybackRecordingUITests`.

Each fixture serves rolling HLS with authenticated Jellyfin or Emby DVR routes. It gives an active and a pending timer for the same airing, switches programs while fetching recording defaults, and verifies that recording actions preserve the playback session and close the tuner only when the player closes.

## Moonbase future-showing recording

Run `python3 native-apple/Integration/run-moonbase-complete-showing-fixture.py jellyfin` and `python3 native-apple/Integration/run-moonbase-complete-showing-fixture.py emby`. Set `TEST_RUNNER_MOONFIN_JELLYFIN_COMPLETE_SHOWING_URL` and `TEST_RUNNER_MOONFIN_EMBY_COMPLETE_SHOWING_URL` to their printed addresses for `MoonbaseCompleteShowingUITests`. The fixtures verify current-only and later-only choices, a later-showing conflict after the current timer starts, and refusal to write after the airing changes. Start a separate Jellyfin fixture and set `TEST_RUNNER_MOONFIN_JELLYFIN_GUIDE_LATER_URL` to verify the guide can record only the future showing while leaving the current airing unscheduled.

For the live test, pass a checkout of [Moonbase at ae1fde4](https://github.com/Moonfin-Client/Plugin/tree/ae1fde43697524b181e25409bd57732f0dff5692) to the disposable server runner. Run Docker and generate the native project first.

```sh
TMPDIR=/private/tmp python3 native-apple/Integration/run-live-moonbase-complete-showing.py SIMULATOR_ID --moonbase-source /path/to/Plugin --result-bundle /private/tmp/MoonfinCompleteShowing.xcresult
```

The runner builds Moonbase for Jellyfin 10.10.7 and supplies two synthetic XMLTV airings. It shuts down the server after the signed test confirms the later airing twice and verifies Jellyfin kept exactly one timer.

## Moonbase incomplete recordings

Run `python3 native-apple/Integration/run-moonbase-incomplete-recordings-fixture.py jellyfin` and `python3 native-apple/Integration/run-moonbase-incomplete-recordings-fixture.py emby`. Set `TEST_RUNNER_MOONFIN_JELLYFIN_INCOMPLETE_URL` and `TEST_RUNNER_MOONFIN_EMBY_INCOMPLETE_URL` to the printed addresses for `MoonbaseIncompleteRecordingsUITests`. The fixtures verify scoped DVR badges and confirmation of Keep as Complete for exactly one recording after the app rechecks the viewer’s permissions and the recording’s current state.

## Seasonal Home settings sync

Run `python3 native-apple/Integration/run-seasonal-home-settings-fixture.py` and set `TEST_RUNNER_MOONFIN_SEASONAL_HOME_SYNC_URL` to the printed address for `MoonbaseHomeSettingsUITests/testSeasonalPreferencesOptInAndRetryWithoutOverwritingOtherFields`. The signed iPhone test opts in per profile, pulls the server settings, encounters a concurrent revision, retries a single-field edit, and syncs the enabled seasonal row without changing the other Home rows.

## Moonbase linked Home row visibility

Run `python3 native-apple/Integration/run-home-row-visibility-fixture.py` and pass its printed loopback address as `TEST_RUNNER_MOONFIN_HOME_ROW_VISIBILITY_URL` to `MoonbaseHomeSettingsUITests/testLinkedVisibilityIsLocalUntilExplicitlyPublishedAndCanRecoverReadback`. Pass `--legacy-null` to verify publishing a hidden row from the older default-visible value. Both variants check the exact row, preservation of unrelated settings, and read-only recovery after a lost write confirmation.

## Moonbase linked Home row order

Run `python3 native-apple/Integration/run-home-row-order-fixture.py` and set `TEST_RUNNER_MOONFIN_HOME_ROW_ORDER_URL` to its printed loopback address for `MoonbaseHomeSettingsUITests/testLinkedOrderRemainsLocalUntilConfirmedAndRecoversWithoutASecondPost`. The signed iPhone test moves an exact row locally, confirms the separate publication, and checks that only the participating rows change slots. It verifies recovery with one recorded write.

## Moonbase peer order for linked Home rows

Run `python3 native-apple/Integration/run-home-row-peer-order-fixture.py` and pass the printed address as `TEST_RUNNER_MOONFIN_HOME_ROW_PEER_ORDER_URL` to `MoonbaseHomeSettingsUITests/testSyncReceivesCompletePeerOrderAndPreservesTheLocalMove`. The signed iPhone test uses the existing Moonbase sync action to exercise partial and fully verified peer layouts, then checks that a local Move Up survives a later peer change. The fixture records zero writes.

## Moonbase mixed built-in and linked Home row order

Run `python3 native-apple/Integration/run-home-row-mixed-order-fixture.py` and pass the printed address as `TEST_RUNNER_MOONFIN_HOME_ROW_MIXED_ORDER_URL` to `MoonbaseHomeSettingsUITests/testMixedOrderPublishesOwnedGenresAndLinkedRowWhileKeepingInheritedStudios`. The signed iPhone test verifies the exact Genres and linked row slots, preserves inherited and malformed rows, and recovers one lost confirmation without another write.

## Moonbase Continue Watching and Next Up order

Run `python3 native-apple/Integration/run-home-activity-order-fixture.py` and set `TEST_RUNNER_MOONFIN_HOME_ROW_ACTIVITY_ORDER_URL` to its printed loopback address for `MoonbaseHomeSettingsUITests/testMixedHomeOrderPublishesMergedActivityAsAnAdjacentPairAndRejectsStaleMode`. The test verifies atomic pair placement, rejection of a stale grouping value at the same revision, and recovery of one confirmed write without another POST.

## Moonbase incoming mixed Home row order

Run `python3 native-apple/Integration/run-home-row-peer-mixed-fixture.py` and pass its printed address as `TEST_RUNNER_MOONFIN_HOME_ROW_PEER_MIXED_URL` to `MoonbaseHomeSettingsUITests/testSyncReceivesOwnedMixedOrderAndKeepsADeliberateLocalMove`. The signed iPhone test checks the visible Home shelves after a partial response, an observed race, a fully verified peer order, and a deliberate local move. The fixture records zero companion writes.

## Moonbase activity grouping sync

Run `python3 native-apple/Integration/run-home-activity-setting-fixture.py` and pass its printed address as `TEST_RUNNER_MOONFIN_HOME_ACTIVITY_SETTING_URL` to `MoonbaseHomeSettingsUITests/testActivityGroupingSyncIsOptInAndPublishesOnlyAfterFreshConfirmation`. The signed iPhone workflow covers opt-in import, stale and revoked confirmations, and one exact authorized write that preserves the rest of the layout and other profiles.

## Moonbase incoming activity row order

Run `python3 native-apple/Integration/run-home-row-peer-activity-fixture.py` and pass its printed address as `TEST_RUNNER_MOONFIN_HOME_ROW_PEER_ACTIVITY_URL` to `MoonbaseHomeSettingsUITests/testSyncReceivesSplitAndGroupedActivityOnlyWithVerifiedProfileMode`. The signed iPhone workflow checks visible split and merged Home rows, inherited and stale grouping responses, and a subsequent local Move Down. The companion receives zero settings writes.

## Home Continue Listening

Run `python3 native-apple/Integration/run-home-listening-fixture.py` and pass the printed address as `TEST_RUNNER_MOONFIN_HOME_LISTENING_URL` to `MoonbaseHomeSettingsUITests/testOptInContinueListeningPagesAndResumesTheExactAudioTitle`. The signed iPhone test checks opt-in, the separate audio query, paging by the raw server offset, and existing native Music playback from the exact saved position.

## Federated Continue Listening

Run `python3 native-apple/Integration/run-federated-listening-fixture.py` and set `TEST_RUNNER_MOONFIN_FEDERATED_FIXTURE_URL` to the printed loopback address. Set `TEST_RUNNER_MOONFIN_FEDERATED_LISTENING=1` for `FederatedSearchUITests/testFederatedContinueListeningOpensTheCurrentBookmarkOnlyOnItsAuthorizedOrigin`. The signed iPhone and iPad test uses two origins with colliding audio IDs, checks PIN cancellation and a denied origin, and plays the newer bookmark from the exact authorized source.

## Home On Now

Run `python3 native-apple/Integration/run-home-on-now-fixture.py` and set `TEST_RUNNER_MOONFIN_HOME_ON_NOW_URL` to its printed address for `LiveTVChannelPickerUITests/testHomeOnNowRejectsChangedAndRevokedAiringsBeforeTuningTheExactChannel`. The signed test exercises the direct card tap, the separate Details action, a replaced airing, a revoked lineup, and real HLS playback through the exact current tuner.

## Live TV Home hub

Run `python3 native-apple/Integration/run-live-tv-home-fixture.py` and pass the printed address as `TEST_RUNNER_MOONFIN_LIVE_TV_HOME_URL` for `LiveTVChannelPickerUITests/testHomeLiveTVCompositeUsesAvailabilityAndTunesOnlyTheAuthorizedFavorite`. The signed iPhone test covers the bounded Edit Home checks, the bundled and standalone On Now placements, Guide and Home using the same channel order, and HLS playback through the exact authorized favorite.

## Settings search

Run `SettingsSearchUITests` on a signed iPhone simulator. Set `TEST_RUNNER_MOONFIN_ADMIN_BACKUPS_FIXTURE_URL` to the address printed by `python3 native-apple/Integration/run-admin-backups-fixture.py` to exercise the administrator and viewer profiles. The demo walkthrough covers playback, Home rows, and offline download destinations.

## Seasonal IMDb suggestions

Run `python3 native-apple/Integration/run-federated-search-fixture.py --seasonal-legacy-imdb` and set `TEST_RUNNER_MOONFIN_FEDERATED_FIXTURE_URL` and `TEST_RUNNER_MOONFIN_SEASONAL_LEGACY_IMDB_FIXTURE=1` for `FederatedSearchUITests/testSeasonalSuggestionsRecheckAccessAndRequestTheExactMovie`. The signed iPhone test checks sign-in, a blocklisted IMDb result, and the exact title and year fallback before requesting the movie. `--seasonal-suggestions` and `TEST_RUNNER_MOONFIN_SEASONAL_SUGGESTIONS_FIXTURE=1` exercise that test with the direct TMDB path.

## Live TV channel selection and favorites

Run `python3 native-apple/Integration/run-live-channel-picker-fixture.py jellyfin` and `python3 native-apple/Integration/run-live-channel-picker-fixture.py emby`. Set `TEST_RUNNER_MOONFIN_JELLYFIN_CHANNEL_FIXTURE_URL` and `TEST_RUNNER_MOONFIN_EMBY_CHANNEL_FIXTURE_URL` to their printed addresses for the signed iPhone channel-picker tests. Run a separate Jellyfin fixture with `--reject-close` and set `TEST_RUNNER_MOONFIN_FAILED_CHANNEL_CLOSE_URL` for the tuner refusal case.

The fixtures serve rolling HLS and require authenticated favorite mutations. They check that each successful switch reports stop and closes the old tuner before requesting the next channel, and that a refused tuner closure leaves the next tuner unopened. A stop report identifies the playback session and the separate close request releases the shared tuner exactly once.

For signed player ordering, start a fresh Jellyfin fixture with `--player-order iphone` and use its printed address as `TEST_RUNNER_MOONFIN_LIVE_TV_PLAYER_ORDER_IPHONE_URL` for `LiveTVChannelPickerUITests/testPlayerPickerReordersConfirmedFavoritesAndKeepsTheCurrentChannel`. For Apple TV, use a separate `--player-order tvos` fixture with `TEST_RUNNER_MOONFIN_LIVE_TV_PLAYER_ORDER_TV_URL` and set `TEST_RUNNER_MOONFIN_LIVE_TV_PLAYER_ORDER_SEED=1`. Run the hosted `testSeedAppleTVPlayerChannelOrderAccount` followed by the UI test `testSiriRemoteUsesGuideOrderAndFocusesTheCurrentChannelAcrossThePicker` in the same signed run.

## Apple TV channel carousel

Run `python3 native-apple/Integration/run-live-channel-picker-fixture.py jellyfin` and set `TEST_RUNNER_MOONFIN_LIVE_TV_CAROUSEL_URL` to its printed address. With `TEST_RUNNER_MOONFIN_LIVE_TV_CAROUSEL_SEED=1`, run `MoonfinNativeTVTests/LiveTVChannelPickerTests` and `MoonfinNativeTVUITests/LiveTVChannelPickerUITests` on the same signed Apple TV simulator with parallel testing disabled. The Siri Remote test uses the current and upcoming programs and authenticated logo artwork, opens the full channel list, and checks that browsing, Back, and selecting the current channel leave the tuner alone. Selecting a different channel must close the old tuner before opening the new one.

## In-player Live TV program guide

Run `python3 native-apple/Integration/run-live-channel-picker-fixture.py jellyfin` and set `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_URL` to its printed address for `LiveTVChannelPickerUITests/testPlayerGuideShowsCurrentAndNextRejectsAChangedAiringAndRetunes`. The test checks current and upcoming programs over a rolling stream and samples changing pixels in the in-player preview. It checks that activating the preview returns to the same tuner. The fixture changes the active program after the viewer opens its details and verifies that no old recording is submitted. It then checks the acknowledged tuner handoff and the replacement channel’s preview.

For the signed iPhone channel-only action, use a fresh Jellyfin fixture with `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_WATCH_URL` for `LiveTVChannelPickerUITests/testPlayerGuideUpcomingAiringWatchesTheExactAuthorizedLiveChannel`. It checks the exact current and upcoming actions, a revoked lineup, and returning to the playing channel without an extra tune.

For future-airing cancellation, run a fresh Jellyfin fixture with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CANCEL_URL` for `LiveTVChannelPickerUITests/testGuideCancelsOnlyTheExactAuthorizedFutureAiringTimer`. The signed test checks confirmation, stale timer and lineup rejection, the exact single-timer DELETE, and the active tuner lifecycle.

For guide favorites, run a fresh Jellyfin fixture and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_FAVORITE_URL` for `LiveTVChannelPickerUITests/testGuideFavoriteConfirmsItsExactChannelWithoutTuningOrReplaying`. The signed test checks exact channel identity, read-only recovery from an unconfirmed write, updated picker order, and continued playback.

For the mobile guide filters, run a fresh Jellyfin fixture with `--guide-filter` and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_FILTER_URL` for `LiveTVChannelPickerUITests/testGuideFiltersConfirmedFavoritesAndKeepsThePlayingChannel`. The fixture records exact guide windows and verifies confirmed favorite changes, revoked channels, and an uninterrupted active tuner.

For the mobile guide program categories, run a Jellyfin fixture with `--guide-categories` and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CATEGORIES_URL` for `LiveTVChannelPickerUITests/testGuideMoviesAndSeriesKeepFilteredCellsDistinctFromEmptySlots`. This supplies exact movie and series flags and an explicitly non-movie title named Movie Marathon. It records the unchanged guide window and both explicit channel handoffs.

For the remaining guide categories, use a Jellyfin or Emby fixture with `--guide-extra-categories`. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_EXTRA_CATEGORIES_URL` and, for Emby, `TEST_RUNNER_MOONFIN_LIVE_GUIDE_EXTRA_CATEGORIES_PROVIDER=emby` before running `LiveTVChannelPickerUITests/testPlayerGuideProviderCategoriesKeepTheCurrentChannelPlaying`. The fixture supplies exact Premiere, Sports, News, and Kids flags and checks the playing tuner while the native filter shows only eligible channels.

For the standalone portrait guide layout, start two Jellyfin fixtures with `--guide-now-next-profile first` and `--guide-now-next-profile second`. Set `TEST_RUNNER_MOONFIN_GUIDE_NOW_NEXT_FIRST_URL` and `TEST_RUNNER_MOONFIN_GUIDE_NOW_NEXT_SECOND_URL` to their respective loopback addresses and run `LiveTVChannelPickerUITests/testStandalonePortraitGuideDefaultsToNowAndNextAndRemembersGridPerProfile`. The fixtures use the same provider channel IDs on separate authorized origins. The case verifies the default Now and Next list, the saved timeline choice, a removed channel, and explicit live playback without changing the in-player guide layout.

For standalone guide date selection, use a Jellyfin fixture with `--guide-date` and pass its loopback address as `TEST_RUNNER_MOONFIN_LIVE_GUIDE_DATE_URL`. Run `LiveTVChannelPickerUITests/testStandaloneGuideCalendarConfirmsOneExactWindowAndCancellationDoesNotTune` to verify the native calendar, the unchanged window after cancellation, the precise future window after confirmation, and the separate in-player guide.

For standalone All-guide paging, start the Jellyfin fixture with `--guide-paging`, and pass its loopback address as `TEST_RUNNER_MOONFIN_LIVE_GUIDE_PAGING_URL`. Run `LiveTVChannelPickerUITests/testStandaloneAllGuideLoadsOnlyTheAuthorizedPrefixAndPagesAsYouScroll`. The fixture verifies both exact 50-channel requests on a 105-channel lineup, no request for the last five while still browsing the second page, and a fresh first page on a new schedule window. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_PAGING_MODE=grid` to run the same case against the Grid.

Use the same `--guide-paging` fixture with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_NOW_URL` for `LiveTVChannelPickerUITests/testStandaloneGridNowReturnsToTheLiveEdgeWithoutReloadingTheSameWindow`. Use a portrait iPhone or iPad mini so the complete schedule does not already fit. The test scrolls to later channel rows and pans the programmes, checks that the time header stays vertically visible and follows programme times horizontally, opens the exact visible programme details, and verifies both the same-window Now scroll and the exact Later and live windows with no tuning. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_NOW_PROVIDER=emby` with an Emby fixture or `TEST_RUNNER_MOONFIN_LIVE_GUIDE_NOW_RTL=1` to run the same time and programme gestures in Arabic.

For pinned standalone Grid channels, use the `--standalone-guide-gap` fixture with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CHANNEL_RAIL_URL` and a portrait iPhone or iPad mini. Run `LiveTVChannelPickerUITests/testStandaloneGridPinsChannelNamesWhileProgrammesScrollAndWatchesTheExactChannel` to verify physical programme movement, both aligned channel names, exact programme details and explicit Beta HLS playback with one tuner. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CHANNEL_RAIL_PROVIDER=emby` with an Emby fixture or `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CHANNEL_RAIL_RTL=1` to run the gesture and hit-testing in Arabic with right-to-left layout.

For selective Favorites, use `--guide-favorites-paging` and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_FAVORITES_PAGING_URL`. Run `LiveTVChannelPickerUITests/testStandaloneGuideFavoritesLoadsOnlyTheMissingConfirmedOffPageChannel`. The 105-channel fixture confirms favorite channels 7 and 103, so only channel 103 needs a programme request when Favorites first opens. Returning to All and Favorites preserves the already loaded rows. The same optional Grid argument applies.

For the standalone local Premiere filter, use `--guide-premiere-paging` and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_PREMIERE_PAGING_URL`. Run `LiveTVChannelPickerUITests/testStandalonePremierePagesAuthoritativeRawRowsAndTunesOnlyTheConfirmedChannel` to verify the cached All prefix, bounded ordinary schedule pages, the actual gap beside a filtered airing, and exact Alpha tuner authorization. The fixture initially revokes Alpha before an attempted selection, then restores the channel for real HLS playback. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_PREMIERE_PAGING_PROVIDER=emby` for a fixture started with `emby`.

For the standalone Jellyfin Movies filter, run `python3 native-apple/Integration/run-live-guide-movies-fixture.py` and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_URL` to its printed address. Run `LiveTVChannelPickerUITests/testStandaloneMoviesGuideUsesCappedAuthenticatedSearchAndKeepsVerifiedGaps` to check the exact 200-channel flagged batches, raw schedule coverage for confirmed matches, filtered cells and genuine gaps, and reuse of the first All page. The fixture records every read and rejects attempts to open a tuner.

To verify the unsupported or denied filter response, add `--movie-filter-status 400` or `--movie-filter-status 403`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_FILTER_STATUS` to the matching code, and run `LiveTVChannelPickerUITests/testStandaloneMoviesGuideFallsBackOnlyForAnExplicitUnsupportedFilter` with the fresh fixture address.

For Emby Movies, start the same fixture with `--provider emby` and add `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_PROVIDER=emby`. The existing standalone Movies and unsupported/denied checks then require the documented GET query shape on every Emby request. The fixture checks the exact bounded fragments of each candidate batch, rejects a mismatched-channel response from the wrong fragment, and returns the requested unsupported or denied status on the second fragment.

To verify supersession during that Emby read, add `--hold-first-movie-fragment`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_SUPERSEDE=1`, and run `LiveTVChannelPickerUITests/testStandaloneEmbyMoviesStopsFetchingWhenTheFilterIsSuperseded`. The fixture completes the first response after the user returns to All, so the test can verify exactly which reads are still allowed when Movies opens again.

For the standalone Jellyfin category matrix, add `--category-matrix` to the same fixture. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CATEGORY_MATRIX_URL` to its printed address and run `LiveTVChannelPickerUITests/testStandaloneJellyfinGuidePagesExactSeriesSportsNewsAndKidsFlags`. The fixture verifies each exact request flag, distinct off-page rows, Series continuation, the local Premiere route and no tuner activity. To include a Sports authorization error in this sequence, add `--denied-filter IsSports` and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MATRIX_DENIED_SPORTS=1`. The next category must still use its own authorized filter.

For the same Emby category matrix, add `--provider emby`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_CATEGORY_MATRIX_PROVIDER=emby`, and run `LiveTVChannelPickerUITests/testStandaloneEmbyGuidePagesExactSeriesSportsNewsAndKidsFlags`. The documented GET query splits long lists and verifies each exact fragment, including the local Premiere schedule. The Sports denial in this mode arrives on the second fragment so the test can check the first fragment is discarded and News and Kids remain independently scoped.

For guide gaps, use a fresh Jellyfin fixture with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_GAP_URL` for `LiveTVChannelPickerUITests/testEmptyGuideCellWatchesOnlyItsExactAuthorizedChannel`. The signed test checks empty schedule cells, an unauthorized or replaced channel, and one ordered switch to the restored channel.

For a standalone guide's genuine No Program cell, use `--standalone-guide-gap` and `TEST_RUNNER_MOONFIN_LIVE_GUIDE_STANDALONE_GAP_URL` with `LiveTVChannelPickerUITests/testStandaloneGenuineGuideGapWatchesOnlyItsConfirmedChannel`. It checks the labeled action, revocation, a replacement with a different channel ID, and the exact restored Beta tune and shutdown over rolling HLS. For the Emby fixture, add `TEST_RUNNER_MOONFIN_LIVE_GUIDE_STANDALONE_GAP_PROVIDER=emby`.

For Apple TV, run the same fixture and use `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_TV_URL` with `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_TV_SEED=1`. Run the hosted `testSeedAppleTVPlayerGuideAccount` followed by the signed UI `testSiriRemoteGuideShowsMovingVideoAndKeepsOneTunerUntilRetune` in the same simulator run. The UI test captures moving pixels before and after the Siri Remote retune and verifies that using Select and Back keeps the original tuner active.

For standalone Apple TV programme details, run `run-live-channel-picker-fixture.py jellyfin --standalone-guide-focus` or its `emby` counterpart. Use the TV fixture URL and hosted seed above, `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_STANDALONE_FOCUS=1`, and `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_TV_PROVIDER=emby` for Emby. Run `testSiriRemoteStandaloneGuideShowsAuthorizedFocusDetailsBeforeExplicitTune`. It verifies the exact current and future focus metadata, full visible captions, removal of stale details by Favorites and renewed lineup scope, cached authorized reads during browsing, and one explicit Alpha playback and close.

For standalone Apple TV directional guide focus, use `run-live-channel-picker-fixture.py jellyfin --standalone-guide-top-edge` or its `emby` counterpart with the dedicated TV URL and hosted seed above. Set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_STANDALONE_TOP_EDGE=1` and the provider flag if using Emby. Run `testSiriRemoteStandaloneGuideUpFromLaterAiringReachesGuideControls`. The fixture fixes the later column's position. The signed test checks Up between channel rows at the same time, Up into the guide date controls and then filters, Favorites, explicit Back, and zero tuner activity.

For standalone Apple TV focused programme Primary artwork, run `run-live-channel-picker-fixture.py jellyfin --standalone-guide-artwork` or its `emby` counterpart. Seed the dedicated TV account with the existing URL flags, use the Emby provider flag for that server, and set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_STANDALONE_ARTWORK=1`. `testSiriRemoteStandaloneGuideArtworkKeepsOnlyTheFocusedAuthorizedPrimary` verifies the recognizable four-color image, stale delayed reply cancellation, no request for an empty cell, rejection of mismatched programme metadata and a redirect, and no tuner activity.

For the Apple TV guide Sort control, add `--guide-sort` and run `testSiriRemoteGuideShowsFullSortCaptionAndSortsWithoutRetuning` after the same hosted seed. Its channel names and numbers produce distinct orders. The test recognizes the full visible Sort caption, drives the native menu with the Siri Remote, confirms the order when reopening the guide, and checks the single authorized retune from Alpha to Beta.

For Apple TV in-player All/Favorites, use `--guide-tv-favorites` and run `testSiriRemoteGuideFiltersConfirmedFavoritesAndKeepsThePlayingChannel` after the same hosted seed. Only Beta is a favorite, so the fixture can verify Alpha stays playing while its row is hidden, test revocation of Beta, and allow one explicit restored Beta retune. To verify selective loading on standalone Apple TV, use `--guide-favorites-paging` with the same seed and `testSiriRemoteStandaloneFavoritesLoadsOnlyTheConfirmedOffPageChannel`. Channel 007 is cached from All and 103 is an authorized off-page favorite. Siri Remote focus then continues to channel 051 in All after loading the next authorized page.

For standalone Apple TV Jellyfin Movies, use `run-live-guide-movies-fixture.py` with the same hosted seed and run `testSiriRemoteStandaloneMoviesLoadsAuthorizedPagesAndKeepsVerifiedGaps`. It verifies the capped exact IsMovie reads, raw backfill, cached All, verified gaps and a single destination for explicit playback. That fixture intentionally denies tuner requests. With `--movie-filter-status 403`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_FILTER_STATUS=403` and run `testSiriRemoteStandaloneMoviesDoesNotBroadenAnAuthorizationFailure`. For an actual signed HLS tune after a filtered cell selection, use the Live TV channel-picker fixture with `--guide-categories`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_HLS=1` and run `testSiriRemoteStandaloneMoviesOnlyTunesTheSelectedFilteredCell`.

For standalone Apple TV Jellyfin Series, add `--category-matrix` to the same sparse fixture and run `testSiriRemoteStandaloneSeriesLoadsAuthorizedPagesAndKeepsVerifiedGaps` with the existing hosted seed. To exercise a denied typed read, additionally pass `--denied-filter IsSeries`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_SERIES_FILTER_STATUS=403`, and run `testSiriRemoteStandaloneSeriesDoesNotBroadenAnAuthorizationFailure`. For real HLS from a filtered cell in Series, use the channel-picker fixture with `--guide-categories`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_SERIES_HLS=1`, and run `testSiriRemoteStandaloneSeriesOnlyTunesTheSelectedFilteredCell`.

For standalone Apple TV Jellyfin Genres, use the same hosted seed and `run-live-guide-movies-fixture.py --category-matrix` with `testSiriRemoteStandaloneGenresUseExactJellyfinFlagsAndPreserveTheGuide`. It checks native menu focus, three exact flags, raw matched schedules and the selected caption while the guide has focus. For an isolated Sports permission denial, add `--denied-filter IsSports`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_GENRES_DENIED=1`, and run `testSiriRemoteStandaloneGenresKeepAuthorizationFailureScopedToSports`. For the signed exact News slot tune, use `--guide-extra-categories` with the rolling channel-picker HLS fixture, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_GENRES_HLS=1`, and run `testSiriRemoteStandaloneGenresOnlyTunesTheExplicitlySelectedNewsCell`.

For standalone Apple TV Jellyfin Premiere, use the rolling channel-picker fixture with `--guide-premiere-paging`, the standard Apple TV hosted seed, and `testSiriRemoteStandalonePremierePagesRawRowsAndTunesOnlyTheConfirmedChannel`. The fixture rejects typed guide requests for this route. The test checks the 50-channel raw pages, explicit provider premiere and repeat fields, actual guide gaps, denied tuner access after Alpha is revoked, and real Alpha HLS after the exact channel is restored and selected.

For standalone Apple TV Emby Premiere, use `run-live-channel-picker-fixture.py emby --guide-premiere-paging`, the Apple TV hosted seed, and `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_TV_PROVIDER=emby`. Run `testSiriRemoteStandaloneEmbyPremierePagesRawRowsAndTunesOnlyTheConfirmedChannel` to verify ordinary 50-ID reads, exact premiere, repeat and new flags, the genuine empty schedule slot, revocation before tuning, and authorized HLS only after an explicit Siri Remote selection. The same `emby` rolling fixture drives the iPhone selector when `TEST_RUNNER_MOONFIN_LIVE_GUIDE_PREMIERE_PAGING_PROVIDER=emby` is set with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_PREMIERE_PAGING_URL`.

For standalone Apple TV Emby Movies, use `run-live-guide-movies-fixture.py --provider emby` and the same hosted TV seed with `TEST_RUNNER_MOONFIN_LIVE_PLAYER_GUIDE_TV_PROVIDER=emby`. Run `testSiriRemoteStandaloneEmbyMoviesLoadsAuthorizedPagesAndKeepsVerifiedGaps` for exact authenticated GET fragments, the matching raw schedule, continuation, and cached All. Use `--movie-filter-status 400` or `403` with the corresponding `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_FILTER_STATUS` and `testSiriRemoteStandaloneEmbyMoviesFallsBackOnlyForAnUnsupportedFilter` to check final-fragment fallback or denial. For real HLS after explicit selection, launch `run-live-channel-picker-fixture.py emby --guide-categories`, set `TEST_RUNNER_MOONFIN_LIVE_GUIDE_MOVIES_HLS=1`, and use `testSiriRemoteStandaloneEmbyMoviesOnlyTunesTheSelectedFilteredCell`.

For standalone Apple TV Emby Series, Sports, News, and Kids, add `--category-matrix` to the Emby sparse guide fixture and keep the Emby TV hosted seed. Run `testSiriRemoteStandaloneEmbySeriesLoadsAuthorizedPagesAndKeepsVerifiedGaps` and `testSiriRemoteStandaloneEmbyGenresUseExactFlagsAndPreserveTheGuide`. The first tests continuation and genuine guide gaps. The second checks the visible menu, exact typed GET fragments for each choice, the active caption after focus moves into the guide, and the cached All path. Use `--unsupported-filter IsSeries` or `--denied-filter IsSeries` with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_SERIES_FILTER_STATUS=400` or `403` for `testSiriRemoteStandaloneEmbySeriesFallsBackOnlyForAnUnsupportedFilter`. Use `--denied-filter IsSports` and `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_GENRES_DENIED=1` for `testSiriRemoteStandaloneEmbyGenresKeepsAuthorizationFailureScopedToSports`. For actual Emby HLS, run `--guide-categories` with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_SERIES_HLS=1` or `--guide-extra-categories` with `TEST_RUNNER_MOONFIN_LIVE_GUIDE_TV_GENRES_HLS=1` in the separately seeded rolling channel-picker fixture and select the corresponding Emby Series or News TV test.

For the Apple TV focus header, run the same Jellyfin fixture with `--guide-focus` and the guide TV URL and seed variables above. Run `testSiriRemoteGuideShowsTheFocusedChannelAndAiringWithoutTuning` to check the visible title, local time, episode and overview separately from the still-playing miniature and tuner lifecycle.

## Live TV bitrate

Run `python3 native-apple/Integration/run-live-jellyfin-bitrate.py <simulator-id> --result-bundle <new-result.xcresult>` with Docker and FFmpeg. It starts a disposable authorized Jellyfin server with a single M3U tuner, then verifies HLS playback, the selected bitrate, Automatic, and a single Stop and Close per session.

Run `run-live-hls-fixture.py` and set `TEST_RUNNER_MOONFIN_LIVE_HLS_FIXTURE_URL` to its printed address for the native rolling HLS and strict Emby checks in `LiveStreamingQualityTests`.
## Chromecast sender fixture

Run `python3 native-apple/Integration/run-chromecast-fixture.py` and set `TEST_RUNNER_MOONFIN_NATIVE_TRACK_FIXTURE_URL` to the printed URL and `TEST_RUNNER_MOONFIN_TEST_CHROMECAST=1`. Run `NativeMediaTrackUITests/testGoogleCastNegotiatesAndControlsTheExplicitReceiver` in a Debug build. The disposable Jellyfin fixture checks the Cast receiver profile, playable media address, receiver commands, and return to the same local playback session. It also verifies that Jellyfin playback reports belong to the local session. The app uses the loopback test adapter for this case.

Run `python3 native-apple/Integration/run-plex-chromecast-fixture.py` and pass the printed address in `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_URL`. Use `TEST_RUNNER_MOONFIN_PLEX_HOME_ACTIVITY_SEED=1` for `PlexTests/testSeedTheSyntheticPlexHomeActivityProfile`, then set `TEST_RUNNER_MOONFIN_PLEX_CHROMECAST=1` for `NativeMediaBarUITests/testPlexChromecastUsesItsConfirmedEncoderAndPreservesLocalPlayback` on the same simulator. The fixture checks the receiver’s Plex capabilities, exact encoder decision and cleanup, token-only media URL, and the return to the same local Plex session.

Run `python3 native-apple/Integration/run-silo-chromecast-fixture.py --media /path/to/synthetic.mp4` for `SiloPlaybackUITests/testSiloChromecastOwnsItsSourceClockAndPlaybackLease`. Use an MP4 of at least 60 seconds and set `TEST_RUNNER_MOONFIN_SILO_CHROMECAST_FIXTURE_URL` to the printed address. The fixture checks Silo PIN scope, the receiver's token-only media URL, local Stop before remote reports, and the receiver's source-time progress and Stop.

Start a fresh fixture with `MOONFIN_SILO_FIXTURE_REFUSE_LOCAL_STOP=1` and set `TEST_RUNNER_MOONFIN_SILO_CHROMECAST_REFUSAL_FIXTURE_URL` for `SiloPlaybackUITests/testSiloChromecastAbortsOnRefusedLocalStopAndTheTitleCanPlayAgain`. This case verifies that a refused local Stop releases the candidate receiver session without a resume sample and permits starting the title again.
