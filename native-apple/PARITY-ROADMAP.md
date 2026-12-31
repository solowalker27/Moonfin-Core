# Moonfin Native parity roadmap

## Progress at a glance

**184 of 214 work packages complete. 30 remain.** Each detailed milestone status row counts once. The totals measure tracked scope, and work packages vary in size.

| Milestone | Complete | In progress | Planned | Needs verification |
| --- | ---: | ---: | ---: | ---: |
| iPhone and shared playback | 48 | 0 | 3 | 2 |
| iPhone and shared catalog | 55 | 0 | 3 | 1 |
| iPhone and shared personal features | 11 | 0 | 2 | 2 |
| Apple TV | 48 | 1 | 3 | 1 |
| iPad | 18 | 0 | 3 | 3 |
| Plex, Emby and Silo | 3 | 0 | 3 | 1 |
| Administration and release | 1 | 0 | 2 | 0 |
| **Total** | **184** | **1** | **19** | **10** |

**Active work** covers Apple TV Countdown Ready Play and its temporary Full Calendar view. The next Jellyfin playback and Siri workflows are being audited.

- **Complete** means the scope in that row has shipped with acceptance evidence. Related work may have a separate row.
- **In progress** means implementation or focused verification is active.
- **Planned** means a defined implementation or release task remains.
- **Needs verification** means hardware, a supported source or an external dependency is required to close the row.

Jellyfin playback and everyday use come first. Work starts on iPhone, then Apple TV, with dedicated iPad work after the Apple TV user-facing gate. Plex, Emby, Silo, and broader administration follow the Jellyfin user-facing milestone.

Use the [feature inventory](PARITY-INVENTORY.md) for the provider and platform boundary of shipped features, the [test map](PARITY.md) for acceptance, and the [integration guide](Integration/README.md) for running focused checks.

## Jellyfin iPhone and shared implementation

