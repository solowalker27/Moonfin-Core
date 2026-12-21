# Moonfin Native remaining parity plan

## Checkpoint and how to use this plan

The planning baseline is SwiftUI commit `baf65f62d`. The Flutter functional reference is `fa455bc06`, the EDL-enabled branch point. Use the [feature inventory](PARITY-INVENTORY.md) for shipped behavior and the [test map](PARITY.md) for individual Flutter-to-native scenarios. This plan tracks implementation, verification and provider limitations at milestone level. A milestone is complete when its remaining behaviors are implemented or their exact platform or provider limits are documented with evidence. Keep implementation, signed simulator, stock server and physical-device results distinct.

| Work now | Status | Next checkpoint |
| --- | --- | --- |
| Saved Recording Favorites | Next DVR slice | Verify exact per-viewer Favorite and Unfavorite on the selected recording, then signed Details checks |
| Plex manual Subtitle Off from a single file into a split episode | In progress from pushed source | Exact selected original and bookmark, visible Off, no preference write, independent reopen |
| Emby preferred subtitle download languages | In progress from pushed source | Stock culture codes, exact library save, preserved legacy codes and provider settings |
| iPad playback controls | Paired focused checks passed on the branch | Repeat broad iPad regression at the next shared playback checkpoint and retain the observed control visibility timing in the inventory |

