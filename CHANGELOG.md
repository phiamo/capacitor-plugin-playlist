# Changelog

## [9.0.1] - 2026-12-24

### Changed
- **BREAKING (DRM hosts):** `AudioDrmSession` has a new required method `setPlaying`. The plugin reports play and pause to it, also from the lock screen, notification and audio focus. Forward it to drm-kit 0.5.0 `setPlaying`; sessions without renewals can ignore it. Apps without DRM need no change.

### Fixed
- **iOS:** a track with a start position could begin at 0:00. The item's `duration` and `status` events shared one debounce, so `readyToPlay` was dropped when it followed the duration within 0.5 s, and the deferred seek with it. A dropped `failed` also hid the error from JS.

## [9.0.0] - 2026-12-19

### Changed
- Capacitor 9: peer `@capacitor/core` `>=9.0.0`, iOS 16, minSdk 26, AGP 9. Requires Node 24+.

## [8.4.13] - 2026-12-13

### Fixed
- **Android tests:** `CapacitorPublicAssetTest` runs on Robolectric SDK 34 like the other tests; CI only vendors that jar.

## [8.4.12] - 2026-12-13

### Fixed
- **Android:** `replaceItem` of the current track keeps `playWhenReady`. ExoPlayer `isPlaying` is still false while BUFFERING after `playTrackById`, so swapping in the DRM URL used to finish paused and needed a second play tap.

## [8.4.11] - 2026-12-01

