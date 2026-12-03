# Native Apple feature coverage

The SwiftUI app targets iPhone first, with the same media and account model on iPad and Apple TV. The Flutter app is the functional reference. Native controls determine presentation and interaction on each device.

## Test translation

The fixture-based UI suite runs without a media server. The translated scenarios keep the user-facing behaviors of the originals and exercise them through each platform's accessibility tree.

| Original Moonfin tests | Native acceptance |
| --- | --- |
| `test/ui/setup_wizard_gate_test.dart`, `test/ui/setup_wizard_screen_test.dart` | Fresh launch can skip setup and open Home. |
| `test/auth/server_repository_idn_test.dart`, `packages/server_jellyfin/test/jellyfin_items_api_test.dart`, `packages/server_emby/test/emby_items_api_test.dart` | Swift tests cover server address normalization, authorization, proxy paths, item decoding, paging, and user-specific API routes. |
| `test/ui/widgets/bottom_nav/bottom_navbar_test.dart`, `bottom_nav_model_test.dart` | Home, Libraries, Search, Settings, and Downloads are reachable on iPhone and iPad. |
| `test/ui/library_browse_grid_focus_test.dart`, `test/ui/navigation/item_destination_test.dart` | Opening a library and selecting a title navigates to its own details. Siri Remote focus on Apple TV moves from navigation to the featured title. |
| `test/ui/widgets/focus/context_action_hide_resume_test.dart`, `test/ui/widgets/focus/context_action_home_dismissals_test.dart` | The Continue Watching context action hides a title or series locally, can restore it, and preserves the resume position. |
| `test/ui/widgets/local_search_field_test.dart`, `test/ui/screens/search/search_late_people_test.dart` | Typing a title finds it and opens its details. |
| `test/ui/widgets/quick_connect_code_dialog_test.dart` | The native code field accepts entry, dismisses cleanly from Settings, and confirms authorization of a fixture code. |
| `test/ui/screens/downloads/downloads_home_test.dart`, `test/offline/download_catalog_test.dart` | Downloads shows an empty state, and a saved demo title opens the local file in the player. |
| `test/ui/screens/detail/modern_phone_play_label_test.dart`, `test/ui/navigation/playback_launcher_test.dart`, `player_routes_test.dart` | A title exposes a labeled playback action. Closing the player by touch or Siri Remote Menu returns to the same title. |
| `test/util/season_queue_context_test.dart`, `test/playback/appletv_prompt_controller_test.dart` | Swift tests and iPhone UI tests cover episode order, inlined specials, manual queue selection, and advancing or dismissing Next Up. |
| `test/offline/smart_download_planner_test.dart`, `test/offline/remove_watched_planner_test.dart` | Smart Downloads tests cover subscription persistence, episode selection, watched replacement and protection for manually kept and actively playing files. |
| `test/offline/offline_progress_sync_test.dart` | Offline resume tests cover newer server bookmarks, older or unstamped state, completion, failed fetches, and active playback protection. |
| `packages/server_plex/test/plex_items_api_test.dart`, `packages/server_plex/test/plex_playback_api_test.dart` | Plex fixtures cover link-code request headers, server selection policy, catalog decoding, part selection, universal HLS queries and timeline reports. |
| `test/playback/edl_playback_policy_test.dart`, `jellyfin_edl_service_test.dart`, `playback_manager_edl_test.dart` | Swift tests cover EDL syntax, cuts, commercials, mute, export responses, and player timeline transitions. |
| `test/livetv/guide_episode_titles_test.dart`, `guide_past_program_test.dart`, `guide_window_test.dart` | Swift tests cover episode labels and the airing interval used to offer live tuning. |
| `test/ui/screens/admin/admin_dashboard_screen_test.dart` and Jellyfin and Emby administration API tests | Swift tests cover administrator policy, server-specific dashboard routes, partial data, and active playback labels. |

## Feature inventory

