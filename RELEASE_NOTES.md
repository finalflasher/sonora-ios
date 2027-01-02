# Sonora iOS Release Notes

## v3.2.9 (Build 32) — 2027-01-02

### Player Transitions, Lyrics Clean Swap & Visualizer Sheet Polish
- **Zero-Ghost Full-Player Open & Close**: Removed `GeometryReader` from `BreathingMeshBackdrop` so the player backdrop is 100% full-bleed opaque on Frame 1, isolated `.ultraThinMaterial` compositing via `.compositingGroup()` and a full-bleed `.mask` (preserving the 1:1 pull-down corner-radius morph without exposing safe-area edges), added a backing dim scrim and hit-test isolation in `ContentView`, removed competing double animations, and added instant Frame-1 thumbnail fallback in `ArtworkImageView` so no old screen, previous track, or placeholder flashes when opening or rapidly toggling the player.
- **Zero-Overlap Live Visualizer Settings Sheet**: Refactored `VisualizerSettingsSheetView` to a clean 2-line Apple Settings slider layout (title + monospaced value above a full-width slider, `44pt` touch targets, `22pt` drag-indicator clearance, Dynamic Type truncation/wrapping, and accurate `410pt` initial fitted height + `8pt` breathing margin) so no controls overlap on any iPhone width or Dynamic Type size while preserving every setting, default, Reset action, Toggle, dim scrim, and live 60fps preview 1-to-1.
- **Zero-Ghost Lyrics Open & Close**: Wrapped `.artwork` and `.lyrics` modes as atomic `.compositingGroup()` branches inside a `ZStack` with non-overlapping asymmetric opacity transitions (`SonoraMotion.modeOut` `0.11s` → `SonoraMotion.modeIn` `0.20s` delayed `0.08s`, Reduce Motion `0.15s` clean fade) and `.id("lyrics-\(track.id)")` so artwork-mode controls never ghost behind the lyrics panel across synced/plain/loading/empty states, track changes, or rapid toggles.
- **Unified Apple Motion Language (`SonoraMotion`)**: Added `playerPresent` (`spring(0.36, 0.88)`), `modeOut`, `modeIn`, and `reducedIn` tokens so player open/close, artwork↔lyrics swap, dock button reflow, and visualizer sheet scrim share one coherent, interruptible, Reduce Motion-aware motion system.

## v3.2.8 (Build 31) — 2027-01-02

### Live Audio Quality (kbps) Indicator on Player
- **Truthful, Real-Source Bitrate & Codec**: Upgraded the Now Playing player quality badge into a polished `AudioQualityPill` displaying the actual bitrate and codec of the currently playing stream or file (e.g., `320 kbps AAC`, `256 kbps AAC`, `128 kbps AAC`), or an honest `—` state while resolving.
  - **JioSaavn & YouTube Adaptive Streams**: Derived from real stream format metadata (`bitrateKbps` / `codec` without fabricated 128 kbps fallbacks) and verified against the loaded `AVAssetTrack.estimatedDataRate` and `CMFormatDescription` FourCC once ready.
  - **HLS & Muxed Fallbacks**: Derived live from `AVAssetTrack.estimatedDataRate` and `AVPlayerItemNewAccessLogEntry` (`indicatedAverageBitrate` / `indicatedBitrate`) with zero per-frame polling.
  - **Offline Downloads & Pre-Cached Files**: Inspected directly from the actual local file's audio `AVAssetTrack.estimatedDataRate` (with file-size/duration fallback only if rate metadata is absent) — replacing hard-coded `"Offline AAC"` and `"AAC Cached HQ"` labels.
  - **Relaunch Resume & Live Transitions**: Clears immediately on track switch so stale kbps never lingers; updates across Next/Previous, Radio Mix, source fallback, video-mode exit, and paused offline/cached relaunch restore.
- **Design & Accessibility**: Styled with `SonoraDesignSystem` tokens (`SonoraMetrics`, `SonoraMotion`), Dynamic Type `.caption2.weight(.semibold).monospacedDigit()`, stable minimum pill dimensions, Reduce Motion-aware `.numericText()` / `.opacity` transitions, and full VoiceOver accessibility labels.

