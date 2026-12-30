# Native Apple parity verification

Use the [parity roadmap](PARITY-ROADMAP.md) for current priorities, status, and remaining work. Use this guide to find the Swift tests for a Flutter behavior, select the smallest verification run, and identify the evidence it needs.

The [pinned Flutter source](https://github.com/solowalker27/Moonfin-Core/tree/fa455bc06a1ace3f6ee96cb7c512be33ce288489) supplies the functional reference. The Swift tests exercise the equivalent behaviors through platform-native controls, accessibility trees, and provider requests.

## Test translation

Paths in the Flutter column are relative to the functional reference. The native column gives entry points in the [Swift test targets](Tests/) and [signed UI test targets](UITests/). The integration guide gives the arguments and environment for tests that require a live provider or loopback fixture.

| Flutter reference | Native acceptance |
| --- | --- |
| `test/ui/setup_wizard_gate_test.dart`, `test/ui/setup_wizard_screen_test.dart`, `test/ui/widgets/bottom_nav/bottom_navbar_test.dart`, `test/ui/widgets/bottom_nav/bottom_nav_model_test.dart` | Fresh launch reaches Home after Skip. Home, Libraries, Search, Settings, and Downloads are reachable through the native iPhone and iPad destinations. See [MoonfinUITests](UITests/MoonfinUITests.swift). |
| `test/auth/server_repository_idn_test.dart`, `packages/server_jellyfin/test/jellyfin_items_api_test.dart`, `packages/server_emby/test/emby_items_api_test.dart` | Normalize server addresses, preserve proxy paths, authorize the right user and device, decode items, and page results. See [ShellTests](Tests/ShellTests.swift), [CatalogTests](Tests/CatalogTests.swift), and [EmbyConnectTests](Tests/EmbyConnectTests.swift). |
| `test/ui/library_browse_grid_focus_test.dart`, `test/ui/navigation/item_destination_test.dart`, `test/ui/widgets/local_search_field_test.dart`, `test/ui/screens/search/search_late_people_test.dart` | Opening a library card or search result reaches the exact title. Siri Remote focus reaches the featured title and stays usable when search replies arrive late. See [MoonfinUITests](UITests/MoonfinUITests.swift) and [FederatedSearchUITests](UITests/FederatedSearchUITests.swift). |
| `test/ui/widgets/focus/context_action_hide_resume_test.dart`, `test/ui/widgets/focus/context_action_home_dismissals_test.dart` | Hide and restore the intended title or series in Continue Watching while preserving resume. See [HomeVisibilityTests](Tests/HomeVisibilityTests.swift) and [HomeVisibilityUITests](UITests/HomeVisibilityUITests.swift). |
| `test/ui/widgets/quick_connect_code_dialog_test.dart` | Validate the six-digit code, dismiss the entry cleanly, and show fixture approval. See [ShellTests](Tests/ShellTests.swift) and [MoonfinUITests](UITests/MoonfinUITests.swift). |
| `test/ui/screens/downloads/downloads_home_test.dart`, `test/offline/download_catalog_test.dart`, `test/offline/download_subtitle_repair_test.dart` | Show the empty state, open the saved file and its version's captions, and recover interrupted transfers. See [OfflineDownloadEditionUITests](UITests/OfflineDownloadEditionUITests.swift), [DownloadCatalogTests](Tests/DownloadCatalogTests.swift), and [BackgroundDownloadsTests](Tests/BackgroundDownloadsTests.swift). |
| `test/ui/screens/detail/modern_phone_play_label_test.dart`, `test/ui/navigation/playback_launcher_test.dart`, `test/ui/navigation/player_routes_test.dart` | Play from a clearly labeled action and return to the same Details via touch Close or Siri Remote Menu. Check that the phone's actions hide and return with the native transport. See [MoonfinUITests](UITests/MoonfinUITests.swift) and [PlaybackChromeUITests](UITests/PlaybackChromeUITests.swift). |
| `test/util/season_queue_context_test.dart`, `test/playback/appletv_prompt_controller_test.dart` | Preserve episode order and inline specials. Exercise manual item selection and Next Up choices in the player. See [PlaybackQueueTests](Tests/PlaybackQueueTests.swift) and [PlaybackEpisodeBrowserUITests](UITests/PlaybackEpisodeBrowserUITests.swift). |
| `test/playback/next_up_air_date_test.dart`, `test/data/upcoming_episode_reminder_test.dart`, `test/preference/detail_metadata_layout_test.dart` | Resolve the immediate successor in the correct series, handle local midnight and verify the upcoming card's dismissal, reminder and delayed-response behavior. See [PlaybackUpcomingEpisodeTests](Tests/PlaybackUpcomingEpisodeTests.swift) and [PlaybackEpisodeBrowserUITests](UITests/PlaybackEpisodeBrowserUITests.swift). |
| `test/offline/smart_download_planner_test.dart`, `test/offline/remove_watched_planner_test.dart`, `test/offline/offline_progress_sync_test.dart` | Persist subscriptions, replace watched downloads, protect kept or active files, reconcile bookmarks, and retry uploads for the correct account. See [SmartDownloadsTests](Tests/SmartDownloadsTests.swift), [SmartDownloadStorageTests](Tests/SmartDownloadStorageTests.swift), and [OfflineProgressUploadTests](Tests/OfflineProgressUploadTests.swift). |
| `packages/server_plex/test/plex_items_api_test.dart`, `packages/server_plex/test/plex_playback_api_test.dart` | Verify link-code headers, server selection, catalog decoding, media parts, universal HLS and timeline reports. See [PlexTests](Tests/PlexTests.swift), [PlexMultipartTests](Tests/PlexMultipartTests.swift), and [LivePlexPlaybackTests](Tests/LivePlexPlaybackTests.swift). |
| `test/playback/edl_playback_policy_test.dart`, `test/playback/jellyfin_edl_service_test.dart`, `test/playback/playback_manager_edl_test.dart` | Parse edit decisions, apply cuts, commercials and mute, and use the authorized version's export and original source clock. See [PlaybackTests](Tests/PlaybackTests.swift), [PlaybackNavigationTests](Tests/PlaybackNavigationTests.swift), and [LiveJellyfinPlaybackTests](Tests/LiveJellyfinPlaybackTests.swift). |
| `test/livetv/guide_episode_titles_test.dart`, `test/livetv/guide_past_program_test.dart`, `test/livetv/guide_window_test.dart` | Verify episode labels, guide windows and tuning eligibility. See [LiveTVGuideTests](Tests/LiveTVGuideTests.swift) and [LiveTVPlayerGuideTests](Tests/LiveTVPlayerGuideTests.swift). |
| `test/ui/screens/admin/admin_dashboard_screen_test.dart` and the Jellyfin and Emby admin API tests | Check administrator policy, dashboard and task results, and authorized device, user, key, library, and plugin operations. See [ServerAdministrationTests](Tests/ServerAdministrationTests.swift) and the `Administration*Tests` in the test targets. |
| `test/data/services/recommendation_scoring_test.dart`, `test/data/services/recommendation_filler_test.dart` | Score eligible items, preserve saved settings, and enable the recommendation row. See [HomeRecommendationTests](Tests/HomeRecommendationTests.swift). |
| `test/syncplay/sync_correction_policy_test.dart` and the Flutter SyncPlay provider tests | Verify group messages, queue occurrences, scheduled commands, drift, reconnect and repeat. See [SyncPlayTests](Tests/SyncPlayTests.swift), [SyncPlayQueueTests](Tests/SyncPlayQueueTests.swift), and [SyncPlayDriftTests](Tests/SyncPlayDriftTests.swift). |

## Feature inventory

The [feature inventory](PARITY-INVENTORY.md) maps platform and provider coverage. The [parity roadmap](PARITY-ROADMAP.md) tracks active work and release priorities.

## Recent acceptance coverage

Find the exact runner, selectors, fixture settings, and expected evidence by scenario in the [integration guide](Integration/README.md). For earlier scenario receipts and signed-run counts, see the [archived acceptance matrix](https://github.com/solowalker27/Moonfin-Core/blob/9cbf35c1806a9831430c8a7d65837df804f5bd81/native-apple/PARITY.md#recent-acceptance-coverage) or run `git log --follow -p -- native-apple/PARITY.md`.

## Verification criteria

- Verify the exact platform, provider, viewer and affected behavior. For navigation, exercise the native input and check the destination and return focus. Include the affected device form factor for toolbar, pane and focus changes.
- For Jellyfin playback, identify the authorized item and source, Direct Play or the negotiated HLS rendition, and the original source position after edits. Cover the relevant missing or refused route and the applicable session and encoder cleanup.
- Match the evidence to the claim. For a rendered caption, inspect the actual cue or bitmap pixels. For a selected audio track, measure the decoded signal on the approved rendition. For a provider write, check the request and read back the affected server state.
- Keep the source revision, simulator or device and OS, fixture and provider version, test selectors, outcome and skipped cases with the receipt. Keep the result bundle and the relevant screenshots or server chronology until the result is reviewed. Device-only capabilities require a matching device or receiver.

## Simulator verification

Use Xcode 27 or later and an installed runtime appropriate to the change. The shared `MoonfinNative` scheme runs iPhone and iPad tests. Use `MoonfinNativeTV` and the TV test targets for Apple TV. See the [native build instructions](README.md#test) for project setup and optional projects.

Run a complete feature set through its affected selectors. A details or settings change can use the corresponding native or fixture UI test. A transport change can use an exact playback selector with the relevant provider fixture. Run a setup seeder when the fixture calls for one.

From the repository root, use `xcrun simctl list devices available` to choose the exact simulator. For a scoped EDL contract check on iPhone or iPad, replace `SIMULATOR_UDID` with its identifier.

```sh
xcodebuild test -project native-apple/MoonfinNative.xcodeproj \
  -scheme MoonfinNative -destination 'id=SIMULATOR_UDID' \
  -parallel-testing-enabled NO \
  -only-testing:MoonfinNativeTests/PlaybackTests/testEDLExportUsesBasePathActiveAuthorizationAndSelectedVersion
```

For the server-free Apple TV Siri Remote entry and return check, select the Apple TV simulator.

```sh
xcodebuild test -project native-apple/MoonfinNative.xcodeproj \
  -scheme MoonfinNativeTV -destination 'id=SIMULATOR_UDID' \
  -parallel-testing-enabled NO \
  -only-testing:MoonfinNativeTVUITests/MoonfinUITests/testAppleTVRemoteOpensAndClosesFeaturedPlayback
```

When a runner takes paths, give each run fresh locations for DerivedData, the `.xcresult`, and any fixture receipt. Read XCTest pass, fail and skip totals with `xcrun xcresulttool get test-results summary --path RESULT.xcresult`. Follow the [simslim profile instructions](Integration/README.md#simulator-background-services) to verify the exact test simulator before running and retire the disposable device, server and build data afterward.

| Platform | Verification entry points |
| --- | --- |
| iPhone | Use the [stock library Browse and Search runner](Integration/README.md#iphone-jellyfin-library-browse-search), [title and in-player Episode fixtures](Integration/README.md#episodes-during-playback), and [touch controls after Playback Info](Integration/README.md#iphone-touch-controls-after-playback-info). |
| Apple TV | Use the [Search categories and focus checks](Integration/README.md#jellyfin-search-categories-on-apple-tv), [native chapter controls](Integration/README.md#apple-tv-standalone-movie-chapter-controls), [External Subtitles](Integration/README.md#apple-tv-external-subtitles), and [Playback Timeline](Integration/README.md#apple-tv-playback-timeline). Use the viewer seed when documented. |
| iPad | Use `MoonfinNative` on an iPad destination. Run the affected navigation, keyboard or download test on the tablet. For device-dependent playback, use the [Picture in Picture](Integration/README.md#picture-in-picture) or [Aether build and playback](Integration/README.md#aether-compatibility-playback) instructions that match the change. |

## Live Jellyfin verification

The [stock Jellyfin runner](Integration/README.md#live-jellyfin-playback) uses a disposable Jellyfin instance, the local EDL plugin, authored media, and a temporary viewer. Choose the documented scenario for the change. The guide includes [Episodes and track carry](Integration/README.md#episodes-during-playback), [Next Up and encoder ownership](Integration/README.md#explicit-next-up), [native streaming quality](Integration/README.md#native-streaming-quality), [Live TV time shifting](Integration/README.md#live-tv-time-shifting), and [original-edition downloads](Integration/README.md#jellyfin-original-edition-download-fixture).

For example, run just the signed Resume Rewind scenario from the repository root with the iPhone simulator and local plugin checkout.

```sh
python3 native-apple/Integration/run-live-jellyfin.py SIMULATOR_UDID \
  --plugin-source ../jellyfin-edl --resume-rewind
```

Keep signed playback results paired with their exact source and session receipts. The authenticated request and response identify what the server negotiated. Caption pixels and decoded audio establish what the tested device rendered.

## Silo and administration fixtures

Use the [Silo contract fixtures](Integration/README.md#silo-contract-fixtures) for authenticated account and playback flows, including exact leases, source time and Watch Together. Use the [administrator fixtures](Integration/README.md#administrator-media-overview-fixture) and [backup cases](Integration/README.md#administrator-backups-fixture) for authorized admin reads and mutations. Follow the individual fixture instructions for its seed, scope and readback.

## Live Plex verification

Use the [stock Plex playback guide](Integration/README.md#live-plex-playback) for catalog and timeline verification on a disposable server. Use the [Plex Episode fixtures](Integration/README.md#episodes-during-playback) for reordered tracks and exact multipart handoff, the [Plex indexed Timeline guide](Integration/README.md#plex-indexed-video-timeline) for previews, and the [server-rendered caption checks](Integration/README.md#plex-server-rendered-subtitle-switching) for paused source, track and encoder behavior.