| Area | Native implementation | Remaining Flutter coverage |
| --- | --- | --- |
| Setup and accounts | Welcome and server connection, direct Jellyfin and Emby login, Jellyfin Quick Connect, Plex link-code approval, Plex Home profile switching and PIN verification, Emby Connect, Jellyfin and Emby public profiles and LAN discovery, device-local and Moonbase profile PINs, a confirmed Plex Moonbase companion, and a saved-profile startup policy. | Silo sign-in, automatic Plex companion discovery, forced reauthentication, mTLS and appearance previews during setup. |
| Home and libraries | Featured title, continue watching, next up, recently added, per-library layout, sorting and filtering, folders and collections, playlist and collection editing, favorites, genre browsing, library pins, row visibility and order, optional favorites, playlists and collections, and hide and restore for Continue Watching. | Custom and plugin rows, recommendations, merged multi-server results, global genre aggregation and library-specific home layouts. |
| Search and details | Media and people search, details, cast, related titles, extras, local and linked trailers, favorites and played state, seasons and episodes, artists and albums, photo slideshows, a media version picker, Smart Search, and profile-scoped search history. | Automatic online trailer discovery, review providers and configurable layouts. |
| Playback | AVKit playback, resume and server session reporting, native audio and subtitle tracks, server transcoding fallback, version-specific Jellyfin EDL, intro and credits skip controls, Series and Season Resume or Play, album and playlist Play All, an editable queue with a cancelable Next Up countdown, Still Watching, chapter navigation, seek previews, external text subtitles with configurable appearance, synchronized Jellyfin and Plex lyrics, and playback information. Plex uses native direct play or server HLS and reports one whole-title timeline across multiple parts. | Aether codec and HDR handling, dual subtitles, external playback and casting integration, Plex subtitle negotiation. |
| Offline | iPhone and iPad Jellyfin and Emby downloads with local playback and reading, season grouping, media filters, failed-download retry, local resume, read-only import of newer server bookmarks, per-series Smart Downloads, and optional removal of watched automatic downloads. | Background transfers, quality presets, Plex downloads, external subtitles and outbound offline progress synchronization. |
| Books and games | EPUB reading with saved position and appearance, Jellyfin and Emby reading progress, CBZ and CBT reading with page spreads, vertical scrolling, immersive controls and keyboard page turning, PDF page restoration, outline navigation and Find, chapter and page bookmarks, EPUB highlights, and Quick Look preview of images and plain text on iPhone and iPad. | CBR and CB7 comics, LibriVox discovery, audiobook chapters, emulation, controller configuration, RomM, native saves and save states. |
| Live TV and discovery | Channel tuning, per-channel and grid guides, one-time and series recording, scheduled and saved recordings, Moonbase Seerr discovery, search and media requests, and a Sonarr/Radarr release calendar with reminders. | Live TV time-shifting and stall recovery, Seerr administration, issues, watchlists, discovery sliders and calendar progress filters. |
| Settings and shared viewing | Account management, appearance, resume, EDL preference, maximum bitrate, and Kids Mode with a device-local exit PIN. | Theme store, screensaver, advanced per-library settings, per-format subtitle styles, server messages, remote control, Watch Parties, SyncPlay and Achievements. |
| Interface and accessibility | SwiftUI controls, native navigation and accessibility labels. | Flutter localization catalog, keyboard and controller shortcuts, checks with VoiceOver and extra-large Dynamic Type. |
| Administration | Administrator-only dashboard with server information, users, libraries, active sessions, and scheduled tasks with run, stop and trigger controls. | Analytics, server configuration, editing users and libraries, plugins and repositories, task execution logs, devices, API keys, backups, metadata editing, and DVR configuration. |

## Recent acceptance coverage