### Player UX, Visualizer & Gapless Crossfade Improvements
- **Smooth 1:1 Lyrics Pull-Down to Mini-Player**: Replaced the non-interactive `.fullScreenCover` snap with an interactive full-screen overlay presentation in `ContentView` + 1:1 finger-tracking pull-down gesture (`distance > 110pt` or velocity flick `predictedEndTranslation > 260pt`), dedicated grabber/header drag handles, and scroll-to-top detection (`LyricsScrollTopOffsetKey`) so lyrics scrolling and pull-to-minimise never conflict.
- **Visualizer Panel Background Dimming**: Removed `.presentationBackgroundInteraction` on `VisualizerSettingsSheetView` and added a smooth Reduce Motion-aware dimming scrim (`0.38` dark/light, `0.34` OLED black) behind the sheet so background controls stay non-interactive and the sheet itself stays un-dimmed.
- **Fixed Visualizer Button Pop When Lyrics Open**: Replaced the `HStack` `.frame(width: 0).clipped()` dock layout (which chopped the `waveform.path` button to 0px on frame 1) with explicit GPU-animated `ZStack` offsets, scale (`0.68`), and opacity so the Visualizer button fades/scales out smoothly while Lyrics and AirPlay glide to 50%/50%.
- **Deep Gapless Crossfade Fix (Zero Next-Song Stutter/Pause)**: Added dual `AVAudioPlayerNode` (`playerNodeA`/`playerNodeB`) + `AVAudioMixerNode` inside `AVAudioEngine` for true 0ms gapless DSP crossfades without `engine.stop()`, routed non-DSP local/cached M4A crossfades through dual-`AVPlayer` to avoid CoreAudio cold-start glitches, pre-buffered incoming `AVPlayer` items, opened `AVAudioFile` off the main thread, and moved non-lifecycle `savePlaybackState` disk writes off the main thread.

### Multi-Signal AI-Slop Detection & Radio Queue Skip
- **Centralised Multi-Signal AI-Slop Engine (`AISlopDetector`)**: Replaced the legacy 16-word literal substring check with a precision-calibrated weighted scoring engine (`skipThreshold = 100`) combining hard signals (`explicit_ai_platform_credit +100`, `explicit_ai_label_tag +100`, `youtube_synthetic_disclosure +100`, `known_ai_distributor_credit +85`) and corroborating soft signals (`flagged_ai_slop_imprint +45`, `bulk_release_flood_anomaly +35`, `micro_audience_recent_release +25`, `slop_hashtag_stuffing +25`, `cover_clone_phrasing_variant +25`, `topic_channel_no_official_artist +20`, `generic_ai_title_phrasing +15`, `suspicious_duration_band +10`, `missing_album_and_label +10`) with word-boundary regexes and diacritic/punctuation normalization so legitimate songs (e.g. `"Artificial Love"`, `"Suno Na"`, `"Virtual Insanity"`, `"A.I.M."`) are never false-positived.
- **Richer Radio & Non-Blocking Background Enrichment**: Upgraded `YouTubeMusicService.parsePlaylistPanelTracks` to preserve `artistBrowseID`, `album`, `albumBrowseID`, `releaseYear`, and `" - Topic"` channel origin before stripping the suffix; added cached, non-blocking `/player` + artist-browse enrichment to inspect descriptions, synthetic-content disclosures, view counts, hashtag density, and rapid 2026+ single-release bursts without stalling playback.
- **Defence-in-Depth Radio Queue Enforcement**: Enforced AI-slop filtering across every radio path—queue insertion (`fetchRadioQueue`), playback boundary (`nextTrack` with bounded max 12 skips + max 2 radio top-ups + graceful notice, plus `startPlayback` guard), `precacheNextTrack()`, app relaunch restore (`restorePersistedPlaybackIfNeeded()`), background enrichment re-checks, and live Settings toggle ON (`handleFilterAICoversChanged`)—while never blocking explicit manual user taps.

### Exact-Match Song Search Ranking & Top-Result Retrieval
- **Order-Independent Exact Title + Artist Ranking (`SearchRelevanceRanker`)**: Added a centralised, deterministic, thread-safe relevance ranker for song search results so exact title + artist matches always rank #1 in either word order (e.g. `"reflections misterwives"` and `"misterwives reflections"`, including compound-spacing variants like `"mister wives"` and featuring-artist suffixes) above other songs by the same artist, covers/live/remix variants (unless explicitly queried), and popularity-biased upstream ordering—while preserving upstream order for artist-only, title-only tie-breakers, and no-match queries.
- **Top Result Card Parsing, Deterministic Traversal & Targeted Retrieval Fallback**: Fixed `parseTracksRecursively` to parse YouTube Music's `musicCardShelfRenderer` Top Result card (previously dropped) and traverse JSON containers deterministically instead of Swift's hash-randomised dictionary order; added a zero-overhead targeted fallback (Top Results card + `nextContinuationData` page 2) triggered only when a multi-token query misses an exact studio title+artist match on page 1, re-filtered through `isPureAudioSong` and `filterAI` so AI slop is never resurrected.

