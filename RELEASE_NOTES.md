# Sonora iOS Release Notes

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