| Scenario | Verification |
| --- | --- |
| Plex Home, Emby Connect, and public profiles | Fixture tests cover provider-specific authentication, server selection, profile PINs, and access restrictions. |
| Profile PIN and startup policy | A signed iPhone simulator verified Keychain persistence, lockout, startup policy, account switching, the passwordless reauthentication gate and Moonbase lockout responses with fixtures. Plex companion verification used signed simulator Keychain and protocol fixtures. |
| Local Jellyfin and Emby discovery | An iPad simulator exercised actual UDP queries and replies for both protocols. The physical-device multicast entitlement requires Apple provisioning. |
| Playlist and collection editing | Six iPhone contracts and an opt-in live Jellyfin test cover playlist creation, reordering, and entry removal while preserving the media. Emby and Plex mutation routes have fixture coverage. |
| Home and genres | iPhone UI tests opened a pinned library, navigated through a genre to its title, hid and restored a title in Continue Watching, and verified that the Movies list layout persisted independently of the TV Shows grid. |
| Chapter navigation | Six iPhone tests and a native UI test cover chapter selection, a rendered seek preview, and mapping between the displayed timeline and an EDL cut. |
| Still Watching and downloads | The iPhone UI test used the Settings picker, watched two episodes, and verified that Continue opened the third. Download tests cover episode grouping, legacy data, and book routing. |
| EPUB and CBZ reading | Native iPhone and iPad smoke tests cover rendering, restored reading position, appearance, page spreads, continuous comic scroll, authenticated progress, PDF Find, saved bookmarks, auto-hiding comic controls, and consecutive keyboard page turns. Synthetic Return and Escape did not toggle comic controls during simulator verification. |
| Seerr and release calendar | The iPhone fixture tests cover authentication, search encoding, proxy responses, movie and television request payloads, and calendar dates and reminder routes. Live Moonbase and Seerr verification remains open. |

## Verification criteria

- iPhone and iPad run the title, search, setup, downloads, and settings scenarios through SwiftUI navigation. Apple TV builds and retains focus during Siri Remote navigation.
- A missing EDL export leaves ordinary playback available. An actionable export applies its edits to the selected media version. Unit tests exercise EDL independently of the demo.
- The demo fixture verifies rendering and navigation. The live suites verify Jellyfin credentials and EDL, and Plex playback against disposable servers. Live Emby servers, Plex cloud account approval, broad codec coverage, and physical-device capabilities require separate integration verification.

## Simulator verification

Xcode 27.2 built the phone, tablet, and television apps. Home screen visual review covered the iPhone 18 Pro and iPad Pro running 27.2, and the Apple TV 4K running 27.0. The iPhone uses a floating bottom tab bar, the iPad exposes a top tab bar and sidebar, and Apple TV responds to Siri Remote focus.

| Simulator | Result |
| --- | --- |
| iPhone 18 Pro, iOS 27.2 | The signed regression suite passed 249 tests with nine opt-in live cases skipped. The combined UI suite passed 18 tests. Separate signed tests covered Kids Mode PIN entry and exit. |
| iPad Pro 13-inch (M5), iPadOS 27.2 | Passed the nine baseline UI scenarios, followed by the local discovery and EPUB, PDF, CBZ and CBT reader acceptance tests. |
| Apple TV 4K (3rd generation), tvOS 27.0 | Passed the Siri Remote test from navigation to the featured title, into playback, and back to its details. |

## Live Jellyfin verification

The iPhone simulator passed four opt-in playback tests against Jellyfin 12.4 and the actual EDL plugin. Direct playback used the selected version’s sidecar, applied cuts and mute, and persisted resume on the original timeline. Forced HLS retained the edit timing. A title without a sidecar played normally. A real external SRT cue rendered in AVPlayer direct playback and cleared after seeking outside the cue.

The combined live run passed all seven Jellyfin cases with both `--smart-downloads` and `--library-lists` enabled. The TV fixture verified loading a playable original-file download, deferring watched removal while the file was open, and replacing it with the next episode after closing playback. See the [live runner](Integration/README.md).

The episode queue passed seven state and ordering tests plus two iPhone UI tests for manual selection and timed autoplay. Eight Plex contract tests passed on the iOS SDK.

The opt-in bookmark test imported a newer Jellyfin completion into an older downloaded record and verified the server bookmark stayed the same. Jellyfin and Emby’s public user-data updates offer no conditional write to protect a competing remote change, so this path reads server bookmarks and preserves newer local work.

## Live Plex verification

The iPhone simulator passed two additional tests against an unclaimed ARM64 Plex Media Server 1.43.6.11212. They exercised catalog search and details, direct play at a resume position, server-persisted timeline updates, and universal HLS playback. Plex account linking and authenticated server discovery have fixture coverage. A disposable Plex server grouped two real MP4 files without returning part durations. AVFoundation read both durations. Simulator tests verified file transitions, whole-title resume, one logical stop event, and independent transcode sessions.
