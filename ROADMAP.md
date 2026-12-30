# miniamp roadmap

A native macOS music player for a local library. It plays FLAC, MP3, ALAC, and AAC (M4A) at each file's original sample rate, with no resampling whenever the output device supports that rate, and DSD (DSF and DFF) as DoP or converted to PCM.

## Stack

- **Language and UI:** Swift, SwiftUI, with AppKit (`NSTableView`) for the track lists, which stay smooth at 10,000+ tracks
- **Decoding:** `AVAudioFile`, which handles all four formats natively; DSD is read by miniamp itself
- **Playback:** `AVAudioEngine` with `AVAudioPlayerNode`
- **Output control:** Core Audio HAL properties for sample rate, physical format, and hog mode
- **Metadata:** TagLib (read and write)
- **Database:** SQLite through GRDB, with FTS5 for search

## Ground rules

- **Two signal paths.** Bit-perfect mode connects the player node straight to the output. DSP mode adds EQ and gain. Anything that alters samples (EQ, ReplayGain, crossfade) lives only in DSP mode, and the UI always shows which mode is active.
- **Query, don't assume.** Read the device's supported sample rates at runtime. The built-in headphone jack on recent MacBook Pros tops out at 96 kHz; a USB DAC may go higher.
- **Honest indicator.** The quality label shows the file's format and the device's live rate, and says plainly when playback is resampled.
- **Play counting.** A play counts after 30 seconds of actual listening. Paused and seeking time doesn't count.

## Milestones

M1 to M9 are done. M10 is next.

### M1: Playback proof of concept

This carries most of the technical risk, so it comes first.

- [x] Xcode project, app target, GRDB and TagLib dependencies
- [x] Play one file of each format (FLAC, MP3, ALAC, AAC) through `AVAudioEngine`
- [x] Switch the device's nominal sample rate to match the file, and wait for the change notification before starting
- [x] Set the device's physical format to its highest bit depth at that rate
- [x] Connect nodes using the file's processing format so the mixer converts nothing

**Done when:** a 96 kHz FLAC plays through the headphone jack and Audio MIDI Setup shows 96 kHz, then a 44.1 kHz file switches it back.

### M2: Playback core

- [x] Queue with next, previous, shuffle, and repeat
- [x] Play Next and Play Last from a song or album, and Up Next edits (play now, play next, remove, drag to reorder)
- [x] Seek and position reporting
- [x] Gapless transitions between tracks with the same format
- [x] Output device selection, and handling for device changes (unplugged headphones, DAC connected)
- [x] Fallback when the device can't do the file's rate: pick the integer half rate where possible (176.4 to 88.2, 192 to 96) and resample at high quality
- [x] Optional hog mode
- [x] Volume through the device, not through sample scaling
- [x] Mono files play in both channels, not the left only

**Done when:** an album plays gaplessly, and a 192 kHz file on the built-in jack plays at 96 kHz and reports itself as resampled.

### M3: Library

- [x] Database schema: tracks, albums, artists, playlists, play history
- [x] Folder picker with security-scoped bookmarks
- [x] Background scanner that reads tags, duration, sample rate, and bit depth
- [x] FSEvents watcher that rescans only changed files
- [x] Artwork extraction with an on-disk thumbnail cache
- [x] Full-text search

**Done when:** a 10,000-track folder scans without blocking the UI, and adding a file to the folder shows up without a manual rescan.

### M4: Interface

- [x] Sidebar with artists, albums, songs, and playlists
- [x] Track table with sorting
- [x] Now-playing view with cover art and queue
- [x] Quality label and bit-perfect indicator
- [x] Search field
- [x] Sleep timer
- [x] Position updates once a second, aligned to the second, and paused while the window is hidden, to keep CPU and power low during playback

**Done when:** the app is usable day to day without touching a debugger.

### M5: System integration and library tools

