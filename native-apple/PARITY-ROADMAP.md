# Moonfin Native remaining parity plan

## Priorities

1. **Jellyfin first.** Finish Jellyfin’s user-facing behavior and acceptance on the primary platforms before opening new Plex, Emby or Silo parity work. Shared changes can serve more providers when their behavior is already proven.
2. **Playback, then everyday use.** Give actual playback, EDL, correct source-time reporting, player controls and the common Home, Search, Details, library, downloads and DVR flows the first implementation and verification slots. Schedule broader administration after those workflows. Take on an admin dependency earlier only when it enables a user-facing workflow.
3. **iPhone, Apple TV, then iPad.** Keep iPhone as the first acceptance target. Give Apple TV the next implementation and device slots, including its living-room playback and navigation. Maintain existing iPad checks where shared changes affect them and schedule its dedicated parity milestone after Apple TV.

## Checkpoint and how to use this plan

The planning baseline is SwiftUI commit `baf65f62d`. The Flutter functional reference is `fa455bc06`, the EDL-enabled branch point. Use the [feature inventory](PARITY-INVENTORY.md) for shipped behavior and the [test map](PARITY.md) for individual Flutter-to-native scenarios. This plan tracks implementation, verification and provider limitations at milestone level. A milestone is complete when its remaining behaviors are implemented or their exact platform or provider limits are documented with evidence. Keep implementation, signed simulator, stock server and physical-device results distinct.

| Work now | Status | Next checkpoint |
| --- | --- | --- |
| Jellyfin Apple TV Search copy comparison | Catalog workstream. Audit the signed iPhone file and viewer facts in the native Siri chooser. | Verify useful per-copy details and exact focus through delayed or unavailable responses. |
| Jellyfin Apple TV play from a selected music playlist entry | Music workstream. Audit exact Siri row Play and the retained Now Playing queue. | Check the exact duplicate entry and the original session across Menu and reopen. |
| Jellyfin iPhone selected picture subtitle on HLS Episode steps | Playback workstream. Audit an active exact embedded PGS subtitle through a manual episode change. | Confirm authorized stock picture cues, original EDL, and safe missing or ambiguous matches. |
| iPad playback controls | Paired focused checks passed on the branch | Maintain targeted checks on affected shared playback code. Run the broad iPad checkpoint in its platform milestone. |

