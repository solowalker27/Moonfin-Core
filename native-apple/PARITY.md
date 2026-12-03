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
| `test/offline/offline_progress_sync_test.dart` | Offline resume tests cover newer server bookmarks, furthest progress reconciliation, failed upload retry, completion, account isolation, and active playback protection. |
| `packages/server_plex/test/plex_items_api_test.dart`, `packages/server_plex/test/plex_playback_api_test.dart` | Plex fixtures cover link-code request headers, server selection policy, catalog decoding, part selection, universal HLS queries and timeline reports. |
| `test/playback/edl_playback_policy_test.dart`, `jellyfin_edl_service_test.dart`, `playback_manager_edl_test.dart` | Swift tests cover EDL syntax, cuts, commercials, mute, export responses, and player timeline transitions. |
| `test/livetv/guide_episode_titles_test.dart`, `guide_past_program_test.dart`, `guide_window_test.dart` | Swift tests cover episode labels and the airing interval used to offer live tuning. |
| `test/ui/screens/admin/admin_dashboard_screen_test.dart` and Jellyfin and Emby administration API tests | Swift tests cover administrator policy, dashboard routes, task execution results, activity, server logs, API keys, devices, users, libraries, plugins and repositories. |
| `test/data/services/recommendation_scoring_test.dart`, `test/data/services/recommendation_filler_test.dart` | Native Home tests cover scoring, eligibility, saved settings, and enabling a recommendation row. |
| `test/syncplay/sync_correction_policy_test.dart` and Flutter SyncPlay provider tests | Native tests cover group messages, queue occurrences, scheduled commands, drift correction, reconnection and repeat. |
| `test/offline/download_subtitle_repair_test.dart` and background transfer tests | Native tests cover recovering a live task, restoring caption files for the selected version, and playing the saved captions without server playback. |

## Feature inventory