- [x] Media keys and Control Center through `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter`
- [x] Playlist create, edit, and reorder; drag songs onto a playlist (or New Playlist) in the sidebar
- [x] M3U8 export
- [x] Metadata editing with TagLib, followed by a rescan of the edited file
- [x] Play history recording with the 30-second rule

**Done when:** media keys work with the app in the background, and a tag edit survives a full rescan.

### M6: DSP mode

- [x] Engine graph switch between bit-perfect and DSP mode
- [x] Multiband EQ with `AVAudioUnitEQ` and presets
- [x] ReplayGain: read existing tags and apply track or album gain
- [x] ReplayGain scanning with libebur128 (EBU R128), results stored in the database

**Done when:** turning bit-perfect mode on removes every DSP node from the graph, and the indicator reflects it.

### M7: Lyrics and listening stats

- [x] LRC parser, including word-timed enhanced LRC
- [x] Embedded lyrics and sidecar `.lrc` files
- [x] Synced lyrics view that follows playback position
- [x] Online lookup through LRCLIB for tracks with no lyrics
- [x] Listening stats and a yearly recap with Swift Charts

**Done when:** a track with a sidecar `.lrc` scrolls in sync, including after a seek.

### M8: Later

Unordered. Pick these up as interest dictates.

- [x] Duplicate review, by tags and duration
- [x] Duplicate review by Chromaprint fingerprints
- [x] A WidgetKit widget (a menu bar mini player came with it, since removed)
- [x] Crossfade with beat detection (DSP mode only)
- [x] DSD playback (DSF, DFF) over DoP to compatible DACs, converted to PCM for everything else
- [x] Backup and restore of the database and settings
- [x] Lyric translation and romanization
- [x] Lyrics editing and timing, saved in the song's tags, with duet voices (`v1:`, `v2:`)
- [x] Artwork-based tinting
- [x] Build TagLib from source and embed it in the app

### M9: Lyrics and listening, continued

Gaps found by comparing with other local-library players.