At the start of each slice, add its scope, owner and acceptance checks to the active table. At handoff, record the pushed commit, verification and disposal of owned test resources in the inventory and move the active row to its successor. Leave unverified items open. Use an exact branch snapshot for test runs and verify the checked-in [simslim profile](Integration/README.md#simulator-background-services) for each dedicated test simulator before testing and before retirement. Keep signed receipts and patches needed to reproduce the result.

## Completed slices

- Saved Recording Details backdrop, `9727eb0b9`. Signed Jellyfin and Emby iPhone tests and 16 hosted checks passed in the recovery run. Published with the original signed iPad and tvOS evidence. The dedicated recovery simulator, fixtures and build were retired.

## iPhone and shared implementation

### 1. Playback, downloads and DVR

**Weeks 1–3.** Run playback, DVR, and provider settings in parallel. Ship the recovered or recreated slices first.

- [ ] Finish the DVR Details experience. Own artwork and profile-specific interactions come first. Audit remaining Flutter record actions, source options, and status handling against confirmed DVR contracts. Cover actual recording playback, tuner buffering and time shifting, stream recovery, and advanced one-time, series and tuner settings. Verify guide preview and recording playback on device where available.
- [ ] Complete eligible Plex multipart track carry, pre-play track choices and split sidecar or embedded formats. Extend audio and primary subtitle carry on other eligible providers and menu paths. Include accepted Stop, one logical clock, original-file identity, explicit Off, forced and ambiguous tracks, and a fresh reopen. Add picture subtitle downloads and the remaining supported subtitle appearance and timing controls.
- [ ] Finish shared queue and timeline paths. Cover the remaining eligible Plex, Silo and other provider Next Up preview timing, supported Video Timeline player paths, native menu parity, Still Watching and reminder behavior. Check the progress clock through edits and quality changes, session takeover, a pause-description overlay with Settings preview, and minimized video, Live TV and casting continuity on applicable platforms. Match the provider’s playback diagnostics where the information is exposed. Add direct TMDB or other automation transports where Flutter has a verified integration, and cover supported automation sync and hardware delivery.
- [ ] Expand playback transport and device routes. Check protected, encrypted and low-latency HLS against actual sources, client certificate compatibility, Aether codec/HDR support, external players, receiver-specific Chromecast coverage, and on-device AirPlay, Picture in Picture and rotation. Keep stream-copy behavior and EDL source-time assertions in stock Jellyfin regression.
- [ ] Close offline gaps. Audit other provider and picture subtitle downloads, recovered completion notices for durably identified batches, preference synchronization, and real iOS background fetch, suspension, cellular changes and low storage. Pinned Flutter downloads only the first part of a split Plex item, so a complete multipart offline workflow is a product extension unless the pinned reference supports one.

Exit when the top playback routes pass signed iPhone tests and the stock media contracts distinguish direct, remux and encoded output. Record separate hardware and entitlement-dependent results.

### 2. Home, catalog, discover and sharing

**Weeks 2–5.** Start after the first playback and DVR handoffs. Use shared profile and catalog models so tablet and TV can reuse verified behavior.

- [ ] Finish Home composition and sync. Cover complete mixed Moonbase row layouts, ownership, local-only rows, merged activity pairs, missing companion entries and concurrent updates. Expand verified provider activity paging, immediate-play actions, recommendation sources and managed shelves.
- [ ] Close catalog and detail differences. Audit provider-specific sorting and filters, library bulk workflows, review integrations, additional title, People and Silo Requests actions, and physical Voice Search. Preserve stable pagination and exact title, source and account identity.
- [ ] Broaden Discover, Requests and Calendar. Verify remaining server slider types, advanced Calendar options, Seerr administration, issue notifications and terminated-app notification actions. Cover physical notification delivery and exact deep links.
- [ ] Finish multi-device viewing and remote control. Reproduce any Jellyfin SyncPlay reconnect failure, verify stock Silo peers on separate devices and broader in-player controls, expand authorized remote navigation, and check Emby and Plex generic server messages independently of Seerr relays. Include drift, interrupted playback, late join and authority changes.

Exit with signed navigation and accessibility proof across provider/account transitions, stock sessions for provider-dependent changes, and matched fixture or device proof for external integrations.

### 3. Administration, personal features and release accessibility

**Weeks 3–7.** Run independently alongside the shared catalog work.

- [ ] Finish the subtitle language selector. Then audit remaining library, server and tuner configurations, plugin-specific forms, analytics and bulk edits against the pinned UI and actual provider behavior. Keep edits capability-scoped with exact confirmation and readback on disposable records.
- [ ] Cover reader and audiobook provider/format gaps, chapter and accessibility behavior on hardware, public catalog interoperability and resumable sync.
- [ ] Finish supported games, controller configuration, archive/core coverage and divergent save resolution. Audit After Hours launch, scores, controls and privacy, along with remaining achievements and Friends privacy actions.
- [ ] Verify theme and subtitle appearance details, Kids Mode controls and screensaver edge states. Exercise seasonal effects, controller diagnostics, dynamic and plural translations, right-to-left layout, larger Dynamic Type, Reduce Motion, VoiceOver and keyboard access across setup, Home, library, Details, player and Settings.

Exit with feature-specific acceptance records, existing data migration checks and an iPhone physical smoke test that covers the major paths.

## iPadOS

### 4. Tablet layout and interaction

**Weeks 4–7.** Start shared smoke testing as iPhone slices land. Schedule the dedicated tablet pass once playback and navigation settle.

- [ ] Exercise compact iPad mini and regular-width iPad Pro layouts in portrait, landscape and supported multitasking sizes. Cover top tabs, sidebar, focus restoration and Back, Quick Look and Details, collection layouts, Search, Downloads, Calendar, administration forms and DVR. Port the wide Calendar agenda with persistent selection and inspector, and the wide Settings list with a live preview. Choose these layouts from the current window size so split windows can return to the compact navigation.
- [ ] Verify keyboard navigation, app-wide keyboard shortcuts, VoiceOver, large text, touch target geometry, trackpad/controller behavior and popover/sheet dismissal. Cover native controls at each size, not just compilation of a shared view.
- [ ] Verify playback timeline rotation, same-title close, Picture in Picture, AirPlay, protected transport, offline transfers, guide preview and exact receiver behavior where supported. Record the observed interval between AVKit and Moonfin hiding and verify both layers return after one picture tap from fully hidden.
- [ ] Run targeted signing and tablet runtime checks for new iPhone features plus an integrated broad iPad suite. Record physical iPad checks separately from signed simulator checks.

Exit with two signed size classes and physical smoke evidence for system interactions when hardware is available.

## tvOS

### 5. Living-room navigation and playback

**Weeks 6–9.** Reuse verified shared contracts from milestones 1–3. Start focus-contract tests earlier when they do not depend on an unfinished iPhone behavior.

- [ ] Complete Siri Remote focus and Back on Home styles, Media Bar, Search and keyboard suggestions, collections, title details, guide, recordings, queue and Settings. Cover long lists, repeated navigation, initial and restored focus, directional remote input and release, selection while scrolling and interrupted playback. Exercise remembered-user and recent-server suggestions, locale keyboard input, caret movement, paste and one-level Back.
- [ ] Verify native remote player controls, channel preview and DVR navigation, Next Up, Still Watching and marker priority, queues, secondary subtitle choices and spacing, speed, EDL, resume and system overlays on the supported receiver paths. Verify on physical Apple TV where required, including HDMI surround formats, HDR and frame cadence.
- [ ] Port the signed Top Shelf extension, the account-aware cache publisher and cold/warm deep links. Verify that a tile opens its exact authorized title or library after profile switches and stale cache updates. Audit Now Playing and remote media commands across supported player routes.
- [ ] Cover profile setup, device links and phone-to-TV certificate import scoped to the exact HTTPS origin. Cover parties, remote messaging and games/controller interaction. Verify Apple TV reader availability for EPUB, comics and PDF with remote page controls, saved progress and one-level Back. Ordinary offline downloads are outside the pinned tvOS behavior.
- [ ] Verify Aerial handoff, sleep, wake, paused playback, resume and Siri Remote/controller input on actual hardware. Retain signed tvOS guide navigation and playback regressions alongside the hardware evidence.

Exit with a signed remote regression across the primary navigation paths plus a hardware smoke test or documented dependency for each system-only workflow.

## Integration and schedule

| Window from plan start | Release gate |
| --- | --- |
| First 2 workdays | Restore interrupted slices where evidence exists. Write tests before recreating missing patches. Publish the current work list and confirm simulator ownership. |
| Weeks 1–3 | Ship iPhone playback, DVR and provider settings in small independently verified deltas. Recheck stock Jellyfin EDL and Plex handoff regressions. |
| Weeks 3–7 | Close shared catalog, offline, administration, accessibility and multi-device gaps. Verify iPad layouts and cross-feature interactions as they become stable. |
| Weeks 6–9 | Finish tvOS-specific focus, playback and hardware checks. Run signed integrated iPhone and iPad gates in parallel with final TV verification. |
| Weeks 9–12 | Audit each pinned Flutter capability against the inventory and signoff matrix. Resolve coverage holes, validate supported combinations, and rerun the integration and hardware gates. |

These are planning ranges for three parallel workstreams with access to the required stock fixtures and hardware. Provider credentials, receiver hardware, a licensed Emby DVR or real background delivery can extend their own verification dates. Keep those checks visible separately so independent implementation can continue. Re-estimate from signed acceptance results at the end of each milestone.

Every feature handoff includes a source reference, tests before production changes, a signed relevant device run, integration or build coverage for affected platforms, exact cleanup, and the pushed commit. The final signoff should tie each outstanding inventory row to completed evidence or a documented source/platform restriction.