| Area | Native implementation | Remaining Flutter coverage |
| --- | --- | --- |
| Setup and accounts | Welcome and server connection, Jellyfin and Emby passwords, Jellyfin Quick Connect, Plex link codes and Home profiles, Emby Connect, Silo password and device-code sign-in, household PINs, local discovery, Keychain profiles, Moonbase profile PINs, a shared saved-profile startup policy including Silo, and optional fresh authentication for Jellyfin, Emby and Silo. | Automatic Plex companion discovery, broader fresh-authentication policies, mTLS and appearance previews during setup. |
| Home and libraries | Featured, Continue Watching, Next Up, recently added, library layout, sorting, filtering, genres, pins, row visibility and order, optional favorites, and profile-scoped custom Home rows for named playlists, collections and library genres with See All actions. Since You Watched supports Moonfin ranking or server recommendations, and Rewatch covers completed movies, series and collections. Silo profiles can enable and reorder their server-curated Home sections. Movies and series can be browsed across profiles authorized during the current launch, with per-library paging and provider-ID grouping. | External and plugin-defined Home rows, cross-server genres and Home rows, library-specific Home layouts, broader recommendation providers and advanced merged filters. |
| Search and details | Media search with independent People and Live TV channel results, optional concurrent search of profiles authorized during this launch, details, cast, related titles, extras, local and linked trailers, favorites and played state, seasons and episodes, artists and albums, photo slideshows, a media version picker, Smart Search, profile-scoped search history, and a native Moonbase review reader for Jellyfin and Emby. | Multi-server indexing and ranking for Smart Search, additional search filters and result layout settings, automatic online trailer discovery and additional review providers. |
| Playback | AVKit with resume and session reporting, direct play and HLS, version-specific Jellyfin EDL, chapters and seek previews, intro and credits skip, an editable playback queue, Still Watching, synchronized lyrics, dual text subtitles including Plex SRT and WebVTT overlays, playback information, and the iPhone and iPad system AirPlay picker. Plex reports a whole-title timeline across multiple parts and burns a server-selected embedded subtitle during HLS. Silo can replan compatible direct or HLS playback in place. | Aether codec and HDR handling, broader casting and external playback, switching burned Plex subtitle tracks in session, and additional server-side track and seek controls. |
| Offline | iPhone and iPad Jellyfin and Emby downloads, system-managed background transfers, transfer recovery, season grouping, failed-download retry, local playback and reading, version-specific downloaded text captions, outbound resume and completion, per-series Smart Downloads, H.264/AAC download presets for Jellyfin and Emby, and original single-file Plex downloads when the server grants permission. | Additional provider and multipart downloads, picture subtitles, and some background behaviors on physical devices. |
| Books and games | EPUB reading with saved position and appearance, Jellyfin and Emby reading progress, CBZ and CBT reading with page spreads, vertical scrolling, immersive controls and keyboard page turning, PDF page restoration, outline navigation and Find, chapter and page bookmarks, EPUB highlights, Quick Look preview of images and plain text on iPhone and iPad, and LibriVox discovery with native chapter playback and resume. Moonbase Games exposes authenticated libraries, systems, games and metadata, with bundled Libretro cores, touch and hardware-controller input, local save states and Moonbase synchronization for save states and battery saves. RomM account linking includes a device approval code, polling, cancellation and unlinking. | CBR and CB7 comics, audiobook chapters for additional providers, multi-file and BIOS workflows, controller configuration and manual conflict resolution for divergent game saves. |
| Live TV and discovery | Channel tuning, rewinding in an available HLS buffer, jump to live, per-channel and grid guides, one-time and series recording, scheduled and saved recordings, Moonbase Seerr discovery, server-managed shelves, search, media requests, issue management and watchlists, and a Sonarr/Radarr release calendar with reminders. Seerr movie and series browsing supports paging and filters for genres, release years, scores, language, and sorting. Profiles can pin server-managed shelves to Home. Title pages show similar titles, recommendations, regional streaming providers and cast filmographies. | Tuner-specific time shifting and stall recovery, Seerr administration, issue notifications, and calendar progress filters. |
| Settings and shared viewing | Account management, appearance, resume, EDL, bitrate, Kids Mode, and a configurable in-app screensaver with an idle delay and preview. External text subtitles support a separate HDR appearance profile. The community Theme Store saves, previews, applies and removes palettes using native controls. Moonbase server messages include a profile-scoped inbox, one-time popups, and live Jellyfin delivery while the app is active. Native remote control discovers authorized Jellyfin and Emby devices and sends playback, navigation and volume commands. Jellyfin Achievement Badges includes rank, score, progress, suggestions, leaderboard and library completion. Jellyfin SyncPlay covers group membership, transport, queue editing, repeat and shuffle, buffering readiness, drift correction and reconnection. | Custom theme fonts and effects, additional screensaver content, subtitle font and outline refinements, live Emby and Plex message events, receiving remote controls and messages, separate Watch Parties, achievement quests, recaps, shops and social features, and more SyncPlay tuning. |
| Interface and accessibility | SwiftUI controls, native navigation and accessibility labels. | Flutter localization catalog, keyboard and controller shortcuts, checks with VoiceOver and extra-large Dynamic Type. |
| Administration | Administrator-only dashboard, scheduled tasks and last results, activity, server logs, API keys, devices, user permissions and passwords, library scans and creation, and plugin and repository management. The title editor supports names, overview, ratings, classification, tags and provider IDs on Jellyfin and Emby with a fresh version check before saving. | Analytics, advanced server and library configuration, plugin-specific settings, backups, bulk metadata edits, primary image edits, and DVR configuration. |

## Recent acceptance coverage