### 1. Playback, downloads and DVR

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Direct Play, HLS and EDL** | Original-time resume and reporting, HEVC and surround stream copy when compatible, and separate delivered video and audio in Playback Info. |
| Complete | **Playback recovery** | Eligible iPhone Jellyfin HLS movies reopen at the original EDL position after terminal connection loss, with Automatic quality, the same AAC audio and subtitles Off. |
| Complete | **HLS Episode recovery after connection loss** | iPhone recovers the exact eligible Jellyfin HLS Episode at its original EDL position with verified AAC after Jellyfin accepts the prior Stop. |
| Complete | **Active tracks in Playback Info** | Eligible iPhone HLS movies mark the exact playing audio and loaded primary SubRip separately from delivered output facts. |
| Complete | **Everyday playback controls** | Auto-hiding player controls, chapter and Timeline navigation on verified sources, speed, skip settings, intro and credits, Next Up and Still Watching. |
| Complete | **Hold to fast-forward** | Hold the iPhone picture during eligible playback for temporary 2× speed, then release to restore the selected speed. |
| Complete | **Brightness swipe** | Optional left-side iPhone gesture and readback indicator with verified ownership logic. Physical brightness remains in the hardware package. |
| Complete | **Eligible episode and quality handoffs** | Exact audio and caption choices across covered Direct Play and HLS paths, including eligible manual PGS carry and safe fallback for ambiguous tracks. |
| Complete | **Guide and recording workflows** | Channel favorites, Guide preview and Watch Live, one-time and series scheduling, and exact saved recording Details and playback. |
| Complete | **Download and offline foundations** | Original and preset transfers, Smart Downloads, followed series, saved-file management, text and eligible PGS playback, and offline progress sync. |
| Complete | **WebVTT pre-play** | Eligible iPhone Jellyfin MP4 movies Direct Play with an external WebVTT track selected in Details, Automatic audio and the original EDL clock. |
| Complete | **WebVTT across manual episode changes** | Eligible iPhone Jellyfin Direct Play episodes keep the exact WebVTT and independent AAC choice through Previous and Next, with captions Off for ambiguous matches. |
| Complete | **Full-screen album Previous and Next** | iPhone adds track Previous and Next for chapterless Jellyfin Direct Play albums and retains the same Now Playing when minimized. |
| Complete | **WebVTT in the Episodes picker** | Eligible iPhone Jellyfin Direct Play episodes keep the exact caption and independent audio when chosen from the picker, with captions Off for ambiguous matches. |
| Complete | **iPhone album Repeat** | Eligible local Jellyfin Direct Play albums offer Off, All and One, including natural track changes while minimized and mini-player Next. |
| Complete | **WebVTT through terminal Next Up** | Eligible iPhone Jellyfin Direct Play episodes retain exact WebVTT and independent audio through automatic Next Up after accepted Stop. |
| Complete | **WebVTT selected in Episode Details** | Compatible iPhone Jellyfin MP4 episodes Direct Play with selected external WebVTT and Automatic audio, preserving authorized fallback when needed. |
| Complete | **WebVTT with explicit AAC in Episode Details** | Eligible iPhone Jellyfin episodes Direct Play with the exact AAC and external WebVTT choices and use the selected indices for authorized fallback. |
| Complete | **SubRip selected in Episode Details** | Compatible iPhone Jellyfin episodes Direct Play with external SubRip and Automatic or eligible explicit AAC, with exact authorized fallback. |
| Complete | **Selected tracks through Credits Next Up** | Eligible iPhone Jellyfin Direct Play episodes retain the exact external WebVTT caption and independent AAC across Play Next and the Credits countdown. |
| Complete | **SubRip in Episodes and Credits Next Up** | Eligible iPhone Jellyfin Direct Play episodes retain the exact SubRip caption and independent AAC choice through the Episodes picker and Credits Next Up. Ambiguous SubRip choices use Off. |
| Complete | **iPhone caption outlines and shadows** | Eligible app-rendered Jellyfin text on iPhone has configurable outline and shadow on primary and secondary cues, with independent Standard and HDR outline preferences. |
| Complete | **Portable text caption emphasis** | Eligible iPhone Jellyfin Direct Play preserves authored bold, italic and underline on app-rendered SubRip and WebVTT cues. |
| Complete | **Secondary captions on saved Originals** | The same eligible iPhone Jellyfin episode retains the exact secondary selection or Off between online playback and its saved Original. |
| Complete | **PGS on converted iPhone downloads** | Eligible Jellyfin Mobile MP4 movies retain exact embedded PGS as an optional sidecar with original timing and independent text. |
| Planned | **Remaining captions and player routes** | Extend pre-play, manual and automatic episode transitions to remaining supported formats and sources. Finish appearance, delay and picture-subtitle download coverage. |
| Complete | **Next Up after automatic Credits** | Eligible iPhone Jellyfin Direct Play episodes show early Next Up after automatic Credits reaches a playable post-credits scene, when enabled. |
| Complete | **Recap, Preview and Commercial markers** | Eligible iPhone Jellyfin Direct Play episodes offer independent Ask, Automatic and Off settings and respect the original EDL clock. |
| Complete | **Deliberate seeks and Ask markers** | Eligible iPhone Jellyfin chapter and picture seeks keep Ask prompts quiet at the landing, preserve automatic skips and restore Ask on genuine re-entry. |
| Complete | **Private music playlist Repeat on iPhone** | Eligible Jellyfin Direct Play preserves exact duplicate occurrences and Repeat One, All and Off through iPhone full-screen and minimized playback. |
| Complete | **Repeat-aware Next in the iPhone mini-player** | Next honors the eligible Jellyfin playlist’s exact One, All or Off mode and preserves the current occurrence when Jellyfin refuses Stop. |
| Complete | **Jellyfin album Radio continuation on iPhone** | Eligible foreground Jellyfin albums in Repeat Off append authorized distinct Instant Mix tracks and continue after the exact accepted predecessor Stop. |
| Complete | **iPhone Jellyfin Music Sleep Timer** | Eligible iPhone Jellyfin albums offer Off, 15, 30 or 60 minutes and End of Track, preserving the exact existing occurrence. |
| Planned | **Remaining queue, marker and automation behavior** | Resolve preview timing and marker precedence, finish supported Timeline routes, and cover reminders and automation transport or sync. |
| Complete | **Original downloads from Movie Details** | iPhone Jellyfin resumes a matching playable saved MP4 Original without a server playback session when no edit applies, with one-shot Play from Server. |
| Complete | **Original downloads from Episode Details** | iPhone Jellyfin can start the exact saved Original and retain the authorized Series queue, including an unsaved next episode. |
| Complete | **Original downloads through terminal Next Up** | After an eligible iPhone Jellyfin Direct Play predecessor stops, terminal Next Up can start the exact saved episode at zero. |
| Complete | **In-player series recording readback** | iPhone Jellyfin confirms exact series edits in the live player and its Guide, refreshing current and next timer status on the same stream. |
| Complete | **Moonbase download policy** | iPhone Jellyfin imports and publishes Mobile quality, Wi-Fi and storage limits for future transfers, with read-only recovery after an interrupted publish. |
| Complete | **Saved Originals in manual episode changes** | Eligible iPhone Jellyfin episode navigation opens the exact saved Original. Play Queue from Server keeps the selected queue online. |
| Complete | **Verified Series Recordings edits** | iPhone Jellyfin Series Recordings confirms the changed rule and refreshes Scheduled before dismissing the editor. |
| Complete | **Automatic Live TV retune** | iPhone Jellyfin restores the exact channel after terminal failure when the old session Stop and tuner Close are accepted. A refusal or viewer exit prevents adoption. |
| Complete | **Finished manual download prompts** | With Ask Me enabled, iPhone offers Keep, Not Now or exact local removal after eligible manually saved playback passes 90% and the queue closes. |
| Complete | **Timed removal of watched manual downloads** | iPhone applies the selected delay to exact watched manual Jellyfin downloads and preserves active, kept, pre-policy and automated copies. |
| Complete | **Saved Originals through early Credits Next Up** | Eligible iPhone Jellyfin Play Next and Credits countdown open the exact saved episode at zero after Jellyfin accepts the previous Stop. |
| Complete | **Saved Originals from Home activity shelves** | iPhone Jellyfin Home Continue Watching resumes an eligible exact saved Episode, and Next Up starts its exact local successor at zero. |
| Complete | **Offline skip markers on iPhone** | Eligible exact Jellyfin Originals retain Ask and Automatic skip markers at original source times while disconnected. |
| Complete | **Live TV On Now controls on iPhone** | Native iPhone controls show the exact tuned Jellyfin channel and current programme, follow scheduled rollover and clear stale information on retune. |
| Complete | **Series and Season bulk downloads on iPhone** | Authorized Jellyfin Series and Season Details queue exact eligible All or Unwatched episodes with selected quality and existing-copy deduplication. |
| Complete | **Selected audio in iPhone Mobile downloads** | Eligible iPhone Jellyfin Mobile Movie downloads keep the exact selected AAC track and original clock through transfer and verified retry. |
| Planned | **Advanced downloads and DVR** | Finish remaining Original routes, advanced recording configuration, and tuner-specific buffering and recovery. |
| Needs verification | **Additional transport support** | Verify supported indexed Live TV audio, client certificates, protected, encrypted and low-latency HLS, external players, casting and Aether codecs. The tested stock M3U tuner exposed only default audio. |
| Needs verification | **iPhone playback and offline hardware** | Verify AirPlay, Picture in Picture, rotation, Controls Lock with VoiceOver, Guide preview, brightness adjustment and restoration, background delivery, cellular changes and low storage. Check the iOS 26.0 mini-player fallback on that runtime. |

