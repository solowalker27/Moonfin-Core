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
| `test/ui/widgets/local_search_field_test.dart`, `test/ui/screens/search/search_late_people_test.dart` | Typing a title finds it and opens its details. |
| `test/ui/widgets/quick_connect_code_dialog_test.dart` | The native code field accepts entry, dismisses cleanly from Settings, and confirms authorization of a fixture code. |
| `test/ui/screens/downloads/downloads_home_test.dart`, `test/offline/download_catalog_test.dart` | Downloads shows an empty state, and a saved demo title opens the local file in the player. |
| `test/ui/screens/detail/modern_phone_play_label_test.dart`, `test/ui/navigation/playback_launcher_test.dart`, `player_routes_test.dart` | A title exposes a labeled playback action. Closing the player by touch or Siri Remote Menu returns to the same title. |
| `test/util/season_queue_context_test.dart`, `test/playback/appletv_prompt_controller_test.dart` | Swift tests and iPhone UI tests cover episode order, inlined specials, manual queue selection, and advancing or dismissing Next Up. |
| `test/offline/smart_download_planner_test.dart`, `test/offline/remove_watched_planner_test.dart` | Smart Downloads tests cover subscription persistence, episode selection, watched replacement and protection for manually kept and actively playing files. |
| `packages/server_plex/test/plex_items_api_test.dart`, `packages/server_plex/test/plex_playback_api_test.dart` | Plex fixtures cover link-code request headers, server selection policy, catalog decoding, part selection, universal HLS queries and timeline reports. |
| `test/playback/edl_playback_policy_test.dart`, `jellyfin_edl_service_test.dart`, `playback_manager_edl_test.dart` | Swift tests cover EDL syntax, cuts, commercials, mute, export responses, and player timeline transitions. |
| `test/livetv/guide_episode_titles_test.dart`, `guide_past_program_test.dart`, `guide_window_test.dart` | Swift tests cover episode labels and the airing interval used to offer live tuning. |
| `test/ui/screens/admin/admin_dashboard_screen_test.dart` and Jellyfin and Emby administration API tests | Swift tests cover administrator policy, server-specific dashboard routes, partial data, and active playback labels. |

## Feature inventory

| Area | Native implementation | Remaining Flutter coverage |
| --- | --- | --- |
| Setup and accounts | Welcome and server connection, direct Jellyfin and Emby login, Jellyfin Quick Connect, Plex link-code approval and server selection, Keychain account switching. | Server discovery, Emby Connect, Plex Home profiles, Silo sign-in, profile PINs, mTLS, appearance previews during setup. |
| Home and libraries | Featured title, continue watching, next up, recently added, library sorting and filtering, folders and collections, playlists and favorites. | Custom rows, library pinning, recommendations, merged multi-server results, genre sections, playlist editing. |
| Search and details | Media and people search, details, cast, related titles, extras and local trailers, favorites and played state, seasons and episodes, artists and albums, and a media version picker. | Smart Search, online trailer discovery, review providers, chapters, slideshows and configurable layouts. |
| Playback | AVKit playback, resume and server session reporting, native audio and subtitle tracks, server transcoding fallback, version-specific Jellyfin EDL, intro and credits skip controls, and an editable episode queue with a cancelable Next Up countdown. Plex uses native direct play or server HLS and reports its timeline. | Aether codec and HDR handling, dual subtitles, trickplay, still-watching prompts, external playback and casting integration, Plex multi-part playback and subtitle negotiation. |
| Offline | iPhone and iPad Jellyfin and Emby downloads with local playback, local resume, per-series Smart Downloads, and optional removal of watched automatic downloads. | Background transfers, retry and quality presets, episode grouping, Plex downloads, external subtitles and outbound offline progress synchronization. |
| Books and games | Media catalog browsing and Quick Look preview for PDF, images, and plain text on iPhone and iPad. | EPUB and other dedicated ebook and comic readers, reading progress, LibriVox discovery, audiobook chapters, emulation, controller configuration, RomM, native saves and save states. |
| Live TV and discovery | Channel tuning, per-channel guide, record and cancel actions, scheduled and saved recordings. | Grid guide, Live TV time-shifting and stall recovery, series timers, Seerr and Sonarr/Radarr calendar. |
| Settings and shared viewing | Account management, appearance, resume, EDL preference, and maximum bitrate. | Theme store, screensaver, Kids Mode and PIN, per-library settings, subtitles appearance, server messages, remote control, Watch Parties, SyncPlay and Achievements. |
| Interface and accessibility | SwiftUI controls, native navigation and accessibility labels. | Flutter localization catalog, keyboard and controller shortcuts, checks with VoiceOver and extra-large Dynamic Type. |
| Administration | Administrator-only dashboard with server information, users, libraries, active sessions, and scheduled tasks. | Analytics, server configuration, editing users and libraries, plugins and repositories, task controls and logs, devices, API keys, backups, metadata editing, and DVR configuration. |

## Verification criteria

- iPhone and iPad run the title, search, setup, downloads, and settings scenarios through SwiftUI navigation. Apple TV builds and retains focus during Siri Remote navigation.
- A missing EDL export leaves ordinary playback available. An actionable export applies its edits to the selected media version. Unit tests exercise EDL independently of the demo.
- The demo fixture verifies rendering and navigation. The live suite verifies Jellyfin credentials and EDL against a disposable server. Emby, real Plex account approval, broad codec coverage, and physical-device capabilities require separate integration verification.

## Simulator verification

Xcode 27.2 built the phone, tablet, and television apps. Home screen visual review covered the iPhone 18 Pro and iPad Pro running 27.2, and the Apple TV 4K running 27.0. The iPhone uses a floating bottom tab bar, the iPad exposes a top tab bar and sidebar, and Apple TV responds to Siri Remote focus.

| Simulator | Result |
| --- | --- |
| iPhone 18 Pro, iOS 27.2 | Passed 43 unit tests and 9 UI scenarios, including four AVPlayer-backed tests in the unit suite. |
| iPad Pro 13-inch (M5), iPadOS 27.2 | Passed all 9 UI scenarios. |
| Apple TV 4K (3rd generation), tvOS 27.0 | Passed the Siri Remote test from navigation to the featured title, into playback, and back to its details. |

## Live Jellyfin verification

The iPhone simulator passed three opt-in tests against Jellyfin 12.4 and the actual EDL plugin. Direct playback used the selected version’s sidecar, applied cuts and mute, and persisted resume on the original timeline. Forced HLS retained the edit timing. A title without a sidecar played normally.

A separate authenticated TV fixture verified Smart Downloads from server metadata through a playable original-file download, deferred watched removal while the file was open, and replacement with the next episode after closing playback. See the [live runner](Integration/README.md).

The episode queue passed seven state and ordering tests plus two iPhone UI tests for manual selection and timed autoplay. Eight Plex contract tests passed on the iOS SDK.
