# Native Moonfin feature inventory

Use the [Parity Roadmap](PARITY-ROADMAP.md) for the progress totals, current work and remaining milestones. This inventory describes the scope already available on the SwiftUI branch and the boundaries that matter when using it. The [acceptance map](PARITY.md) and [integration guide](Integration/README.md) cover verification and reproduction.

## Platform scope

| Platform | Available | Remaining boundary |
| --- | --- | --- |
| **iPhone** | Native tabs, setup and Settings Search, Home, Library, Search, Details, Jellyfin playback and EDL, music mini-player, downloads, guide and DVR. | Physical system actions, additional media and tuner routes, remaining accessibility and external service checks. |
| **Apple TV** | Native Siri Remote navigation, merged Search, Home and Library options, player menus, guide and DVR, music Now Playing, SyncPlay, Top Shelf in the simulator. | First-press focus after some player overlays, remaining device and keyboard routes, and physical Top Shelf, HDR, cadence, audio and sleep checks. |
| **iPad** | Top tabs and sidebar, compact and regular shared views, native playback, Picture in Picture, AirPlay entry and offline controls. | Dedicated layouts and input at both size classes, multitasking, and physical playback and transfer acceptance. |

## Jellyfin and shared user features

| Area | Available | Scope and open boundaries |
| --- | --- | --- |
| **Accounts and setup** | Password and Quick Connect, saved accounts and Keychain credentials, discovery, profile PINs and startup policy. | Physical discovery, fresh-auth exceptions and authenticated phone-to-TV certificate import remain open. |
| **Home** | Classic, Modern and Carousel, per-profile Media Bar, recent and featured shelves, activity playback and Details, Rewatch and Since You Watched. | Jellyfin iPhone and Apple TV include Movie, TV Shows and mixed recommendation scopes. Moonfin ranking honors visible-library candidates, and the separate Media Server mode retains Jellyfin’s authorized order. Mixed Moonbase layout sync remains open. |
| **Library** | Visibility and order, grid or list, media and activity filters, alphabet, critic and activity sorts, Random, and authorized merged libraries. | Play Count, Date Episode Added and Random have exact flat Jellyfin iPhone and Apple TV scopes. Jellyfin can reshuffle each Random page independently. |
| **Search and Details** | Profile-scoped history, typed groups, People and Studios, Voice Search controls, Quick Look, titles and seasons, versions, trailers and extras. | Jellyfin merged Movie or TV Show copies preserve exact provider identity and server choice. iPhone and Apple TV show authorized per-copy file and watch facts. Linked confirmation and access checks still apply. |
| **Playlist and collection actions** | Supported private playlist creation, rename, reorder and removal, exact Movie or Episode adds and eligible Series expansion, and provider-authorized collection operations. | Remaining catalog entry points and read-only or provider-specific limits are tracked separately. |
| **Playback and EDL** | AVKit Direct Play and HLS, compatible remux and stream copy, original EDL clock and resume, Playback Info, chapters and previews, Quality, speed and auto-hiding controls. iPhone supports temporary hold-to-fast-forward. | Compatible 4K HEVC and surround AAC stream copy have physical iPhone evidence. System playback actions and additional receiver, Aether, certificate and transport cases remain open. |
| **Tracks and captions** | Native and external text or picture captions, dual text, delay and appearance, eligible Quality and Episode carry, and safe ambiguous-track fallback. | Manual iPhone and Apple TV Episode steps cover eligible AAC, Primary Off, native embedded text clean HLS SubRip and eligible HLS PGS. Apple TV starts the exact ambiguous native-text successor with captions Off for that episode only. |
| **Queue and markers** | Editable queue, Episodes, chapter-first Previous and Next, intro and credits, Next Up, Still Watching, and supported reminders. | Remaining timing and provider routes, Timeline focus and additional automation or hardware delivery are open. |
| **Music** | iPhone native mini-player with expanded and inline controls, artwork and profile retirement. Apple TV retained album playback and Siri Now Playing. | Private audio-only Jellyfin playlists preserve duplicate entries. iPhone and Apple TV support Play from an exact selected occurrence. Both platforms also offer verified private playlist Shuffle. On iPhone, Artist Play keeps the exact credited track queue while browsing. Other playlist scopes and iOS 26.0 fallback verification remain open. |
| **Live TV and DVR** | Channel favorites, guides and preview, player guide, showings, one-time and series scheduling, growing and completed recording playback. | Tuner-specific differences remain. The tested stock M3U tuner exposed only default AAC. Physical Guide preview and advanced configuration remain open. |
| **Offline** | Original and preset transfers, Smart Downloads and followed series, searchable downloads, queue safety and offline progress. Eligible text and picture captions play offline. | The optional Aether build covers verified offline Matroska and M2TS. Background delivery, low storage, cellular changes and more Original routes remain open. Ordinary downloads are outside Flutter’s Apple TV scope. |
| **Discover and Calendar** | Authorized Seerr sign-in, shelves, watchlists, issues, requests and quota, Arr integrations, Calendar art, filters and reminders. Agenda on iPhone and Apple TV has Upcoming and Recently Aired periods. iPhone offers inline reminders for eligible releases. | More server slider types, Calendar controls, admin actions and real notification delivery remain open. |
| **Watch Together and remote control** | Jellyfin group rosters, refresh, transport, queue and modes, reconnect, and exact album Create and Join. Apple TV includes native Group Queue focus and authorized Siri Play/Pause. | Broader separate-device recovery, drift, remote destinations and provider-specific messages remain open. Moonbase Watch Parties and Silo rooms use their own provider contracts. |
| **Readers and audiobooks** | EPUB, PDF and supported comic archives, reading layout and progress, audiobook chapters, bookmarks, speed and sleep timer. | More sources and formats, companion sync and hardware accessibility remain open. Public LibriVox catalog access returned 403 in the tested environment. |
| **Games, rewards and appearance** | Authenticated Moonbase Games and RomM catalogs, supported cores and saves, Jellyfin achievements, quests and stats, themes, localization, Kids Mode and screensavers. | More controller and save-conflict workflows, After Hours, Friends privacy, dynamic localization and physical Aerial behavior remain open. |

## Provider and administration boundaries

| Area | Available | Remaining boundary |
| --- | --- | --- |
| **Plex** | Link and Home profiles, companion Smart Search, activity shelves, authorized playback, selected multipart audio and captions, and eligible single-file originals. | Complete multipart carry and more transports and notifications. Flutter downloads the first file of a split Original. Full multipart offline support is outside the current reference. |
| **Emby** | Password and Emby Connect, catalog and activity, track choices, native playback, supported downloads and DVR. | Additional transport and DVR, catalog and authentication, and independent generic messages. |
| **Silo** | Password and device-code sign-in, authorized discovery, requests and watchlist, player markers, and room, host and guest controls. | Broader offline and remote actions, additional player routes, and physical two-device Watch Together. |
| **Administration** | Role-gated Jellyfin and Emby server, library, user, device, task, plugin, branding, archive and artwork controls. Selected Plex owner artwork and Silo administrative actions are available. | Advanced server, tuner and library configuration, deeper analytics and bulk edits remain open. |

Earlier signed results and implementation notes are available in the [archived verification record](https://github.com/solowalker27/Moonfin-Core/blob/80fa51e2b777f2353931d4a4a63a11771ae84ca0/native-apple/PARITY-INVENTORY.md#verification-record).