### 2. Home, catalog, Discover and sharing

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Home and activity shelves** | Classic, Modern and Carousel, Media Bar and per-profile settings, activity paging and play or Details actions on supported routes. |
| Complete | **Home description and watch progress** | Jellyfin iPhone profiles can hide Home descriptions and progress independently while preserving Details and saved bookmarks. |
| Complete | **Home unwatched counts** | iPhone Jellyfin Favorite Shows displays the viewer’s unwatched episode count, with an independent per-profile setting to hide it. |
| Complete | **Rewatch and recommendations** | Viewer-scoped Rewatch and Since You Watched, exact episode parent, visible-library settings and the separate server ranking behavior. |
| Complete | **Library browsing and everyday actions** | Typed filters, alphabet and activity sorts, Random paging, ordinary Favorites, watched state, playlists and collections on covered owner routes. |
| Complete | **Search, Details and title links** | Typed Search, history, Voice Search interface, exact merged-copy chooser and file facts, Details and Quick Look, and authorized incoming title links. |
| Complete | **Music playback while browsing** | Native iPhone mini-player with artwork and controls, exact album reopening, and retained private audio-only playlist Play All and selected entry playback. |
| Complete | **Jellyfin Watch Together foundations** | Group roster and refresh, exact queue editing, repeat and shuffle, reconnect, and Create and Join from eligible album playback. |
| Complete | **Discover, Requests and Calendar foundations** | Authorized Seerr account, core browsing, requests, watchlists and issues, and Calendar artwork, filters and reminders. |
| Complete | **Favorite Home shelves in companion layouts** | Jellyfin iPhone profiles import and publish the order of Favorite Movies, Favorite Shows and a linked custom row through Moonbase. |
| Complete | **Built-in-only Home layouts** | Jellyfin iPhone imports and publishes the exact order of supported built-in shelves in an owned Moonbase mobile profile with independent rows. |
| Complete | **Import Home shelf visibility** | iPhone Jellyfin imports present visibility values for supported shelves from an owned Moonbase profile, preserving the local order and omitted rows. |
| Complete | **Publish Home shelf visibility** | iPhone Jellyfin publishes reviewed visibility edits to owned Moonbase shelves and verifies interrupted confirmation without resending. |
| Complete | **Home activity pair order** | iPhone Jellyfin syncs owned Continue Watching and Next Up ranks with Moonbase, preserving a merged block or separate shelves. |
| Complete | **Home companion layout synchronization** | Owned iPhone Jellyfin Moonbase layouts support mixed and built-in order, split or merged activity, visibility, and deliberate order conflict resolution. |
| Complete | **People filmography** | Local Jellyfin Person pages on iPhone show movies, series, guest appearances and music videos, with exact roles, sorting and return to the same section. |
| Complete | **Private playlist moves in Details** | Eligible iPhone Jellyfin owned playlists support exact Move Up and Move Down in Details and Edit with visibility and stale-order checks. |
| Complete | **People sort across visits** | iPhone and Apple TV retain local Jellyfin People sorting per server and viewer, with Alphabetical as the default. |
| Complete | **Playlist filters, sort and playback** | iPhone Jellyfin owned playlists sort and filter exact occurrences, which drive Play All, Shuffle and row Play. |
| Complete | **Private playlist drag** | iPhone Jellyfin Details and Edit offer native drag for fully visible private playlists in original order, with exact single-move verification. |
| Complete | **People sort with Moonbase** | iPhone can import or publish the owned Moonbase Global People sort and preserves existing device overrides. |
| Complete | **Jellyfin Details section preferences** | iPhone controls Cast, Directors and Writers, Studios, Extras, More Like This and supported Reviews per viewer on eligible Movie and Series Details. |
| Complete | **Collections in title Details** | iPhone Movie and Series Details show authorized parent Jellyfin Collections and their members in release order, with a per-viewer visibility control. |
| Complete | **Missing movies in Jellyfin Collections** | iPhone BoxSet Details verifies complete authorized membership before showing missing movies and offers exact supported Seerr requests. |
| Complete | **Seerr issues from Jellyfin Details** | Eligible iPhone Jellyfin titles open the exact authorized Seerr issue form, including verified Season and Episode values. |
| Complete | **Jellyfin Library poster controls** | Eligible iPhone Movie and Series Library grids show or hide watch progress and unwatched counts independently per viewer. |
| Complete | **Seerr Watchlist from Jellyfin Details** | Eligible iPhone Jellyfin Details manage the exact authorized Seerr Movie or Series Watchlist entry, including a verified Season or Episode parent. |
| Complete | **Request More from local Series Details** | iPhone Jellyfin Series Details requests exact eligible Seerr seasons with current quality, quota and read-only receipt verification. |
| Complete | **Cancel owned pending requests from Jellyfin Details** | iPhone confirms exact viewer, title, quality and pending status before cancelling the authorized Seerr request and verifies the result. |
| Planned | **Remaining catalog and title actions** | Finish reviews and remaining title or discovery actions. |
| Complete | **Calendar Agenda** | iPhone Upcoming and Recently Aired share one authorized range and retain the current view on Details Back. |
| Complete | **Calendar Agenda reminders** | Schedule and remove reminders on eligible iPhone Agenda rows with exact viewer scope. |
| Complete | **Private music playlist Shuffle** | iPhone Shuffle preserves every authorized occurrence and the same ordered queue on reopen. |
| Complete | **Artist Play** | iPhone plays only the artist’s exact authorized track credits and keeps that queue available while browsing. |
| Complete | **Discover Browse filters** | iPhone Seerr Movie and TV Show shortcuts offer status and alphabet filters while preserving the server filters. |
| Complete | **Discover shelf continuation** | Configured iPhone Discover rails load later pages in place and share that snapshot with See All. |
| Complete | **Artist Shuffle** | iPhone shuffles the exact authorized credited tracks and keeps the chosen order while browsing. |
| Complete | **Standalone songs while browsing** | iPhone retains the exact authorized Music-library song with native reopening and Stop. |
| Complete | **Lyrics across song changes** | iPhone Lyrics stays open as a Jellyfin album advances, clears the old lines and shows the current song’s lyrics. |
| Complete | **Sort Seerr Requests** | iPhone offers Newest and Last Modified, preserving the authorized requester, status, exact paging and Details Back. |
| Complete | **Calendar Countdown Go to Series** | An eligible iPhone Jellyfin Countdown episode opens its exact authorized parent Series and returns to the same release. |
| Complete | **Open Seerr Issues from Issue Updates** | iPhone opens the current authorized Issues list from the exact Jellyfin companion destination. |
| Complete | **Moonbase Calendar filter import** | iPhone imports the viewer’s authorized effective Mobile release filters from Moonbase while preserving omitted settings and rejecting stale selections. |
| Complete | **Moonbase Calendar filter publishing** | iPhone reviews and publishes only selected Mobile filter changes, checks freshness before saving and verifies uncertain saves without another write. |
| Complete | **Seerr Discover genre filtering** | iPhone keeps the exact Discover genre while sorting, filtering and switching between supported Movies and TV Shows, with exact Details and Back. |
| Complete | **Movie Details from iPhone Countdown** | Open the exact eligible Jellyfin Movie or the typed Seerr Movie for an unlinked release and return to the same Countdown. |
| Complete | **Moonbase Calendar appearance and action transfer** | iPhone imports and reviews Mobile Calendar appearance and action changes, with exact verified publishing and unrelated filters retained. |
| Complete | **Moonbase Upcoming Releases settings transfer** | iPhone imports and publishes the viewer’s shared Home and Calendar release settings, preserving omitted preferences and verifying uncertain updates. |
| Complete | **Upcoming Releases Merge** | iPhone gates new merge selection on both Home rows and reviews exact Mobile merge transfers while preserving the viewer’s row choices. |
| Complete | **Per-viewer Calendar layout and scope** | iPhone Jellyfin keeps Calendar and shared Home view settings per viewer, offers deliberate legacy adoption and transfers supported Mobile values through Moonbase. |
| Complete | **Featured Countdown reminders** | iPhone Countdown can schedule or remove an exact eligible featured Movie or Episode reminder and verifies the viewer’s result. |
| Complete | **Mobile Home release-row visibility** | iPhone imports and reviews the viewer’s exact Radarr and Sonarr Home switches, respecting owned Mobile layout and preserving the related Calendar sources. |
| Complete | **Featured Countdown Play and Request** | iPhone Countdown directly plays an eligible exact Ready release or opens the authorized typed Seerr request route. |
| Planned | **Discover and Calendar expansion** | Finish remaining provider-specific Calendar options and supported deep links. |
| Complete | **Watch Together reconnect after a missed seek** | An eligible iPhone Jellyfin guest waits for the confirmed queue, parks the same paused Direct Play item at the shared source time, then reports Ready. |
| Complete | **Watch Together reconnect after an occurrence change** | A paused iPhone Jellyfin guest resumes the exact authorized Direct Play movie after the predecessor Stop is accepted. A refusal or later group Stop blocks the handoff. |
| Complete | **Watch Together reconnect to an actively playing occurrence** | An iPhone Jellyfin guest keeps its exact Direct Play session, restores the authoritative source time and resumes on the server’s Unpause. |
| Planned | **Multi-device viewing and remote navigation** | Finish Jellyfin SyncPlay authority and recovery across late join and interrupted playback, and verify remaining authorized remote destinations. |
| Needs verification | **Physical search and notification delivery** | Verify Voice Search recognition, external links and notification delivery or action after app termination. |