### Fixed
- **Android / iOS:** relative `assetUrl` / `albumArt` paths (`assets/...`) play from Capacitor `public/` instead of being opened as a host filesystem path (`No such file or directory` on Android, issue #149).
- **Android:** drop the `kotlin-stdlib` dependency that referenced unset `rootProject.ext.kotlin_version` on Capacitor 6+ apps.

## [8.4.10] - 2026-11-26

### Changed
- **npm metadata:** clearer package description, more search keywords (`capacitor-plugin`, DRM, media terms) and the homepage now points to this repository's README. No code changes.

## [8.4.9] - 2026-11-26

### Fixed
- **iOS:** deferred FairPlay seek on `readyToPlay` now emits `RMXSTATUS_SEEK` (`isCommand: true`) so JS keeps scrub/resume position aligned with the native head.

## [8.4.8] - 2026-11-25

### Fixed
- **iOS:** FairPlay `session.start()` runs only when a track becomes current (`startDrmSessionIfNeeded`), so parked queue rows no longer mint licenses before JS can remint `/playback`.

## [8.4.7] - 2026-11-24

### Fixed
- **iOS:** `setTracks` skips `setCurrentIndex` and seek when `replaceAllItems` fails (e.g. after `release` + paused `setPlaylistItems` on mini exit).

## [8.4.6] - 2026-11-24

### Fixed
- **iOS:** `replaceItem` / queue rebuilds no longer call `replaceAllItems` plus `setCurrentIndex` (double `AVQueuePlayer` teardown). Current-item swaps at index > 0 use a single `rebuildLiveQueue` pass; failures surface as Swift errors instead of `SIGABRT` from uncaught AVFoundation exceptions (`QueueExceptionGuard`).

## [8.4.5] - 2026-11-24

### Fixed
- **iOS:** `replaceItem` no longer rebuilds the whole `AVQueuePlayer` when swapping DRM placeholders or updating a non-current track, so skip/next and JS `TRACK_CHANGED` handling no longer flip titles across queued items. Queued placeholders (`https://localhost/queued`) are not inserted into the live queue; `setCurrentIndex` advances over placeholders with `advanceOnce` instead of `removeAllItems`.

## [8.4.4] - 2026-11-15

### Fixed
- **Android:** `release()` clears a stuck video-handoff retain before it ends the foreground service, so closing the player stops the session and removes the notification.
- **Android:** a preparing player that is already audible is reported as `playing` instead of `loading`.

## [8.4.3] - 2026-10-28

### Fixed
- **Android:** reset `OfflineStorage` singletons before the no-backup dir test so CI does not fail on a leftover Robolectric application.
- **Android:** boxed-type and deprecation warnings in playlist unit tests.

### Changed
- First publish of `@dwbn/capacitor-plugin-playlist` to the `@dwbn` npm organization.

## [8.4.2] - 2026-10-26

### Added
- **Android / iOS:** unpackaged (clear) HLS can use `startDownload` without `drm`. The plugin skips licence acquire, stores a non-expiring package, and plays `downloadId` without Widevine/FairPlay.

### Fixed
- **Android:** video overlay prewarm retains the media-service foreground state without preparing the queued placeholder URL, so leftover audio DRM sessions are not opened while video decrypts.

## [8.4.1] - 2026-10-17

### Fixed
- **CI:** the iOS job now builds the scheme (`generic/platform=iOS`) instead of `xcodebuild test`, which the scheme does not define. That unblocks the npm publish workflow for `@dwbn/capacitor-plugin-playlist`.

## [8.4.0] - 2026-10-16

**Renamed to `@dwbn/capacitor-plugin-playlist`.** The package now lives in the `@dwbn` npm organization. The unscoped `capacitor-plugin-playlist` is deprecated and receives no further releases. To switch, replace the dependency, change imports from `'capacitor-plugin-playlist'` to `'@dwbn/capacitor-plugin-playlist'`, and run `npx cap sync`. The native plugin name (`Playlist`) and the Android package are unchanged. **iOS:** the pod and the Swift Package product are renamed `CapacitorPluginPlaylist` → `DwbnCapacitorPluginPlaylist`, because Capacitor derives the Swift package name from the npm name.

### Added
- **iOS:** protected audio playback via a host-registered FairPlay `AudioDrmProvider`/`AudioDrmSession` (`AudioDrm.swift`), mirroring the existing Android `AudioDrm` hook and `@dwbn/capacitor-video-player`'s own `VideoDrm.swift`, its sibling plugin. `setPlaylistItems`/`addItem`/`addAllItems`/`replaceItem` now reject `{code: "noProvider"}` for `drm` items when no provider is registered, replacing the `notSupported` placeholder. DRM session errors surface on the existing `status` channel's `value.error`.
- **Android:** offline downloads of protected HLS audio. New `startDownload`, `cancelDownload`, `deleteDownload`, `renewDownload`, `listDownloads` and a `download` listener (`queued | downloading | completed | failed | expired`), backed by a Media3 `DownloadManager` / `DownloadService` (`dataSync` foreground service). Licences and renewal are delegated to a host-registered `AudioOfflineProvider` (`AudioOffline.setProvider`); the licence is acquired before any segment is fetched. Playlist items with `downloadId` play from the download cache without network; an `expired` provider state refuses playback with the existing `expired` error. Cache, index and metadata live under `noBackupFilesDir`; the cache key ignores the URL query so a re-signed URL reuses cached segments. New error discriminator `offlineDeviceLimit`. Web rejects `notSupported`. See [docs/drm.md](./docs/drm.md#offline-downloads-android-and-ios).
- **iOS:** offline downloads of protected HLS audio. `startDownload` / `cancelDownload` / `deleteDownload` / `renewDownload` / `listDownloads` and the `download` listener now run on iOS via `AVAssetDownloadURLSession`. Licences and renewal stay on a host-registered `AudioOfflineProvider` (`AudioOffline.setProvider`); the FairPlay `skd://` identifier is read and the licence acquired before any media is fetched. Playlist items with `downloadId` play the local asset (empty `assetUrl` is ok); an `expired` provider state refuses playback with the existing `expired` error. Media, index and metadata live under Application Support with `isExcludedFromBackup`. A failed download retried with a fresh URL starts a new task and discards partial media. Web still rejects `notSupported`. See [docs/drm.md](./docs/drm.md#offline-downloads-android-and-ios).

### Changed
- **iOS:** the minimum is iOS 15 again (was iOS 18 since 0.9.4). Nothing in the plugin needs more, and iOS 15–17 devices can install apps that use it.

### Fixed
- **iOS:** catalog listen uses `AVAudioSessionCategoryPlayback` (speaker, ignores the Ring/Silent switch) instead of `.playAndRecord`, which routed to the earpiece or went silent after FairPlay video.
- **Android / iOS:** `addItem` / `addAllItems` are now idempotent by `trackId`. A second add of a queued track is a no-op and does not emit `ITEM_ADDED`, so JS retries cannot duplicate the native queue.
- **Android:** `playTrackById` now switches even while another item is playing. It only skips `beginPlayback` when the requested id is already the current playing track.
- **Android:** no more crash (`ForegroundServiceStartNotAllowedException`) when Android restarts `MediaService` in the background, e.g. after the app process died during playback. Android 12+ refuses `startForeground` there; the service now keeps running without the foreground notification instead of taking the app down.
- **Android:** replacing a DRM item (`replaceItem`, e.g. restoring the protected track after a video handoff) could leave the player on the released DRM session. Media3 updated the equivalent media source in place and kept the old session's `DrmSessionManager`, so the next license request failed with `unknown`. DRM replacements now always build a new media source.

### Documentation
- README shortened to an overview. Guides moved to `docs/`: installation, usage, events, DRM, upgrading, legacy versions, history & credits. The generated API reference now lives in `docs/API.md`.
- New end-to-end [audio ↔ video handoff guide](./docs/video-handoff.md) together with `@dwbn/capacitor-video-player`, including protected (Widevine) playback with drm-kit.
- Added `LICENSE` (MIT, crediting the original cordova-plugin-playlist by Rolamix).

## 8.0.0

**The version scheme changed: the major now tracks the Capacitor major.** This package has required `@capacitor/core >= 8.0.0` since 0.12.0 while still calling itself `0.x`, which made the supported Capacitor version impossible to read off the version number. From here the major matches Capacitor's, as it already does for `capacitor-video-player`. There is no 1.x–7.x and there never will be; 8.0.0 follows 0.15.0 directly.

This entry consolidates everything since **0.14.4**, the last version most consumers will be on. 0.14.5 and 0.15.0 were published to npm in error during this release (a stray tag push triggered the publish workflow twice) and are deprecated — 0.14.5 briefly held the `latest` tag despite not containing the #144 fix. Do not use either; go straight from 0.14.x to 8.0.0.

### Breaking — action required

Three changes need a look at consuming code. All are in service of #143/#144 and none of them change the TypeScript API, which is purely additive since 0.14.4: `isStream` is still declared, still optional, and still drives pause/resume live-edge behavior on Android and iOS.

1. **Extensionless HLS now needs `mimeType`.** If you relied on `isStream: true` to make an HLS playlist behind an extensionless URL work on Android, that no longer happens and the source will fail to play. Set `mimeType: 'application/x-mpegURL'` on the track. Details below.
2. **iOS error codes were remapped.** Every `AVPlayerItem` failure previously reported `RMXERR_DECODE` (3). It now reports `RMXERR_NETWORK` (2), `RMXERR_DECODE` (3) or `RMXERR_NONE_SUPPORTED` (4) by class, so `if (code === RMXERR_DECODE)` — which used to catch every playback failure on iOS — will now catch almost none. Android moves network failures from `4` to `2` for the same reason. This is the point of #143, but it is a semantic break in error-handling code.
3. **iOS emits `status: "stalled"` and stops position events while stalled.** `RMXSTATUS_PLAYBACK_POSITION` is suppressed during a genuine stall rather than repeating a frozen position, so a progress bar driven off those events sees the stream stop. A consumer switching on `status` now sees a value it has never seen before — treat it as "still trying", not as an error.

Minor, and not reachable from JS: on the Android artifact, `AudioMediaItemFactory.shouldUseHlsMimeType(String, boolean)` was removed, `AudioMediaItemFactory.fromUrl(String, boolean)` became `fromUrl(String, String)`, and `PlaylistPlaybackPolicy.hasStalled` lost its single-argument JVM overload. All were internal by intent, with no callers outside the factory and its own tests; this only matters if you reached into the plugin's Java/Kotlin directly.

### Breaking (Android) — #144 in detail

- **`isStream: true` no longer implies HLS.** Since 0.12.0, `AudioMediaItemFactory` set `MimeTypes.APPLICATION_M3U8` on any `isStream` track whose URL had no recognised media extension, which removed ExoPlayer's content sniffing. A progressive stream behind an extensionless URL (Audius, Icecast, signed CDN links) was therefore parsed as an HLS playlist and failed with `ParserException: Input does not start with the #EXTM3U header` roughly 2s after LOADING, and `skipFailedItem` walked the queue ([#144](https://github.com/phiamo/capacitor-plugin-playlist/issues/144)). Thanks to @jeremystewart-jpg for the report, which pinned the cause exactly.

  HLS is now selected by the URL's **path** ending in `.m3u8`, or by the new explicit `mimeType` — never by `isStream`, which is documented as being about pause/resume buffering and is used for exactly that elsewhere. Everything else is sniffed again, as it was on 0.11.4.

  The 0.12.0 entry's "Capacitor JS API unchanged" was inaccurate for this shape; that behavior change arrived silently with the Media3 rewrite and is corrected here. If you were relying on it for an extensionless HLS source, set `mimeType: 'application/x-mpegURL'` on the track.

- Fix (Android): the extension checks were a `String.contains` over the whole URL, so an extension appearing only in a query string or fragment decided how the source was parsed — `…/stream?p=.m3u8` forced HLS, `…/x?file=a.mp3` counted as "has a known extension". The check now looks at the path alone, so `…/audio.m3u8?token=abc` still resolves to HLS while `…/stream?p=.m3u8` does not.

### Release process

- The npm publish workflow now verifies that a `v*` tag's commit is an ancestor of `main` before publishing. This release was itself the cautionary tale: a `git push --follow-tags` carried a long-stale local `v0.14.5` tag along with `v0.15.0`, and the workflow published both — 0.14.5 landing second and taking the `latest` tag. Push release tags explicitly (`git push origin vX.Y.Z`), never with `--follow-tags`.

### Tests

- Test (Android): `ExtensionlessStreamPlaybackTest` — instrumented tests that prepare a real `ExoPlayer` against fixtures served from an in-process HTTP server, so the #144 behavior is asserted through the actual Media3 pipeline rather than only at the MIME-resolution level. Covers an extensionless progressive MP3 reaching `STATE_READY`, the same URL declared as HLS failing with `ERROR_CODE_PARSING_MANIFEST_MALFORMED` (the reporter's error, now opt-in only), and real HLS still playing from an `.m3u8` path with and without a query string. Verified that restoring the 0.14.x heuristic makes the first two fail.
- Test (Android): `ExampleInstrumentedTest` — a leftover from the Capacitor plugin template, asserting the template's own package name, so it had never passed in this repo. Fixed to assert the library module's actual target context.

### Added

- Feat: `AudioTrack.mimeType` — an optional container hint for sources whose URL carries no usable extension, e.g. `'application/x-mpegURL'` for an HLS playlist served from an extensionless URL. Honoured on Android (passed to `MediaItem.setMimeType`) and on web (routes the source through hls.js). A no-op on iOS, where AVFoundation determines the type itself.

### Stall detection (originally tagged 0.14.5)

- Feat (Android): `AudioPlayerOptions.stallTimeoutMs` makes the issue #143 position-freeze stall detector's threshold configurable (default unchanged at 10000ms). Requested by a reporter on #143 whose own app-level watchdog used 6s.
- Feat (Web, iOS): parity position-freeze backstop for `RMXSTATUS_STALLED`, using the same `stallTimeoutMs`. Both platforms' primary stall signal (the browser's `waiting`/`stalled` events; `AVPlayerItemPlaybackStalledNotification`) is native and normally reliable, but shares the same class of gap the Android fix closed — it can fail to fire while playback is genuinely frozen. Web polls `currentTime` every second while playing; iOS folds the same check into its existing 1s periodic time observer. Both guard against double-firing when the native signal already reported the stall, and both fix a pre-existing gap where iOS's `itemStalledPlaying` reported `status: "playing"` instead of `"stalled"` in its own event payload.

### Fixed — error classification ([#143](https://github.com/phiamo/capacitor-plugin-playlist/issues/143) follow-up)

`RMXSTATUS_ERROR` never carried `RMXERR_NETWORK` on any platform, so a consumer could not tell a dropped connection (worth retrying) from an unusable source (skip). Reported on #143 after the 0.14.4 retest, where a mid-track network loss surfaced as `RMXERR_NONE_SUPPORTED` — the same code as an unparseable source.

- Fix (Android): `RmxPlaybackErrorMapper` mapped only the three decoder codes and sent everything else, including every IO code, to `RMXERR_NONE_SUPPORTED`. Network codes (`ERROR_CODE_IO_NETWORK_CONNECTION_FAILED` / `_TIMEOUT`, `ERROR_CODE_IO_BAD_HTTP_STATUS`, `ERROR_CODE_IO_UNSPECIFIED`) now map to `RMXERR_NETWORK`; a missing file, a bad content type and the container/manifest parsing failures stay `RMXERR_NONE_SUPPORTED`.
- Fix (iOS): every `AVPlayerItem` failure was reported as `rmxerr_DECODE`. Now classified from the `NSError` — `NSURLErrorDomain` / `NSPOSIXErrorDomain` (including a wrapped underlying error) → `rmxerr_NETWORK`, `AVFoundationErrorDomain` decode/parse codes → `rmxerr_DECODE`, otherwise `rmxerr_NONE_SUPPORTED`.
- Fix (Web): `RMXSTATUS_ERROR` carried no error code at all — it emitted a track status object, not the `{ code, message }` shape `OnStatusErrorCallbackData` declares. It now maps `HTMLMediaElement.error.code` onto the shared `RmxAudioErrorType` values and emits a superset of the old payload, so existing consumers reading `status`/`trackId`/`currentIndex` are unaffected.

## 0.15.0

Published to npm in error during the 8.0.0 release and deprecated there; its contents are 8.0.0's. Use 8.0.0.

## 0.14.5

Published to npm in error during the 8.0.0 release and deprecated there; it briefly held the `latest` tag despite predating the #144 fix. Its contents are folded into 8.0.0 above. Use 8.0.0.

## 0.14.4

Test-only, no behavior change.

- Test (Android): added `PlaylistManagerAttachDrainTest` — a long-deferred item from the spec-55-4 review ("constructing `PlaylistManager`/`ExoPlayer` is more than a direct test") turned out to be feasible with Robolectric, which this repo already depends on for other tests. Confirms a `beginPlaybackAt` call that arrives before the player is attached (e.g. JS `play()`/`setPlaylistItems` racing `MediaService.onCreate()`) is replayed against a real `ExoPlayer` once `attachPlayer()` runs, asserting the actual `currentPosition`/`playWhenReady` outcome rather than just that no exception was thrown.

## 0.14.3

Fixes from an automated review of the 0.14.1/0.14.2 diff.

- Fix (Web): `isSeeking` (0.14.2's seek-suppression guard) was only cleared on `'seeked'`, so a seek interrupted by `'error'` instead of completing, or a track change mid-seek (which tears down the `<audio>` element before its `'seeked'` ever fires), left it stuck `true` for the rest of the session — silently disabling `RMXSTATUS_STALLED` for every later track. Now also reset on `'error'` and directly in `setCurrent()` when a new element is created, instead of relying solely on the new element's `'loadstart'` (which races the `.src` assignment that precedes listener registration).
- Fix (iOS): two native (non-JS) playlist-loop restarts — `playerItemDidReachEnd` and the `currentItem`-reaches-nil KVO handler — still called `setCurrentIndex(0)` with 0.14.2's new default (starts at 0), an unintended behavior change; native loop restart isn't an explicit JS track selection, so both now pass `resumeAtSavedPosition: true`, matching `advanceToNextItem`'s wraparound.
- Hardening (Android): the 0.14.2 fix narrowed but couldn't fully close the process-wide race on `experimentalEnableStuckPlayingDetection` — a `synchronized` block around the flag flip further narrows it to other code that also synchronizes on `ExoPlayer.Builder`, though a host app building an `ExoPlayer.Builder` on another thread without doing so can still race it; full elimination isn't possible since Media3 doesn't offer a non-static way to request this per instance.
- Test (iOS): `PositionResumeTests` for `resumeAtSavedPosition` only asserted which track became current, not the actual seek target, since `AudioTrack` is `final` and its `currentTime()` doesn't reflect a seek against an unloaded asset. Added a player-level seek-capturing subclass so the 0 vs. saved-position target is now directly asserted.

## 0.14.2

Code-review follow-up on 0.14.0, continued.

- Fix (iOS): `AVBidirectionalQueuePlayer.setCurrentIndex()` — shared by native skip *and* the explicit JS `playTrack`/`selectTrack` paths — always resumed the new current item at its saved `startPositionSeconds`. Explicit JS selection now defaults to 0 like Android's `beginPlayback`/`selectTrackByIndex`/`playTrackByIndex` (`call.getFloat("position", 0f)`); only native-skip call sites (`playPreviousItem`, `advanceToNextItem`'s wraparound) opt in via a new `resumeAtSavedPosition` parameter. Also added the `position` param to `selectTrackByIndex`/`selectTrackById`, which iOS previously didn't accept at all.
- Fix (Android): `ExoPlayer.Builder.experimentalEnableStuckPlayingDetection` (0.14.0) is a static, process-wide flag read once inside the `Builder` constructor — leaving it set to `true` for the life of the process meant any other `ExoPlayer.Builder` built elsewhere in the host app (e.g. a separate video player plugin) would silently inherit stuck-player detection too. Now flipped only around the single `ExoPlayer.Builder(this)` constructor call in `MediaService.onCreate()`, then restored to its prior value.

## 0.14.1

Code-review follow-up on 0.14.0.

- Fix (Web): the 0.14.0 `RMXSTATUS_STALLED` listeners set `lastState = 'stalled'` with nothing guaranteed to clear it back — `'playing'`/`'pause'`/`'error'`/`'canplay'`/`'ended'` now explicitly clear it, so a subsequent `RMXSTATUS_PLAYBACK_POSITION` tick can't get stuck reporting `status: "stalled"` after playback has actually resumed.
- Fix (Web): the same listeners fired on the routine `'waiting'` a seek or the initial buffering of a new source causes, producing false `RMXSTATUS_STALLED` on ordinary use. Now suppressed while a seek is in flight and before the first `'canplay'` of the current source, and de-duplicated so only one `RMXSTATUS_STALLED` fires per stall episode.
- Fix (Android): `AudioTrack.startPositionMs`'s negative-value clamp lived only in the property's custom setter, which Kotlin does not invoke for the property-initializer assignment — a negative JS-supplied `startPosition` was clamped on every later reassignment but not at construction. Fixed by clamping at the initializer too.
- Fix (Android): `AudioTrack.toDict()` didn't include `startPosition`, unlike iOS's equivalent — JS read back a track's resume position on iOS but not Android. Added for parity.

## 0.14.0

- Feat (Android): enable Media3's own stuck-player detector (`androidx.media3:media3-exoplayer` 1.9.0+, already present at the pinned 1.11.1) — `experimentalEnableStuckPlayingDetection = true` for the fast STATE_READY-no-progress case, and `setStuckBufferingDetectionTimeoutMs()` tightened from the 10-minute default to 60s for the STATE_BUFFERING case. Both report through the existing `onPlayerError` → `RMXSTATUS_ERROR` path as a "give up" backstop underneath 0.13.3's faster `RMXSTATUS_STALLED` signal.
- Feat (Web): emit `RMXSTATUS_STALLED` on the native `'waiting'`/`'stalled'` `HTMLMediaElement` events — parity with Android (0.13.3) and iOS, which already had this via `AVPlayerItemPlaybackStalledNotification`.
- Fix (Android): `pause()` silently dropped the request while a track was still loading/preparing (not yet reporting `isPlaying`), so a later "ready" callback could resume playback against an explicit pause. Adapted from [PR #142](https://github.com/phiamo/capacitor-plugin-playlist/pull/142) by @mustafa0x — its PlaylistCore-specific implementation predates the Media3 migration and couldn't apply directly, but the underlying bug was still present; the fix (call `pause()` unconditionally, already null-safe against no/loading player) ports over directly.
- Fix (Android): `seekTo()` dropped a redundant "snapshot isPlaying, seek, then force-pause if it wasn't already playing" step left over from the same pre-Media3 architecture — `Player.seekTo()` never touches `playWhenReady` on its own, so this was dead weight rather than an active fix under the current handler. Adapted from [PR #141](https://github.com/phiamo/capacitor-plugin-playlist/pull/141) by @mustafa0x, same PlaylistCore-vs-Media3 caveat as above.
- Fix (Android): `release()` never tore down the foreground service/notification — under `SHOW_NOTIFICATION_FOR_IDLE_PLAYER_ALWAYS` (Media3 never auto-hides on idle), the "now playing" notification stuck around indefinitely after the app was done with playback. This was flagged and deferred earlier (`endForeground()` had no caller); it's wired up now, scoped to `release()` specifically so a mid-session `clearAllItems()` (about to load a new queue) isn't affected.

## 0.13.3

- Fix (Android): emit `RMXSTATUS_STALLED` when `currentPosition` fails to advance for 10s while the player claims PLAYING ([#143](https://github.com/phiamo/capacitor-plugin-playlist/issues/143)). On a mid-stream network loss, ExoPlayer's own `playbackState`/`isPlaying` can stay at "playing" indefinitely with no `Player.Listener` transition to react to, so a frozen position is the only reliable signal. Previously this produced an unbroken stream of `RMXSTATUS_PLAYBACK_POSITION` with a frozen position and `status: "playing"`, with no way for JS to tell "playing normally" from "dead stream".

## 0.13.2

- Fix (Android): the system media notification and hardware media buttons invoke `Player.seekToNext()`/`seekToPrevious()` — distinct from `seekToNextMediaItem()`/`seekToPreviousMediaItem()`, which `HandoffForwardingPlayer` already overrode. Without an override, these fell through to the wrapped ExoPlayer's own default ("restart current track if progressed" for previous, "seek to 0" for next), bypassing the playlist's skip logic and the 0.13.0/0.13.1 position-resume fix entirely for anyone using system-level controls.
- Fix (Android): the system notification controller's available skip commands were granted once at `MediaSession` connect time (typically before any track was loaded) and never refreshed, so the notification's next/previous buttons — and the commands they're allowed to send — stayed frozen at that snapshot for the life of the session. `MediaService` now re-grants them via `refreshSkipAvailability()` on every track transition and queue load.

## 0.13.1

- Fix (Android): `startPosition` (0.13.0) was only refreshed when a track was left via native skipToNext/Previous. Switching tracks via `playTrackById` (the JS "tap a playlist item" path) now also snapshots the outgoing track's position, so a later native skip back to it resumes correctly regardless of which mechanism was used to leave it.

## 0.13.0

- Fix (Android/iOS): Skipping to the next/previous track — via the in-app Next/Previous buttons or a native OS media control (notification, headset button, Android Auto/CarPlay, lock screen) — restarted the target track from 0:00 instead of resuming where it was left. Tracks now carry an optional `startPosition` (seconds) set from the host app's last-known playback position, and native skip/advance now resumes there. `AudioTrack.startPosition` is new and optional; existing hosts are unaffected until they start passing it.

## 0.12.0

- Feat (Android): Replace ExoMedia + PlaylistCore with **androidx.media3** 1.11.1 — `MediaService` extends `MediaSessionService`, playlist is ExoPlayer `MediaItem` list, notification via `DefaultMediaNotificationProvider`. Capacitor JS API unchanged.
- Feat (Android): Media3 video handoff — retain the foreground service on `prepareForVideoHandoff` (teaching-sequence path has no prewarm), pause even while buffering so audio focus drops, keep the notification in the foreground past Media3's 10-minute FGS cap, ignore MediaSession play during video, and play-then-seek on audible in-place resume. JS API unchanged (`prepareForVideoHandoff` / `resumeAfterVideoHandoff` / `getLastKnownPosition`).

### Notes for host apps

- Run `npx cap sync android` after bumping to 0.12.0.
- Pin `media3Version = '1.11.1'` and force every `androidx.media3` module in the host Gradle (see README [Upgrading a host app (0.12.0)](./README.md#upgrading-a-host-app-0120)).
- Remove host dependencies on `playlistcore` / `exomedia` if present. Do not add ExoPlayer 2.x artifacts.
- Declare `POST_NOTIFICATIONS` in the host manifest and request at runtime on API 33+.
- Remove `android:name="org.dwbn.plugins.playlist.App"` if still set. Do not call `startForeground` beside `MediaService`.
- If the APK also uses another Media3 library (for example native video), pin one `media3Version` in Gradle (see README). No Capacitor/JS changes required.

## 0.11.4

- Fix (Android): apply `kotlin-android` only for standalone/CI builds (AGP < 9); AGP 9+ consuming apps use built-in Kotlin.

## 0.11.3

- Fix (Android): AGP 9 compatibility — use `proguard-android-optimize.txt` and drop redundant `kotlin-android` plugin (built-in Kotlin in AGP 9+).

## 0.11.2

- Fix (Android): Separate playlist identity from track ids so colliding public `trackId` values do not break setup, playback, selection, or removal ([#139](https://github.com/phiamo/capacitor-plugin-playlist/pull/139)).
- Fix (Android): Retain playback position when replacing the playlist; preserve explicit `playFromPosition` (including zero) and otherwise keep current progress ([#140](https://github.com/phiamo/capacitor-plugin-playlist/pull/140)).
- Chore (CI): Upgrade GitHub Actions to v5 and Node.js 24.

## 0.11.1

- Feat: `addItem({ item, index? })` — insert at a 0-based index without interrupting playback ([#80](https://github.com/phiamo/capacitor-plugin-playlist/issues/80)).
- Feat: `moveItem({ from, to })` — reorder playlist in place without restarting the current track ([#81](https://github.com/phiamo/capacitor-plugin-playlist/issues/81)).
- Feat: `replaceItem({ index?, id?, item })` — replace track metadata/URL in place; preserves position when replacing the current track ([#94](https://github.com/phiamo/capacitor-plugin-playlist/issues/94)).
- Feat: New status events `RMXSTATUS_ITEM_MOVED` (112) and `RMXSTATUS_ITEM_REPLACED` (113).
- Fix: `replaceItem` preserves existing track id when `item.trackId` is omitted (TS wrapper, Android bridge, iOS).
- Fix (Android): Correct current-index bookkeeping when moving the playing track.
- Fix (iOS): Avoid `RMXSTATUS_ITEM_ADDED` flood when mutating the queue in place.
- Chore: Add Vitest, JUnit, and XCTest coverage for playlist mutations; gate release publish on CI.

## 0.11.0

- Fix (Android): Share playlist manager through `PlaylistRuntime` using the host application context; host apps no longer need `android:name="org.dwbn.plugins.playlist.App"` (legacy `App` class kept as deprecated shim).
- Fix (Android): Declare `MediaService`, `WAKE_LOCK`, `FOREGROUND_SERVICE`, and `FOREGROUND_SERVICE_MEDIA_PLAYBACK` in the plugin library manifest for automatic manifest merge.

## 0.10.10

- Fix (web): `release()` clears `currentTrack` and resets `lastState` so resume after video (or any `release()`) cannot leave the plugin in a “current track but no `<audio>` element” state where `play()` / `playTrackById` silently no-op.

## 0.10.9

- Chore: Bump version; stop committing built `dist/` (consumers build via `prepublishOnly` / local `npm run build`).

## 0.10.8

- Feat (iOS): `resumeAfterVideoHandoff` seek-then-play (when `play: true`) and returns `{ resumed: true }` so JS can skip redundant `playTrackById` after video exit.
- Feat: `play` option on `resumeAfterVideoHandoff` — paused video exit must pass `play: false` so audio stays paused (Android clears handoff retain and returns `{ resumed: false }`).

## 0.10.7

- Fix (iOS): During video handoff, set `actionAtItemEnd = .none` and pin the current track id so a failed/ended HLS item cannot advance the queue to the next track while native video owns the session. `resumeAfterVideoHandoff` restores `.advance` and re-selects the pinned track if the queue drifted.

## 0.10.6

- Fix (iOS): `playCommand` always re-activates `AVAudioSession` after video handoff (no longer skips when `isOtherAudioPlaying` is briefly true during AVPlayer teardown). `resumeAfterVideoHandoff` always calls `activateAudioSession()` for the same reason.

## 0.10.5

- Fix (Android): `resumePlaybackAfterVideoHandoff` plays before seek so playlistcore `onSeekComplete` does not pause after video→audio handoff (seek-while-paused race left UI “playing” with silent native audio).

## 0.10.4

- Feat: `resumeAfterVideoHandoff` resolves with `{ resumed: boolean }`. Android returns `true` when in-place resume already seeked and started playback so JS can skip redundant `seekTo`/`play` (smoother video→audio handoff). iOS and web always return `{ resumed: false }`.

## 0.10.3

- Fix (Android): During video handoff prewarm, `AudioPlaylistHandler` no longer requests audio focus or plays audio while native video owns focus. Prevents video sound from dropping shortly after start.
- Fix (Android): `onPrepared()` during prewarm prepares at seek position but stays silent (paused, focus abandoned) until `resumeAfterVideoHandoff` clears the prewarm flag.
- Fix (iOS): Register `prepareForVideoHandoff`, `resumeAfterVideoHandoff`, and `getLastKnownPosition` in `pluginMethods` allow-list.
- Feat (iOS): `resumeAfterVideoHandoff` accepts optional `prewarm` option.

## 0.10.2

- Fix (iOS): Swift 6 SPM build with v5 language mode and concurrency globals.

## 0.10.1

- Chore: Include committed `dist/` for git/npm consumers that install without running `prepare`.

## 0.10.0

- Feat (iOS): Swift Package Manager support (`Package.swift`, `CAPBridgedPlugin`).

## 0.9.5

- Fix (npm): Remove `prepare` script to fix consumer CI installs that do not run build on install.

## 0.9.4

- Fix (iOS): Raise minimum deployment target to iOS 18; Swift 6 error handling updates.

## 0.9.3

- Fix (Android): Catch `ForegroundServiceStartNotAllowedException` and background MediaService start failures in `beginPlayback`.
- Merge: Integrate interop branch (0.9.1–0.9.3 background audio and bridge fixes).

## 0.9.2

- Fix (Android/iOS): Application state notifications for background audio status handling.

## 0.9.1

- Fix (Android/iOS): Suppress `RMXSTATUS_PLAYBACK_POSITION` bridge emissions while the WebView is backgrounded; emit one live playback snapshot on foreground resume instead of flushing a backlog of stale position ticks.
- Fix (Android): Do not retain `PLAYBACK_POSITION` events in the Capacitor bridge (`notifyListeners` retain=false for msgType 40); discrete events (PLAYING, PAUSE, TRACK_CHANGED, etc.) remain retained.

## 0.9.0

- Chore: Version bump after merging interop fixes into main for release.

## 0.8.11

- Fix (iOS): `observeValue case "rate"` now uses the new rate value to determine playing/paused state instead of `player?.isPlaying` (which equals `timeControlStatus == .playing`). During the `.waitingToPlayAtSpecifiedRate` transition right after `play()`, `isPlaying` was `false` even though rate had changed to 1, causing a spurious PAUSE event to be sent to JS immediately on resume.
- Fix (iOS): `resumeAfterVideoHandoff` now resets `lastTrackId = nil` so the `timeControlStatus` KVO guard (`lastTrackId != trackId || isAtBeginning`) does not suppress the PLAYING event for same-track non-index-0 resume. Without this, any audio track at playlist index > 0 would never receive a PLAYING status after video handoff.

## 0.8.10

- Fix (Android): `resumeAfterVideoHandoff` now calls `beginPlayback(positionMs, startPaused=true)` to re-arm the MediaService and re-acquire audio focus before JS sends `play()`. Previously it was a pure no-op (stored position only), so if the audio service had stopped itself after audio focus was abandoned (e.g. during a long video session), the subsequent `Playlist.play()` call would silently no-op, leaving audio permanently paused after exiting video.
- Fix (Android): `Playlist.play()` now self-heals when `playlistHandler` or `currentMediaPlayer` is null: falls back to `beginPlayback(lastKnownPositionSec, startPaused=false)` so audio is re-prepared and started instead of silently doing nothing. Removes unsafe `!!` non-null assertion on `isPlaying`.

## 0.8.9

- Fix (Android): `destroyResources()` no longer nulls `statusCallback`; `onStatus` / `onError` lazily recreate it if missing. Prevents all audio events (`PLAYING`, `PAUSE`, `PLAYBACK_POSITION`, etc.) from being permanently silenced after `Playlist.release()` (e.g. video hand-off).
- Fix (iOS): `releaseResources()` now removes KVO observers (`currentItem`, `rate`, `timeControlStatus`) and resets `commandCenterRegistered`; `initialize()` is idempotent; `playbackTimeObserver` is re-armed on `initialize()`, `setPlaylistItems`, and `playCommand` via `installPlaybackTimeObserverIfNeeded()`. Prevents periodic events (`PLAYBACK_POSITION`, periodic `PLAYING`/`PAUSE`) and lock-screen controls from going dead after `Playlist.release()`.

## 0.8.8

- Feat: `prepareForVideoHandoff`, `resumeAfterVideoHandoff`, `getLastKnownPosition` on iOS, Android, and web stub.
