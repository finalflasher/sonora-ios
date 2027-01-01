# Sonora iOS Release Notes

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