### 3. Jellyfin personal features and accessibility

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Accounts, setup and profile basics** | Native onboarding and Settings search, Jellyfin password and Quick Connect, saved profiles, PINs and profile-scoped policy. |
| Complete | **Reading and audiobooks foundations** | Local and supported server reader formats, bookmarks and reading progress, and audiobook chapters, bookmarks and playback controls. |
| Complete | **Games and personal activity foundations** | Authenticated Games and RomM catalogs, supported cores and saves, and Jellyfin achievement, recap and personal statistics views. |
| Complete | **Appearance and family settings** | Theme and artwork controls, Kids Mode and profile-aware screensavers, and bundled language support. |
| Complete | **Jellyfin Books series browsing** | iPhone groups authorized issues across all catalog pages and offers viewer-scoped folder grouping, with exact issue Details and return. |
| Complete | **Jellyfin Books format filtering** | iPhone Books Titles filters authorized Books, Audiobooks and Comics and retains the selected format through exact title Details and Back. |
| Complete | **Jellyfin Book Read and Unread** | Native iPhone Details and Reader Hub update the exact Book read state while retaining the viewer’s cursor and named bookmarks. |
| Complete | **Jellyfin Books Favorites on iPhone** | Browse the viewer’s exact authorized favorite Books, Audiobooks and Comics and return to the same format after Details. |
| Planned | **Reading and audiobook expansion** | Finish format and provider gaps, public catalog interoperability, and resumable companion synchronization. |
| Complete | **Friends message notifications** | iPhone Friends Privacy controls notification consent and announces eligible incoming previews in the active inbox. |
| Complete | **Foreground Friends announcements and playback mute** | Authorized new iPhone Friends messages appear while browsing, with default-on mute during eligible full-screen Jellyfin Movie playback. |
| Needs verification | **Moonbase Games alphabet and search** | Verify the native Games library can enter Systems, then confirm exact title and filename word-prefix and letter filters. The existing library row did not enter Systems on either signed baseline. |
| Complete | **Open the Friends thread from a banner** | Eligible iPhone foreground banners open the exact authorized conversation Details and retain the original browsing location. |
| Planned | **Games, achievements and privacy** | Expand supported cores, controller configuration and save conflict resolution, plus After Hours and remaining Friends privacy actions. |
| Needs verification | **Accessibility and localization** | Cover physical VoiceOver and keyboard access, larger text, Reduce Motion, right-to-left layout, plurals, theme detail and Kids Mode or screensaver edge cases. |

## tvOS