| Scenario | Verification |
| --- | --- |
| Plex Home, Emby Connect, and public profiles | Fixture tests cover provider-specific authentication, server selection, profile PINs, and access restrictions. |
| Profile PIN and startup policy | A signed iPhone simulator verified Keychain persistence, lockout, startup policy, account switching, the passwordless reauthentication gate and Moonbase lockout responses with fixtures. Plex companion verification used signed simulator Keychain and protocol fixtures. |
| Local Jellyfin and Emby discovery | An iPad simulator exercised actual UDP queries and replies for both protocols. The physical-device multicast entitlement requires Apple provisioning. |
| Playlist and collection editing | Six iPhone contracts and an opt-in live Jellyfin test cover playlist creation, reordering, and entry removal while preserving the media. Emby and Plex mutation routes have fixture coverage. |
| Home and genres | iPhone UI tests opened a pinned library, navigated through a genre to its title, hid and restored a title in Continue Watching, verified independent Movies and TV Shows layouts, and enabled a Since You Watched row through the Home editor. |
| Custom Home rows | Signed iPhone tests verified account scope, ordering and persistence. A signed-in fixture added a named server playlist to Home, opened its movie, and reached the full playlist from the shelf header. |
| Silo Home | Signed iPad tests covered scoped preferences and server section ordering. An authenticated fixture enabled Hidden Gems in Edit Home and opened its movie. |
| Moonbase server messages | An authenticated iPhone fixture verified a one-time popup, persisted inbox read state, and delivery of a new broadcast through the Jellyfin settings event stream. |
| Remote control | A signed iPhone fixture discovered an authorized receiver and delivered Pause, Resume and a supported navigation command. Contract tests cover seek and volume payloads and excluding the current device. |
| Moonbase Games and RomM | A signed iPhone fixture opened a game through its library and system, showed its metadata, and exercised device pairing and unlinking. |
| Native games | A signed iPhone simulator downloaded a synthetic ROM, rendered frames from the repository’s test Libretro core, and paused, resumed and closed the game. The Apple TV device build bundled the supported core frameworks with their matching license notices. |
| Game saves | Signed iPhone tests saved and loaded game state through the native controls and pushed battery-backed RAM on close. Protocol tests verified profile scoping, reconnect retry and preserving divergent saves. |
| Multi-server search and browsing | Signed iPhone fixtures authenticated to two Jellyfin profiles, displayed matching item IDs as separate results in Search and merged Movies, and opened the correct server's title after confirming the account switch and validating the profile PIN. |
| Search categories | A signed iPhone fixture delayed People while the user selected Movies, then verified Movies stayed selected and a channel matched an accent-insensitive query from the cached lineup. |
| Title metadata editing | An authenticated iPhone fixture changed a title, kept another editor’s newer overview and the existing provider data, and showed the saved title after refetching Details. |
| Chapter navigation | Six iPhone tests and a native UI test cover chapter selection, a rendered seek preview, and mapping between the displayed timeline and an EDL cut. |
| Subtitle appearance | Signed iPad tests covered legacy preference preservation and independent HDR settings, including standard caption selection for a server transcode of an HDR file. |
| Still Watching and downloads | The iPhone UI test used the Settings picker, watched two episodes, and verified that Continue opened the third. Download tests cover episode grouping, legacy data, and book routing. |
| EPUB and CBZ reading | Native iPhone and iPad smoke tests cover rendering, restored reading position, appearance, page spreads, continuous comic scroll, authenticated progress, PDF Find, saved bookmarks, auto-hiding comic controls, and consecutive keyboard page turns. Synthetic Return and Escape did not toggle comic controls during simulator verification. |
| Seerr and release calendar | iPhone fixture tests cover authentication, search encoding, proxy responses, movie and television requests, calendar dates and reminder routes, watchlist paging and edits, and discovery filtering. A title-detail fixture opened cast filmography, verified regional streaming providers and followed a paged recommendation. Live Moonbase and Seerr verification remains open. |
| Seerr server shelves | A signed iPhone fixture browsed a server-managed shelf across two pages, verified the blocklist and disabled-row handling, then pinned and opened the shelf from Home. |

## Verification criteria

- iPhone and iPad run the title, search, setup, downloads, and settings scenarios through SwiftUI navigation. Apple TV builds and retains focus during Siri Remote navigation.
- A missing EDL export leaves ordinary playback available. An actionable export applies its edits to the selected media version. Unit tests exercise EDL independently of the demo.
- The demo fixture verifies rendering and navigation. The live suites verify Jellyfin credentials and EDL, and Plex playback against disposable servers. Live Emby servers, Plex cloud account approval, broad codec coverage, and physical-device capabilities require separate integration verification.

## Simulator verification

Xcode 27.2 built the phone, tablet, and television apps. Home screen visual review covered the iPhone 18 Pro and iPad Pro running 27.2, and the Apple TV 4K running 27.0. The iPhone uses a floating bottom tab bar, the iPad exposes a top tab bar and sidebar, and Apple TV responds to Siri Remote focus.