## v3.2.7 (Build 30) — 2027-01-02
- **Apple HIG Design System & Screen-by-Screen UI Polish (UI-Only, Zero Behaviour Changes)**:
  - Added shared `SonoraDesignSystem.swift` tokens (`SonoraMetrics`, `SonoraSurface`, `SonoraMotion`, `SonoraPressButtonStyle`) unifying page margins (`20pt`), player grid margins (`24pt`), section spacing (`24pt`), carousel card sizes (`154pt` / `14pt` radius), minimum `44pt` tap targets, OLED/dark canvas surfaces, and Reduce Motion-aware spring curves.
  - **Home**: Unified all horizontal carousels to `154pt` cards with `.viewAligned` snapping, Dynamic Type `.title2.weight(.bold)` section headers, tail-ellipsis truncation, and tactile press feedback.
  - **Library**: Standardized `Downloads`, `Favorites`, `Songs`, and `Local Playlists` rows with `32×32` rounded Apple Music icon tiles, icon-aligned separators, monospaced right-aligned counts, tail truncation, and `44pt` Play/Shuffle tap targets.
  - **Search**: Aligned header, capsule search bar, filter pills, suggestions, and recent searches to `20pt` margins, added an animated iOS `Cancel` button when focused, `44pt` row/clear targets, and tail-ellipsis truncation.
  - **Settings & EQ**: Preserved the v3.2.5 native inset-grouped Settings layout 1-to-1 while hardening large Dynamic Type label wrapping/truncation; polished EQ 10-band dB/Hz label fitting, animated preset switches and Slowed/Reverb drawers, pill Reset button, and `.scrollBounceBehavior(.basedOnSize)`.
  - **Now Playing & Sheets**: Aligned artwork, title row, scrub bar, volume bar, compact header, and bottom dock to a uniform `24pt` grid; optically centered `play.fill`; expanded title-row and MiniPlayer tap targets to `44pt`; added tail truncation and `44pt` rows in `TrackActionsSheetView` and `Queue`.
- **Smooth Lyrics <-> Visualizer Dock Reflow Animation**:
  - Opening the Lyrics panel (`mode == .lyrics`) smoothly fades, scales down, and collapses the Visualizer dock slot while Lyrics and AirPlay reflow smoothly to equal 50%/50% positions using an interruptible spring (`response: 0.30, dampingFraction: 0.84`, Reduce Motion fallback `.easeInOut(duration: 0.16)`), with hit-testing and gestures disabled while hidden; closing Lyrics smoothly restores the 3-slot dock with zero layout jump or rapid-toggle desync.

## v3.2.6 (Build 29) — 2027-01-02
- **Persistent Playback Position & Resume on App Reopen**:
  - Added lightweight `sonora_playback_state.json` persistence saving current track metadata, position, queue, index, playing/paused state, repeat, shuffle, and radio mix state (throttled every 5s during playback + immediate atomic saves on pause, seek, track change, shuffle/repeat toggle, route change, interruption, background, and termination).
  - Reopening after close/kill immediately restores the track and exact position in the player/mini-player, resumes playing if it was playing (re-resolving expired streams with `readyToPlay` seek or opening offline downloads directly at the saved timestamp), or restores paused ready to play—with near-end advancement/clearing and zero impact on existing `sonora_library.json`.
- **Radio Mix Reliability Fixes**:
  - `startRadioMix()` now inserts fresh non-duplicate radio tracks immediately after the current track (instead of appending after the entire existing playlist) and precaches the next radio track without interrupting playback.
  - Added `RD<videoId>` fallback alongside `RDAMVM<videoId>`, `enablePersistentPlaylistPanel`, HTTP status verification, and `playlistPanelVideoWrapperRenderer` primary-renderer parsing in `YouTubeMusicService.fetchRadioQueue`.
  - Tracked real radio-added queue IDs (`radioTrackIDs`) so the Radio Mix button shows ON after app restart only when real upcoming radio tracks are queued and ready to play/continue (never a dead ON state on ordinary playlist tracks), made tapping while genuinely active cleanly toggle Radio Mix OFF (clearing upcoming radio tracks), ensured queue-end continues radio when Radio Mix is active even if Autoplay is off, and added transient failure feedback.