### 4. Living-room navigation and playback

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Native Siri browse and Details** | Home and activity rails, grouped Favorites, scoped Search, Library sorts and settings, exact title focus and Menu on covered routes. |
| Complete | **Merged Search selection** | Native two-server source chooser, exact local and linked title selection and Siri Menu return. |
| Complete | **Search copy comparison** | Authorized file and watch facts load on the exact server row without moving Siri focus. |
| Complete | **On-demand transport and episode controls** | Native playback, chapters, EDL and chapter-first episode controls, eligible AAC, embedded text and SubRip carry, and track and quality controls. |
| Complete | **Active tracks in Playback Info** | The supported native TV Info tab marks exact selected audio and SubRip and preserves Siri transport on return. |
| Complete | **Guide, DVR and audiobook playback** | Siri browsing and actions for covered guide and recordings routes, with verified audiobook chapter and next-file controls. |
| Complete | **Album and private playlist browsing** | Menu back to browsing, continued audio, and Now Playing reopening for eligible album and Play All routes. |
| Complete | **Album Repeat** | Siri Remote provides Off, All and One for local Jellyfin Direct Play albums at natural track end and retains the mode in Now Playing. |
| Complete | **Album Previous and Next** | Siri Remote controls honor Repeat on chapterless Jellyfin Direct Play albums and preserve focus and Now Playing. |
| Complete | **Chapter-aware album transport** | Apple TV Jellyfin Direct Play album transport steps verified embedded chapters first and retains Siri focus and Repeat through Now Playing. |
| Complete | **Transport for encoded albums** | Apple TV transport and Repeat work for eligible Jellyfin Opus-to-AAC HLS albums and wait for exact Stop and encoder release before a track change. |
| Complete | **Standalone songs while browsing** | Apple TV retains the exact authorized Music-library song through Siri Menu, browsing, Now Playing and Close. |
| Complete | **Playback from a private playlist row** | Exact selected music occurrence and surrounding queue, with stale-order protection and Siri Menu or Now Playing. |
| Complete | **Jellyfin Watch Together on Siri Remote** | Group directory, Ignore Wait, exact group queue, room transport and album Create and Join on covered routes. |
| Complete | **Top Shelf foundation** | Simulator-verified extension, viewer-scoped Latest Media and exact warm and cold title links. |
| Complete | **Picture subtitle carry between episodes** | Exact embedded PGS and independent AAC through eligible Apple TV HLS Previous and Next, with safe ambiguity fallback. |
| Complete | **Calendar Agenda** | Native Siri Upcoming and Recently Aired, exact return from release Info, and separate Month Grid. |
| Complete | **Calendar Go to Series** | Native Siri action opens the exact authorized Series, with same-release focus on Menu and inline refusal. |
| Complete | **Artist Play** | Exact credited tracks from Apple TV Artist Details, with the same session in native Now Playing and exact Siri return. |
| Complete | **Artist Shuffle** | Native Siri Shuffle preserves the exact credited tracks, the same queue while browsing, and return focus. |
| Complete | **Discover Browse filters** | Native Siri status and alphabet filters, bounded pagination, and exact return for Seerr Movie and TV Show shortcuts. |
| Complete | **Discover shelf continuation** | Configured rails load later pages in place and preserve loaded cards and Siri focus through Details and See All. |
| Complete | **Private music playlist Shuffle** | Every authorized music occurrence remains in the same shuffled queue while browsing and reopening Now Playing. |
| Complete | **Folder ancestry navigation** | Siri Remote jumps to exact ancestors in local Jellyfin Libraries and restores child focus and library state. |
| Complete | **People filmography on Siri Remote** | Apple TV local Jellyfin Cast opens typed credits with exact roles and sorting, and Menu restores the exact credit and Cast focus. |
| Complete | **Search long library filters** | Apple TV searches long Jellyfin Genre and Tag lists with Siri Remote, preserves other filters and restores View Options focus. |
| Complete | **Import People sort on Apple TV** | Siri Remote can import the exact owned Moonbase TV sort or its inherited Global value for the current viewer. |
| Complete | **Sort Seerr Requests with Siri** | Apple TV switches between Newest and Last Modified with exact requester, status, paging and Menu focus. |
| Complete | **Calendar library settings** | Apple TV saves the viewer’s authorized Jellyfin library selection across Agenda, Countdown and Month, with a restore to All Libraries. |
| Complete | **Typed Favorites in Saved Titles** | Apple TV browses and sorts authorized Movie, Series and Episode favorites, with Siri pagination and exact Details return focus. |
| Complete | **Books format filtering on Apple TV** | Apple TV filters authorized Jellyfin Books, Audiobooks and Comics and restores the exact title and Siri focus through Details and Back. |
| Complete | **Books Series on Apple TV** | Apple TV groups authorized Jellyfin issues by metadata or optional folders, shows viewer progress and restores exact Siri focus through Details. |
| Complete | **Companion Search return** | Authorized Apple TV Jellyfin companion Search returns through result Details and the current query to the original exact library title. GoHome clears that return. |
| Complete | **Home account access** | Apple TV Home opens the native account chooser, returns focus on Cancel and switches to the exact saved Jellyfin viewer. |
| Complete | **Companion navigation past idle overlays** | Authorized Apple TV Jellyfin GoHome and GoToSearch dismiss the Home account sheet or remote notice before restoring native focus. |
| Complete | **Apple TV Details section preferences** | Apple TV Jellyfin Movie and Series Details retain the viewer’s Siri-selected Cast, Crew, Studios, Extras and More Like This visibility. |
| Complete | **Books Favorites on Apple TV** | Siri browses the viewer’s exact authorized favorite Books, Audiobooks and Comics and restores the selected format through Details Back. |
| Complete | **Apple TV Guide last-channel focus** | Fresh Apple TV Jellyfin Guide entry focuses the last authorized, visible tuned channel for the current viewer without retuning. |
| Complete | **Books Authors on Apple TV** | Siri browses exact authorized per-title author credits in a Jellyfin Books library and restores author, title and toolbar focus after returning. |
| Complete | **Apple TV Home card visibility** | Apple TV Jellyfin viewers can independently hide Home descriptions, watch progress and Favorite Shows unwatched counts. |
| Complete | **Apple TV Carousel shelf focus** | Native Siri Down and Up reach adjacent local Jellyfin Carousel shelves and Menu returns to the exact selected item. |
| In progress | **Featured Apple TV Countdown actions** | Open a Ready Jellyfin release and temporary Full Calendar while preserving exact Countdown context and Siri Back. |
| Planned | **Remaining Siri and navigation routes** | Finish focus and one-level Back in long lists, keyboard suggestions, account setup, Settings, books, games and remote destinations. |
| Complete | **Private music playlist Repeat** | Eligible Apple TV Jellyfin Direct Play playlists offer Repeat One, All and Off with exact duplicate occurrences and Siri focus. |
| Complete | **Apple TV album Lyrics continuity** | The native Lyrics panel keeps the exact eligible Jellyfin album open through a natural track change and displays the successor’s own lyrics. |
| Complete | **Favorite the playing album track on Apple TV** | Siri updates and verifies favorite status for the exact authorized Jellyfin album track without interrupting playback. |
| Complete | **Apple TV Album Radio** | Eligible Apple TV Jellyfin albums append exact authorized Instant Mix recommendations, show them in Siri Queue, and start only after accepted predecessor Stop. |
| Complete | **Add the playing song to a playlist on Apple TV** | Siri adds the exact active Jellyfin album track to an owned private music playlist and verifies uncertain results without another write. |
| Complete | **Reversible album Shuffle on Apple TV** | Siri can shuffle or restore the eligible exact Jellyfin album queue around the current occurrence without interrupting playback. |
| Planned | **Remaining player controls and focus** | Extend Music transport to other eligible encoded formats and verify remaining Queue transitions. Restore first Play/Pause after Timeline, Quality, fallback Playback Info and refused Playlist Previous. Keep Full Screen Timeline Jump accurate and native controls usable. Preserve original playback and confirmed Quality values. |
| Complete | **Screensaver excluded genres** | Apple TV saves exact Jellyfin genre names per viewer with Siri and filters native Library Art Preview. |
| Needs verification | **Apple TV hardware and services** | Verify HDR, cadence, HDMI audio, Guide preview, system Now Playing and external remote, Aerial, sleep or wake, and Top Shelf invalidation with provisioning. |
| Planned | **Phone-to-TV certificate import** | Implement authenticated pairing and HTTPS-origin-scoped certificate import, then verify on hardware. |