At the start of each slice, add its scope, owner and acceptance checks to the active table. At handoff, record the pushed commit, verification and disposal of owned test resources in the inventory and move the active row to its successor. Leave unverified items open. Write feature tests first, finish the scoped feature set, then run one focused batch covering affected behavior. Reuse signed results for equivalent, unchanged code paths. Include playback regressions when a change can affect playback. Compile each affected Apple platform when a shared change calls platform-specific APIs. Reserve full suites for broad changes or platform checkpoints. Use an exact branch snapshot for test runs and verify the checked-in [simslim profile](Integration/README.md#simulator-background-services) for each dedicated test simulator before testing and before retirement. Keep signed receipts and patches needed to reproduce the result.

## Completed slices

- Jellyfin iPhone Play from a selected private music playlist entry, `b393551fe`. One focused signed stock check verified the second occurrence of a repeated song with its exact previous and upcoming entries. A real queue change invalidated the stale action before playback started. Normal tap still opened Details. Browsing and reopening reused the same session, and Stop ended it once. Dedicated resources were retired.
- Jellyfin iPhone Search copy comparison, `f78700946`. Two focused signed stock checks verified exact per-copy video, audio, file size, and watch state across two ordinary Jellyfin viewers. Series showed only the watch state Jellyfin supplied. A delayed response stayed with its old chooser, revoked access showed Unavailable, and linked confirmation remained explicit. Dedicated resources were retired.
- Jellyfin Apple TV selected primary SubRip on manual HLS episode steps, `291dfaaf9`. Two focused signed stock checks verified visible reindexed captions in both directions, exact audible AAC and EDL, and old Stop and encoder release before the successor. An ambiguous track stayed Off with no sidecar read. Native Close restored Play focus. Dedicated resources were retired.

- Jellyfin Apple TV private music-only playlist playback while browsing, `9a8713485`. Two focused signed stock checks verified duplicate queue entries, one-level Siri Menu, continued audio, exact Now Playing reopen without another session or queue read, and one accepted Stop on Close. A mixed playlist retained ordinary playback. Dedicated resources were retired.
- Jellyfin Apple TV merged Search copies across two servers, `63119b108`. Two focused signed stock checks verified the native Search Scope in the header, matching Movie and Series copies in grid and single-result views, and exact Siri Menu focus. Cancel made no Details requests. Explicit confirmation opened the exact linked copy using its authorized viewer. Dedicated resources were retired.
- Jellyfin iPhone private music-only playlist playback while browsing, `4cd3af0b5`. One focused signed stock test verified the complete private order, authorized artwork, two separate occurrences of a repeated song, and reopening the same session. Each Next waited for one accepted Stop, and direct Stop worked from Home. Mixed playlists kept the ordinary player. Dedicated resources were retired.

- Jellyfin iPhone selected primary SubRip on manual HLS episode steps, `7e64a72d0`. One focused signed stock test verified visible reindexed Spanish on Next and Previous, retained independent AAC, safe captions Off without a sidecar read when the match was ambiguous, and exact EDL positions. The successor started only after both accepted Stop and encoder release. Dedicated resources were retired.
- Jellyfin Apple TV embedded text subtitles on manual Direct Play episode steps, `2bf1f3091`. Three focused signed stock checks verified the actual reordered Spanish cue, independent Japanese AAC, exact EDL positions, and safe handling of a refused Stop. When the exact successor has indistinguishable native caption choices, that episode starts with captions Off without saving a preference. Native Close restored Play focus. Dedicated resources were retired.

- Jellyfin iPhone merged Search copies across two servers, `18eeeb581`. Three focused signed stock checks verified exact same-type provider identity, no merging for unrelated equal item IDs, independent stock viewer permissions, the native source chooser, and explicit linked account confirmation. Cancel and decline made no Details request. Local Details retained the Search context on Back. Dedicated resources were retired.
- Jellyfin iPhone inline album mini-player, `90d112fb9`. One focused signed iOS 27.2 stock test collapsed the native tab bar by scrolling a real library. The native action sheet appeared above Search and both physical Next and Stop taps worked without reopening the player. Jellyfin recorded one Start and Stop for each exact track. Dedicated resources were retired.
- Jellyfin Apple TV album playback while browsing, `0d90176c3`. Two focused signed stock checks verified that Siri Menu closes the nested Queue first, then returns to the original Details while the album keeps playing. Now Playing reopened the exact session and queue and restored the focused Library on return. Explicit Close sent one Stop after one original Start. Dedicated resources were retired.
- Jellyfin Apple TV Random Library sort, `197662f9c`. Two focused signed stock checks verified raw filtered paging with overlapping pages, deduplication, the exact searched Movie, and Siri Menu and adjacent focus after Details. TV Shows Random and independent saved Movie preferences passed. Jellyfin can reshuffle each page independently. Dedicated resources were retired.
- Jellyfin iPhone embedded text subtitles on manual Direct Play episode steps, `137697aa6`. Two focused signed stock checks verified the actual reordered Spanish cue in both directions, independent Japanese AAC, exact EDL positions, and no successor after a refused Stop. Indistinguishable native language options fall back to Automatic. Dedicated resources were retired.
- Jellyfin iPhone album mini-player artwork, Next, and Stop, `ae40c8777`. One focused signed stock test verified the exact tagged cover, playback and queue identity through Next, accepted Stop before advancing, and direct Stop while browsing. Refusal retained the current track, and an extra tap during the held Stop sent no extra request. The collapsed accessory menu has separate runtime verification pending. Dedicated resources were retired.
- Jellyfin iPhone Random Library sort, `f2589095f`. Two focused signed stock checks verified exact Movie and TV Shows scopes, saved filtering, raw Jellyfin paging with repeated IDs, deduplicated visible cards, and Details Back without another draw. Searching from the bottom brought the result into view with no remote search. Each Jellyfin page can reshuffle independently. Dedicated resources were retired.
- Jellyfin Apple TV clean HLS audio and Primary Off on manual episode steps, `7efade8ee`. Two focused signed stock checks verified actual audio for exact reordered AAC, ambiguity fallback with independent Primary Off, original EDL timing, and no successor before both exact Stop and encoder release. Siri Close restored Play focus. Dedicated resources were retired.
- Jellyfin iPhone online album mini-player, `27b5d0234`. One focused signed stock test verified Minimize back to browsing, native tab accessory playback controls, continued background playback, and reopening the same queue without a second Start. Close and an independent profile switch each stopped their exact session once. The stale accessory disappeared on the profile change. Dedicated resources were retired.
- Jellyfin Apple TV Library activity sorting, `8a1173c89`. Two focused signed stock checks verified all six Siri-selected directions for Play Count and Date Episode Added, with Favorites and separate library settings intact. Details and Menu preserved the exact card and adjacent focus. The workflow made no playback calls or provider writes. Dedicated resources were retired.
- Jellyfin iPhone clean HLS audio and Primary Off on manual episode steps, `e03b4d611`. One focused signed stock test verified reordered AAC and Automatic for an ambiguous match while Primary stayed Off. Real decoded audio and each original EDL position matched. The successor waited for exact old Stop and encoder release, and native Close retired the same session. Dedicated resources were retired.
- Jellyfin iPhone Library activity sorting, `9ad24c067`. Two focused signed stock checks verified ascending and descending Play Count in Movie and TV Shows libraries, and Date Episode Added in TV Shows. The stock query preserved Favorites, used the title tie-break, and kept preferences separate by viewer and library. Details and Back preserved the ordered view. The workflow made no playback calls or provider writes. Dedicated resources were retired.
- Jellyfin Apple TV Siri Play/Pause during synchronized album playback, `1a5356dfa`. Two focused signed stock checks verified an ordinary guest's refused and accepted commands, one suppressed extra press while acknowledgement was pending, and no local resume before Jellyfin's exact response. The same track occurrence and session paused normally without queue changes or another Start. Dedicated resources were retired.
- Jellyfin Apple TV Direct Play track carry on manual episode steps, `898ad84fe`. Three focused signed stock checks verified Siri transport, reordered AAC in actual output, fallback for ambiguous audio with independent Primary Off, refusal and held Stop, and exact EDL positions. Manual step choices leave the existing Episodes browser preference intact. Dedicated resources were retired.
- Jellyfin Apple TV Watch Together Join during album playback, `da9f868d8`. Two focused signed stock checks verified the native confirmation, Cancel and refusal preserving local playback, and exact guest cleanup when access to the host's song was refused. Successful Join adopted the host's exact duplicate track at 13 seconds after one original Stop. Create remained accessible. The host queue stayed intact. Dedicated resources were retired.

- Jellyfin Apple TV recommendation visibility for Movies-only and TV Shows-only, `fca6ea77e`. Two focused signed stock checks covered both scopes with both ranking sources, exact typed libraries, ordered server results and late Details. Siri Menu restored each selected card with adjacent navigation. The workflow made no playback calls or provider writes. Dedicated resources were retired.
- Jellyfin iPhone Direct Play track carry on manual episode steps, `a6024ef51`. Two focused signed stock checks verified the exact AAC choice across reordered stream indices, Primary Off with a real forced subtitle, and default audio on an ambiguous match while Primary stayed Off. The decoded audio and each exact EDL position matched the fixtures. Refused Stop left the original session intact. Dedicated resources were retired.
- Jellyfin Apple TV Group Queue focus during synchronized album playback, `71dceb7df`. Two focused signed stock checks verified the real Siri route, exact initial focus on a duplicate track's current occurrence, browsing the adjacent entry, and one Menu back to Group Queue. The same guest session responded to the companion. Browsing sent no playback or queue commands. Dedicated resources were retired.

- Jellyfin iPhone recommendation visibility for Movies-only and TV Shows-only, `7b2230a60`. Two focused signed stock tests covered all four combinations of media scope and ranking source. Each used visible typed seed parents and returned to the exact late card. Moonfin ranked visible candidates, while Media Server preserved the authorized Jellyfin order. The test caused no playback or provider writes. Dedicated resources were retired.
- Jellyfin Apple TV Watch Together Create during album playback, `67af2baf8`. Two focused signed stock checks verified native Siri access, Cancel and Menu return, and no stop after server refusal. A refused queue write left only the newly created group. A successful handoff used the exact three-song order, current song and position, with one accepted original Stop before synchronized Start. Siri recovered Watch Together through adjacent controls after refusal. Dedicated resources were retired.
- Jellyfin Apple TV library visibility in both mixed recommendation modes, `1dde738fa`. Two focused signed stock checks verified one native Siri Remote transition between Moonfin and Media Server. Both used exact visible seed parents. Moonfin used only scoped candidates, and Media Server preserved Jellyfin's native response order. Late Details and exact Siri focus return passed in both modes, with no playback or provider writes. Dedicated resources were retired.
- Jellyfin Apple TV chapter-first Previous and Next for eligible Series playback, `de035550c`. Two focused signed stock checks verified native Playback Options, exact chapters and adjacent Episodes on their own EDL clocks, and no successor request before exact old Stop and release. A refused Stop kept the original Episode. Siri Remote Play/Pause worked on return, and Back restored Play focus in the exact Episode Details. Dedicated resources were retired.
- Jellyfin iPhone chapter-first Previous and Next for eligible Series playback, `729f5d366`. One focused stock signed test verified that the controls hide with the player and reappear with one tap. Previous and Next stepped through the original chapters and both adjacent episodes on their own EDL clocks. A refused Stop kept the original episode. Accepted Stop and encoder release preceded the successor request, and Close returned to the same Series. Dedicated resources were retired.
- Jellyfin iPhone library visibility in mixed Media Server recommendations, `434924680`. Two focused signed stock tests verified visible Movie and Episode seed parents, exact same-viewer Similar requests with the Moonfin bypass, and Jellyfin's original result order. A viewer-hidden authorized suggestion remained in the server list. A late card opened exact Details and Back restored it. Denied titles stayed inaccessible, and navigation made no local ranking calls, writes, or playback requests. Dedicated resources were retired.
- Jellyfin iPhone Watch Together Join during album playback, `7b771d308`. A focused signed stock test verified Cancel and refusal on the same local track and clock, exact guest Leave after a refused song read, and successful adoption of the host's specific duplicate occurrence at 13 seconds after one accepted original Stop. The host queue and neighboring group kept their exact entries and position. Dedicated resources were retired.
- Jellyfin iPhone library visibility in mixed Moonfin recommendations, `9fd59a4fa`. Two focused signed stock tests verified visible Movie and Episode seed parents, global watch order, and locally ranked Movie and Series candidates constrained to visible libraries. Three hidden titles remained directly accessible, while two denied titles returned 404. A late cross-type card opened exact Details and Back restored it. Navigation made no unscoped Similar requests, writes, or playback calls. Dedicated resources were retired.
- Jellyfin Apple TV clean HLS Episode Quality with primary and secondary SubRip, `5ed735c60`. Two focused signed stock checks verified French at +500 ms through the capped change, then both French and Spanish at +500 ms and −300 ms on return to Automatic. Both incompatible descriptors were rejected while the original session stayed active. Audible Japanese, the original EDL, exact Stops and releases, and native Close passed. The separate Quality sheet Back issue remains open. Dedicated resources were retired.
- Jellyfin Apple TV Rewatch library visibility and focus, `a86b46c2a`. Two focused signed stock checks verified the Siri-accessible Library Navigation list row, real Hide and Restore with exact own-viewer preferences, and the resulting Movie and Episode parent scopes. Menu returned from exact Details to the same selected card. The test started no playback. Dedicated resources were retired.
- Jellyfin iPhone clean HLS Episode Quality with primary and secondary SubRip, `7fbd06398`. One focused signed stock test verified exact French at +500 ms through the capped change, then French and Spanish at independent +500 ms and −300 ms delays on return to Automatic. Each mismatched descriptor preserved the original. Audible Japanese, exact edited clock and ownership, one authenticated read per subtitle, and native Close passed. Dedicated resources were retired.

- Jellyfin iPhone Watch Together Create and Start Together from an active album, `884923242`. One focused signed stock test verified Cancel and refusal on the same local track and clock, exact cleanup after a refused queue write, and acceptance only after Jellyfin confirmed the album order, selected occurrence, and position. The original Stop preceded synchronized Start at the same exact ticks. The new sheet copy currently uses English fallback. Dedicated resources were retired.
- Jellyfin Apple TV clean HLS Episode Quality with a primary embedded PGS cue, `94d90c349`. Two focused signed stock checks confirmed the same +500 ms bitmap, audible Japanese, and the original edited clock through a refused descriptor, 2 Mbps, and Automatic. Jellyfin recorded one exact bitmap read and each required Stop and release. Native External Subtitles returned to working first-press transport. The separate Quality Back issue remains open. Dedicated resources were retired.

- Jellyfin iPhone Rewatch library visibility, `104c258ef`. A targeted request test and signed stock iPhone UI verified exact compatible library filters. Hide and Restore each wrote to Jellyfin once and read back the exact viewer preference. Hidden authorized media remained accessible, denied titles returned 404, and the exact Movie and first Episode opened Details without playback. Dedicated resources were retired.
- Jellyfin iPhone clean HLS Episode Quality with a primary embedded PGS cue, `d2a5bb139`. One focused signed stock test verified actual color changes at +500 ms and kept that bitmap, Japanese audio, and the original edited clock from Automatic to 2 Mbps and back. A changed descriptor preserved the original playback. Exact Stop and release, one authorized picture-subtitle read, and native Close passed. Dedicated resources were retired.
- Jellyfin Apple TV mixed Home recommendations beyond item 15, `718acc4fd`. Two focused signed stock checks verified both exact anchor rows, mixed candidates, and one Similar request per anchor. Siri Remote reached the exact late Series, Menu returned to the same visible card, and both adjacent moves worked. Navigation made no additional recommendation requests, writes, or playback calls. Dedicated resources were retired.
- Jellyfin Apple TV SyncPlay group discovery, `370146e33`. Two focused signed tests against stock Jellyfin 12.4 verified group-scoped rosters, native Refresh focus, stale Join protection during a pending or refused refresh, and one exact idle Join and Leave. Siri Remote Menu returned once from either directory state. Focus returned to Refresh after Leave, with a directional move to the previous group. The test caused no playback. Dedicated resources were retired.
- Jellyfin Apple TV clean HLS Episode Quality switch with an active secondary cue, `410bda4f1`. Two focused signed stock tests verified Automatic to 2 Mbps and back, the original source clock and EDL, audible Japanese, delayed Spanish, Primary Off, and exact Stop and release. An incompatible subtitle descriptor left the original session intact. Native External Subtitles Back passed first Play/Pause. Separate Quality Back diagnostics remain open. Dedicated resources were retired.
- Jellyfin iPhone mixed Home recommendations beyond item 15, `db2d4dfd7`. Two focused signed tests verified ranking and navigation. Stock Jellyfin 12.4.0 supplied the watched Movie and one exact Series parent for two played Episodes. A cross-type Series beyond item 15 opened its exact Details and Back restored the same card. A restricted Movie and a restricted Series remained inaccessible. Scrolling and returning made no additional recommendation reads or writes. Dedicated resources were retired.
- Jellyfin iPhone SyncPlay group discovery, `5d223acab`. A focused signed stock Jellyfin 12.4 test distinguished two groups with the same name by their participant lists. A pending or refused refresh prevented stale joins, and a fresh list enabled one exact idle Join and Leave. Jellyfin received no playback requests. Dedicated resources were retired.
- Jellyfin Apple TV Home Series recommendations beyond item 15, `02b5c2b28`. On stock Jellyfin 12.4.0, two watched Episodes resolved to the same exact authorized Series parent. Siri Remote opened the intended Series, Menu restored the same card, and Left and Right reached its neighbors. The test observed one Series candidate read and one parent Similar read, with no playback or writes. Both targeted signed tests passed. Dedicated resources were retired.
- Jellyfin iPhone clean HLS Episode Quality switch with an active secondary cue, `603bea88c`. Signed stock verified Automatic to 2 Mbps and back, unchanged audible Japanese, visible delayed Spanish, Primary Off and both original session ownership checks. A descriptor mismatch left the original session intact. Dedicated resources were retired.

- Jellyfin Apple TV Since You Watched Movie continuation, `7bea7f05d`. Two signed stock checks verified real Siri focus beyond 15, exact selected Details, same-card Menu and adjacent directional input without repeating the recommendation reads. No playback or writes. Dedicated resources were retired.

- Jellyfin iPhone SyncPlay Repeat and Shuffle, `83bd7686e`. Signed stock verified all three repeat modes, both shuffle values, authoritative updates after held responses, and refusal with unchanged state. The same current occurrence and paused clock stayed intact. Dedicated resources were retired.

- Jellyfin Apple TV clean HLS Episode Audio switch with an active secondary cue, `fcca1a2a7`. Two signed stock checks verified audible English and Japanese, visible Spanish, independent Primary Off, retained playback after refused Stop, exact accepted handoff and first Siri Play/Pause after Back. Dedicated resources were retired.

- Jellyfin iPhone Home Since You Watched beyond 15, `51655d24c`. Signed ranking and stock UI checks verified the identical first 15, an authorized lower-ranked card, exact Details and same visible card after Back. No recommendation-specific query repeated, and restricted library items remained unavailable. No playback or writes. Dedicated resources were retired.

- Jellyfin Apple TV in-player SyncPlay upcoming queue edits, `9f683dce7`. Two signed stock checks verified exact duplicate occurrence moves and removal, a held update with separate Siri focus preserved, safe refusal, and the same paused current item. No other group command issued in the passing run. Dedicated resources were retired.

- Jellyfin iPhone clean HLS Episode Audio switch with an active secondary cue, `9d7af0571`. Signed stock verified audible original and replacement tracks, the exact visible Spanish cue through refused and held handoffs, independently Off primary captions, and accepted Stops and encoder releases. The measured replacement time remained within one microsecond of the original. Dedicated resources were retired.

- Jellyfin iPhone in-player SyncPlay upcoming queue edits, `77ea078b8`. Signed stock verified numbered same-title rows, exact moves and one exact removal, refusal with unchanged order, and disabled pending controls until the real stock group update arrived. The original paused video and current occurrence stayed intact. Dedicated resources were retired.

- Jellyfin canonical Movie secondary subtitles, `a01d38f15`. Three signed stock checks verified saved independent Spanish cues and explicit Off on iPhone Direct Play and clean HLS and Apple TV clean HLS. Burned-in French stayed separate, the original tracks and EDL stayed exact, and all adopted sessions stopped and released their encoders. Dedicated resources were retired.

- Jellyfin iPhone incoming title links on cold startup, `079b639c2`. A signed stock case verified that an exact saved viewer restores before full Movie Details opens and that one Back returns Home. Signed-out, mismatched, unbound and PIN-protected cases were refused, with the optional PIN status supplied by the fixture. No playback or writes. Dedicated resources were retired.

- Jellyfin Apple TV in-player SyncPlay Ignore Wait, `cd906f7ee`. Two signed stock checks verified the existing Siri control without product changes. A held acknowledgement suppressed another Select, refusal kept the confirmed state, Menu restored Group focus, and the original video stayed paused at eight seconds. Dedicated resources were retired.

- Jellyfin iPhone incoming title links with an active profile, `081d3f57f`. A signed stock case verified system Open, exact Movie, Series and Episode Details and Back, rejected mismatched and unbound inputs, and made no playback or provider writes. Cold launch before profile restoration remains a separate check. Dedicated resources were retired.

- Jellyfin iPhone in-player SyncPlay Ignore Wait, `1bc0b16db`. One signed stock workflow verified exact member On and Off, one refused Off preserving On, a held acknowledgement without duplicate requests, and same paused playback with no group command. Stock acknowledges its session-specific setting. Dedicated resources were retired.

- Jellyfin Apple TV clean HLS Episode secondary subtitles, `e48de8b9e`. Two signed stock checks verified restored visible Spanish, independent burned-in French, explicit Off, unchanged sibling and first Siri Play/Pause. Five exact original sessions stopped and released their encoders. Dedicated resources were retired.

- Jellyfin Apple TV in-player SyncPlay group and Leave, `3fdd40fce`. Two signed stock checks verified exact Group focus and independent Queue, denied Leave with the group intact, accepted guest detach on the same local session, and one resume and pause from two bare presses. Siri Menu reported one local Stop and the owner’s group continued. Dedicated resources were retired.

- Jellyfin iPhone HLS Episode secondary subtitles, `165619ff6`. One signed stock workflow verified visible selected and restored Spanish on the exact clean rendition, independent burned-in French, no cue on the other Episode, and explicit Off. All five original-clock sessions had accepted Stops and encoder releases. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV private playlist Rename, `dfeee2e68`. Three signed stock checks verified one owner name-only update, unchanged ordered duplicates and sharing, read-only Verify, refusal and cancellation without writes, and Back to the same renamed playlist. No playback ran. Dedicated resources were retired.

- Jellyfin iPhone in-player SyncPlay group and Leave, `11e51e7e6`. Signed stock with a real owner and guest verified group information, refusal without leaving, one accepted guest Leave, and the same local video at eight seconds. A later owner Seek stayed on the host. One local Stop closed playback without a group-wide command. Dedicated resources were retired.

- Jellyfin iPhone Secondary Subtitles and preferred-language ranking, `0e904bf7c`. Three signed checks verified new profile Off, existing preference preservation, ranked picker without automatic choice, explicit visible text, zero reads while disabled and exact same-source restored choice. Only the affected selector repeated for native picker fixture corrections. Dedicated resources were retired.

- Jellyfin Apple TV Edit Playlist Move Up and Move Down, `10f9d856b`. Four signed stock checks across Move and the directly affected Remove path verified exact ordered readback, stable Siri occurrence focus and nearest surviving Remove focus. Hidden, ambiguous and stale rows issued no move. An ordinary collection write was refused and remains in the admin milestone. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV completed DVR Episode Create and Add, `27512fd11`. Three signed stock checks verified one exact private creation containing only the authorized completed Episode, read-only Verify, peer refusal, and same recording Back. No playback or extra tuner opened. Dedicated resources were retired.

- Jellyfin iPhone exact Episode secondary subtitle restore, `5b0e6223e`. One signed stock workflow verified visible authored French and Spanish on their own original episodes, explicit Off, no French sidecar on the successor, six exact Direct Play sessions and accepted Stops. Primary and audio were verified through their player controls. Only stock SRT was tested. Dedicated resources were retired.

- Jellyfin Apple TV completed DVR Episode Add to Playlist, `2c7543bd0`. Two signed stock checks verified an exact ordered private append, a read-only Verify after interrupted readback, protected peer and active recording state, and Siri Menu back to the same recording. No playback or new tuner opened. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV Series Search private Add and Create, `2919c9d10`. Three signed stock checks verified the exact authorized Series, ordered expansion of all 67 episodes, intact earlier duplicate entries, and read-only Verify after interrupted accepted writes. Both paths returned to the same Search result and no playback started. Dedicated resources were retired.

- Jellyfin iPhone completed DVR Episode Add to Playlist, `7c1402f4e`. Signed stock verified one exact ordered append to the viewer's private list, exact Episode and parent readback, and Back to the same recording. Refusal, stale public destination and Cancel made no write. No playback or new tuner started. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV standalone Season Episode Go to Series, `eaa429acc`. Three signed stock checks verified the exact parent, safe refusal and dismissal, one-level Back, and no duplicate parent from nested Season or direct Series. Siri restored the exact Episode after refusal and Back. No playback or writes, and dedicated resources were retired. Spotlight modal navigation remains open.

- Jellyfin Apple TV alternate in-player Chapter Previews, `6f34221ba`. Signed stock verified distinct tagged artwork, original-clock Jump, the first bare Play/Pause and one exact Stop for both Direct Play and HLS. HLS released its encoder. Optional External Subtitles were outside this fixture’s eligibility. Only affected selectors repeated for test navigation and relay corrections. Dedicated resources were retired.

- Jellyfin Apple TV DVR completion during playback, `2d2bdea89`. Two signed stock checks verified the same growing source became a finite episode, one accepted Stop before exact completed Details readback, the updated title and actions, and Siri return to the renamed recording row. No other playback or tuner opened. Dedicated resources were retired.

- Jellyfin Apple TV Nouveau Details alternate Movie Chapters, `a8ed6a7ba`. Two signed stock checks verified the distinct tagged artwork, one original alternate Direct Play from its own EDL boundary. One Siri Menu sent the Stop and restored the same alternate chapter card. Dedicated resources were retired.

- Jellyfin Apple TV completed DVR Watched actions, `0284c8279`. Two signed stock checks verified exact Mark Watched and Mark Unwatched and stable Siri focus as Restart disappeared. Neighbor and peer data stayed intact, the separate active recording kept growing, and no playback started. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV Series Library Create and Add, `1008b683d`. Three signed stock checks verified one private creation with all 67 authorized episodes in order, refused stale paging without writes, and read-only Verify after an interrupted readback. Existing playlists stayed intact and Siri focus returned to the original Series. Dedicated resources were retired.

- Jellyfin iPhone Nouveau Details alternate Movie Chapters, `909568e32`. Two signed stock checks verified visibly distinct edition artwork, an exact chapter starting at the alternate’s own EDL boundary, one accepted Stop and the same chapter on Back. The exact edition denies sibling artwork and missing authorization. Dedicated resources were retired.

- Jellyfin Apple TV saved recording Go to Series, `c7b7dc4ec`. Two signed stock checks verified the exact recorded Series and Season, both saved episodes, refused and delayed response handling, and one Siri Menu press per screen through the original record to Recordings. The focused run verified the nested Back repair. No writes or playback started. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV Movie Library and Episode Details Create and Add, `65ceaa4d9`. Signed stock verified one private create per deliberate action, exact sole membership, refused Season access without writes, and read-only Verify after interrupted accepted readback. Both returned to the original cards. No playback ran, and dedicated resources were retired.

- Jellyfin iPhone live primary text Size and Vertical Offset, `7c3ca9e32`. Two signed checks verified exact optical glyph size and picture-relative offset in paused stock Direct Play, independent secondary text, saved Settings, Standard and HDR profile routing and peer isolation. The original EDL session stopped once. Dedicated resources were retired.

- Jellyfin iPhone saved recording Go to Series, `1fd0dfc91`. Signed stock verified the exact completed recording’s DVR-library Series and Season, both saved episodes, denial and mismatched parent protection, and Back through Series and the original recording to Recordings. The native route retains its own navigation stack. No writes or playback started. Dedicated resources were retired.

- Jellyfin Apple TV Episode card playback, viewer actions and playlists, `5d6c529df`. Two signed stock checks verified original Play and Resume, exact owner Favorite and watched changes, one private playlist addition and refused public access. Siri Menu returned to the exact Episode from Details, player and picker. Spotlight still needs separate Apple TV runtime verification. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Record Series from a current airing, `09c4d3f3a`. Two signed stock checks verified the three exact mode outcomes, preserved the existing active timer ID, recorded no app playback, and restored each exact Siri airing. Only test navigation needed correction. Dedicated resources were retired.

- Jellyfin Apple TV online PGS Subtitle Delay, `e1f05e435`. Signed stock verified exact bitmap timing, unchanged independent secondary placement, Reset and Off on original Direct Play and embedded HLS. Native Siri Back and the first bare Play/Pause worked. Only the embedded fixture repeated after test navigation corrections. Dedicated resources were retired.

- Jellyfin iPhone Episode card playback, viewer actions and playlists, `f19de26f0`. Signed stock verified Play and Resume on exact original sessions, owner Favorite and watched actions, a private playlist addition and denial after it became public. Native short tap, Back and both hide actions remained available. The same run verified Spotlight menu placement and picker dismissal. Dedicated resources were retired.

- Jellyfin iPhone standalone Guide Record Series from a current airing, `60f73dec9`. Signed stock verified one exact rule for each choice, a skipped rerun with no timer, an actual new recording, and retention of a pre-existing active timer ID when it joined the new rule. Refusal and dismissal did not write. Guide refreshed and no app playback started. Dedicated resources were retired.

- Jellyfin iPhone online PGS Subtitle Delay, `e6173f83c`. A signed unit and two stock playback checks verified exact original-clock cue changes at a held frame, Reset, independent secondary text, and Off on the same external Direct Play or embedded HLS session. Only the two affected UI selectors repeated after AVKit test-driver corrections. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Watch Channel Live, `92fc2e48a`. Two signed stock checks verified all three airing labels, exact authorization, one live session and tuner release, and no recording writes. Siri Menu returned first to the focused Watch row and then the same Favorites airing and window. The focused run verified the return focus repair. Dedicated resources were retired.

- Jellyfin Apple TV Episode activity in Series and Season Details, `4d5179875`. Two signed stock checks verified both local hide actions, exact Siri Select and Menu focus, immediate Home changes and unchanged Jellyfin bookmarks. Independent rows and the other viewer stayed intact with no provider writes or playback. The Spotlight grid remains flagged for runtime. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV alternate Movie Direct Play with Automatic audio and captions, `5702e446e`. Eleven signed stock checks covered native Automatic English audio, exact Off, embedded MOV_TEXT and external SRT at the original alternate EDL, exact incompatible fallbacks, same-index sibling refusal, and retaining Off after deliberately playing without edits. Dedicated resources were retired.

- Jellyfin iPhone standalone Guide Watch Channel Live, `4ba86cb66`. Signed stock verified Watch Live for current and Watch Channel Live for past or future airings. An exact channel refusal prepared nothing. Deliberate playback opened one tuner, then reported one exact Stop and Close and kept the selected airing and Guide window. Dedicated resources were retired.

- Jellyfin iPhone Episode activity in Series and Season Details, `99c0c7b29`. Signed stock verified exact Episode Hide from Continue Watching in the Season shelf and exact Series Hide from Next Up in direct Series Episodes. Both updated Home locally, preserved server bookmarks and had no playback or provider writes. The Spotlight grid shares the action and still needs its own runtime check. Dedicated resources were retired.

- Jellyfin Apple TV standalone timeline Guide channel Favorites, `33af2b853`. Signed stock verified one exact add and remove, viewer-specific readback, the same Guide window, and no playback. A surviving airing kept exact Menu return. Removing the focused favorite kept its row through navigation, then removed it when the Favorites control gained focus. One Left press reached All. Focus candidates were retired and dedicated resources removed.

- Jellyfin iPhone and Apple TV alternate Movie Direct Play with explicit AAC and captions, `077d67567`. Signed stock verified exact audio with Off, embedded MOV_TEXT or authenticated SRT on the alternate’s original EDL, and reset both selections on edition change. A sibling descriptor with the same index was refused. Incompatible fallbacks kept both indices and released their encoders. Only one TV fallback selector repeated for a caption assertion correction. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV Movie Library Hide from Continue Watching, `47b019844`. Signed stock verified the exact bookmarked Movie, immediate local Home visibility and intact server bookmarks. Fresh Movies, parent Series with bookmarked children and separate viewers kept their previous state. No playback or provider writes. Only the affected TV selector repeated after a Siri fixture correction. Dedicated resources were retired.

- Jellyfin iPhone Series Library context actions, `e720bd41a`. Signed stock verified exact next-episode Resume and fresh Play, four Series-only Favorite and watched actions, and one authorized ordered private playlist append preserving duplicates. Read-only Verify recovered a simulated failed response with no duplicate write, and Details returned to the exact grouped Series. Only the affected selector repeated for touch fixture corrections. Dedicated resources were retired.

- Jellyfin iPhone standalone timeline Guide channel Favorites, `72e719785`. A signed stock case verified one exact Favorite and Unfavorite, fresh viewer and channel readback, and Favorites membership in the same Guide window with one initial timeline fetch. Refusal and dismissal made no writes. Neighbor and peer state stayed unchanged, with no playback or tuner. Dedicated resources were retired.

- Jellyfin Apple TV Direct Play with explicit AAC on an alternate Movie edition, `fbe15b724`. Four signed stock checks verified exact original bytes and range, native Siri edition and audio choice, audible output, Automatic subtitles and source-specific EDL. Switching to the primary edition restored Automatic audio. The incompatible edition kept its exact AAC through confirmed releases. Dedicated resources were retired.

- Jellyfin iPhone Direct Play with explicit AAC on an alternate Movie edition, `1b92c3840`. Signed stock verified the exact original alternate bytes and range, audible selected audio at its own EDL, Automatic subtitles, and primary audio reset when switching editions. An incompatible alternate used its exact AAC index with accepted releases. Only that selector repeated after a relay fixture correction. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Record the current airing, `9f18b2000`. Two signed stock checks verified one exact active recording, production of a growing recording, one Guide refresh, and one Siri Menu back to the same airing. Dismissal and refused access made no timer write. Focus fixture retries used the same product, and dedicated resources were retired.

- Jellyfin Apple TV Series Add to Playlist, `5b817269d`. Two signed stock checks verified 67 authorized episodes append in exact order after 62 existing entries, preserving duplicate occurrences. A refused read after the one accepted write recovered through read-only Verify. Siri focus returned to the exact Series. A separate probe excluded blocked and removed episodes. Dedicated resources were retired.

- Jellyfin iPhone standalone Guide Record the current airing, `8ff0c7bc5`. The signed stock workflow verified one exact active recording, a growing file, fresh Guide status, and Watch Live and Cancel Recording. Dismissal, refused access and the simulated Future Only choice made no timer write. A clean exact build passed after a mixed-build attempt crashed before reaching Guide. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV Direct Play with explicit AAC and text captions, `2fbb10bd6`. Signed stock verified the selected audio and exact embedded MOV_TEXT or authorized external SRT at original EDL on both platforms. Ambiguous and incompatible sources kept both selected indices and released encoders after accepted Stops. Only the affected iPhone SRT selector repeated after correcting a native control assertion. Both simulators were retired.

- Jellyfin Apple TV Series Library context actions, `7624839fb`. Two signed stock checks verified exact next-episode Resume and fresh Play, one accepted Stop each, four Series-only Favorite and watched writes, and stable Siri reopening and Back to the exact grouped card. The focused fixture was adjusted for Siri action accessibility. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Record Series, `9cdc0d0a3`. Two signed stock checks verified all three episode choices, one exact rule per choice, fresh selected airing and Guide status, and one Siri Remote Menu press back to the same airing. Refused access and dismissal made no writes. The existing one-time timer and unrelated schedules stayed intact. Dedicated resources were retired.

- Jellyfin iPhone Movie Library context actions, `b4f67590d`. Signed stock verified grid Resume at 18 seconds, filtered list Play from zero, two accepted Stops, four exact Favorite and watched writes, and one confirmed private playlist addition. Dismissal made no write, and playback and Details returned to the same library and search. Only the affected selector was repeated after fixture setup and Close assertions were corrected. Dedicated resources were retired.

- Jellyfin iPhone and Apple TV Direct Play with explicit AAC and Subtitles Off, `428efeb47`. Signed stock verified audible selection, no forced caption and the exact original EDL on both platforms. Ambiguous and incompatible sources used the exact audio index and Off sentinel with accepted encoder release. Only the two affected selectors were repeated after correcting fixture assertions. Both sequential slim simulators were retired.

- Jellyfin iPhone standalone Guide Record Series, `fbc27cd77`. The signed stock workflow verified New Episodes Only, All Episodes and Episodes Not Already Recorded, one exact accepted rule per choice, fresh rule and airing readback, and Guide refresh. It preserved an existing one-time timer and made no write on dismissal or refused access. Only the affected selector was repeated after correcting the short-airing fixture tap. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Record an ordinary future airing, `0a686d4d5`. Two signed stock checks verified one exact unlinked timer, fresh selected Program and Guide state, and one Siri Remote Menu back to the exact airing. Dismissal and refused access issued no write. Neighbor timers stayed intact and zero playback started. Dedicated resources were retired.

- Jellyfin Apple TV grouped Favorite removal when a rail disappears, `a3694c314`. Signed stock verified persistent focus in another rail, focus on a real adjacent Movie when the selected rail disappears, and View Options when the final rail disappears. Back from Details restored the same Movie. Three exact owner removals preserved peer Favorites and bookmarks with zero playback. Only the focused selector was repeated after correcting the fixture HTTP status. Dedicated resources were retired.

- Jellyfin Apple TV Direct Play with explicit embedded AAC, `121cc9628`. Five signed stock checks verified native Siri selection, sustained audio on the exact original EDL, Automatic subtitles, and exact server fallback for ambiguous and incompatible sources with accepted Stop and encoder release. Shared iOS code compiled and dedicated resources were retired.

- Jellyfin iPhone standalone Guide Record an ordinary future airing, `f49439041`. A signed stock workflow verified fresh authorization and timer defaults, one exact accepted timer creation, confirmed selected Program and timer readback, Cancel Recording, and one in-place Guide refresh. Back and refused access made no writes. Neighboring schedules stayed intact and no playback started. Dedicated resources were retired.

- Jellyfin Apple TV scoped Movie Genre Collection Play and Shuffle, `b1c8a1bdf`. Two signed checks verified the complete 62-title queue, native Siri return, original source EDL, Resume at 18 seconds, and Shuffle starting at the first playable second after the 4-second cut. Both Direct Play sessions had one accepted Stop. The stock receipt was validated without repeating signed checks after correcting the runner's TV selector count. Dedicated resources were retired.

- Jellyfin iPhone Direct Play with explicit embedded AAC, `71e67ff5c`. Signed stock confirmed the unique native track with sustained live PCM, the original EDL and Automatic subtitles. Ambiguous and incompatible tracks used the exact server audio index with accepted Stop and encoder release. Only the two affected fixtures were repeated after correcting sample timing and synthetic keyframes. The Apple TV build compiled and dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Record a skipped airing, `4da5149e8`. Two signed stock checks verified one authorized reactivation of the exact skipped child, fresh selected Program and Guide readback, and one Siri Remote Menu press back to the same airing. Dismissal and refused access made no writes. Sibling and unrelated timers stayed scheduled. No playback started. Dedicated resources were retired.

- Jellyfin iPhone scoped Movie Genre Collection Play and Shuffle, `a76242954`. Three signed stock checks verified the complete 62-title queue, including authorized same-Genre linked members. Wrong-Genre and inaccessible titles were excluded. Play used the original 18-second bookmark, Shuffle started at zero, each session produced one accepted Stop, and Back returned to the same card. Dedicated resources were retired.

- Jellyfin iPhone standalone Guide Record a skipped airing, `9710ff029`. Signed stock verified fresh exact selected future airing and rule authorization, one one-time timer request, exact original child changing from Cancelled to New, and fresh Guide readback. Dismissal or denied request made no write, and siblings and unrelated timers remained unchanged. Dedicated resources were retired.

- Jellyfin Apple TV Direct Play with explicit embedded MOV_TEXT, `49745b33e`. Five signed stock checks verified exact French cue on native Direct Play, Automatic audio, original EDL, native Info and first Play/Pause, and exact server fallback for ambiguous and incompatible choices. Dedicated resources were retired.

- Jellyfin Apple TV Guide Series Settings refresh, `e918adfc8`. Signed stock verified native Siri choices, saved exact changes in both episode modes, rule and airing readback and same-card Guide Back. A dismissed draft and refused Program read issued no writes. Neighbor timers stayed scheduled and no playback started. Dedicated resources were retired.

- Jellyfin Apple TV typed Genre collection grouping, `f3abaf5ef`. Signed stock verified exact Movie and Series Genre paging, scoped mixed Collection Details, same Genre members from authorized libraries, wrong-Genre omission and exact Siri Back. An independent stock probe confirmed a restricted viewer did not receive inaccessible linked members. Zero playback or viewer writes. Dedicated resources were retired.

- Jellyfin iPhone Direct Play with explicit embedded MOV_TEXT, `f57f725ed`. Signed stock verified the unique French AVKit option on the exact original Movie with Automatic audio at original EDL time, and exact server Encode for ambiguous or incompatible cases. The shared tvOS app compiled. Dedicated resources were retired.

- Jellyfin iPhone Guide Series Settings refresh, `ef7e07f31`. Signed stock verified exact rule saves in both directions between New Episodes Only and All Episodes, fresh rule and Program readback, immediate Guide status and one-level Back. Dismissal and revoked airing access made no write. Other timers stayed scheduled and no playback started. Dedicated resources were retired.

- Jellyfin iPhone typed Genre collection grouping, `94373681e`. Signed stock verified exact authorized Movie and Series Genre pages, occupied 60+3 paging, viewer settings, mixed Collection Details showing matching members and exact Back. Scoped Details offers individual titles. The subsequent Apple TV stock probe verified same-genre members from another authorized library and exclusion for a restricted viewer. Zero playback or viewer writes. Dedicated resources were retired.

- Jellyfin Apple TV Guide skipped series airing, `253ddbb7f`. Signed stock verified exact linked/no-timer status, suppression on a refused or mismatched rule response, a scheduled sibling, available Record and Series Settings, exact Series cancellation and Siri Back. No playback requests. Dedicated resources were retired.

- Jellyfin Apple TV Direct Play with explicit external SRT, `26a933904`. Five signed stock checks verified the visible selected French cue, Automatic audio, no HLS for the compatible original, native Info and Off, no-follow redirect refusal and compatible exact server fallback after unused encoder release. Dedicated resources were retired.

- Jellyfin iPhone Guide skipped series airing, `bc4e56011`. Signed stock verified a real linked airing without a timer, the exact verified rule, no badge on refused access or a scheduled sibling, and existing Record, Series Settings and cancellation. A separate stock probe verified one-time Record reactivates the exact skipped timer while preserving its sibling. Dedicated resources were retired.

- Jellyfin Apple TV Libraries Settings collection default, `661a4a8bd`. Three focused signed checks verified searchable native Settings, profile-default inheritance for typed Movie and Series, independent peer, saved explicit Off and reset, and unchanged Folder View. No server writes or playback. Dedicated resources were retired.

- Jellyfin iPhone Direct Play with explicit external SRT, `f6557228a`. Signed stock verified the chosen French cue on the exact compatible original in Direct Play at EDL second 4 with Automatic audio, refusal of a redirected sidecar before playback, and exact server subtitle fallback after accepted release of the incompatible native probe. The shared tvOS app compiled. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide series rule cancellation, `d74293d48`. Signed stock verified pure Menu cancellation, refused exact read, one accepted SeriesTimers DELETE, fresh selected and sibling airing readback, original Siri focus, and unchanged unrelated series and one-time timers. Zero playback requests. Dedicated resources were retired.

- Jellyfin iPhone Libraries Settings collection default, `113b82a4f`. Four signed stock checks verified default-off per-profile Settings and search entry, preserved prior saved choices, explicit library Off and reset to inheritance, independent viewer, and direct Folder View. Historical absent values inherit the profile’s default. No server writes or playback. Dedicated resources were retired.

- Jellyfin iPhone standalone Guide series rule cancellation, `fe5d69012`. Signed stock verified inert dismissal, a refused exact rule read without writes, one confirmed cancellation of the selected series rule, and refreshed two related airings. The unrelated series and independent one-time timer stayed scheduled and no playback started. Dedicated resources were retired.

- Jellyfin Apple TV Direct Play with explicit Subtitles Off, `edbbe496e`. Four signed stock checks verified real forced caption suppression, unchanged Automatic audio, exact compatible original EDL at second 4 without HLS, and incompatible server Off after confirmed unused encoder release. The shared arm64 iOS app compiled. Dedicated resources were retired.

- Jellyfin Apple TV Group Items into Collections, `4ce30e42b`. Signed stock verified exact local Movie and Series opt-in, occupied 60+1 pages, exact Collection membership and one Menu to the same card. Turning collapse off restored the previous grouping. Default is off, settings are separate by viewer and library, and zero playback or viewer writes were made. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide Cancel Recording, `f8c18000c`. Signed stock verified native dismissal and refused fresh reads make no write, exact confirmed future and in-progress timer cancellation and readback, a preserved neighboring timer, no extra tuner or playback, and one Menu to the exact airing. Dedicated resources were retired.

- Jellyfin iPhone Direct Play with explicit Subtitles Off, `b8873a711`. Stock AVKit and signed Details verified an eligible canonical Movie stays on the exact original MP4-family source with Automatic audio and no selected subtitle after starting playback at original EDL second 4. The separate incompatible-file case released the unused plan, negotiated verified server Off and started HLS at original second 9. Dedicated resources were retired.

- Jellyfin iPhone Group Items into Collections, `80098571d`. Three focused signed stock checks verified opt-in for exact local Movie and Series libraries, separate viewer and library settings, 60+1 occupied collapsed pages, exact Collection membership and cached Back. The option is off by default and pauses in Folder View, Genre, filters or search. No admin requests, playback or viewer writes. Dedicated resources were retired.

- Jellyfin iPhone standalone Guide Cancel Recording, `f6a00a4d0`. Signed stock verified pure dismissal, an authorization refusal without a write, two exact selected future and in-progress timer cancellations and confirmed Guide readback. The neighboring timer stayed scheduled and no new tuner or app playback started. Dedicated resources were retired.

- Jellyfin Apple TV Home Genre Library picker, `606430923`. Signed stock verified the real Home shelf, exact existing authorized libraries, a late Movie reply after Series selection, separate saved grouping, exact Series Back and one Siri Menu back to the same Showcase card. Zero playback or viewer writes. Dedicated resources were retired.

- Jellyfin Apple TV canonical Direct Play Chapter Previews, `62c315c6f`. Signed stock verified three tagged chapter images, native Chapters and Next, readable previews, exact jump to original second 58 and first Play/Pause after Back, with one accepted Stop and no HLS or encoder requests. Dedicated resources were retired.

- Jellyfin Apple TV Search activity visibility, `4ba27f903`. Signed stock verified the three explicit device-local hides, exact Siri card focus, fresh Movie or Episode and Series scope, unchanged bookmarks and peer behavior, inert cancellation and zero server writes or playback. Dedicated resources were retired.

- Jellyfin iPhone Home Genre Library picker, `29e6c5cc7`. Signed stock verified actual Home Genres entry, reuse of known authorized libraries, exact typed pages, stale prior Movie response isolation, independent grouping, exact Series Details and Back to the same Home card. No playback or viewer writes. Dedicated resources were retired.

- Jellyfin iPhone Search activity visibility, `f7d28e89f`. Signed stock verified device-local Hide from Continue Watching for Movies and Episodes and Hide from Next Up for the exact authorized Series. All three preserve the Jellyfin bookmarks and issue zero writes or playback requests. The pinned fallback uses Mark Unwatched and can clear a bookmark. Dedicated resources were retired.

- Jellyfin Apple TV Genre Library filter, `c347323b1`. Signed stock verified native All, Movie and Series scope, an exact old Movie response released while Series retained Library focus, exact Warner Bros. Series occurrence after Details and Back without a new query, and saved independent grouping. Zero playback or viewer writes. Dedicated resources were retired.

- Jellyfin Apple TV native Playback Info, `7853606cf`. Eligible on-demand videos use a native tab reached from the AVKit controls. Signed stock verified the saved Info setting off and on, readable source and requested output, exact Direct Play and HLS playback, first bare Play/Pause after Back, and coexistence with External Subtitles and Chapter Previews. Dedicated resources were retired.

- Jellyfin Apple TV Search Create and Add, `203cb31b1`. Signed stock verified one exact private creation each for Movie and Episode, owned single-member readback, inert nonempty native keyboard drafts on Cancel, exact Siri card return, unchanged other lists and zero playback requests. Dedicated resources were retired.

- Jellyfin iPhone Genre Library filter, `7461fd943`. Signed stock verified All or an authorized Movie or Series library, exact typed pages, late prior Movie page suppression, independent group choices, exact Series Details and cached Back, and return through All. The case made zero playback or viewer writes. Dedicated resources were retired.

- Jellyfin iPhone Search Create and Add, `317b12aa2`. Signed stock verified one private creation request each for an exact Movie and Episode, fresh ownership and single-member readback, inert drafts on Cancel, unchanged existing and peer lists and zero playback requests. The accepted-receipt retry is read-only by implementation; the signed case verified successful readback. Dedicated resources were retired.

- Jellyfin Apple TV Chapter Previews, `9d6d3da5a`. Signed stock verified three exact tagged artwork reads, authored previews at 512 by 288 pixels, ordinary native Chapters, coexistence with External Subtitles, Jump to original EDL second 58, one Back and the first bare Play/Pause on the same source. Dedicated resources were retired.

- Jellyfin Apple TV typed Movie and Series Genre Group By, `7c36754a7`. Signed stock verified all four modes in both exact typed Genre scopes, both authorized pages, same Comedy occurrence after Details and Back without re-fetch, and distinct saved Genre and parent preferences. Zero playback requests or viewer writes. Dedicated resources were retired.

- Jellyfin Apple TV Episode Search Add to Playlist, `51c8a5fb7`. Signed stock verified exact Episode and parent, one accepted Episode-only add to an existing private owned playlist, membership readback, pure Cancel and rejection after a privacy change. Siri Remote returned to the same exact result. The case made zero playback requests. Dedicated resources were retired.

- Jellyfin iPhone Episode Search Add to Playlist, `a1915ed8f`. Signed stock verified the exact leaf and its authorized parent, one private playlist add with fresh membership, inert Cancel, and refusal after the destination became public. Other membership was unchanged. The run made zero playback requests. Dedicated resources were retired.

- Jellyfin iPhone typed Movie and Series Genre Group By, `281e936c1`. Signed stock verified all four modes on exact authorized Genre pages for both parent libraries, exact selected card and Back without re-fetch, and bounded artwork hits. The native saved genre choice stays separate from its parent library choice. Zero playback requests and writes. Dedicated resources were retired.

- Jellyfin Apple TV Series Search Favorite and Watched actions, `71da036bf`. Signed stock verified the four exact Series requests, full child membership readback for Watched, refreshed native labels, exact Siri Remote focus and Details Back, and stale category cancellation. Peer and unrelated Series stayed unchanged with no playback requests. Dedicated resources were retired.

- Jellyfin iPhone Series Search Favorite and Watched actions, `2b5a8957e`. A stock probe verified one Series-level request updates only that viewer’s Series and child episodes and resets their child bookmark. Signed UI verified all four actions, exact membership readback, stale query cancellation, and unchanged peer and unrelated Series. Zero playback requests. Dedicated resources were retired.

- Jellyfin Apple TV Episode HLS audio and external SRT carry, `d53c4c5a7`. Three signed stock workflows verified manual Episodes, terminal Play Next and the real Credits countdown. Each held exact original Stop and encoder release independently, then played reordered 960 Hz and the matching SRT at original successor second 9 with one authorized sidecar read. Dedicated resources were retired.

- Jellyfin Apple TV grouped Movie context focus, `b5e294833`. Signed stock reproduced a focus jump after a pending Favorite removal completed in a new group. The fixed run applied the exact owner-only removal while preserving Genres focus and both Studio rails. Focus when the entire current rail disappears remains unverified. Dedicated resources were retired.

- Jellyfin Apple TV Episode Search quick actions, `9560f4305`. Signed stock verified four exact leaf writes with fresh readback, Go to Series, ordinary Episode Details and exact Siri Remote Back, unchanged siblings and peer, and canceled pending work after a category change. The run made zero playback requests. Dedicated resources were retired.

- Jellyfin Apple TV Episode HLS audio and embedded PGS carry, `ea2f417c8`. Four signed stock workflows verified manual Episodes, terminal Play Next, Credits autoplay and a refused manual encoder release. Successful cases held the old Stop and release independently, then played the EDL successor at second 9 with reordered 960 Hz and the exact bitmap. Refusal opened no successor. Dedicated resources were retired.

- Jellyfin iPhone Episode Search quick actions, `2993bb86f`. Signed stock verified four exact leaf writes and readback, Go to Series for the verified parent, ordinary Details and Back, query-change cancellation, and unchanged sibling and peer data. The run made zero playback requests. Dedicated resources were retired.

- Jellyfin Apple TV linked owner Details Back, `1b5c64a95`. Signed stock reproduced the failed first Menu both immediately and after three idle seconds. The fixed owner route passed both timings, returned to the same owner’s Libraries, and made no playback, write or disallowed requests. Dedicated resources were retired.

- Jellyfin iPhone Next Up HLS audio and external SRT carry, `985c79064`. Two signed stock cases verified terminal Play Next and early Credits autoplay. Each held original Stop and encoder cleanup separately, then carried 960 Hz and one visible authorized SRT at original successor second 9. The exact successor stopped once on Close. Dedicated resources were retired.

- Jellyfin Apple TV Movie Search Add to Playlist, `ca3489784`. Signed stock verified exact owned private playlist add, before and after membership, pure Menu and Cancel, rejection after a privacy change, exact Siri Remote card return, and zero playback or wrong-viewer requests. Dedicated resources were retired.

- Jellyfin Apple TV linked Movie and Series Library Group By, `7b029df3a`. Signed two-server stock verified all four modes in both libraries, exact independent cursors, repeated-card local Back without re-fetch, isolated preferences and confirmed linked owner Details. The run made no disallowed reads, writes or playback requests. One earlier immediate Menu press left linked Details open. The separate owner Back fix is recorded above. Dedicated resources were retired.

- Jellyfin iPhone manual Episode HLS audio and external SRT carry, `f909947cc`. Two signed stock cases verified exact original Stop and encoder release before the successor, reordered 960 Hz at its original EDL second 9, and one authenticated visible SRT read or explicit Off when the matching sidecar was missing. Dedicated resources were retired.

- Jellyfin iPhone Movie Search Add to Playlist, `2e8796ce7`. Signed stock verified pure Cancel, a destination that became public while open blocked before write, one accepted exact add to an owned private playlist and fresh membership readback. Search and ordinary Details stayed available, and the case made zero playback requests. Dedicated resources were retired.

- Jellyfin iPhone Credits Next Up HLS audio and embedded PGS carry, `e7d627029`. Two signed stock cases verified deliberate Play Next and the 15-second Credits countdown, with independent Stop and encoder holds, zero successor traffic until both accepted, and 960 Hz plus the authored bitmap at original EDL second 9. Dedicated resources were retired.

- Jellyfin Apple TV Movie Search Favorite and Watched actions, `4712a5c69`. Signed stock verified all four exact current-viewer mutations, refreshed labels, repeated Siri selection of the same card, Details and Back, and cancellation after leaving the category. Other viewer records stayed unchanged, and the run made zero playback requests. Dedicated resources were retired.

- Jellyfin iPhone linked Movie and Series Library Group By, `7d9c64071`. Two signed hosted checks and a signed two-server stock case verified all four modes, distinct equal-ID cards, separate typed cursors, exact local Details and cached Back, and linked Details only after owner confirmation. Saved modes remained separate by viewer and library kind. Zero disallowed reads, writes or playback. Dedicated resources were retired.

- Jellyfin iPhone terminal Next Up HLS audio and embedded PGS carry, `4756cbddc`. Three signed stock cases verified deliberate Play Next, timed autoplay and refusal of exact encoder release. Successful handoffs carried reordered 960 Hz and the authored bitmap at original successor second 9, after accepted old Stop and encoder release. Refusal opened no successor. Dedicated resources were retired.

- Jellyfin iPhone Movie Search Favorite and Watched actions, `43b2606d6`. Signed stock verified four exact current-viewer writes and readback, inert dismissal, stale query suppression, preserved adjacent and peer records, and ordinary Details and Back. The case generated zero playback requests. Dedicated resources were retired.

- Jellyfin Apple TV Series and Episode Search Play and Resume, `924808080`. Signed stock verified exact first or Next Up Episode at zero or 18 seconds, and exact standalone Episode at zero or its 23-second bookmark. Each Direct Play session stopped once. Native menu dismissal, ordinary Details, and return to the same query, category and card focus passed. Dedicated resources were retired.

- Jellyfin iPhone manual Episode HLS audio and embedded PGS carry, `c6ec937f8`. Four signed stock cases verified accepted original Stop and encoder release before the exact successor, reordered 960 Hz and the authored bitmap at original second 9, independent fallback on either ambiguous track, and a refused Stop keeping the original playable. Dedicated resources were retired.

- Jellyfin Apple TV Series Library Group By, `8de36fe22`. Five signed stock checks verified all four Series grouping modes, two authorized pages, exact repeated-card Back, Series Folder View, independent Movie settings, relaunch and viewer isolation. The scope made zero playback requests and viewer writes. Dedicated resources were retired.

- Jellyfin iPhone Series and Episode Search Play and Resume, `e951c7c97`. Signed stock verified the exact first or Next Up Episode at zero and 18 seconds and exact searched Episodes at zero and their own 23-second bookmark. Each Direct Play session stopped once. Ordinary Details, menu dismissal, Search return, and another viewer’s bookmarks stayed correct. Dedicated resources were retired.

- Jellyfin iPhone Movie and Series Library Group By, `48b0ba897`. Signed stock verified genres, ratings, decade and studio in both library types, exact repeated-card Details and Back, two authorized pages, independent preferences, relaunch, viewer isolation and Folder View. Three focused hosted checks passed. The UI verified the selected title and reused authorized pages, with no playback requests or viewer writes. Dedicated resources were retired.

- Jellyfin Episode HLS Audio with active primary captions, `2c866271b`. Five signed stock workflows on iPhone and Apple TV verified the exact Episode, retained external SRT or embedded PGS, alternate 880 Hz at the same original EDL clock, one authorized caption read and native Close. The iPhone descriptor mismatch retired the unused candidate and preserved the original playback. Dedicated resources were retired.

- Jellyfin Apple TV Movie Search contextual Play and Resume, `9fbaf2e66`. Signed stock verified native context Cancel, exact first and adjacent bookmarked Movies, Direct Play at zero and 18 seconds, one accepted Stop for each and focus returning to the same result and category. Ordinary Details, the Person exclusion and the other viewer bookmark stayed correct. Dedicated resources were retired.

- Jellyfin Apple TV Movies Library Group by Genre and Studio, `d500b68d1`. Six focused unit checks and the signed stock navigation case verified multiple membership, Other and Unknown shelves, authorized metadata over two pages, exact grouped-card Back focus, and saved viewer and library settings. Ratings, Decade and None remained available. The UI case made zero playback requests and viewer writes. Dedicated resources were retired.

- Jellyfin iPhone Movie Search contextual Play and Resume, `b82c86a3e`. Signed stock verified adjacent cards open their own menus, pure dismissal, exact Direct Play at zero or the saved 18 seconds, one accepted Stop per session, and Back to the same query. Ordinary Details and the other viewer’s bookmark stayed correct. Dedicated resources were retired.

- Jellyfin iPhone HLS Audio with active embedded PGS, `bb4110bfb`. Two signed stock cases verified the same bitmap and paused source clock while switching from 439 to 880 Hz, the subsequent bitmap after the cut at second 16, one authorized SUP read and native Close. A changed same-index descriptor retained the original rendition and bitmap. Dedicated resources were retired.

- Jellyfin Apple TV Movies Library Group by Parental Rating, `999078a9c`. Four signed checks on stock verified genuine rating metadata, severity order with Unrated last, both raw pages, exact Details and Back focus, and preference isolation by viewer and library. Decade, None, Years and Folder View stayed available. The UI case made zero playback requests and viewer writes. Dedicated resources were retired.

- Jellyfin Apple TV HLS Audio with active embedded PGS, `d1c13895c`. Five signed stock cases verified one authenticated bitmap read, the original bitmap through held Stop, 880 Hz audio at original EDL second 4, the next exact bitmap after the edit at second 16, and native Play/Pause and Close. Stop refusal, a changed same-index subtitle descriptor, SRT and Off passed. The generic iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone HLS Audio after a manual Episode pick, `0c1cf109e`. Five signed stock cases verified picker dismissal, exact old Stop and encoder release before successor playback, reordered 960 Hz at the new Episode’s EDL second 9, both refusal paths, Close during a held Stop, and stock default on ambiguity. Automatic Next Up passed. An additional Direct Play external PGS control fetched both exact sidecars and opened the successor, then timed out at XCTest Pause. Its rendered successor bitmap and Close remain to be reconfirmed. Dedicated resources were retired.

- Jellyfin Apple TV Movies Library Group by Decade, `912f09e04`. Eight signed stock checks verified native decade shelves with Unknown last, raw-page continuation, exact bookmark playback and Back, Years, Folder View and viewer and library settings. Stock saved the position at one accepted Stop and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV HLS Audio after a manual Episode pick, `e0b4532ef`. Signed stock verified exact authorized confirmation, accepted old Stop and encoder release, reordered 960 Hz at successor EDL second 9 with Off and native Play/Pause and Close. Closing during a held Stop released the exact original encoder once. Both refusals, terminal and Direct Play manual PGS, and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone HLS Audio after Next Up, `3234f433d`. Four signed stock cases verified reordered 960 Hz on the exact successor with Off, accepted old Stop and encoder release, default on ambiguity, and refusal keeping successor activity closed. Episode Off, Movie SRT and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV HLS Audio after Next Up, `415d18dc9`. Six signed stock workflows verified a reordered Japanese track and Off on the exact successor, safe default for ambiguous audio, old Stop and encoder refusal, Movie SRT, and successor embedded PGS. Native controls and signed iPhone passed. Post-test simulator profile drift was corrected and verified before retirement. Dedicated resources were retired.

- Jellyfin iPhone HLS Audio with active external SRT, `be1e09847`. Three signed stock cases verified the exact rendered cue before, during and after audio adoption, a single authorized SRT read, and refusal and mismatched descriptor retaining the original. Episode Off, Direct Play audio and PGS, and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Episodes contextual Play and Resume, `29b8d1f53`. Twelve signed stock checks verified exact later-page Play from zero or Resume from 32 seconds, one accepted Stop, preserved typed pages and both Back levels. Go to Series, Remove, Movie and linked Episode and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Episode HLS Audio with subtitles Off, `2818d696c`. Signed stock verified same-edition 880 Hz audio at original EDL second 7 after accepted Stop and encoder release, first and repeated native Play/Pause, final Close, refusal retaining 439 Hz, and Movie SRT. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone Episode HLS Audio with subtitles Off, `9d548b996`. Signed stock verified the exact Episode and selected edition at EDL second 7, same-position 880 Hz adoption after accepted old Stop and encoder release, and refusal preserving the 439 Hz original. Movie and Direct Play audio and PGS, and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Movies contextual Play and Resume, `52549d29d`. Ten signed stock checks verified the exact later-page Movie at zero and at the 26-second bookmark, original Direct Play and one Stop, Back through Details without reloading its typed page, and existing Remove, Latest and linked playback. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV HLS Audio with active external SRT, `9935eaa4d`. Five signed stock workflows verified the same visible authorized cue before, during and after adopting 880 Hz at original second 4.05, first native Play/Pause and one final Stop. Same-index wrong edition, refused old Stop, legacy Off and external PGS passed. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone HLS Movie Audio with subtitles Off, `feba150ba`. Signed stock verified the 439 Hz original and 880 Hz alternate on the same exact edition and EDL position after accepted old Stop and encoder release. Refusal kept the original. Native Play and Close, Direct Play audio and PGS, and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV HLS Audio with subtitles Off, `4ddb7610c`. Seven signed checks verified the genuine 439 Hz to 880 Hz rendition switch on one original edition and source clock, accepted old Stop and encoder release, immediate native Play/Pause and final Stop. Refusal kept the original and Chapters and signed iPhone passed. Active captions remain open. Dedicated resources were retired.

- Jellyfin Apple TV Latest Movie Remove from Favorites, `3a29d2a86`. Ten signed stock checks verified exact removal and readback, same-card focus and Add availability, unchanged bookmark and watched state, refusal and retry, separate viewer, Resume and See All. Existing typed removal and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Latest Movie contextual Play and Resume, `4c7fd103d`. Eight signed stock checks verified pure Cancel, explicit exact Movie Play from zero or Resume from 18 seconds, original Direct Play and one Stop, and native Back through Details to the same card. Short Select, See All, Favorite, linked scope and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone in-player Episode Favorite, `ac472a8c9`. Signed stock verified ordinary playback, manual Episodes and timed Next Up, exact Add and Remove, authorized successor lookup only for a missing value, and original playback with one Close. The Movie stale-read regression and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Episodes Go to Series, `567d3c027`. Ten signed stock checks verified the exact authorized parent and Seasons, Back to the seventeenth Episode without a redundant page request, refusal retaining focus and original 32-second Resume. Existing Favorite removal, linked Episode, local Resume and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone in-player Movie Favorite, `5cc83639e`. Four signed stock phone flows verified exact Add and Remove on a selected alternate edition, refusal, no mutation following Close during a held read, and retention of a write Jellyfin accepted before Close. Native seek and one original Stop and the Apple TV ordinary and stale cases passed. Both dedicated environments were retired.

- Jellyfin Apple TV first Play after HLS chapter selection, `9108fa199`. Eighteen signed checks verified first Play at original second 58 across two stock fixtures and two clickpad modes, a deliberate native scrub to second 48, exact Stops, Cast and External Subtitles. The public AVKit callback correction applies to the matching old cursor for one item. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Continue Watching Mark Watched, `cc54b5350`. Ten signed stock checks verified the exact 24-second bookmark cleared by Jellyfin, watched state, original successor appearing in Next Up, no implicit playback and focus on the surviving bookmarked Movie. Refusal retained original state and focus. Next Up, Go to Series and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Next Up Mark Watched, `aa1ee0307`. Ten signed stock checks verified one exact watched update and readback, focus on the actual successor, separated peer and sibling state, and deliberate EDL playback from second 11. Controlled refusal, Go to Series, Latest Focus and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone Cast after manual Episode pick, `afd034bd3`. Signed stock verified one authorized credit confirmation, no playback before the accepted original Stop, no repeated credit read, exact successor Person and Back to the same paused EDL session. Timed Next Up and inherited Season passed on the unchanged product. Dedicated resources were retired.

- Jellyfin Apple TV Home Go to Series, `2a53a1939`. Ten signed stock checks verified Continue Watching and Next Up, exact authorized Series and Seasons, no request on menu Cancel, one Back to the same card, controlled refusal and original EDL Resume or Play. Play-on-Select, Latest Favorite and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone Cast after Next Up, `d68d2a74f`. Signed stock automatic and deliberate Play Next verified exact successor credits after accepted original Stop, authorized Person, Back to the same paused successor, and one accepted Close. Denied credits, refused Stop, timed PGS and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV queued Episode Cast, `8343778f7`. Fourteen signed stock checks verified manual Episode picks, deliberate and timed Next Up, own successor credits after exact accepted original Stop, and one authorized Person after accepted successor Stop. Refusal and stale response, ordinary Cast, embedded PGS and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Latest Movie Add to Favorites, `db7ee437a`. Ten signed stock checks verified exact native card identity, authorized Add and readback, sibling and peer isolation, refusal and retry, See All and original bookmark playback. The candidate’s overlapping card hit area was fixed and validated before integration. Linked cards retained their existing scope. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone in-player Episode Cast & Crew, `c0de9a1d1`. Four signed stock Episode cases verified Season and Series fallback, wrong-parent rejection and Close during a held lookup. Person selection paused the original and Back retained it. Movie, landscape lock and the signed Apple TV Episode route passed. Dedicated resources were retired.

- Jellyfin Apple TV native named HLS chapters, `eb515c977`. Seven signed stock checks verified names on a rendition whose manifest lacked chapters, one Back, one Select to original source second 58, immediate native Play/Pause at the new clock, and one accepted Stop. The built-in marker path lost the first Play, and an earlier menu reverted to the old scrubber time. The shipped native menu passed both gates. Artwork remains open. Dedicated resources were retired.

- Jellyfin iPhone in-player Movie Cast & Crew, `a81f2d275`. Signed stock verified dismissing Cast while moving or paused, exact authorized Person and read-only appearances, return to the same paused EDL source, one-tap control reveal, explicit resume and one accepted Stop. Denied Person and authored PGS passed alongside signed Apple TV. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Shows context removal, `f3ac7d2e4`. Eight signed stock checks verified exact Series removal and readback, preserved child and peer state, neighbor focus and corrected cursor, and native playback through a surviving Season and Episode. Refusal and retry, local Episode, linked Series and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Episodes context removal, `f849bfc90`. Eight signed stock checks verified exact removal and readback, refusal and retry, original bookmark and watched state, independent sibling, parent and viewer, and exact later-page Episode playback. Existing Movie removal, linked Episode and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV in-player Episode Cast & Crew, `166069f93`. Five signed stock Episode workflows verified exact child roles, Season precedence, authorized Series fallback, Back and immediate Play/Pause, and the exact inherited Person after accepted Stop. Refusal and stale parent work opened no Person. Movie and External Subtitles and signed iPhone passed. Manual and automatic Episode transitions passed in `8343778f7`. Dedicated resources were retired.

- Jellyfin iPhone playback orientation lock, `2910df885`. Signed stock portrait and landscape origins verified actual full-screen landscape lock across a portrait event, Allow Rotation, native ten-second seek and Play/Pause on the original EDL source, and Close restoring the originating orientation with one accepted Stop. Stock PGS and signed Apple TV passed. Physical-device rotation remains open. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Movies context removal, `00edef2e2`. Eight signed stock checks verified Cancel, one exact removal and readback, safe refusal and explicit retry, preserved watched state and bookmark, nearest card focus and correction of the next raw offset. Existing local paging, linked Movie playback and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV in-player Movie Cast & Crew, `bda7a84e3`. Four signed stock workflows verified first and repeated Play/Pause after native Back, sibling External Subtitles, selecting the exact stock Person after accepted original Stop, and safe refusal and held Close. The duplicate display-name case used synthetic labels for distinct stock Person IDs. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone Quality visibility, `6a7d16f95`. Signed stock verified per-viewer hidden Quality with the saved 8 Mbps cap, native seek, a real restored 2 Mbps HLS encoder and ordered return to Automatic at the original clock. Forty-one models, Playback Info and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV automatic Home recovery, `ba65b9f4d`. Six signed stock checks verified a real connection drop, inconclusive 503 and 403, silent Details/background/playback, preserved Home focus and one authorized foreground recovery. The recovered title played from 18 seconds and accepted one Stop. Manual Refresh, See All and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone Playback Info visibility, `e2397e38f`. Signed stock verified independent viewer hide and restore at largest Dynamic Type, exact Direct Play source diagnostics, and MKV Server Stream with actual FFmpeg video copy. The stock session’s Transcode classification and offered codecs remained distinct. Fifty-one models, authored PGS and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Home Refresh, `2aeeb27e1`. Six signed stock checks verified zero reads on focus or Cancel, one controlled failure preserving visible rows, one explicit retry revealing the new Resume item, restored Home Options focus, and exact Direct Play from 18 seconds. Latest See All, Edit Home and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV in-player Favorite, `c710c6cb9`. Five signed stock Movie workflows verified native Add and Remove, viewer and edition isolation, hidden settings, safe refusal and Close during a held read. The original EDL player retained native chapters and one Stop. Three Live TV Favorite regressions and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV Latest-in-library See All, `257333c9b`. Six signed stock checks verified both authorized Movie and TV tail cards, exact library route, Native Back focus, exact bookmark playback and one accepted Stop. Empty and restricted libraries stayed outside the route. Existing Movie grid/list and custom Collection and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone Playback Speed visibility, `fc4bd1c59`. Signed stock at largest Dynamic Type verified the per-viewer hide choice, the same ten-second native seek, second-viewer default, relaunch and measured restored 2.0019× and 1.0024× rates. Thirty-six models, authored PGS and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Quality visibility, `5176a2354`. Ten signed stock checks verified hidden Quality with the saved 8 Mbps limit and protected the original transport. Restored Quality completed an ordered Direct Play to genuine 2 Mbps encode to Automatic handoff with one accepted Stop per session on the same source clock. Speed, Zoom and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV linked Favorite Episodes, `1e09913f7`. Twenty-one signed checks verified exact owner selection and native Episode Details, matching IDs kept distinct, Direct Play from 48 seconds, one accepted Stop, and Back. Merge Off, linked Series, local Episodes and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Zoom Mode visibility, `c5535eb17`. Twelve signed stock checks verified hidden Zoom with saved Stretch still applied, restored native cycling through measured Stretch, Fit and Zoom to Fill, independent fresh defaults, legacy preferences, exact chapters and Stop and the Speed regression. Dedicated resources were retired.

- Jellyfin Apple TV linked Favorite Series, `a556dfe9e`. Fifty-five signed checks verified separate Movie and Series pagination, matching source IDs, native linked Series, Season and Episode navigation, exact Direct Play from 48 seconds and Back to owner Home. Merge Off and local paging passed, including one rerun of the local focus checkpoint. Dedicated resources were retired.

- Jellyfin iPhone secondary subtitle spacing, `4e68cbd37`. Signed stock measured 31.0 and 46.67 points of secondary movement at 4% and 6%, with fixed primary placement and glyph sizes. The peer kept Default and the first viewer’s 4% survived relaunch. Eighteen models, stock PGS and color, and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Playback Info visibility, `eae176ed7`. Ten signed stock checks verified native hide and restore across relaunch, legacy hidden settings, exact Direct Play and remux diagnostics, original Back and Stop and the Speed regression. Native Play/Pause works after directional refocus. The preexisting first-press issue remains open. Dedicated resources were retired.

- Jellyfin Apple TV linked Favorite Movies, `6f393c97c`. Fifty-four signed checks verified two authorized servers with matching item IDs, independent paging and sorted cards, pure owner Cancel, exact Direct Play from the linked 48-second bookmark and Back through owner Home. Merge Off, initial unopened scope, local Favorites, linked Collections and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone secondary subtitle color, `408392eb2`. Signed stock measured Green, inherited Yellow, and Magenta French glyphs with unchanged English, an independent White viewer and saved Magenta after relaunch. Seventeen models, signed authored PGS and relative-size regressions, and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Playback Speed visibility, `2c3d6de75`. Ten signed stock checks verified hidden and restored native Speed across relaunch, playback at 0.998× while hidden and 2.003× after selecting 2×, exact chapters, native Play/Pause, Stop, and both clickpad regressions. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone secondary subtitle size, `4cd0c8e69`. Signed stock measured 24-point French glyphs at Default and 31 points at +30%, with English fixed at 24 and unchanged anchoring. The other viewer kept Default and the first viewer’s choice survived relaunch. Sixteen models, stock PGS and Timing and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Songs paging, `feb029660`. Fifty-two signed checks verified exact 15-item pages, the 21st Song’s native Details and deliberate Direct Play, one accepted Stop and Back to the same card. The separate viewer, ordinary Favorites, other shelves and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV clickpad seeking, `672038d6e`. Fourteen signed stock checks verified all three saved modes, visible reveal on a blocked or held press, the next deliberate seek, paused preview and Select, and exact native transport, chapters and Stop. Signed iPhone and Top Shelf passed. Physical touchpad swipes remain open. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Albums paging, `7d0d95701`. Fifty-two signed checks verified exact 15-item pages, stock Direct Play from the 21st Album, one accepted Stop and identical card focus after Back. The peer, ordinary Favorites, related shelves and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone secondary subtitle timing, `bd9573d95`. Signed stock verified the shared native cue ruler from the subtitle picker and Settings, ±100 ms and Reset, visible independent English and French cues and 44-point touch targets. Off retained timing on the original EDL session and Close sent one exact Stop. Fifteen models, stock PGS and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Artists, `8bc427746`. Fifty-four signed checks verified an opt-in typed shelf, exact second-page Artist and Album navigation, native Direct Play of the selected authorized track and Back to the same Home card. Viewer isolation, ordinary Favorites, related shelves and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV audiobook timer dismissal, `1174340bc`. Six signed stock checks verified a real five minutes, one Back from the replacement chooser with Timer Off, original pause and restored Play focus, deliberate resume and one exact Stop. The existing replacement choice and End of Chapter passed. Dedicated resources were retired.

- Jellyfin iPhone text subtitle size, `c0a6095ba`. Signed stock measured 24-point and 31-point glyphs at sizes 20 and 26 with the same saved picture-relative anchor. The 12–48 even grid, separate viewer and HDR values, existing size migration, stock authored PGS and signed Apple TV passed. Dedicated resources were retired.

- Jellyfin Apple TV Quick Connect approval QR, `115c4c339`. Seven signed checks verified the actual QR pixels and exact selected server and proxy path on stock Jellyfin 12.4 and 10.11.8, one Back and a single fresh redemption, and manual code with controlled older version metadata. The signed iPhone and Top Shelf builds passed. Dedicated resources were retired.

- Jellyfin iPhone primary text position, `8bb21387b`. Signed stock measured 54.33 points of lift at 24% of the letterboxed picture, retained secondary cue spacing and verified the independent 4% default and separate HDR settings. Sixteen hosted checks, stock PGS and the signed Apple TV build passed. Physical HDR remains open. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Music Videos, `f2e92e8a7`. Fifty-three signed checks verified the separate opt-in shelf, exact typed second-page playback from a 32-second bookmark, a visibly advancing picture and an accepted Stop at 43.21 seconds. Back restored the same card. The second viewer, ordinary Favorites, related shelves and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV keyboard Back and stale remote input, `40e56d97e`. Verification-only signed stock tested one-level Back, newer authorized Search text surviving delayed receiver input, exact Movie Details and Back, and no detached edit reopening Search or stealing the later Add Account Back. Existing signed native keyboard and Search regressions passed. Dedicated resources were retired.

- Jellyfin iPhone subtitle backgrounds, `09a9e95b6`. Signed stock verified Transparent for fresh profiles, actual named Red backing, separate viewer defaults, and an HDR edit preserving the first viewer’s rendered SDR background. Legacy opacity models, PGS and signed Apple TV passed. Physical HDR remains separate. Dedicated resources were retired.

- Jellyfin Apple TV Favorite People, `5ff6dbd00`. Fifty signed checks verified exact typed stock pages, viewer-isolated Person Details and Appearances, related movie playback and Back to the same person, and adjacent Favorites and Genre regressions. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone scoped subtitle fill, `74046e4c1`. Signed stock measured two viewer colors and first-viewer relaunch, verified independent SDR and HDR selection, and kept the exact EDL player and stock Close. Hosted model and PGS regressions and the signed Apple TV build passed. Live HDR display stays a hardware check. Dedicated resources were retired.

- Jellyfin Apple TV explicit recent server removal, `67366b403`. Nine signed checks verified only the unused exact address can be removed, Cancel and Confirm preserve native focus, removal survives relaunch and failed auth, explicit sign-in alone restores its address, and the saved other credentials stay usable. Generic iPhone and old sign-in regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorite Episodes, `05b21c887`. Forty-seven signed checks verified the independently enabled Episode-only shelf, exact stock second-page bookmark playback and card focus after Back, peer same-name isolation and separate authorized ordinary Favorites Libraries. Movie and Series paging, Genre and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV recent server address retention, `6309bd8ad`. Seven signed checks verified the address after final account removal, no reused username or credentials, exact isolated failed and successful West sign-in, and prior native recent-address and remembered-user workflows. Signed iPhone and Apple TV passed. Dedicated resources were retired.

- Jellyfin iPhone Controls Lock accessibility, `503c282e7`. Signed stock verified the named unlock action, minimum target, hidden locked controls, largest Dynamic Type, deliberate touch unlock and one exact accepted Close. Existing idle and paused cases and signed Apple TV passed. Spoken VoiceOver and direct assistive navigation still need supported physical hardware. Dedicated resources were retired.

- Jellyfin Apple TV Favorites continuation, `32fc71d3e`. Fifty signed checks verified real Movie and Series pages, exact third-page bookmark and Back after Home refresh, stale sort response isolation and prior visibility, sorting and Genre regressions. Separate models covered viewer/master changes and the cap. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV standalone movie chapter controls, `e5c92cc28`. Twenty-four signed checks covered exact EDL seeks on the selected edition, chapterless restart, normal completion and exact Back, with existing playlist and Playback Info regressions. Latest combined Still Watching stock and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone stock Still Watching, `be88ab816`. Signed exact playback waited for accepted second Stop, opened the authorized third EDL source only on Continue, and kept Stop, native sheet Back, timed, Off and refusal safe. Backdrop taps retained the prompt. Signed Apple TV regressions passed. Hardware Escape remained unhandled on the simulator. Dedicated resources were retired.

- Jellyfin Apple TV Favorites shelf sorting, `857383997`. Forty-four signed checks verified the actual stock Movie and Series orders, exact saved bookmark playback and Back, relaunch, independent peer and Favorites Library order, and unrelated Genre and visibility regressions. Signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV terminal playlist Next, `685bfec34`. Eighteen signed checks verified a later chapter on the same final video, exact runtime completion when a true queue is exhausted, the chapterless singleton, and existing accepted and refused queue advancement. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV Favorites shelf visibility, `fc562be53`. Forty signed checks verified the separate viewer gate preserving row selection and order, authorized Home and ordinary Favorites Library reads, and exact stock bookmark playback and Back. Genre paging, models and a signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone Picture in Picture eligibility, `a5195e446`. Signed controller checks verified AVKit auto-inline for eligible standalone video, and stock foreground return kept one exact Direct Play EDL session and accepted Close. This simulator reports PiP unavailable, so floating start, restore and floating Close require a supported-device run. The one-tap and signed Apple TV regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Live TV quality, `e2fa30373`. Five signed stock cases verified staged real 2 Mbps encoding and exact one-tuner acceptance, original rewind preserved on refusal, and safe Close while held without replacement Start. Automatic return and signed iPhone and Apple TV model regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Studio selection drafts, `56f1ecc6b`. Thirty-nine signed checks verified pure Back and Cancel, Select All and Clear All across the full authorized catalog, confirmed exact IDs and relaunch, a separate viewer, real bookmark playback and exact Back. Studio master, Genre and signed iPhone regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV playlist Previous, `262f24170`. Seventeen signed checks verified chapter and restart behavior, exact prior repeated occurrence only after accepted Stop, and refusal retaining the old session and saved playlist. Existing Next and Queue and a signed iPhone build passed. Immediate Play/Pause after the refused alert remained unreliable until focus returned to native transport. Dedicated resources were retired.

- Jellyfin Apple TV Display Studio Row, `2471175c0`. Thirty-five signed checks verified the master gate, reachability of Home Options on sparse Home, the exact persisted selections after re-enable, scoped stock playback and Back to the same Studio card. Peer, Genre paging and signed iPhone regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Live TV portrait controls, `383d75223`. Signed stock verified nine distinct accessible touch targets at 402 and 375 points, optical hide and one-tap reveal, exact Timeline, Go Live, moving Guide and Close with one tuner. Three signed VOD regressions and a signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV playlist Next, `f1a7a10d4`. Signed stock stepped the exact 64-second chapter before any Stop, then waited for accepted Stop before opening the authorized queued finale. Refusal retained the original source, same playback session and exact repeated row. Existing Queue and signed iPhone regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV secondary timing ruler, `b118a3210`. Signed stock verified the 100 and 500 ms controls, Reset and Off at the exact same EDL pause, fixed independent primary delay and caption geometry, native controls and one accepted Stop. Twelve model cases, original primary Delay and PGS and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV discovered genre shelf paging, `96e2f5672`. Thirty-seven signed checks verified stock 0, 15 and 30 offsets, exact page-two bookmark playback and focus after Back, held former-sort isolation, and stock denial after access changed. Media-scope transition and Series continuation were checked in signed models. Relevant Home regressions and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone Live TV recovery and named Retry, `c1686187d`. Six signed stock and hosted checks verified the exact failed channel, deliberate Retry before and after retune, same-tuner recovery behind live after one HLS interruption, Go Live, moving Guide and one Stop and tuner Close per logical session. Both dedicated devices were retired. A separate signed slice fixed the portrait control overflow.

- Jellyfin Apple TV secondary subtitle spacing, `a07c63e2f`. Signed stock measured directional normalization, both bounds, unchanged primary placement and fills, and two viewers’ independent restored settings. Native transport and four exact accepted Stops, twelve model cases, primary offset, PGS and relative-size regressions and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV Genre Row Options, `db6b0eb64`. Thirty-two signed checks verified real Name and both Date Added orders, exact authenticated aggregate and member scope, preserved manual/editor ordering and independent viewer defaults. Native bookmark and Back, Collection and Playlist regressions, and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone offline M2TS Originals, `55dd1ffce`. Signed stock verified exact unchanged alternate bytes, active Japanese AC-3, local Resume and paused seek, genuine extracted bitmap and Off, and a local bookmark with Jellyfin blocked in the optional Aether build. MKV, standard AVKit MP4, ownership tests and a standard signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV opt-in genre shelves, `196c46f99`. Twenty-nine signed checks verified the authorized genre list, distinct manual same-genre scope, preserved existing aggregate choice, exact bookmark playback and Back, and separate viewer defaults. Collection and Playlist regressions and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV relative secondary text size, `2a3753c2a`. Signed stock measured both directional limits, the separate 48-point clamp, unchanged gap and color, peer Default and original viewer relaunch. Signed models covered legacy migration and active Standard and HDR rules. PGS and secondary palette regressions and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV linked-server collection shelves, `2a1e53207`. Twenty-seven signed checks verified authorized discovery gating, colliding stock IDs, exact local cancellation and owner selection, owning server bookmark playback and one accepted Stop, linked relaunch, and unchanged other viewer state. Local and Merge Off regressions and the iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone recovered download batch completion, `9243e7996`. Signed stock restored an existing native Automatic Original episode task after library reconstruction, sent one notice only for the exact owner’s saved batch and played the exact local files with the server blocked. Thirty-three signed hosted checks, the alternate Original regression and the signed Apple TV build passed. Physical process eviction and system notification display remain separate. Dedicated resources were retired.

- Jellyfin Apple TV secondary text fill color, `29b080251`. Signed stock matched the primary on Default, verified Green altered only the secondary cue, restored the original viewer selection after relaunch, and kept the peer’s own Default. Native transport, one Stop per session, primary and PGS regressions and signed model checks passed. Dedicated resources were retired.

- Jellyfin iPhone DVR completion during playback, `af7109063`. Signed stock verified exact authorized recording refresh immediately after the growing session’s accepted Stop, completed title, episode context, duration and actions, then finite playback from the same recording without reopening the tuner. Existing growing and completed playback and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV elapsed audiobook sleep timer, `613122c6a`. Signed stock waited a real five minutes of play, kept the exact source paused while choosing a replacement 15-minute timer, and resumed and stopped the same session. Chapter-end, speed, Playback Info and nine signed iPhone transport checks passed. Closing the replacement chooser has separate signed coverage in `1174340bc`. Dedicated resources were retired.

- Jellyfin Apple TV individual episodes on discovered playlist shelves, `0c4956c19`. Thirty signed checks verified original playlist occurrences, default series folding without extra catalog requests, exact episode playback and Back, and safe native Back after a denied parent. Playlist order, aggregate order, Collection expansion and signed iPhone passed. Dedicated resources were retired.

- Jellyfin iPhone completed DVR episode metadata, `0680d9511`. Signed stock verified the exact completed episode’s title, own series and season and episode numbers through playback, post-Stop Watched readback and Back. Movie and growing DVR paths kept their own fields and playback. The signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin iPhone completed DVR Watched, `906b39dce`. Signed stock verified exact ordinary-viewer Watched and Unwatched, authorization refusal with no write, playback of the real recording, and an exact fresh Details read after accepted Stop updating the label. Growing DVR and Favorite regressions and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV aggregate Playlists shelf sorting, `18ea4f592`. Twenty-three signed checks verified stock bounded Name and Date orders, native focus after Details and relaunch, authorized peer defaults, and unchanged manual and Collection requests. Existing repeat-card bookmark and Collection regressions and signed iPhone passed. Dedicated resources were retired.

- Jellyfin Apple TV saved Zoom Mode, `26fd07ba1`. A test-only signed stock replay measured Stretch after relaunch and after reopening, Fit only in the locally changed session, and the independent viewer’s Fit default. Original framing, exact captions and three separate accepted Stops passed. Dedicated resources were retired.

- Jellyfin Apple TV in-player Zoom Mode, `16a3d63bd`. Signed stock measured Fit, Zoom to Fill and Stretch on the same authorized EDL session and verified the local cycle, independent saved preference, exact transport and Stop. PGS and Playback Info regressions and six signed iPhone model checks passed. A separate signed replay verified actual framing after relaunch. Dedicated resources were retired.

- Jellyfin Apple TV discovered playlist member ordering, `2fc5a8512`. Twenty-two signed checks verified exact authorized saved order with repeat occurrences, directed sort, peer and manual isolation, precise Back focus and bookmark playback, and playlist discovery and Collection regressions. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone early Next Up embedded PGS, `1ba86f77c`. Ten new signed stock workflows verified deliberate and timed succession from authentic Credits, exact original Stop and encoder release, reordered bitmap and Japanese at original successor second nine, same-session Back, default Skip Credits and safe refusals or caption matching outcomes. Three iPhone and four signed Apple TV regression checks passed. Dedicated resources were retired.

- Jellyfin Apple TV primary subtitle colors, `346fa1bea`. Stock signed verified actionable native presets, isolated viewer defaults, exact yellow text and red backing with an independent cyan secondary cue, and native transport and Stop. Offset and PGS regressions and separate signed HDR and legacy profile models passed. Dedicated resources were retired.

- Jellyfin Apple TV automatic playlist shelves, `15e65add3`. Nineteen signed checks verified separate viewer opt-in and authorized own, public and shared results with private exclusions, same-name identity, manual precedence, exact focus and bookmark playback, and stock collection regressions. A signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV primary text subtitle vertical offset, `9aff8d07c`. Signed stock verified both bounds, measured position changes in the preview and original paused video, independent secondary spacing and persisted Settings. Original native transport, Stop, and Size, Delay and PGS passed. Separate signed iPhone model tests covered legacy, viewer, HDR and Standard values. Dedicated resources were retired.

- Jellyfin Apple TV Show Individual Episodes, `d1cb5f70e`. Thirteen signed checks verified default collapsed series, exact ordinary stock episode lookup and ordering, native playback from the selected bookmark, two Back levels, per-viewer persistence and safe denied fallback. Collection sort regressions and a signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone terminal Next Up embedded PGS, `5c66b35a0`. Eight new signed stock workflows verified deliberate and timed continuation, the accepted original Stop and encoder release, matching bitmap and Japanese at original successor second nine, and safe refusals and selection controls. The existing iPhone manual and early external cases and four signed Apple TV checks passed. Dedicated resources were retired.

- Jellyfin Apple TV primary text subtitle size, `dbf851b37`. Signed stock verified actual glyph resizing and reset on the same authenticated SDR EDL source, exact Back with working native transport, and one accepted Stop. Delay and PGS regressions and separate signed Standard, HDR and viewer profile checks passed. Dedicated resources were retired.

- Jellyfin Apple TV discovered collection member ordering, `a8ff461c3`. Nine signed checks verified the exact nonrecursive stock collection and sorting, the unchanged collapsed series and manual sibling, native Details Back, and stock Direct Play from the original movie bookmark. Aggregate and manual regressions and a signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone manual Episodes embedded PGS, `79a03d844`. Seven new signed stock cases verified exact accepted Stop and encoder release, Japanese and reordered bitmap at original successor second nine, both denial paths, and explicit Off, ambiguity, forced-only and unavailable cases. Existing iPhone external, Apple TV manual and Apple TV Credits regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Book Details, `897e0ec7e`. Signed stock verified primary Read or Resume Reading focus, the availability notice, exact focus after OK or Back, and return to the book with unchanged reading progress. Adjacent audiobook Direct Play and established Apple TV comic and iPhone reader workflows passed. Dedicated resources were retired.

- Jellyfin Apple TV aggregate Collections shelf sorting, `1cfd3415a`. Eight signed checks verified distinct stock date and name orders, native remote selection and exact card focus, per-viewer persistence, unchanged manual and discovered shelves, and their bookmark playback. The signed iPhone build and localization passed. Dedicated resources were retired.

- Jellyfin Apple TV early Next Up embedded PGS, `a629041aa`. Eleven signed stock workflows verified deliberate and timed succession from an authentic paused Outro, exact accepted original Stop and encoder release, reordered green bitmap and Japanese at original successor second nine, Back, default Skip Credits, and safe failure cases. Terminal and manual regressions, the combined signed Apple TV replay and the iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV automatic collection shelves, `4a9608541`. Nine signed cases verified two-stage opt-in on stock Jellyfin, exact shelf membership, manual same-ID precedence, a separate viewer, native bookmark playback, and local paging and cancellation. Grouping, manual editing, the signed iPhone build and localization passed. Dedicated resources were retired.

- Jellyfin iPhone Nouveau Details embedded PGS, `b190828ba`. Six signed iPhone cases verified pure Cancel, exact MKV and EDL position, default English, explicit Japanese, rendered subtitle and fresh Off, authorized fallback after encoder release, and safe permission and cleanup refusals. Four signed Apple TV regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Edit Home collection rows, `8b95f3cc3`. Six signed stock cases covered same-name collection identity, one-level Back after Cancel or Add, exact bookmark playback, separately focusable removal with surviving focus, viewer isolation, and grouped and reorder regressions. The signed iPhone build passed and dedicated resources were retired.

- Jellyfin iPhone in-player embedded PGS, `87f5ea8ff`. Signed stock retained one exact HLS session and Japanese while the selected bitmap rendered across EDL edits. Off and native Close passed. Controlled unavailable extraction took the verified burn-in fallback and controlled permission denial preserved the stream. The iPhone external-caption regression and four Apple TV checks passed. Dedicated resources were retired.

- Jellyfin Apple TV terminal Next Up embedded PGS, `4bd6fc2f8`. Nine signed stock workflows verified terminal Play Next and timed autoplay, accepted original Stop and encoder release before any successor request, exact Japanese and reordered bitmap at EDL second nine, and safe refusal, Off, ambiguity and unavailable extraction. The combined signed Apple TV replay and generic iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV Edit Home disabled groups, `2113fdb6d`. Signed stock verified initial enabled-row focus, independent group expansion, exact visibility changes, focus on an offscreen neighbor, and durable enabled order after Back and relaunch. Row movement, real bookmark playback, the signed iPhone build and 67 locale catalogs passed. Dedicated resources were retired.

- Jellyfin iPhone early Next Up external PGS, `124095255`. Nine signed iPhone cases verified Play Next and the timer during Credits, accepted Stop before the exact Direct Play successor, reordered bitmap and Japanese, safe refusal, Off and ambiguity, same-session Back, default Skip Credits, and the existing manual and terminal routes. Four signed Apple TV regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Edit Home row movement, `4e2b27cf2`. Signed stock verified separately focusable native Move controls, one move across a disabled row, same-row actionable focus, preserved flags and Home order after relaunch. Move Down, exact bookmark playback, Next Up and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV manual Episodes embedded PGS, `1f6a64bba`. Stock signed verified the exact held Stop and released encoder before the successor’s one caption-free HLS plan, rendered the reordered full bitmap and Japanese at its original EDL position, and proved refusal, Off, ambiguity and unavailable extraction. External carry, Details fallback and signed iPhone builds passed. Dedicated resources were retired.

- Jellyfin iPhone terminal Next Up external PGS, `f2da9613a`. Seven signed iPhone cases verified deliberate and timed handoff after one exact Stop, original Direct Play at successor EDL second nine with Japanese and the reordered bitmap, and safe refusal, Off and ambiguity. Four Apple TV regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV standalone Continue Watching paging, `378457dc8`. Nine signed stock cases covered exact later bookmark and focus, independent held Resume and Next Up paging, deliberate Load More and exhaustion, plus standalone Next Up and combined regressions. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV pre-play embedded PGS, `a1324df14`. Eight signed stock checks verified native bitmap startup on one exact HLS plan with Japanese, pure Cancel, Off without a SUP request, and 404 fallback retiring the unused plan before the real stock burn-in. Existing caption regressions and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone manual Episodes external PGS, `092bcaebc`. Nine signed stock checks covered exact reordered bitmap and Japanese after an accepted original Stop, the original retained on refusal, and Off and ambiguity fetching no incorrect bitmap. Fresh Details preferences and Apple TV manual and Next Up remained intact. Dedicated resources were retired.

- Jellyfin Apple TV standalone Next Up paging, `b87b2da6f`. Five signed stock cases verified a hidden leading prefix, exact 0/18/36 and manual 54 without unrelated Resume paging, cancellation while Details was open, exact Back focus, exhaustion and combined regressions. Dedicated resources were retired.

- Jellyfin Apple TV embedded PGS in-player, `67836d9c8`. Signed stock rendered both exact bitmap cues on the same existing HLS session with Japanese, crossed the original EDL cut and cleared with Off without reopening playback. External PGS, primary delay and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV combined Home paging after hidden titles, `fd29ef15c`. Four signed stock checks proved authorized 0/18/36 without duplicates, exact Back focus without reloading, explicit offset 54 through Load More, and terminal all-hidden exhaustion. The native bootstrap is bounded to three additional pages. Dedicated resources were retired.

- Jellyfin iPhone Nouveau Details external PGS, `389e7fd1f`. Signed stock confirmed exact native Direct Play through the MP4/MOV representation, PGS with Automatic and Japanese audio, and Off with Japanese retained. Each original EDL session sent one accepted Stop. iPhone in-player and signed Apple TV Details and Episodes regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Hide from Next Up, `8f07bce6f`. Six signed stock checks verified pure Cancel, durable exact-series suppression for the selected viewer, surviving focus, and combined-row reset only for the selected bookmarked episode. The older Continue Watching behavior passed. Dedicated resources were retired.

- Jellyfin Apple TV external PGS in Next Up, `62dae77ec`. Fourteen signed stock checks verified deliberate and timed Next Up, exact accepted or refused Stop, reordered PGS and Japanese on the original nine-second Direct Play successor, Off and ambiguous isolation, and Manual Episodes. No production change was needed. Dedicated resources were retired.

- Jellyfin iPhone external PGS on Direct Play, `06c4dc42b`. Seventeen signed checks covered the exact stock bitmap across Pause and an EDL cut, independent text after Off, native Close and one accepted original Stop, and offline iPhone and Apple TV stock regressions. Dedicated resources were retired.

- Jellyfin Apple TV Hide from Continue Watching, `52600af28`. Signed stock verified exact selected bookmark reset, sibling and other-viewer isolation, cancel, surviving Resume and ordinary Next Up Play. Native focus already returned to the correct card. Dedicated resources were retired.

- Jellyfin Apple TV manual Episodes external PGS, `49667ca2a`. Eight signed stock checks verified the unique reordered full bitmap and Japanese audio on the exact nine-second EDL successor after accepted Stop. Refusal, explicit Off and an ambiguous bitmap case preserved the expected scope. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV merged Home episode entry, `861624b14`. Eight signed stock checks verified two linked ordinary servers with colliding item IDs, exact owner Resume, Next Up and Details, pure Cancel, correct edited clock and one accepted Stop, and local Resume regression. Dedicated resources were retired.

- iPhone native controls after Playback Info, `346f1063b`. Signed stock moving and paused tests verified optical native controls, single-tap reveal, Pause and Play, and actual native Close with exact title Back and one accepted Stop. Four local checks and signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV pre-play external PGS, `0ec65ff69`. Signed stock verified pure Cancel and three Direct Play starts on the exact edited source with PGS, PGS and Japanese audio, and Off with Japanese. Only the two bitmap plays fetched a sidecar. Each stopped once. In-player PGS and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV Home episode entry, `0653ed276`. Ten signed checks covered exact Continue Watching and Next Up playback, ordinary Details and Play-on-Select, both Back focus levels, and one accepted Stop. Existing Aya and Series playback passed. Dedicated resources were retired.

- Jellyfin Apple TV external PGS captions, `e9f13110d`. Signed stock verified the exact selected sidecar with yellow and green bitmap cues on the original paused and moving EDL clock. One Direct Play session retained independent French text, and Off cleared the bitmap. Text timing and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV channel-specific live failure, `e0979e60c`. Signed stock verified the exact failure text on the original and retuned channel, native Retry focus, moving Guide and per-lease release. The ordinary live regression passed and all 67 translations were verified in the signed bundle. Dedicated resources were retired.

- Jellyfin Apple TV primary Subtitle Delay, `dcdae80cf`. Stock signed tests verified exact +100 and −100 ms text timing and Reset, independent secondary cues, primary Off and repeated native Play/Pause on original Direct Play after Back. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone live Playback Info channel and programme, `7c5e77a7e`. Signed iPhone and Apple TV stock checks verified current context, exact retune isolation, refused lookup and a future-only schedule. Pause, Guide and Done kept the iPhone tuner. VOD keyboard dismissal passed. The pre-existing touch Close assertion is a separate check. Dedicated resources were retired.

- Jellyfin Apple TV live recovery and Retry, `073972f5f`. Ten signed checks across five stock runs verified transient recovery on the same behind-live session, one deliberate Retry on the original channel after sustained failure, exact Stop and release, and ordinary rewind and Go Live. No production change was needed. Dedicated resources were retired.

- Jellyfin iPhone live Guide to Saved Recordings, `f0f528fb6`. Three signed stock cases verified exact live Stop and release before opening the recording list, actual saved playback and Back to the originating channel. Refusal kept live playback, and closing during a held Stop released the tuner once. Signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Search result categories, `390d11bc6`. Signed stock verified keyboard Down, direct horizontal category selection, and stable Movies focus after delayed People results. Details Back restored the exact result, query and category. Eight companion signed checks passed. Dedicated resources were retired.

- Jellyfin Apple TV Recordings focus after Back, `73ebc67f4`. Six signed stock checks verified exact focus after completed and growing playback, reopening from the restored shortcut, retained Guide state, and deliberate same-channel tune with no duplicate release or recording write. Dedicated resources were retired.

- Jellyfin Apple TV Aya Home artwork, `006beb930`. Signed stock verified exact rendered artwork, forward wrap, focus holding the title, Details and Back, and native direct Play/Pause on the exact 18-second bookmark. Existing Banner signed regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Skip Button Auto-Hide, `8fc1f479b`. Seven signed stock cases verified searchable settings, paused and moving controls, one-tap reveal, independent EDL deadlines, and deliberate Skip and Dismiss. Three early, terminal and automatic regressions, 33 focused checks and the signed Apple TV build passed. Dedicated resources were retired.

- Checked-in Xcode project, `8ba7a12a9`. Restored Apple TV Live Quality test membership and verified both tests with the rolling HLS fixture. Signed stock Quality, iPhone setup and actual simulator Top Shelf passed through the normal project. Deterministic XcodeGen comparison confirmed target, resource and scheme parity. Dedicated resources were retired.

- Jellyfin Apple TV Live TV Playback Info channel and programme, `a7698cc5c`. Two signed stock workflows verified the exact current context, accepted retunes, stale reply isolation, safe omission on refusal or an empty schedule, and unchanged technical diagnostics. The original Info, Record, Timeline and Guide transport and focused VOD/provider diagnostics passed. Dedicated resources were retired.

- Jellyfin iPhone Next Up countdown display, `cdcb384d1`. Six signed stock cases verified all four saved styles, readable layouts, one offer deadline during Pause and EDL, terminal Next Up, Back, Timeout Off and exact accepted or refused Stops. Forty-seven focused tests and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Skip Button Auto-Hide, `eda719887`. Eight signed stock cases verified searchable Settings, Off and both durations, persisted ten seconds, distinct deadlines across a real EDL cut and no playback mutation on expiration. Deliberate Credits and early Next Up passed. Dedicated resources were retired.

- Jellyfin iPhone Skip countdown display, `b99d48cfd`. Five signed stock cases verified four styles, persistence, touch Dismiss, exact original Pause and EDL source clock and visible native controls. Signed Credits, early Next Up, 37 focused checks and the composed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV native External Subtitles, `0edc1f655`. Signed stock verified first and repeated native Play/Pause after Back from the tab on paused and moving video. Subtitle choice, visible spacing, downloads, refusal, isolation and ordinary transport passed. Dedicated resources were retired.

- Jellyfin Apple TV Next Up countdown display, `976c50858`. Fourteen signed stock result bundles verified all styles, readable native layout, the same deadline through Pause and EDL, and exact accepted and refused Stops. Timeout Off, Back, Minimal, Disabled and marker regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Next Up during Credits, `dce5b9b04`. Nine signed stock cases verified the default-off setting, same-source dismissal, last episode and ordinary Auto, and both deliberate and positive-timeout Next Up using the exact old Stop. Refusal opened no successor. Fifty-eight focused signed cases and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Skip countdown display, `fd5b96a88`. Nine signed stock runs verified all four persisted styles, full visible labels, pause and resume, and a real eight-second EDL jump in the countdown. Native transport and early Next Up regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Credits watched state, `573c01992`. Eight signed stock cases verified deliberate and automatic Credits, one exact watched update and original source second 36, held refusals, Back, Off, Intro and a late old marker. Fifty-seven focused signed cases and a signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Guide in-progress Watch and deliberate retune, `5e7f0f414`. Four signed stock cases verified an exact growing recording while the same timer and file continued, refusal preserving the original, deliberate same-channel return to live on one physical tuner, and completed Watch. No production change was needed. Dedicated resources were retired.

- Jellyfin Apple TV Live TV quality handoff, `492e39127`. Sixteen signed checks verified original Stop refusal after a valid manifest, exact pause or play restoration, visible Close Player or Back during a held Stop, and one cleanup per live reference with no late Start. The accepted 2 Mbps path restored Info and Guide. Dedicated resources were retired.

- Jellyfin Apple TV in-player Guide to completed recording, `e9a37c77d`. Signed stock verified exact recording playback after the old live Stop and tuner release, Back to recording Details and the retired Guide, a refused Stop preserving live playback, and exactly one release when closing during a held Stop. Dedicated resources were retired.

- Jellyfin iPhone compact Trick Play placement, `f5ade0d59`. Four signed stock cases verified viewer-local Distance and Follow, fixed centers and edge clamps, stable dimensions, readable native controls, and the original EDL playback clock. All 31 focused playback regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Live TV Quality, `bead51d52`. Eighteen signed checks verified native Quality, pure Cancel, stock 2 Mbps encoding, candidate manifest validation and candidate-only cleanup on a relay refusal. One physical tuner served two distinct sessions. Live Info, Guide and both VOD quality paths passed. Dedicated resources were retired.

- Jellyfin Apple TV automatic Credits watched state, `f9ccc66ff`. Signed stock verified one exact watched update and the original 36-second seek. Stock refusal still allowed seek and Stop. Off and the late old marker made no watched write. Deliberate Credits, Intro and both Next Up paths passed. Dedicated resources were retired.

- Jellyfin iPhone compact Trick Play Preview Size, `21f4633b8`. Four signed stock workflows measured 30% and 60% Single and Filmstrip previews, preserved both native controls, verified viewer isolation and one EDL Stop at source second 31. Full Screen, moving Filmstrip and 31 focused playback tests passed. Dedicated resources were retired.

- Jellyfin Apple TV Live TV Playback Info, `34ca1bda8`. Signed stock Jellyfin verified native remote diagnostics for the exact H.264 and AAC source, separately labeled HLS output, and one Back to the same tuner. Recorder, Timeline and Guide passed with one accepted Stop and release. All 15 diagnostics tests and the stock rewind regression passed. Dedicated resources were retired.

- Jellyfin Apple TV deliberate Credits watched state, `204812e93`. Signed stock Jellyfin verified one exact watched update, no write on Back, and a successful original-source seek and Stop even after a held watched request was refused. Viewer and title isolation and Intro and Next Up regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV fullscreen episode and series cancellation, `d5d70cd30`. Four signed stock checks verified safe confirmation, exact individual timer and series cancellation, unrelated rules and bookings preserved, and the original tuner and Back. Dedicated resources were retired.

- Jellyfin Apple TV early Next Up during Credits, `bbfbaa739`. Eight signed stock UI cases, a combined acceptance rerun and signed Settings scope verified the opt-in and default, correct last-episode fallback and exact accepted or refused Stop. Intro, default Credits and terminal Next Up passed. Dedicated resources were retired.

- Jellyfin iPhone Full Screen Trick Play, `ab7c72487`. Signed stock Jellyfin verified real selected-edition aspect-fit previews below native controls, pause enabled and disabled, same-session EDL release at second 31, Filmstrip and stale scope. Thirty-one focused cases passed. Dedicated resources were retired.

- Jellyfin Apple TV fullscreen Record Series, `9cb3bf004`. Four signed stock checks verified New Episodes Only from a current new episode and a current rerun, correct stock scheduling, unrelated recorder isolation, pure cancellation of the form and the original tuner. Dedicated resources were retired.

- Jellyfin Apple TV Skip Credits, `1d61497c8`. Signed stock Jellyfin verified deliberate nonterminal Credits seek, Back, native transport, terminal marker behavior and Next Up priority, and a real refused Stop leaving the successor unopened. Intro and composed stock Cinema passed. Dedicated resources were retired.

- Jellyfin iPhone inline Timeline Filmstrip, `9b755c928`. Signed stock Jellyfin verified real three-tile previews across two selected-edition sheets, On and Off pause intent, exact EDL release and Stop, stale scope and navigation regressions. Dedicated resources were retired.

- Jellyfin Apple TV fullscreen recording actions, `6f8f834c3`. Four signed stock cases verified exact current-timer cancellation from fullscreen and Guide, pure dismissal, unrelated program isolation and the same live tuner, Timeline and Guide. The iOS build passed. Dedicated resources were retired.

- Jellyfin Apple TV Skip Intro, `5edc6fa16`. Signed stock Jellyfin verified the real Intro and EDL source clock, Back only hiding the marker, exact deliberate seek to second 36, native Speed selection and Pause and Play, and signed Cinema Skip regression. Dedicated resources were retired.

- Jellyfin iPhone inline Pause While Scrubbing, `4c7d99d4e`. Six signed stock cases verified real source hold and release at EDL second 31, Off, initially paused, Disabled, thumbnail failure, and stale scope and terminal playback. Twenty-four signed navigation cases and a signed tvOS build passed. Dedicated resources were retired.

- Jellyfin Apple TV Live TV rewind and Go Live, `1a3d06346`. Signed stock Jellyfin verified native Timeline after a minute of history, exact live rewinds and Go Live on one tuner, one Back to the same playback, Guide regression and one accepted tuner release. Dedicated resources were retired.

- Jellyfin Apple TV stock Cinema Mode, `1bf1010bb`. Signed stock Jellyfin 12.4 with official Local Intros and real EDL verified exact accepted pre-roll Stop, selected feature Direct Play at six source seconds, native Playback Info and Back. The synthetic regression passed. Dedicated resources were retired.

- Jellyfin Apple TV Follow Scrub Position, `30532f922`. Twelve signed stock checks covered centered and tracking Single Thumbnail and Filmstrip, clamped endpoints, exact-edition pixels, Back without seek, Jump and Stop on the original clock, and the combined iPhone preview integration. Dedicated resources were retired.

- Jellyfin iPhone inline Timeline seek preview, `9b4c23c43`. Signed stock Jellyfin verified real selected-edition preview pixels during a held drag and exact EDL-adjusted source second 31 on release, with one same-session Stop and Close restoring the edition. Twenty-four signed navigation cases and a signed tvOS build passed. Dedicated resources were retired.

- Jellyfin Apple TV Cinema Skip, `35adb4194`. Four signed authenticated playback workflows verified remote Back, Right and Play/Pause on the pre-roll, exact accepted or refused Stop, selected feature EDL and restored native controls, and closing or disabling Skip. Dedicated resources were retired.

- Jellyfin iPhone manual Episodes Audio, `c5be84235`. Ten signed checks verified saved and live audio, ambiguity, pure Cancel, refused Stop, actual stock Japanese at 875 Hz on the exact nine-second Direct Play successor, and caption and Next Up regressions. Dedicated resources were retired.

- Jellyfin Apple TV native transport after manual Episodes, `6bc9f556b`. Signed fast and held Stop cases verified Audio, Pause and Play became accessible on the same successor at nine EDL seconds. Refusal, caption, Audio Next Up and native clickpad regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Distance From Seekbar, `7ed023665`. Signed stock 4K tests verified 32 points of lift in Single and Filmstrip at 80%, unchanged dimensions, viewer-specific 0% defaults, exact edition pixels, Back and Jump, and Pause While Scrubbing. Dedicated resources were retired.

- Jellyfin Apple TV manual Episodes Audio and iPhone Next Up Audio, `047561096`. Ten signed Apple TV and five signed iPhone checks verified exact source and real stock Japanese PCM at nine EDL seconds, safe ambiguity and refusal, and caption and Next Up regressions. Dedicated resources were retired.

- Jellyfin iPhone deliberate series Audio preference, `0dda37e5c`. Six signed tests verified remembered Japanese after provider renumbering, actual audio and Direct Play at nine EDL seconds, current-episode Automatic, Cancel, and separate viewer and series isolation. Embedded captions, Nouveau and Premiere Audio, and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV compact preview size, `9cbbed195`. Signed stock 4K cases measured Single Thumbnail and Filmstrip at 30% and 80%, preserved viewer-local sizes across relaunch, and verified exact preview pixels, Back, Jump and Pause While Scrubbing. Dedicated resources were retired.

- Jellyfin Apple TV Next Up series Audio, `f3b0977a9`. Nine signed checks verified exact accepted Stop before Direct Play Japanese restoration, live 875 Hz on stock at nine EDL seconds, deliberate live and saved choices and safe refusal. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone deliberate embedded subtitle preference, `7da43d19d`. Signed stock Jellyfin verified remembered French MOV_TEXT after exact index renumber, actual native cue without a sidecar on Direct Play at nine EDL seconds, and unrelated viewer and series isolation. Dismissal, the external regression, 19 hosted cases, and a signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV deliberate series Audio preference, `f376e783c`. Signed stock Jellyfin verified Japanese after index renumber, actual live 875 Hz on Direct Play at nine EDL seconds, Cancel preserving English, and no provider preference writes. Caption startup and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV Full Screen Trick Play, `1e535f6f1`. Signed 4K and 1080p stock workflows verified exact staged frame pixels, letterboxing, native controls and same-session Back and Jump. Filmstrip and Single Thumbnail passed. Dedicated resources were retired.

- Jellyfin manual Episodes captions on iPhone and Apple TV, `0a7a74a0a`. Separate signed touch and Siri Remote workflows verified live and saved subtitle choices, Off, the exact successor EDL source and refusal preserving the previous player. Stock and hosted playback, ambiguous matches, Back and existing Next Up passed. Dedicated resources were retired.

- Jellyfin Apple TV Pause While Scrubbing, `bb8b7b5c1`. Signed stock Jellyfin verified On holds only when staging an available preview, Back restores moving intent, and Off, active Disabled and initially paused states keep their exact transport. Native clickpad and Timeline regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Next Up primary subtitles, `31648dafe`. Three signed iPhone workflows verified Full, Off and refusing to open the successor after a rejected Stop. Stock hosted playback independently verified the matching real cue and nine-second EDL successor. Thirteen hosted and three signed Apple TV checks passed. Dedicated resources were retired.

- Jellyfin iPhone in-player primary subtitle preference, `b9c9d4922`. Three signed stock cases verified deliberate Full and Off, pure Cancel, exact later episode and original EDL clock, and unrelated series and viewer isolation. Twenty-five hosted and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Disabled Trick Play, `5b3fdc261`. Signed stock Jellyfin verified zero image requests while disabled, exact source-clock Jump, and the exact authorized image after re-enabling Single Thumbnail. A separate Filmstrip regression passed. Dedicated resources were retired.

- Jellyfin Apple TV Timeline Filmstrip, `ef1a41b62`. Signed stock Jellyfin verified saved mode and ordered exact-edition frames across two sheets, safe bounds, pure Back and same-session EDL Jump. A separate viewer’s default Single Thumbnail passed. Dedicated resources were retired.

- Jellyfin Apple TV Next Up primary subtitles, `e78bdd98c`. Signed Remote cases verified saved and live choices, Off, Back and refused old Stop. Four hosted checks included stock Jellyfin’s accepted Stop, exact Direct Play successor and real cue at nine EDL seconds. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone Episode Details primary subtitle preference, `f08247664`. Two signed stock cases verified exact full-caption restoration after an index change, Off and current-only Automatic, another viewer and series isolation, and the nine-second EDL start. Twelve hosted and four signed Apple TV checks passed. Dedicated resources were retired.

- Jellyfin Apple TV Timeline earlier preview, `139aba3c3`. Signed stock Jellyfin verified actual edition-scoped frames, pure Back, and a deliberate 35.67 to 25.67-second seek on the same paused EDL session. Existing Timeline and AVKit clickpad skips passed. Dedicated resources were retired.

- Jellyfin Apple TV focused episode caption restoration, `f3ab77b52`. Signed stock Jellyfin verified direct card Play/Pause restores a full caption or Off, with an exact later source and nine-second EDL start. Back restored the card, five hosted tests and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone pre-play subtitle search languages, `8d2247099`. Nine signed stock cases verified ordered preferences, deliberate Save and Cancel, exact authorized alternate results, temporary and automatic language, refusal and visible caption with preserved Japanese audio. Eleven hosted and six signed Apple TV checks passed. Dedicated resources were retired.

- Jellyfin Apple TV Streaming Quality, `29130e25e`. Signed stock workflows verified native Quality, Cancel, selected edition Direct to capped HLS and back at the same paused EDL position, refusal retaining the advancing original, exact candidate release, and existing Info and Timeline. Dedicated resources were retired.

- Jellyfin Apple TV in-player primary subtitle preference, `dfbf2dfe5`. Signed stock Jellyfin verified explicit external, native AVKit and Off restoration in the next Episode Details, pure Cancel, and exact paused EDL and viewer scope. Four hosted cases and the signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone Nouveau pre-play Search Subtitles, `ecc34c240`. Five signed stock cases verified alternate-only French caption, exact visible cue at seven EDL seconds, retained Japanese audio, and no writes on denied, revoked or Cancel. Fourteen hosted cases, the signed iPhone in-player case and two signed Apple TV checks passed. Dedicated resources were retired.

- Jellyfin Apple TV Playback Info, `88cdc8b07`. Four signed stock workflows verified Siri Remote access, exact edition Direct Play, HLS copy and encoding, original source diagnostics, unchanged paused EDL session, and existing Timeline focus. Dedicated resources were retired.

- Jellyfin Apple TV Episode Details primary subtitle preference, `9312929f7`. Signed stock Jellyfin restored the exact full cue after relaunch and index renumber, excluded the forced decoy, and preserved the original EDL clock. Explicit Off, current-episode Automatic, Movie and signed iPhone build regressions passed. Dedicated resources were retired.

- Jellyfin iPhone Nouveau pre-play Subtitles, `21393a279`. Six signed authenticated cases verified real French pixels, Off, Automatic, exact index collision isolation, unaffected Audio and Premiere, original EDL and single Back. Twenty hosted cases and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV exact playlist row playback, `156e4b96d`. Signed stock Jellyfin verified the repeated occurrence, fresh zero start, exact Previous and Up Next, accepted Stop before transition, and Back to the same focus. Cancel, View Details, held Play, Play All and Shuffle passed. Dedicated resources were retired.

- Jellyfin Apple TV in-player subtitle search languages, `f36009480`. Eight signed UI workflows and five hosted checks verified saved and automatic exact-edition lookups, temporary choice and Back, no write on revoked permission, and a visible French cue with the same native item, Japanese audio and EDL position. Signed iPhone compiled. Dedicated resources were retired.

- Jellyfin iPhone Nouveau pre-play Audio, `57c902028`. Signed authenticated tests verified actual Japanese and Automatic renditions, exact EDL starts, a colliding index on an edition switch, and Premiere. Twenty hosted cases and a signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Edit Playlist exact occurrence removal, `bdbb918e8`. Six signed stock checks verified one selected occurrence DELETE, surviving order and nearest row focus, blocked ambiguous and stale confirmation, pure Cancel, and Add to Playlist and Play and Resume regressions. Dedicated resources were retired.

- Jellyfin Apple TV in-player exact-edition subtitle download, `de4abe0ba`. Five signed stock UI flows and five hosted checks verified exact alternate-only French save and cue, unchanged native item, Japanese audio and EDL time, and denied, revoked, cancelled and initially empty caption cases. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone offline Matroska PGS, `c3757ec89`. Signed stock Jellyfin verified exact embedded SUP extracts, distinct colors, paused seek, Off, preserved text and Back in the optional Aether build with zero provider reads during local video. Sixteen hosted regressions and a signed standard Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV saved subtitle-search languages, `d0888d5fa`. Thirteen signed checks verified ordered local settings, five-language limit, exact alternate with concurrent searches, Clear restoring automatic, and permission and English save regressions. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV library Movie Add to Playlist, `609865643`. Eight signed stock checks verified one exact append to a private owned playlist, unrelated playlist and bookmark preservation, zero writes on Cancel, and watched, Favorites and Play and Resume regressions. Dedicated resources were retired.

- Jellyfin iPhone offline Matroska compatibility, `08ae9a52f`. Signed stock Jellyfin verified the exact owned Original via the optional Aether build, local Resume and paused seeking, intact bytes and bookmark, and Back with zero server item or video reads. Six signed cases and the standard Apple TV and Top Shelf builds passed. Dedicated resources were retired.

- Jellyfin Apple TV library Movie Favorites, `866aa8b7a`. Six signed stock checks verified Add, Remove, visible heart, pure Cancel, and focus and query through Favorites Only. The existing watched state and 18-second bookmark stayed intact. Catalog validation covered all 67 locales. Dedicated resources were retired.

- Jellyfin Apple TV automatic subtitle-search language, `b85417372`. Fifteen signed checks verified viewer German and exact-alt French fallback, focus and Back, permission refusal, and the original English save with the seven-second EDL start. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone offline 4K PGS responsiveness, `015bc44ee`. Signed stock frame selection returned in under 0.34 ms on the playback actor, from 529–542 ms in the baseline. The real caption followed paused seek, and Off and Close discarded in-flight renders. Sixty-four hosted tests, signed text repair and an Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV subtitle-search Language list, `e1a76dd18`. Eight signed Apple TV checks and one iPhone regression verified readable focused choices, pure Cancel, exact French lookup, checked selection, Back and existing authorized download playback. Dedicated resources were retired.

- Jellyfin Apple TV library Movie watched state, `e36e9d08a`. Ten signed stock checks verified exact viewer and item updates, pure Back, visible watched state, and preserved search and remaining sibling focus after removing a Played result. Play and Resume, Search, Alphabet and Clear Filters passed. Dedicated resources were retired.

- Jellyfin Apple TV Nouveau pre-play Search Subtitles, `07ca6dd6e`. Nine signed stock checks verified the authorized alternate-only download, no writes on denied, cancelled or revoked access, and correct Japanese audio after a stream renumber. The real downloaded cue rendered on the seven-second EDL start and Back restored the same Details. The signed iPhone build passed. Dedicated resources were retired.

- Jellyfin iPhone offline PGS captions, `1db39539b`. Signed stock Jellyfin verified real bitmap pixels from the exact alternate MP4 sidecar, Off at the same paused position, untouched Original and existing French text, and zero server reads during playback. Sixty-two hosted checks, stock text and Original regressions, and a signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV library Movie Play and Resume, `4ba3c6894`. Nine signed stock checks verified grid Resume from 18 seconds, list Play from zero, exact Stop, one Back to the same card and query, pure Cancel, short Select Details and adjacent navigation regressions. Dedicated resources were retired.

- Jellyfin Apple TV Nouveau pre-play Subtitles, `003825fd7`. Twelve signed authenticated cases verified the visible French cue, Off, Automatic, an edition switch with a colliding stream index, the original EDL starts, and the Audio and Version regressions. Dedicated resources were retired.

- Jellyfin Apple TV Mixed and Home Videos Folder View, `788b69413`. Ten signed stock checks verified directory defaults, exact Mixed child and Back, separate persisted flat overrides, and Movies, Search, Alphabet and Clear Filters regressions. Dedicated resources were retired.

- Jellyfin iPhone downloaded-show Play Next Unwatched, `2efa31dd8`. Signed stock Jellyfin played the two owned unstarted Season 2 episodes before resuming the first saved Special at 18 seconds. It verified exact local bookmarks, all six file digests, Downloads Back and zero video reads. Fifty-nine hosted checks and the signed Queue and selection regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Nouveau pre-play Audio, `ceb683758`. Eight signed authenticated cases verified the exact selected rendition, same-edition Automatic, an edition change with a reused stream index, EDL timing, Cancel and Back focus, and the original Version workflow. Dedicated resources were retired.

- Jellyfin Apple TV Movies Folder View, `a17e1e838`. Eight signed stock checks verified switching between flat and immediate-folder browse, exact Back, relaunch persistence, peer-library isolation, restored flat alphabet, Search and Clear Filters. Dedicated resources were retired.

- Jellyfin iPhone offline season Queue, `6147d751c`. Signed stock Jellyfin verified a 24-second local resume, exact owned episode selection from Queue, both local bookmarks advancing and Back to Season 2. The six downloaded Originals stayed intact and the offline run made zero Jellyfin item, series or video reads. Fifty-seven hosted checks and signed saved Details and Seasons regressions passed. Dedicated resources were retired.

- Saved Recording Details backdrop, `9727eb0b9`. Signed Jellyfin and Emby iPhone tests and 16 hosted checks passed in the recovery run. Published with the original signed iPad and tvOS evidence. The dedicated recovery simulator, fixtures and build were retired.
- Emby preferred subtitle download languages, `eb42adac2`. Stock library roundtrips, 202 signed hosted tests and three signed iPhone UI checks passed. The dedicated simulator, fixtures and build were retired before the new priority order.

- Plex manual Subtitle Off into a split episode, `f2db09249`. Finished the previously active slice with three signed iPhone cases and 58 hosted passes. The dedicated simulator, stock fixtures and build were retired.

- Jellyfin Saved Recording Favorites, `85173a2dd`. Stock Jellyfin verified viewer isolation. Signed iPhone and Apple TV verified both actions, exact scope, and Back. The shared Emby fixture and all 16 hosted DVR checks passed. Both owned devices, fixtures and builds were retired.

- Jellyfin Apple TV Next Up focus and Back, `31e296128`. Three signed playback cases and the existing Siri Remote Speed and Close checks passed. The dedicated simulator, fixtures and build were retired.

- Jellyfin iPhone Show Description on Pause, `740bdacd8`. Signed stock Jellyfin verified one-tap transport restoration, Close and the unchanged EDL source clock. Ordinary pause and rotating timeline regressions passed. The Apple TV target compiled. The dedicated simulator, fixtures and builds were retired.

- Jellyfin Apple TV title links, `6c04697bc`. Signed cold and warm URL opens, exact viewer scope, Play focus and Back passed. The ordinary browsing and featured playback checks passed. The dedicated simulator, fixtures and build were retired.

- Jellyfin Apple TV Still Watching, `28bd0c689`. Signed Continue, Stop, Back, and both Next Up regressions passed. The next episode stayed unopened until Continue after the second accepted Stop. The dedicated simulator, fixtures and build were retired.

- Jellyfin Apple TV Timeline, `612e1b293`. Signed Siri Remote access and Back retained the 12-second source position. Deliberate chapter selection sought to 42.5 seconds before resume. Episodes, Speed and Next Up Back passed. The dedicated simulator, fixtures and build were retired.

- Jellyfin Apple TV Top Shelf, `3de3472c5`. Signed Home Screen extension rendering, exact title selection, and five cache and identity tests passed. The dedicated simulator, shared cache, fixtures and builds were retired. Physical App Group provisioning remains open.

- Jellyfin iPhone Controls Lock, `f6547c159`. Signed stock EDL and ordinary pause, Close and rotation passed. The ten hosted checks covered the persistent VoiceOver unlock affordance. Signed Apple TV compilation passed. The dedicated simulator, fixtures and builds were retired.

- Jellyfin Apple TV AVKit title metadata, `8aad5862e`. Signed title, 12-second elapsed time, Pause, Play, Close, EDL Timeline and ordinary playback passed. The simulator Control Center showed no Now Playing tab. External commands remain a physical verification item. The dedicated simulator, fixtures and build were retired.

- Jellyfin Apple TV Top Shelf Settings Search, `cb9349125`. Signed search selection, persisted value and one-level Back passed. The signed Media Bar focus regression passed at both settings levels. The dedicated simulator, fixture and build were retired.

- Jellyfin Apple TV secondary subtitle controls, `c85ef417a`. Signed 4K cue identity, spacing, secondary Off and Back passed with the original EDL clock. Timeline, Speed, Next Up Back and six signed iPhone hosted regressions passed. Both dedicated simulators, fixtures and builds were retired.

- Jellyfin Apple TV Skip Back Length Search, `e96333b07`. Signed tests focused the saved value, changed it explicitly, read it after relaunch, and returned one level. Top Shelf Search passed again. The dedicated simulator, fixture and build were retired.

- Jellyfin iPhone embedded PGS, `01b5ba435`. Signed stock Jellyfin verified rendered bitmap pixels, explicit Off, the unchanged paused EDL clock, and Close. All 28 signed hosted cases passed and Apple TV compiled. The dedicated simulator, server, fixtures and build were retired.

- Jellyfin Apple TV secondary subtitle preferences, `f58f2b3c2`. Signed default Off, preferred-language persistence and stable ordering, and turning an active track Off passed with the original EDL clock. Five signed hosted cases, two adjacent TV playback regressions, and localization passed. The dedicated simulator, fixtures and build were retired.

- Jellyfin Apple TV Timeline skip, `69453e383`. Four signed cases verified exact 15-second source movement, Back without seeking, native clickpad and the existing EDL chapter path. The dedicated simulator, fixtures and build were retired.

- Jellyfin iPhone in-progress DVR playback, `03a7e8274`. Signed stock Jellyfin verified real tuner video, growing HLS and the exact timer still recording after Close. The completed-recording regression, 36 hosted cases and signed Apple TV build passed. The dedicated simulator, server, fixtures and build were retired.

- Jellyfin Apple TV secondary subtitle restore, `6df039db4`. Signed playback restored a renumbered match on the same edition. Explicit Off persisted, while other editions, episodes and viewers stayed isolated. Seven signed hosted tests and the dual-caption regression passed. Dedicated resources were retired.

- Jellyfin iPhone Live TV rewind, `1292ada08`. Signed playback verified rapid tap batching, Go Live and one tuner release. Stock Jellyfin 12.4 grew the retained window and verified rewind and return to the same live session. The Apple TV build signed and the dedicated simulator, fixtures and builds were retired.

- Jellyfin Apple TV Top Shelf Play, `ff057c1f1`. Signed system cold Play, warm playback and independent More Info verified exact title scope and Back. Existing playback survived a second Play link. Dedicated resources were retired. Physical App Group verification remains open.

- Jellyfin Apple TV in-progress DVR playback, `a78b8aec8`. Signed stock Jellyfin verified moving video, exact active source, one Back restoring Play focus, an unchanged tuner count and a continuing timer. Dedicated resources were retired.

- Jellyfin stock SyncPlay reconnect, `a7813283e`. Eight signed hosted cases passed on five fresh stock servers with zero skips. The join-only guest kept the same occurrence, native player item and paused clock and followed the next owner seek. No playback implementation change was required.

- Jellyfin Apple TV Home Banner remote navigation, `8e115d917`. Signed directional selection, exact Details, Back and playback of the selected original media passed. Dedicated resources were retired.

- Jellyfin Apple TV catalog Search Back, `35f2fd5df`. Signed one-level Back restored both tested result cards and the query. Cold and warm title-link regressions passed. Dedicated resources were retired.

- Jellyfin Apple TV Recordings focus layout, `9971d7398`. Signed 1080p and 4K stock DVR and artwork checks preserved readable title, badge and duration, exact playback and same-row Back. Dedicated resources were retired.

- Jellyfin iPhone double-tap seek, `937c3c01b`. Signed stock source-clock playback verified both saved intervals, hidden controls, one-tap reveal, Controls Lock and Close. Nineteen signed iPhone cases and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV delayed People, `bfb64d7e0`. Signed directional navigation reached the lone Person, preserved existing focus when results arrived and restored exact Person focus after Back. Ordinary Search passed. Dedicated resources were retired.

- Jellyfin Apple TV in-player Guide positioning, `12bdf93af`. Signed selection and reopen at channel 61 of 105 preserved native preview focus and the same tuner. Miniature, Favorites and deliberate retune passed. Dedicated resources were retired.

- Jellyfin iPhone Home recovery, `7593eff8d`. Signed stock UI and model checks verified shelf retention on transient failure, a successful update, and empty and denied results. Nineteen signed Home regressions and the Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV recent Search, `f874040a6`. Signed native keyboard recall, prefix behavior, Clear and viewer isolation passed along with late People and Featured playback. Dedicated resources were retired.

- Jellyfin Apple TV standalone Guide return, `a87d80c11`. Signed retune from first-row Alpha to second-row Beta restored Beta focus after one Back while keeping Favorites and the same time window. Adjacent Guide checks passed. Dedicated resources were retired.

- Jellyfin iPhone automatic Home recovery, `bb5653500`. Signed stock reconnect, held profile-change response, manual refresh and twenty-two focused Home checks passed. Apple TV built signed. Dedicated resources were retired.

- Jellyfin Apple TV typed Search suggestions, `330f764f4`. Stock Jellyfin confirmed viewer and library scope. Signed typed recall, stale text and viewer rejection, blank recents and ordinary Search passed. Dedicated resources were retired.

- Jellyfin iPhone Next Up shelf recovery, `0d781b29e`. Signed stock failure, retry, exact cutoff, denial, empty and Continue Watching checks passed. Twenty-two Home regressions and signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Guide date jump, `c2276c36f`. Nine signed TV and four signed iPhone cases verified staged date, Back without a read, one Favorites window read on Done, restored Calendar focus and no tuner. Dedicated resources were retired.

- Jellyfin Apple TV recent-server recall, `770f17964`. Signed recall, edit, one explicit exact-origin sign-in and Back to the originating Settings row passed. Dedicated resources were retired.

- Jellyfin Apple TV Guide Recordings shortcut, `703f7de1e`. Eight signed cases verified standard authorized browsing, one Back preserving Guide state, Calendar and active stock DVR playback. Dedicated resources were retired.

- Jellyfin Apple TV remembered usernames, `39ad3bbac`. Signed exact-proxy recall, editable name, explicit single Sign In and originating Settings focus passed. Recent-server regression passed. Dedicated resources were retired.

- Jellyfin iPhone Home card playback, `fe061d56d`. Signed stock exact bookmark, next episode queue, normal Details, Close and Home Back passed alongside twenty-four focused iPhone cases and the signed Apple TV build. Dedicated resources were retired.

- Jellyfin Apple TV in-player Guide Recordings, `53fa91912`. Eight signed TV checks verified 4K captions, exact authorized browsing, original HLS, one-level Back and adjacent Guide regressions. Stock DVR and signed iPhone build passed. Dedicated resources were retired.

- Jellyfin Apple TV Quick Connect, `eba7e9c3f`. Signed stock Jellyfin 10.11.8 and 12.4.0 verified one Back, stopped polling, one explicit fresh retry, one redemption and the intended ordinary viewer. Dedicated resources were retired.

- Jellyfin iPhone in-library Search, `a354435c8`. Signed stock library scope, later page, folded SortName, exact query on Back and nineteen hosted cases passed. Signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV current-channel Favorite, `4b3adfaeb`. Signed exact mutations, visible status, original tuner, Channels and Guide passed. Six signed TV and one signed iPhone cases passed. Dedicated resources were retired.

- Jellyfin Apple TV music cover art, `c81bea687`. Signed exact artwork, native AVKit elapsed time, same-session Pause and Play and one Stop on Back passed. Ordinary video passed. Dedicated resources were retired. System Control Center remains a physical check.

- Jellyfin iPhone folder browsing, `ea8b63e80`. Signed stock direct children, nested folder, media paging and parent search/sort passed. Twenty-two focused hosted checks and the signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV current-program Record, `47298650d`. Signed exact airing, safe initial Close, deliberate timer creation, readback and uninterrupted live tuner passed. Eight signed TV checks and the iPhone DVR regression passed. Dedicated resources were retired.

- Jellyfin iPhone Folder View preference, `28128842c`. Signed stock mixed, home-video and Movie defaults, independent persistence, direct or recursive requests, and child Search and Back passed. Three signed UI workflows, 26 hosted cases and signed Apple TV builds passed. Dedicated resources were retired.

- Jellyfin Apple TV Read availability, `0f2c972c4`. Signed CBZ Details verified the localized notice, one Back or OK returning focus, and zero document or progress work. Music passed. Dedicated resources were retired.

- Jellyfin Apple TV audiobook Details chapter focus, `d78fc82ba`. Signed playback opened the selected chapter at exactly 12 seconds, stopped once and returned focus to that chapter. Featured video passed. The separate in-player Chapters and Pause activation issue remains open.

- Jellyfin iPhone Clear Filters, `066e5af0a`. Signed stock reset restored results in the saved sort order and persisted the clear state. Library Search, 27 hosted cases and Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Playlist Details and Play All, `8267b084a`. Signed exact playlist navigation, first source, one Stop, restored Play All focus and Back to the exact row passed. Featured playback passed. Dedicated resources were retired.

- Jellyfin Apple TV multi-file audiobook continuation, `6fc285ddf`. Signed stock Jellyfin verified exact chapter start, later files in disc/track order, accepted Stop before each new file and no advance after refusal. Episode Next Up passed. Dedicated resources were retired.

- Jellyfin Apple TV playlist Shuffle, `17bbfe910`. Signed whole-queue membership, watched-prefix inclusion, exact Direct Play, accepted Stop, Shuffle focus and normal Play All passed. Dedicated resources were retired.

- Jellyfin iPhone Playlist Details removal, `a36f35037`. Signed stock exact-entry mutation and readback preserved other entries, playlists and original media. Repeated provider keys hid removal. Twenty-one hosted cases and signed Apple TV build passed. Dedicated resources were retired. Separate Edit Playlist ambiguity remains open.

- Jellyfin Apple TV playlist Queue access, `01089e234`. Eleven signed checks verified exact Queue, Back without Stop, and ordinary Timeline, captions, Speed, Play All and Shuffle. Dedicated resources were retired.

- Jellyfin Apple TV in-player audiobook Chapters, `7ffa901ea`. Signed Select, one Back returning focus, exact 26-second seek and one Stop passed, along with Music, video and stock automatic audiobook continuation. Dedicated resources were retired.

- Jellyfin iPhone personal Playlists navigation, `58badab10`. Signed stock exact Details, one Back, no premature mutation, existing removal and original library route passed. Twenty-one hosted checks and the Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV playlist Queue selection, `045d5c3f4`. Six signed tests verified wait for accepted Stop, refusal preserving the old source and read-only Queue inspection. Dedicated resources were retired.

- Jellyfin Apple TV music artist and album, `f9fcb73ba`. Signed stock test showed exact credits for two different tracks, with ordinary playback, artwork and automatic audiobook regressions. Six signed cases passed and dedicated resources were retired.

- Jellyfin iPhone Edit Playlist occurrence handling, `a3cf5e272`. Signed stock tests blocked duplicate or changed entry IDs, preserved cancellation, and verified one exact readback-confirmed DELETE. Twenty-one hosted checks and signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Cast and Crew, `cc5a6ee0e`. Signed access to the director beyond thirty actors, exact profile, Back, same-name Cast, Search Person and linked-title checks passed. Dedicated resources were retired.

- Jellyfin Apple TV Music Lyrics, `ab3a0fb73`. Signed stock exact track lookups, timed words, same-session progress, Back focus and Pause and Play passed. Six signed cases included ordinary artwork and audiobook Chapters. Dedicated resources were retired.

- Jellyfin iPhone Home Calendar See All, `0e3e01278`. Three signed UI tests verified Month and today, exact release, original Home on Back and preserved ordinary Countdown. Thirteen hosted checks and signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV inline audiobook steps, `ec6b8727b`. Signed stock Next and both Previous behaviors verified exact same-session ticks with the Chapters and natural continuation regressions. Six checks passed. Dedicated resources were retired.

- Jellyfin Apple TV focused episode Play, `5fb7dd29b`. Eight signed checks verified exact saved resume, focus back to the card, Select continuing to open Details, and existing Series, Episodes, Timeline and Next Up. Dedicated resources were retired.

- Jellyfin iPhone Calendar terminal card and visibility, `03ed2fb9c`. Signed split and merged placement, independent toggle, Month, empty shelf and Countdown passed along with seventeen hosted checks and a signed Apple TV build. Dedicated resources were retired.

- Jellyfin Apple TV Collection Details, `d0e8e218d`. Six signed tests verified stable exact collection navigation, selected member and both Back steps, along with Playlist and Series regression coverage. Dedicated resources were retired.

- Jellyfin Apple TV terminal audiobook Next, `e9437c4ae`. Ten signed tests verified held and refused Stop, exact selected successor, original player recovery, inline steps, automatic continuation and existing playlist handoff. Dedicated resources were retired.

- Jellyfin Apple TV Collection release order, `ba16cd459`. Seven signed checks verified all 67 authorized members across bounded pages, exact Classic chronology and both Back focus levels, plus normal Playlist playback. Dedicated resources were retired.

- Jellyfin iPhone Calendar library filtering, `1b4c417c5`. Three signed UI cases verified exact eligible viewer libraries, persistent scoped selection and reset across Calendar layouts. Eighteen hosted checks and signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV single-file audiobook ending, `918b7e113`. Signed stock exact duration, accepted Stop, Play Again and Back passed along with held and refused successor regressions. Six signed cases passed. Dedicated resources were retired.

- Jellyfin iPhone Discover See All availability, `3050f630f`. Signed exact page scope and availability filtering, progress past an empty filtered page, same shelf Back and profile-switch regressions passed. Twenty-six hosted checks and signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Box Set Play and Resume, `85c453fa1`. Fourteen signed checks verified exact start or Resume, authorized nested queue, action focus on Back, chronology, Playlist and combined audiobook behavior. Dedicated resources were retired.

- Jellyfin Apple TV chapterless Finish Audiobook, `8e029c262`. Nine signed cases verified exact 75-second finish, one Stop, Play Again and Back, ordinary music and accepted/refused successor regressions. Dedicated resources were retired.

- Jellyfin Apple TV Box Set Shuffle, `538873301`. Fifteen signed checks verified different pinned top-level and recursive memberships, actual first media, accepted Stop, restored focus and ordinary Play/Resume and Playlist Shuffle. Dedicated resources were retired.

- Jellyfin Apple TV chapterless Next File, `34843b4b9`. Nine signed stock checks verified pending lookup, exact authorized successor after accepted Stop, original file on refusal and preserved Finish, chaptered and regular Music routes. Dedicated resources were retired.

- Jellyfin iPhone owned Discover request cancellation, `f8f32c61e`. Signed exact owner/quality/seasons, stale approval, Keep, readback and Back passed. Four signed UI and nineteen hosted cases plus signed Apple TV compile passed. Dedicated resources were retired.

- Jellyfin Apple TV selected Collection member Play, `151d397d4`. Fourteen signed checks verified exact Movie and Video bookmarks, following Audio queue, Select and Back, plus Episode, Resume and Shuffle. Dedicated resources were retired.

- Jellyfin Apple TV one-step audiobook bookmark, `1da974edb`. Signed stock saved the exact source position and returned to the same session. Eight signed UI and fourteen hosted cases passed, including verified 2× and Music. Dedicated resources were retired.

- Jellyfin iPhone Requests captions, `3e552698a`. Signed standard and Accessibility Medium verified wrapping requester/date and exact Details and Back. Standard-size Pending, existing cancellation, eleven hosted cases and signed Apple TV build passed. Dedicated resources were retired. Combined localization and inventory verified at `ef4a19d4e`.

- Jellyfin Apple TV Box Set Video-to-Audio, `4f6a27bc8`. Eight signed checks verified exact Stop order, refusal, authorized AAC, Queue access and Back. Dedicated resources were retired.

- Jellyfin Apple TV End of Chapter state, `3953ccd93`. Six signed stock checks verified the exact 40-second pause, Play after Done, no successor, one separate Back and the existing Chapters and 2× routes. Dedicated resources were retired.

- Jellyfin iPhone owned Issue Resolve and Reopen, `bd47e3edd`. Four signed UI and eleven hosted checks verified exact owned mutation, in-place stale-state reconciliation, filter and Back. Signed Apple TV build passed. Dedicated resources were retired.

- Jellyfin Apple TV Box Set Audio-to-Video, `3c4f8269a`. Ten signed cases verified exact held/refused Stop, same-source recovery, both mixed directions, Music and Playlist. Dedicated resources were retired.

- Jellyfin Apple TV direct Add Note, `7adcd887a`. Signed stock verified typed cancel and playback restore, explicit save while paused, exact source position, fresh-process viewer/book isolation and existing Bookmark. Dedicated resources were retired.

- Jellyfin iPhone offline embedded text repair, `e236dc82e`. Signed stock selected Mobile alternate, playable recovered cue, retained external sidecar, reopen retry, Original alternate and thirteen hosted checks passed. Apple TV signed build passed. Dedicated resources were retired.

- Jellyfin Apple TV natural Box Set continuation, `e2c297edf`. Twelve signed checks verified held and refused terminal Audio Stop, exact following Video, Back, and manual Box Set, Playlist, Episode and audiobook regressions. Dedicated resources were retired.

- Jellyfin Apple TV chapterless Pause while loading siblings, `10a7ccfc9`. Eight patched signed and four baseline checks verified same-session Pause, Play, exact source bookmark and Finish. Focus stayed on Pause when Next File appeared. Dedicated resources were retired.

- Jellyfin iPhone recovered Original notice, `853e04055`. Signed stock exact bytes, held authorization, viewer isolation, one durable delivery and no duplicate passed with Notification Center, offline playback and twenty-one hosted cases. These checks exercised the background URLSession callback in the foreground. Dedicated resources were retired.

- Jellyfin Apple TV saved Collection order, `c9c181a1e`. The actual pinned Moonbase API proved ordinary-viewer isolation on stock Jellyfin, and fourteen signed UI/hosted cases verified authorized saved-prefix ordering, absent/empty/denied fallback, Back, Resume and Shuffle. Dedicated resources were retired.

- Jellyfin Apple TV saved-note position, `8b65bfffb`. Five signed stock checks verified captured 12-second position, same-session Cancel and Save, persisted identity and ordinary Add Note. Dedicated resources were retired.

- Jellyfin iPhone Saved Shows, `13ddc74be`. Signed stock verified exact Original downloads, Specials and numbered seasons, ordinary viewer isolation, 24-second offline Resume and same-season Close. Four signed Downloads regressions and 33 hosted checks passed. Dedicated resources were retired.

- Jellyfin Apple TV Collection Playlist Order, `2f244a33f`. Seventeen signed checks verified all four local choices, the complete authorized index, Back and exact ordered Play, with saved order and ordinary playback intact. Dedicated resources were retired.

- Jellyfin Apple TV alphabet Back, `5edfc26be`. Signed stock Year-filtered Z beyond two pages verified exact title focus and one Back to Jump to Letter before returning to Libraries. The First Title regression passed. Dedicated resources were retired.

- Jellyfin Apple TV Clear Filters, `a51315d91`. Signed stock one exact reset, persisted cleared state, retained Title and alphabet and the two Back levels passed. Dedicated resources were retired.

- Jellyfin iPhone offline episode Details, `a50ba989e`. Signed stock local synopsis and preview, Back to Season 2, exact Resume with no media/metadata/artwork request, season regression and 34 hosted cases passed. Dedicated resources were retired.

- Jellyfin Apple TV sorted Collection row Play, `cdd442c56`. Twenty-two signed checks verified exact row start, authorized queue order, Back, withdrawn membership refusal, preroll, normal Play and Resume. Dedicated resources were retired.

- Jellyfin Apple TV in-library Search, `4d5e5bfd0`. Signed stock keyboard, selected-scope later alias, exact Back/focus/query, and Clear with no further pages passed along with previous alphabet and reset paths. Dedicated resources were retired.

- Jellyfin iPhone Delete Season, `99f03d147`. Signed stock verified byte-for-byte cancellation and exact owned selected-season removal with zero server DELETE, plus offline resume of a retained season. Signed Details and whole-show deletion and 36 hosted checks passed. Dedicated resources were retired.

- Jellyfin Apple TV plain-folder browsing, `5da8483bf`. Eight signed stock cases verified exact directory-first and nested browse, later direct page and preserved parent query/Back. Dedicated resources were retired.

- Jellyfin Apple TV Version chooser, `cb51df1c9`. Six signed cases verified named edition technical details, exact cancel/focus, source-specific 9-second EDL, unpinned Automatic at 6 seconds and existing Timeline. Dedicated resources were retired.

## Jellyfin iPhone and shared implementation

### 1. Playback, downloads and DVR

**Weeks 1–3.** Start Jellyfin playback and recording work on iPhone. Open the Jellyfin Apple TV playback lane as soon as its shared contracts are stable.

- [ ] Verify indexed Live TV audio on tuner routes that expose stable audio tracks. In the stock Jellyfin 12.4.0 M3U test, both playback plans advertised a single unindexed AAC track and decoded the default audio even when the client requested the verified second track. Tuner sharing and exact cleanup passed. That route remains unchanged.
- [ ] Finish the DVR Details experience. Own artwork and profile-specific interactions come first. Audit remaining Flutter record actions, source options, and status handling against confirmed DVR contracts. Cover completed and in-progress recording playback, tuner buffering and time shifting, stream recovery, and advanced one-time, series and tuner settings. Verify guide preview and recording playback on device where available.
- [ ] Complete eligible Jellyfin pre-play choices, embedded and external captions, and audio and primary subtitle carry across episode picks and menu paths. Include accepted Stop, one logical clock, original-file identity, explicit Off, forced and ambiguous tracks, and a fresh reopen. Add picture subtitle downloads and the remaining supported subtitle appearance and timing controls.
- [ ] Finish shared queue and timeline paths. Cover the remaining eligible Jellyfin Next Up preview timing, supported Video Timeline player paths, native menu parity, Still Watching and reminder behavior. Check the progress clock through edits and quality changes, physical VoiceOver use of iPhone Controls Lock, and system Picture in Picture, Live TV preview and casting continuity on applicable Apple platforms. The Flutter in-app minimized video bar belongs to desktop layout. Audit native playback entry from search and text input. The Flutter takeover tests cover image-cache and keyboard handoff on startup. Match the provider’s playback diagnostics where the information is exposed. Add direct TMDB or other automation transports where Flutter has a verified integration, and cover supported automation sync and hardware delivery.
- [ ] Existing signed iPhone alternate Movie Timeline coverage verifies exact source art and original EDL Jump. A follow-up verification was interrupted before an accepted UI result. No candidate code landed, and dedicated resources were retired.
- [ ] Expand Jellyfin playback transport and device routes. Check protected, encrypted and low-latency HLS against actual sources, client certificate compatibility, Aether codec and HDR support, external players, supported casting, and on-device AirPlay, Picture in Picture and rotation. Keep HEVC and audio stream-copy, Playback Info classification and EDL source-time assertions in stock Jellyfin regression.
- [ ] Close Jellyfin offline gaps. The signed iPhone renders the exact stock external PGS sidecar for a downloaded MP4 Original and preserves existing text. Signed tests cover 4K bitmap responsiveness and stale-frame rejection. Stock extracts embedded PGS from the tested MKV and M2TS Originals. AVKit rejects those local containers. Signed stock verified offline Matroska and M2TS video, Resume, seek and stock-extracted embedded bitmap tracks in the optional Aether build. Continue checking remaining supported Original routes. The signed simulator recovered a durably identified Jellyfin Automatic Original batch, with exact local playback and notice deduplication. Also cover preference synchronization and real iOS background fetch, suspension, notification display, cellular changes and low storage.

The pinned Home Episode Play action opens Episode Details with autoplay. Its Back path returns to ordinary Details, and SwiftUI applies the verified series caption preference through that shared flow.

Exit when the top playback routes pass signed iPhone tests and the stock media contracts distinguish direct, remux and encoded output. Record separate hardware and entitlement-dependent results.

### 2. Home, catalog, discover and sharing

**Weeks 2–5.** Start Jellyfin everyday flows after the first playback and DVR handoffs. Use verified profile and catalog models for the Apple TV work, then iPad.

- [ ] Finish Home composition and sync. Cover complete mixed Moonbase row layouts, ownership, local-only rows, merged activity pairs, missing companion entries and concurrent updates. Expand Jellyfin activity paging, immediate-play actions, recommendation sources and managed shelves. The native Show in Navigation preference already updates Jellyfin. Finish applying it to Rewatch, recommendation seeds, and Moonfin-ranked candidates. Verify the separately sourced Jellyfin Similar results against Flutter. Signed stock checks cover the viewer's server permissions.
- [ ] Close catalog and detail differences. Audit Jellyfin sorting and filters, ordinary library and playlist actions, review integrations, additional title and People actions, and physical Voice Search. Preserve stable pagination and exact title, source and account identity.
- [ ] Broaden Discover, Requests and Calendar. Verify remaining server slider types, advanced Calendar options, Seerr administration, issue notifications and terminated-app notification actions. Cover physical notification delivery and exact deep links.
- [ ] Finish multi-device viewing and remote control. Reproduce any Jellyfin SyncPlay reconnect failure, verify Jellyfin in-player controls and companions on separate devices, and expand authorized remote navigation. Include drift, interrupted playback, late join and authority changes.

- [ ] Extend verified Jellyfin Series Add to Playlist to remaining eligible native catalog menus. Signed iPhone and Apple TV Library verify ordered expansion, duplicates and read-only recovery. Keep exact owner authorization and complete episode membership on each added route.

Exit with signed navigation and accessibility proof across provider/account transitions, stock sessions for provider-dependent changes, and matched fixture or device proof for external integrations.

### 3. Jellyfin personal features and accessibility

**Weeks 4–7.** Finish regular user workflows alongside the Apple TV lane.
- [ ] Cover reader and audiobook provider/format gaps, chapter and accessibility behavior on hardware, public catalog interoperability and resumable sync.
- [ ] Finish supported games, controller configuration, archive/core coverage and divergent save resolution. Audit After Hours launch, scores, controls and privacy, along with remaining achievements and Friends privacy actions.
- [ ] Verify theme and subtitle appearance details, Kids Mode controls and screensaver edge states. Exercise seasonal effects, controller diagnostics, dynamic and plural translations, right-to-left layout, larger Dynamic Type, Reduce Motion, VoiceOver and keyboard access across setup, Home, library, Details, player and Settings.

Exit with feature-specific acceptance records, existing data migration checks and an iPhone physical smoke test that covers the major paths.

## tvOS

### 4. Living-room navigation and playback

**Weeks 2–7.** Schedule Jellyfin Siri Remote navigation and playback ahead of dedicated iPad work. Begin signed tvOS focus tests in parallel with the Jellyfin iPhone work when the shared playback path is ready.

- [ ] Complete Siri Remote focus and Back on Home styles, Media Bar, Search and keyboard suggestions, collections, title details, guide, recordings, queue and Settings. Cover long lists, repeated navigation, initial and restored focus, directional remote input and release, selection while scrolling and interrupted playback. Exercise remembered-user and recent-server suggestions, locale keyboard input, caret movement, paste and one-level Back.
- [x] Verify native focus when a pending Favorite removal empties a grouped Movie rail. The signed stock scenarios cover independent focus, the adjacent title, and View Options when the last rail closes.
- [ ] Restore native Play/Pause after Timeline Back. Signed stock reproduces the ignored first command from paused and moving video. The native External Subtitles tab fixed its own first press. An earlier in-player Timeline experiment fixed the transport but failed Full Screen on the third reopen. A newer native AVKit tab handled all three exact previews and automatic chapter Jump on one source. On stock video with both tabs available, committing Full Screen Jump either opened External Subtitles or left the native controls and both tabs unavailable. Both candidates were retired. Keep the exact-source previews, same player clock, automatic Jump dismissal and working native controls in the acceptance gate.
- [ ] Recheck a native Timeline presentation only if public focus ownership is available. The signed inline public-control-flag trial left native Playback Options focused four seconds after the Timeline opened. The candidate was removed before altering any shipped Timeline behavior. Full Screen and first Play/Pause remain open. Dedicated resources were retired. The public UIKit modal presented by AVKit passed all three exact Full Screen previews and exact Jump with the original paused item. The first bare Siri Play/Pause did not resume within 16 seconds. The trial was removed, and its exact simulator and fixtures were retired.
- [ ] Extend chapter artwork beyond the verified canonical Jellyfin HLS and Direct Play editions when the server exposes an exact authorized tagged image. The native tab covers readable artwork, exact Jump and first bare Play/Pause on both signed transports.
- [ ] Restore first bare Play/Pause after backing out of the existing Apple TV Quality sheet. The signed stock diagnostic reproduced a missed first press after both media transfers passed. A native menu trial optimistically marked a rejected cap as selected and was retired. Preserve confirmed checkmarks and exact server handoff when revisiting this path.
- [ ] Verify first bare Play/Pause for Playback Info fallback presentations outside the supported Jellyfin on-demand native tab. The signed Direct Play and HLS cases inside the native tab resume on the first press and preserve original playback and the saved Info setting. The Live TV and other provider presentations keep their existing routes.
- [ ] Restore immediate Play/Pause after the refused Playlist Previous alert. Signed stock reproduced an ignored first press after OK with the exact original still paused. Two direct AVKit alert trials failed to show the warning, so the shipped warning and existing safe refusal remain. Moving focus back to native transport permits one Play/Pause on the same session. The diagnostic resources were retired.
- [ ] Verify native remote player controls, directional access to the SwiftUI Timeline from AVKit, channel preview and DVR navigation, direct live channel Favorites, Next Up, Still Watching and marker priority, queues, secondary subtitle choices and spacing, speed, EDL, resume and system overlays on the supported receiver paths. Verify on physical Apple TV where required, including HDMI surround formats, HDR and frame cadence.
- [ ] Finish Top Shelf on physical Apple TV after App Group provisioning. The signed simulator verified the extension, viewer-scoped Latest Media publisher and exact cold and warm title links. Verify physical tile invalidation after a viewer change, App Banner and the signed-simulator Play and More Info actions. Verify system Now Playing and commands from an external remote or receiver on physical Apple TV. The signed Chapters list and inline chapter steps seek on the same audiobook session. Terminal manual continuation with an exact successor waits for accepted Stop. Final Next finishes a chaptered book with no authorized successor, and Finish Audiobook handles the equivalent chapterless case. Signed chapterless Next File waits for authorized membership and accepted Stop. Inline Pause remains focused while membership is loading. The simulator verified the title and elapsed time in AVKit, plus foreground Siri Remote playback commands.
- [ ] Cover profile setup, device links and phone-to-TV certificate import scoped to the exact HTTPS origin. The pinned implementation transfers the identity and password over plain LAN HTTP. The native app currently lacks an authenticated pairing transport compatible with its separate bundle identifiers. A secure migration and supported hardware verification remain open. Cover parties, remote messaging and games/controller interaction. Page controls and progress remain in scope on supported reader platforms. The Apple TV Read and Resume Reading availability notice and exact Back are signed on stock Jellyfin. Ordinary offline downloads are outside the pinned tvOS behavior.
- [ ] Verify Aerial handoff, sleep, wake, paused playback, resume and Siri Remote/controller input on actual hardware. Retain signed tvOS guide navigation and playback regressions alongside the hardware evidence.

Exit with a signed remote regression across the primary navigation paths plus a hardware smoke test or documented dependency for each system-only workflow.

## iPadOS

### 5. Tablet layout and interaction

**Weeks 7–9.** Run targeted compatibility checks while shared iPhone and Apple TV features land. Begin dedicated tablet work after the Jellyfin Apple TV user-facing gate.

- [ ] Exercise compact iPad mini and regular-width iPad Pro layouts in portrait, landscape and supported multitasking sizes. Cover top tabs, sidebar, focus restoration and Back, Quick Look and Details, collection layouts, Search, Downloads, Calendar, administration forms and DVR. Port the wide Calendar agenda with persistent selection and inspector, and the wide Settings list with a live preview. Choose these layouts from the current window size so split windows can return to the compact navigation.
- [ ] Verify keyboard navigation, app-wide keyboard shortcuts, VoiceOver, large text, touch target geometry, trackpad/controller behavior and popover/sheet dismissal. Cover native controls at each size, not just compilation of a shared view.
- [ ] Verify playback timeline rotation, same-title close, Picture in Picture, AirPlay, protected transport, offline transfers, guide preview and exact receiver behavior where supported. Record the observed interval between AVKit and Moonfin hiding and verify both layers return after one picture tap from fully hidden.
- [ ] Run targeted signing and tablet runtime checks for new iPhone features plus an integrated broad iPad suite. Record physical iPad checks separately from signed simulator checks.

Exit with two signed size classes and physical smoke evidence for system interactions when hardware is available.

## Later provider expansion and administration

### 6. Plex, Emby and Silo user-facing coverage

**Weeks 8–11, after the Jellyfin user-facing gate.** Reuse proven shared changes and retain independent provider acceptance.

- [ ] Complete Plex multipart caption and audio carryover, pre-play selection, mixed and split Next Up and exact file, encoder, and Stop behavior. Expand supported offline formats and provider download paths. Pinned Flutter downloads only the first part of a split Plex item. A complete multipart offline workflow belongs to a later product extension unless the pinned reference adds it.
- [ ] Complete Emby and Silo playback, chapters, quality replans, native actions, pre-play tracks, cast and edited-clock behavior where supported. Broaden Emby DVR provider coverage and stock Silo two-device Watch Together, Requests and remote actions.
- [ ] Expand fresh authentication, cloud linking, discovery, Home paging and recommendations, catalog sorting, filters, Discover and Calendar, reviews and person actions per supported provider. Verify Emby and Plex generic messages separately from Seerr relays. Confirm authorized notification, offline, reader and game behavior on the supported routes.

### 7. Administration and final verification

**Weeks 10–12 or after the earlier user-facing gates.** Prefer Jellyfin for a new shared settings surface, then verify provider-specific variants.

- [ ] Audit remaining library, server and tuner settings, plugin forms, analytics and bulk edits. Use authorized disposable records, confirm exact write scope and read back the result. Keep feature-enabling prerequisites visible when they are needed earlier for playback or DVR.
- [ ] Audit every pinned Flutter user-facing capability against the inventory and release matrix. Run integrated signed platform and stock provider checks, and report physical hardware, account and service dependencies separately.

## Integration and schedule

| Window from plan start | Release gate |
| --- | --- |
| Current handoff | Land completed signed work, finish verification and cleanup already in progress, and start Jellyfin playback and everyday UI. |
| Weeks 1–3 | Jellyfin iPhone playback, EDL, DVR and daily-use fixes. Start Jellyfin Apple TV playback and Siri Remote focus when the shared behavior is ready. |
| Weeks 2–7 | Jellyfin Home, catalog, Search and sharing in parallel with the dedicated Apple TV navigation, Top Shelf and playback work. |
| Weeks 7–9 | Dedicated iPad Jellyfin layouts and input coverage after the Apple TV gate. Maintain focused shared-route coverage as changes land. |
| Weeks 8–11 | Plex, Emby and Silo user-facing expansion after the Jellyfin user-facing gate. |
| Weeks 10–12 | Remaining administration, release hardening and the final cross-platform verification matrix. |

These are planning ranges for three parallel workstreams with access to the required stock fixtures and hardware. Provider credentials, receiver hardware, a licensed Emby DVR or real background delivery can extend their own verification dates. Keep those checks visible separately so independent implementation can continue. Re-estimate from signed acceptance results at the end of each milestone.

Every feature handoff includes a source reference, tests before production changes, a signed relevant device run, integration or build coverage for affected platforms, exact cleanup, and the pushed commit. The final signoff should tie each outstanding inventory row to completed evidence or a documented source/platform restriction.