- **Audio Engine Hardware Format-Change & Interruption Hardening**:
  - Added minimal `AVAudioEngineConfigurationChange` handling to reinstall the `mainMixerNode` visualizer tap for updated hardware sample rates and restart `AVAudioEngine` only if playback was active (strictly preserving paused state), plus post-interruption `AVAudioSession` reactivation (`force: true`).

## v3.2.5 (Build 28) — 2027-01-02
- **Content-Fitted Player Options & Live Visualizer Sheets**:
  - Replaced hardcoded `.height(410)` and `.height(340)` detents (plus trailing `Spacer` voids) with live measured content-height detents (`SheetContentHeightKey`) and `.scrollBounceBehavior(.basedOnSize)` so both sheets hug their exact content with zero bottom dead space while scrolling gracefully on compact screens or large Dynamic Type.
- **Native Apple iOS Settings Redesign**:
  - Redesigned `SettingsSheetView` with inset-grouped `List` styling, 29×29 coloured SF Symbol icon tiles, icon-aligned row separators, native disclosure chevrons on navigation rows, right-aligned secondary value labels, large collapsing title, and full dark/light + Dynamic Type support—preserving every existing setting, default, and binding 1-to-1.
- **Visualizer Soft-Knee Headroom & Bass Normalization**:
  - Eliminated flat-top bass bar clamping by adding pink-noise per-band bass attenuation (`0.38–0.72` for 32–220 Hz), dual-envelope peak-tracking AGC (+5 dB headroom), and asymptotic `tanh` soft-knee compression (`0.04–0.92` range) with pre-allocated FFT scratch buffers for zero-jank 60fps dynamics even at max sensitivity.

## v3.2.4 (Build 27) — 2027-01-02
- **Dolby Smart Limiter & Auto-Preamp Toggle Restored (Default OFF)**:
  - Restored the global "Dolby Smart Limiter & Auto-Preamp" toggle in Audio Engine & EQ with consistent default **OFF** (`dolbyLimiterEnabled = false`, `dynamicsLimiter.bypass = true`, zero auto-preamp when OFF, fast `AVPlayer` streaming path restored when all DSP is off).
  - Added a safe one-time migration (`dolbyLimiterDefaultOffMigrated`) so existing v3.2.3 installs with forced `true` on disk start OFF once on v3.2.4 and preserve every future user ON/OFF choice. Toggling ON/OFF applies live mid-playback without track restart.
- **Deduplicated Now Playing Controls**:
  - Removed duplicate **Download** (title row) and **EQ** (bottom dock) buttons from Now Playing—both remain cleanly accessible from the Track Options (`...`) sheet, leaving a streamlined 3-slot Liquid Glass bottom dock (**Lyrics • AirPlay • Visualizer**) while keeping live download progress pills visible during active downloads.
- **Direct Playback Mode Controls on Player**:
  - Added **Shuffle**, **Radio Mix** (expands live radio queue from the current track via existing YouTube Music radio logic with active indicator), and **Repeat** (`Off -> Repeat All -> Repeat One` with `repeat` / `repeat.1` active tint) right below the transport controls in Liquid Glass style.

## v3.2.3 (Build 26) — 2027-01-01
- **Dolby Smart Limiter & Auto-Preamp Always Active**:
  - Removed the "Dolby Smart Limiter & Auto-Preamp" toggle from Audio Engine & EQ so soft-knee peak limiting and automatic EQ headroom compensation are permanently active on every launch and device (ignoring any legacy persisted OFF flag in `sonora_library.json`).
  - Simplified `AudioPlayerManager` playback routing so flat and custom EQ streams always route through `AVAudioEngine` with `dynamicsLimiter.bypass = false` (HLS-only streams retain automatic `AVPlayer` fallback).
  - Retained v3.2.2 Per-Device EQ Profiles, live output route switching, and active-device badge intact.