## iPadOS

### 5. Tablet layout and interaction

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Native tablet shell** | Top tabs and sidebar with shared title, library and search flows. |
| Complete | **Shared player compatibility** | Targeted signed tablet playback controls, source-time and Playback Info flows on covered paths. |
| Complete | **iPad cold launch on iOS 27** | A fresh iPad window scene opens native sign-in on iOS 27. |
| Complete | **Adaptive Calendar Month** | iPad Jellyfin Month Calendar stacks or splits by available space and retains the selected day, filters and release Details across rotation. |
| Complete | **Adaptive Calendar Agenda** | iPad Jellyfin Agenda shows Upcoming and Recently Aired with an exact wide preview and a narrow list, retaining selection on rotation. |
| Complete | **Adaptive Search Quick Look** | iPad Jellyfin Movie Search keeps its exact preview and query when Quick Look changes between native sheet and drawer. |
| Complete | **Adaptive Appearance previews** | iPad Detail Style and Home Rows show live samples beside wide layouts or above narrow controls and keep saved selections. |
| Complete | **Wide Guide programme preview** | The wide iPad Jellyfin Guide shows the exact airing and keeps its selection, filter and window through rotation and Details Back. |
| Complete | **Inline Agenda reminders** | Schedule or remove the exact owned Jellyfin release reminder in both iPad Agenda layouts, retaining the selected release and period. |
| Complete | **Saved Episode Details on iPad** | iPad Jellyfin opens the exact saved episode’s Details offline and returns to the same season across rotation. |
| Complete | **Saved show playback and season management** | iPad plays the exact next unwatched local episode from a saved season and removes only the selected season and captions after confirmation. |
| Complete | **Adaptive Series and Episode Quick Look** | iPad Jellyfin Search retains the exact Series or Episode, query and selection as Quick Look changes between sheet and drawer. |
| Complete | **Larger text in the iPad Guide** | The standalone Jellyfin Guide scales its rail, rows and time headers with Dynamic Type while retaining exact airings, filters and Details return. |
| Complete | **Settings category navigation on iPad** | iPad Jellyfin Settings adapts its native category list or picker and preserves the category through width changes, leaf Details and Search Back. |
| Complete | **Downloads navigation pane on iPad** | Wide iPad Jellyfin layouts keep storage, media filters and Active Downloads beside the saved list and retain the exact selection in compact width. |
| Complete | **Library Alphabet rail on iPad** | Eligible iPad Jellyfin Libraries support wide and narrow Alphabet touch jumps, exact title return and native Jump to Letter with large text. |
| Complete | **Verified Series Recordings edits on iPad** | iPad retains the exact draft across rotation, confirms the Jellyfin rule before dismissal and refreshes affected showings. |
| Complete | **Movie Library Folder View on iPad** | iPad Jellyfin switches each eligible Movie Library between flat results and exact direct folders, with native Details Back across widths. |
| Planned | **Dedicated layouts** | Finish remaining compact and regular Settings, sidebar, Quick Look, Search, Downloads and DVR coverage. |
| Needs verification | **Windowed Apps resizing** | Verify a live iPad scene resize at fixed orientation and exact Quick Look return. Device Hub automation did not return UI state in the owned simulator. |
| Needs verification | **Search keyboard Back** | Confirm hardware Escape reaches the active iPad Quick Look or Details layer, then verify one-layer Back with the same query and result. |
| Planned | **Tablet input and accessibility** | Verify keyboard navigation, shortcuts, VoiceOver, larger text, trackpad, controller and sheet or popover dismissal. |
| Needs verification | **Tablet playback on hardware** | Verify rotation, same-title close, native controls, Picture in Picture, AirPlay, protected transport, transfers and receiver behavior. |
| Planned | **Tablet release checkpoint** | Complete signed compact and regular size checks and integrated Jellyfin acceptance after the Apple TV user-facing gate. |

## Later provider expansion and administration