| Simulator | Result |
| --- | --- |
| iPhone 18 Pro, iOS 27.2 | The signed regression suite ran 409 cases with 23 opt-in live cases skipped and zero failures. The combined signed UI suite ran 26 cases with two Silo fixture cases skipped and zero failures. Both skipped cases passed in the separate Silo fixture runs. |
| iPad Pro 13-inch (M5), iPadOS 27.2 | Passed the nine baseline UI scenarios, followed by local discovery, EPUB, PDF, CBZ and CBT acceptance, and separate All Genres, Silo and AirPlay UI checks. The merged signed suite ran 401 cases with 19 opt-in cases skipped and zero failures. It also exercised the permitted Plex contract, live HLS rewind, and a public LibriVox recording. |
| Apple TV 4K (3rd generation), tvOS 27.0 | Passed the Siri Remote test from navigation to the featured title, into playback, and back to its details. The build included the screensaver and Live TV controls. |

## Live Jellyfin verification

The iPhone simulator passed four opt-in playback tests against Jellyfin 12.4 and the actual EDL plugin. Direct playback used the selected version’s sidecar, applied cuts and mute, and persisted resume on the original timeline. Forced HLS retained the edit timing. A title without a sidecar played normally. A real external SRT cue rendered in AVPlayer direct playback and cleared after seeking outside the cue.

The iPad run passed 14 live Jellyfin tests. The Mobile preset produced playable H.264 MP4 at a smaller resolution. Rewatch excluded a partially watched series and offered the fully watched series from its first episode. It exercised system-managed Smart Downloads, outbound resume and completion after reopening the library, cached caption playback in AVPlayer with no server playback session, and private playlist editing. Two authenticated sessions also exercised queue editing, repeat, shuffle, pause, seek, drift correction and WebSocket reconnection. See the [live runner](Integration/README.md).

The iPhone dual-caption fixture exercised a real embedded caption track alongside an external caption, then verified that two external tracks followed the original timeline through an EDL commercial skip.

## Silo and administration fixtures

Signed iPhone and iPad UI runs used disposable loopback Silo fixtures for password and device-code sign-in, household PINs, profile selection and startup, AVPlayer byte range requests, and a 4 Mbps in-session quality change followed by a final progress report. These cases exercised the Silo HTTP contract.

iPhone administration UI fixtures covered activity details and refresh, log viewing and severity selection, key creation and revocation, device and user changes, library creation and scanning, and plugin operations. The Apple TV simulator build passed these surfaces. A separate iPhone Achievement Badges fixture verified Settings navigation, rank and score, locked filters, chase suggestions and spoiler masking. AirPlay picker presence passed on iPhone and iPad. Receiver discovery and playback handoff require a physical receiver.

## Live Plex verification

The iPhone simulator passed two additional tests against an unclaimed ARM64 Plex Media Server 1.43.6.11212. They exercised catalog search and details, direct play at a resume position, server-persisted timeline updates, and universal HLS playback. Plex account linking and authenticated server discovery have fixture coverage. A disposable Plex server grouped two real MP4 files without returning part durations. AVFoundation read both durations. Simulator tests verified file transitions, whole-title resume, one logical stop event, and independent transcode sessions.

The current Plex fixture passed direct and HLS playback. Its unclaimed profile advertised no download permission, and Moonfin declined the download. Separate protocol tests exercised selected-version download requests for an allowed profile and rejection of foreign and multipart source routes. The signed iPad test downloaded and opened the authorized selected edition from the loopback fixture.

A disposable Plex fixture verified simultaneous SRT and WebVTT overlays during direct play and HLS, plus the HLS burn route for a server-selected embedded subtitle.

The iPhone Live TV fixture used rolling HLS windows to verify rewinding, preserving pause on a seek, jumping to live, and hiding controls for a short buffer or ordinary playback.

LibriVox discovery used a catalog fixture. The public catalog returned HTTP 403 here. A public Internet Archive chapter streamed and advanced in AVPlayer, and local audio tests covered chapter changes, automatic advancement, end-of-book and restoring a position within a chapter.