## v3.2.2 (Build 25) — 2027-01-01
- **Dolby Smart Limiter & Auto-Preamp Active by Default on Playback**:
  - Kept **Dolby Smart Limiter & Auto-Preamp** enabled (`true`) by default across `LibraryStore` and `EqualizerSheetView`, and explicitly initialized `dynamicsLimiter.bypass = false` in `AudioPlayerManager`.
  - Fixed `AudioPlayerManager` playback routing (`needsEngine` in `startPlayback` and `anyDSPActive` in `applyDSPSettings`) so fresh installs and first-launch streams immediately route through `AVAudioEngine` with Dolby Smart Limiter & Auto-Preamp active—without needing to open EQ/Settings first.
  - Existing users who manually turned the toggle OFF retain their saved choice; toggling OFF/ON works identically to before.
- **Per-Device EQ Profiles (Live Auto-Switch)**:
  - Equalizer presets, 10-band gains, and Bass Boost now save automatically per output device using stable `AVAudioSession` hardware port UIDs (`portType::uid`, with `portType::portName` fallback and a dedicated `iPhone Speaker` profile).
  - Switching outputs (Bluetooth speakers/headphones, wired headphones, AirPlay, CarAudio, USB, or iPhone Speaker) automatically loads and applies that device's saved EQ live during playback—without restarting the app or track—and defaults untouched devices to Flat without carry-over.
  - Existing global EQ settings seamlessly migrate into the `iPhone Speaker` profile (backward-compatible `sonora_library.json`); the Equalizer sheet now displays the active output device badge and `Reset` only resets the active device's EQ.

## v3.2.1 (Build 24) — 2027-01-01
- **YouTube Music Like / Dislike (Thumbs Up & Thumbs Down) Fixed**:
  - Replaced single heart button on Now Playing with crisp Liquid Glass **Thumbs Down** (`hand.thumbsdown` / `hand.thumbsdown.fill`) and **Thumbs Up** (`hand.thumbsup` / `hand.thumbsup.fill`) buttons with unmistakably clear pressed/filled/glowing active states.
  - Upgraded `YouTubeAuthManager` to emit full `SAPISIDHASH`, `SAPISID1PHASH`, and `SAPISID3PHASH` headers directly from saved cookies (works immediately on existing signed-in sessions without re-login) and updated `WEB_REMIX` client version so `like/like`, `like/dislike`, and `like/removelike` mutations sync reliably.
  - Added live per-track `fetchTrackRating(videoID:)` check + automatic liked-songs sync on app launch so liked tracks always display filled thumbs-up state across Now Playing and track rows.
- **Live Download Progress (% + Downloaded MB / Total MB)**:
  - Upgraded `YouTubeMusicService` chunked & streaming downloader with byte-level `onProgress` reporting.
  - Now Playing, Track Rows, and Library Downloads now display a live **circular progress ring with `%`** and real-time **`Downloading 42% • 3.8 / 9.1 MB`** status pill.
  - Added automatic fallback from JioSaavn to YouTube Music stream if a 320 kbps download fails mid-stream.
- **Multi-Source Synced Lyrics & Accurate Vocal Timing**:
  - Built a 4-source lyrics pipeline: **LRCLIB Exact** → **LRCLIB Duration-Scored Search** (rejects wrong remixes/edits >22s off) → **NetEase Cloud Music Synced LRC** → **YouTube Music Native Lyrics (`MPLYt_`)** → **Lyrics.ovh**.
  - Upgraded LRC parser to support **multi-timestamp compressed lines** (`[00:12.30][01:05.40]Chorus`) and **`[offset:±ms]`** tags.
  - Tightened active lyric trigger timing (`+0.12s` vs `+0.35s`) and added a live **`-0.25s / Sync / +0.25s`** offset nudge + source badge right inside the Lyrics view.
- **Additional Bug Fixes**:
  - Fixed `AppLogger` showing stale `v3.1.1 (Build 22)` — now reads `CFBundleShortVersionString` / `CFBundleVersion` dynamically.
  - Fixed `toggleFavorite` not clearing `dislikedIDs` when liking a previously disliked track.
  - Removed remaining hardcoded pink accent in `YouTubeLoginSheet`.

## v3.2.0 (Build 23)
- Precompiled regexes, ImageIO downsampling cache, pure-Swift HSV palette extraction, bounded Lock Screen cache, debounced persistence & CI benchmarks.