### 6. Plex, Emby and Silo user-facing coverage

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Plex foundations** | Account linking and profiles, authorized discovery and Search, library activity, native playback, selected multipart streams and eligible single-file originals. |
| Complete | **Emby foundations** | Password and Emby Connect, catalog and activity, native playback and supported track choices, selected downloads and DVR. |
| Complete | **Silo foundations** | Password and device-code sign-in, authorized catalogs and Requests, native playback and markers, and Watch Together room lifecycle. |
| Planned | **Plex remaining scope** | Finish multipart audio and captions, exact queue and encoder behavior, remaining Next Up and download routes, cloud checks and generic remote messages. |
| Planned | **Emby remaining scope** | Extend exact playback controls, quality, casting, DVR, fresh authentication, catalog and generic messages. |
| Planned | **Silo remaining scope** | Extend playback and catalog routes, offline, Requests, remote actions and actual separate-device Watch Together synchronization. |
| Needs verification | **Provider and external service breadth** | Verify real accounts and licensed services, reader and game routes where supported, and physical notifications per provider. |

### 7. Administration and final verification

| Status | Feature | Scope or next checkpoint |
| --- | --- | --- |
| Complete | **Jellyfin and Emby administration foundations** | Permission-scoped dashboards, users, tasks, keys, devices, libraries and plugins, branding, and supported archive administration. |
| Planned | **Remaining administrator actions** | Audit deeper library, tuner and server configuration, plugin forms, analytics, bulk metadata and Seerr administration. Keep Jellyfin first. |
| Planned | **Final parity signoff** | Compare the pinned Flutter app with supported native routes, run integrated checks at the release gate, and retain separate hardware and provider limitations. |

## Planning order

| Phase | Milestone |
| --- | --- |
| Weeks 1–3 from plan start | Jellyfin iPhone playback, downloads and DVR. Start Apple TV playback as shared flows stabilize. |
| Weeks 2–7 | Finish daily Jellyfin workflows and Apple TV playback and Siri navigation in parallel. |
| Weeks 7–9 | Dedicated Jellyfin iPad layout, input, playback and device coverage. |
| Weeks 8–11 | Plex, Emby and Silo user-facing expansion after the Jellyfin gate. |
| Weeks 10–12 | Remaining administration, integrated verification and release signoff. |

- **iPhone gate.** Signed everyday Jellyfin playback, DVR, and browse flows, with a hardware smoke check for system actions.
- **Apple TV gate.** Signed Siri navigation and playback on the primary routes, with physical smoke evidence or a documented system dependency.
- **iPad gate.** Signed compact and regular size classes and a physical smoke check for system interactions.

These are planning windows. Update the estimates at milestone handoff as hardware or service dependencies become clear. Update the feature status and counts together when work lands. Write tests first and run only affected checks after completing a feature set. Integrated suites belong at platform or release checkpoints.

## Completed slices

### Playback and recordings

- Jellyfin AVKit Direct Play and HLS, compatible HEVC and AAC or Dolby audio copy, and source-aware Playback Info.
- Eligible iPhone and Apple TV HLS Playback Info marks the exact playing audio and primary SubRip tracks.
- Eligible iPhone Jellyfin HLS Movies and Episodes recover after terminal connection loss at the confirmed EDL position with the same audio.
- Original EDL cuts, resume, seeks and reporting. Chapter artwork and Timeline preview and Jump on verified editions.
- Chapter-first Previous and Next on iPhone and Apple TV, with exact prior-session cleanup before changing episodes.
- Exact Direct Play AAC, Primary Off and native embedded-text carry. Ambiguous choices use the verified per-platform fallback.
- Exact HLS AAC, Primary Off, standalone SubRip and eligible embedded PGS carry on iPhone and Apple TV.
- iPhone Jellyfin Direct Play supports selected WebVTT or SubRip and eligible AAC in Episode Details. WebVTT carries through covered episode changes. Both formats keep eligible AAC through the Episodes picker and early Credits Next Up.
- Quality changes retain eligible primary PGS, primary SubRip and secondary text, with independent subtitle delays.
- Native track menus, secondary subtitle restore scoped to title and viewer, and verified caption size, offset and delay controls. Eligible iPhone Jellyfin text adds configurable outlines, shadows and portable inline emphasis, and secondary choice is retained across a matching saved Original.
- iPhone hold-to-fast-forward temporarily plays at 2× and restores the selected speed on release.
- Optional iPhone left-side brightness swipe with an indicator and scoped restoration logic. Physical brightness verification remains open.
- iPhone Jellyfin supports Recap, Preview and Commercial skip settings on eligible Direct Play episodes and can show Next Up after automatic Credits. Deliberate chapter and picture seeks suppress Ask at the landing, and eligible saved Originals retain their exact offline markers.
- Next Up timing, Still Watching, Cinema Mode, playback speed and eligible queue editing.
- Guide favorites, channel preview, Watch Live, recording scheduling and confirmed iPhone series edits from playback and confirmed Series Recordings edits on iPhone and iPad. Apple TV restores the current viewer’s last visible tuned channel on fresh Guide entry.
- Growing-recording playback and completion on covered routes, including Apple TV continuation. iPhone Jellyfin shows the current programme in auto-hiding controls and retunes the exact channel after confirmed session and tuner closure.
- iPhone Jellyfin supports matching saved Originals from Home activity, Details, eligible manual episode changes, early Credits and terminal Next Up, and Moonbase sync for future download quality, Wi-Fi and storage policy. Eligible watched manual downloads support Ask Me or timed removal with individual and Series Keep. Series and Season Details offer All and Unwatched downloads. Eligible Mobile movies retain explicitly selected AAC.
- Optional Aether offline Matroska and M2TS support, plus exact extracted embedded PGS in eligible iPhone Jellyfin Mobile MP4 downloads.

### Home, search and library