- [x] More lyrics providers (LRCLIB, NetEase Cloud Music, Lyrics.ovh), tried in an order you set, after the file's own lyrics (#53)
- [x] Autoplay: when Up Next runs out, keep playing similar songs from the library, picked on the Mac (#54)
- [x] Share up to five lyric lines as a card tinted with the cover colour (#55)

**Done when:** a song LRCLIB doesn't have gets lyrics from another provider, an album ending with autoplay on keeps playing, and a lyrics card can be shared from the Lyrics pane.

### M10: Interface redesign

Modern macOS, Apple Music's layout taken further, in phases. The redesign plan and baseline observations are in [DESIGN.md](DESIGN.md).

- [x] Phase 0: design tokens and components, a glass modifier with a macOS 15 fallback, a wash for low-saturation covers, and the baseline's bugs (stats rounding, empty Time of day chart, "miniamp" title in the full views, Songs columns) (#56)
- [x] Phase 1: player bar (fewer buttons, a quality badge in words, times on the seek bar) (#57)
- [x] Phase 2: browsing (split artist credits, Home, album and artist pages, the inspector hidden when nothing plays) (#58)
- [x] Phase 3: full-window Now Playing, with lyrics, Up Next, and the visualizer as its modes (#59)
  - [x] Up Next floats as glass beside the library, as the sidebar does, pages scrolling under it
  - [x] Lyrics and the visualizer fill the page, with a switch between them; the visualizer on glass
  - [x] Lyrics timing as a labelled menu; ∞ in Up Next's Autoplay section
  - [x] Full-window Now Playing shares one Up Next queue and keeps song details and transport in the player bar
  - [x] Synced lyrics follow a seek in the lyrics follower test
  - [x] Synced lyrics and visualizer CPU below the recorded baseline ([benchmark results](docs/benchmarks/baseline-2026-11-18.txt))
- [x] Phase 4: Listening Stats, Duplicates, and Settings (#60)
  - [x] Headline cards, tinted charts, and top-list shelves
  - [x] Duplicate copies shown together with covers and formats
  - [x] Grouped Playback, Library, Lyrics, and Advanced settings
- [ ] Phase 5: motion and accessibility (#61)
  - [x] Now Playing and hero transitions respect Reduce Motion
  - [x] Solid panels under Reduce Transparency, stronger borders and lyric contrast under Increase Contrast
  - [x] Keyboard shelf scrolling and accessible labels and actions for the new playback controls
  - [x] On macOS 27.2.1, Tab reaches album buttons in the Home shelf and Right Arrow scrolls it
  - [ ] Verify light and dark appearances and spoken VoiceOver output on macOS 27
  - [ ] Verify light and dark appearances, VoiceOver, and keyboard navigation on macOS 15

**Done when:** every phase meets its check in DESIGN.md, and `make app-bench` is no worse than the baseline.

## Discord Rich Presence (development build)

Let listeners opt in to showing **Listening to MiniAmp** on their Discord profile, with the song title, artist, album and playback progress. Keep playback independent of Discord.

### 1. Installation and connection

The Mac App Sandbox blocked direct access to Discord’s Unix socket. The optional build keeps the player sandboxed and uses an unsandboxed XPC helper for local Discord IPC.

- [x] Install the same `miniamp.app` with either command. Only `make install DISCORD=1` bundles the helper and exposes Discord settings. Running `make install` again removes both.
- [x] Complete a live Discord Desktop handshake using MiniAmp’s public application ID and [direct Rich Presence RPC](https://docs.discord.com/developers/discord-social-sdk/development-guides/setting-rich-presence).
- [x] Verify both Release builds and their code signatures. Switch builds in a temporary installation and confirm the bundle ID, player sandbox and widget stay intact.

### 2. Playback, privacy and display

- [x] Make sharing and online cover lookup separate opt-ins under Settings → Discord. Exclude both preferences from backups and skip sharing and cover searches in scratch libraries.
- [x] Send a Listening activity (type 2) with `artist - title` in the member list. Fall back to the title when the artist is missing. Skip tracks without title tags. Keep filenames, paths, audio and embedded covers private.
- [x] Send the album once on the profile card. Keep whole Unicode characters when shortening long labels. Discord may truncate the displayed line further.
- [x] Update timestamps on play, resume, seek and track changes. Omit the end time for unknown durations. Ignore stale metadata after skips and avoid clearing the same song on unrelated library edits.
- [x] Clear activity on pause, stop, disable and quit. Reconnect after Discord or helper interruptions, restore the latest activity and cancel pending retries when sharing is disabled.
- [x] Use cached public artwork URLs for exact artist and album matches from Apple’s iTunes Search API. Fall back to the `miniamp` logo.

### 3. Verification

- [x] Pass `make check-discord` against a private socket, covering labels, Unicode limits, duplicate album text, missing tags, timestamps, reconnects and clearing. All 258 MiniAmpKit tests also passed.
- [x] Confirm the desktop screenshot shows **Listening to MiniAmp**, the logo, track details, a progress bar and elapsed and total time. The member list shows a music note and a shortened artist credit.
- [ ] Check the revised card from a second account and record the Discord client version. Confirm the album appears once, the member list shows `artist - title` for a short track, and the progress bar advances and follows seeks.
- [ ] Verify rapid skips, gapless playback, crossfade, pause, stop, disable, quit and Discord restarts during live playback. Confirm stale activity clears.
- [ ] Check online artwork with a matching album and confirm logo fallback when lookup is disabled or has no match.
- [ ] Check whether Discord animates equalizer bars beside the status. If absent, test a looping image as an optional decorative badge. Live spectrum streaming and synchronized Listen Along are out of scope.

**Done when** another account sees the correct track and progress after a seek, stale activity clears, and the default sandboxed install still works unchanged. Document which visuals the tested client actually displays.

## Out of scope

- Downloading from streaming services
- Extension repositories
- Haptics and concert listings