- Classic, Modern and Carousel Home, Media Bar, row visibility, customization, and authorized activity shelves.
- iPhone and Apple TV Jellyfin profiles can independently hide Home descriptions, watch progress and Favorite Shows unwatched counts.
- iPhone Jellyfin syncs owned Moonbase Home order and visibility, including activity pairs and explicit adoption after local moves.
- Rewatch and Since You Watched respect visible libraries for eligible Moonfin-ranked queries. Media Server keeps Jellyfin’s authorized order.
- Movie, TV Shows and mixed recommendation shelves reach beyond the first 15 cards on iPhone and Apple TV.
- Exact Home Details and return focus, including grouped Favorites and Apple TV Rewatch, recommendations and adjacent Carousel shelves.
- Library visibility, ordering, typed filters, letter jumps, activity sorts and Random browsing. iPhone Jellyfin Library grids have independent progress and unwatched-count visibility. Apple TV adds exact folder ancestor jumps and searchable Genres and Tags. iPad Jellyfin supports Alphabet touch jumps, a larger-text picker, and per-library Movie Folder View.
- Ordinary Favorites, watched and hide actions, and exact Movie, Series, Episode and recording shortcuts where covered. Apple TV Saved Titles offers typed Favorites with Siri pagination and return. Companion Search restores the exact interrupted library title, and authorized destination commands dismiss owned idle overlays.
- iPhone private playlist Details and Edit support exact move and drag. Eligible playlists sort and filter exact occurrences for Play or Shuffle.
- Typed Search, search history and Voice Search controls, linked server matching and exact source choice. iPhone and Apple TV offer viewer-specific Jellyfin Details sections. iPhone also offers authorized parent Collections and companion-gated Reviews. Eligible BoxSets show verified missing movies and exact Seerr requests.
- iPhone and Apple TV show typed Jellyfin People credits and per-viewer sorting. iPhone publishes the Global sort, and Apple TV can import its resolved Moonbase value.
- iPhone and Apple TV Search source comparison shows authorized file details, watch progress and unavailable copies.
- Exact incoming iPhone Movie, Series and Episode title links with active and saved-profile handling.
- Discover and Requests foundations include watchlists, Issues and Calendar filters. iPhone and Apple TV sort Requests, and iPhone Issue Updates opens the authorized Issues list. Eligible iPhone Jellyfin Details can report an exact Seerr issue or manage its Watchlist entry. Eligible local Series offer exact missing-season requests, and pending owned requests can be cancelled from Details.
- Jellyfin-connected Seerr Movie and TV Show shortcuts on iPhone and Apple TV include availability and alphabet filtering. iPhone Discover genre filters retain the selected genre across supported types.
- Configured Discover shelves on iPhone and Apple TV continue in place and preserve loaded cards in See All.
- iPhone and Apple TV Calendar Agenda separate Upcoming and Recently Aired within one authorized date range.
- iPhone and iPad Agenda offer inline reminders, and iPhone Countdown offers them for the eligible featured release. iPhone imports and publishes supported Moonbase Mobile Calendar filters, appearance, actions and Upcoming Releases settings including exact Home row visibility, eligible merge and viewer-specific layout and scope. Countdown opens eligible exact Movies and local parent Series, plays Ready releases, and offers the exact eligible Seerr request route.
- Apple TV Calendar keeps authorized library filters across Agenda, Countdown and Month. Agenda offers Go to Series with exact authorization and Siri return focus.

### Music and shared playback

- Native iPhone mini-player continues the same album while browsing and in the background. Eligible foreground albums on iPhone and Apple TV append authorized Instant Mix in Repeat Off.
- An authorized standalone Jellyfin song keeps playing while browsing on iPhone and Apple TV.
- iPhone and Apple TV Lyrics stay open through eligible Jellyfin album track changes and display the current song’s lyrics.
- Expanded and inline iPhone artwork, Play/Pause, Repeat-aware Next for eligible albums and playlists, and Stop, with exact profile retirement.
- Apple TV Menu returns from an album to browsing, Now Playing reopens the same session, and Siri can favorite or add the exact playing album track to a private playlist.
- iPhone and Apple TV offer Previous, Next and Repeat on eligible Jellyfin Direct Play albums. iPhone adds Music Sleep Timer. Apple TV also supports chapters eligible Opus-to-AAC HLS transport and reversible Shuffle on supported playing albums.
- Private music-only playlists retain playback and duplicate occurrences on both platforms, with Repeat on eligible Direct Play playlists.
- iPhone context Play and Apple TV row Play start from the exact private playlist occurrence and reject stale ordering.
- iPhone and Apple TV private music playlist Shuffle keeps every occurrence and the same native queue while browsing.
- Artist Play and Shuffle on iPhone and Apple TV keep the exact credited queue while browsing.
- Jellyfin Watch Together rosters and refresh, Join or Leave, queue editing and playback modes on iPhone and Apple TV.
- Jellyfin SyncPlay supports iPhone reconnect after a missed seek, an eligible paused movie change or a playing occurrence, album Create and Join, Apple TV Siri Play/Pause and Group Queue focus.

### Platform, personal and provider foundations

- Native setup, profile selection, account security, settings search, appearance, Kids Mode and language catalogs. iPhone Friends Privacy controls foreground message announcements and offers Movie playback mute. Eligible banners open the exact conversation. Apple TV Home opens the exact saved-account chooser.
- iPhone and Apple TV daily navigation and iPad top tabs, sidebar and shared playback controls on covered routes. iPad Jellyfin Settings uses adaptive native categories.
- iPad launches on iOS 27. Calendar, Movie, Series and Episode Quick Look, Appearance, Guide and saved episodes retain their state across rotation. The standalone Guide scales with Dynamic Type, and Downloads offers wide navigation, local season queues and scoped removal.
- Apple TV simulator Top Shelf and exact viewer-scoped title links. Jellyfin screensaver Preview respects exact genre exclusions selected with Siri.
- Reading and audiobook formats, chapters, bookmarks, accessibility controls and supported sync. iPhone and Apple TV group authorized issues by series or optional folders and filter Titles by format. Both platforms filter exact Books Favorites. Apple TV also browses verified author credits. iPhone marks Jellyfin books Read or Unread while retaining bookmarks. Apple TV shows viewer progress and exact Siri return.
- Games and RomM integration, eligible cores, saves, controllers, Jellyfin badges, recap and statistics.
- Plex, Emby and Silo sign-in and user-facing catalog and playback foundations.
- Jellyfin and Emby administrator dashboards and verified scoped management actions.
