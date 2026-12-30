# MiniAmp

[![macOS CI](https://github.com/TaufiqHdyt/miniamp/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/TaufiqHdyt/miniamp/actions/workflows/ci.yml)

MiniAmp is a native macOS player for music on your Mac or an external drive. Browse albums, queue tracks, and follow synced lyrics while you listen.

[Build and run](#build-and-run-from-source) · [Keyboard shortcuts](#keyboard-shortcuts) · [Benchmarks](docs/benchmarks/README.md) · [Architecture](docs/architecture/README.md) · [Roadmap](ROADMAP.md)

![MiniAmp showing ten albums in the sample library with playback controls below](docs/screenshots/miniamp-albums.png)

## Listening with MiniAmp

- **Library** — Browse by song, album, or artist. Build smart playlists, export playlists as M3U8, and find duplicates by tags or audio fingerprint.
- **Playback** — Play FLAC, ALAC, AAC, MP3, and DSD files. Use bit-perfect playback on compatible hardware or switch to DSP for EQ and crossfade. Tracks with the same sample rate and channel count can play gaplessly.
- **Lyrics** — Read embedded lyrics or place a matching `.lrc` file beside a track in a library folder. Online lookup is optional and off by default.
- **Listening history** — Revisit recent plays and see which songs and artists you played most over the year.

| Songs | Synced lyrics |
| --- | --- |
| [![Songs in the sample library](docs/screenshots/miniamp-songs.png)](docs/screenshots/miniamp-songs.png) | [![Now Playing with the current lyric highlighted](docs/screenshots/miniamp-lyrics.png)](docs/screenshots/miniamp-lyrics.png) |

## Build and run from source

MiniAmp targets macOS 15 or later. The setup below uses an Apple silicon Mac with Xcode 27 or later (Swift 6.4 or later) and [Homebrew](https://brew.sh).

```sh
git clone https://github.com/TaufiqHdyt/miniamp.git
cd miniamp
make bootstrap
make build
open build/Build/Products/Debug/miniamp.app
```

In MiniAmp, choose **File › Add Music Folder…** to import your library, or **File › Open Files…** to play individual files.

## Keyboard shortcuts

| Action | Default shortcut |
| --- | --- |
| Search the current page | ⌘F |
| Jump to a song | ⇧⌘J |
| Jump to a time in the current track | ⌘J |
| Switch between Songs, Queue, and Now Playing | ⌘1, ⌘2, ⌘3 |
| Show lyrics | ⌥⌘L |
| Find a command | ⇧⌘P |
| Show keyboard shortcuts | ⌥⌘/ |

## Development setup

See the [contribution guide](CONTRIBUTING.md) for development and bug reports. The [architecture guide](docs/architecture/README.md) explains where to put a change and how to check it.

If your active developer directory points to the Command Line Tools, select [Xcode](https://apps.apple.com/app/xcode/id497799835) with `sudo xcode-select -s /Applications/Xcode.app` before building.

`make bootstrap` installs XcodeGen and LAME (for test fixtures) and generates the Xcode project. Run `make open` to regenerate and open the project in Xcode.

| Command        | What it does                                         |
|----------------|------------------------------------------------------|
| `make doctor`  | Checks that Xcode and XcodeGen are present           |
| `make project` | Regenerates `MiniAmp.xcodeproj` from `project.yml`   |
| `make build`   | Builds the app from the command line                 |
| `make release` | A Release build zipped to `build/release/miniamp-<version>-<arch>.zip`, plus a local `v<version>` tag if missing; nothing is pushed. Apple silicon by default (`ARCH=x86_64` or `ARCH=universal`) |
| `make dmg` | Builds the Release app and packages it as `build/release/miniamp-<version>-<arch>.dmg` without tagging |
| `make install` | Builds the Release app and installs it at `/Applications/miniamp.app`. Set `APPLICATIONS_DIR` to use another existing directory |
| `make install DISCORD=1` | Installs the same `/Applications/miniamp.app` with optional Discord Rich Presence |
| `make check-artwork` | Tests concurrent requests for Now Playing artwork |
| `make check-discord` | Tests Rich Presence against a private local socket without a Discord account |
| `make clean`   | Deletes the app's `build/` and the Kit's `.build` (`make clean build` builds from scratch) |
| `make run`     | Builds, launches the app, and streams its trace logs here (`VERBOSE=1` adds system messages) |
| `make test`    | Runs the `MiniAmpKit` tests (needs Xcode)            |
| `make fixtures`| Writes 10 s test tones in every format, plus a mono file, to `Fixtures/` |

<details>
<summary>Playback, library, and lyrics commands</summary>

| Command | What it does |
| --- | --- |
| `make ctl ARGS="devices"` | Shows the output device's rates and physical formats |
| `make ctl ARGS="play <file>..."` | Plays files as a queue outside the sandbox and prints the signal path. Options: `--seconds N`, `--seek S`, `--device NAME`, `--hog`, `--repeat off\|all\|one`, `--shuffle`, `--dsp`, `--eq PRESET`, `--gain DB`, `--crossfade S` (add `--no-beats` for a plain fade), `--app-volume V` (0–1), `--lyrics` (prints each synced line as the player reaches it; `--lyrics-offset MS` shifts them) |
| `make ctl ARGS="lyrics [--online] <file>"` | Shows a file's lyrics (sidecar `.lrc` or tags) and where they came from; `--online` asks LRCLIB, NetEase Cloud Music, then Lyrics.ovh when it has none (`--provider lrclib\|netease\|lyricsOvh`, repeatable, picks and orders them) |
| `make ctl ARGS="volume [0-1]"` | Reads or sets the default output device's own volume |
| `make ctl ARGS="library scan <folder>... [--no-artwork]"` | Scans a folder into a scratch library (`$TMPDIR/miniampctl`, or `--db PATH`) and reports scan time and the longest main-actor stall. Also `library search <words>`, `library watch` (follows file changes live), `library stats`, `library browse` (query timings), `library autoplay <words>` (preview recommendations), `library history` (the last 50 plays), and `library recap [YEAR]` (listening stats), `library duplicates [--sound]`, `library backup <file>` and `library restore <file>` |
| `make ctl ARGS="fingerprint <file> [<other>]"` | A file's Chromaprint fingerprint, or how alike two files sound |

</details>

### Discord Rich Presence (optional development build)

Quit MiniAmp before switching builds. Both `make install` and `make install DISCORD=1` replace `/Applications/miniamp.app` and use the same sandbox, library, preferences and widget. The Discord build bundles an unsandboxed XPC service to reach Discord Desktop's local socket. It starts when sharing is enabled. Run `make install` again to remove the service and the Discord settings tab.

Start Discord Desktop and open MiniAmp. In Settings → Discord, enable sharing and play a tagged song. Check Discord's activity privacy settings if friends can't see it. The member list shows `artist - title` or just the title when the artist is missing. Discord may shorten long lines. Discord controls the progress display and animated bars. The app uses MiniAmp's public application ID. The default logo uses the Rich Presence asset `miniamp`.

Sharing starts off. While playing, the app sends the title, artist, album and timing to Discord. It skips files without title tags and clears the activity on pause or stop. Optional cover lookup sends artist and album to Apple's iTunes Search API and gives Discord a public image URL for exact matches. Local artwork, filenames and audio stay private. Discord preferences are excluded from library backups.

### Benchmarks

| Command | What it measures |
| --- | --- |
| `make library-bench` | Generates 10,000 tracks by default (`TRACKS=N`), scans twice against the same database, then removes the temporary library and database |
| `make bench`   | Measures CPU, energy impact, wakeups, and memory while playing silent files in each format (`SECS=N` per case, default 30). Quit miniamp first |
| `make app-bench` | The same for the app: idle, then playing with Up Next, Lyrics, the inspector closed, and the visualizer, on a scratch library in its container (`SECS=N`, `CONFIG=Release`). Needs the screen on: a covered window or a locked screen draws nothing. Quit miniamp first |

See the [benchmark reports](docs/benchmarks/README.md) for playback, UI and library measurements and reproduction steps.

XcodeGen generates both projects. Edit `project.yml` for shared settings and run `make project` for `MiniAmp.xcodeproj`. The optional build adds `project-discord.yml`. Run `make discord-project` for `MiniAmpPresence.xcodeproj` or `make discord-app` to build it without installing.

## Layout

```
App/Sources/
  Application/            Entry point, app state, commands, preferences and window navigation
  Features/               Library, Player, NowPlaying, Lyrics, Visualizer and Settings
  DesignSystem/           Reusable SwiftUI components, artwork and surfaces
  Integrations/           System Now Playing, widget publishing and optional Discord presence
  Support/                Formatting, window visibility and hang logging
DiscordService/           Optional XPC service for Discord Desktop
Shared/                   Theme, now-playing snapshot and playback intents shared with the widget
Widget/                   Now Playing widget (WidgetKit extension)
Packages/MiniAmpKit/      Playback, library, database, CLI and tests
  Sources/TagLibBridge    C++ shim with a C API over TagLib, which is built from source with it (vendor/; see VENDORED.txt)
  Sources/CEBUR128        libebur128 (EBU R128 loudness), vendored unmodified
  Sources/CChromaprint    Chromaprint (audio fingerprints, for duplicates), vendored unmodified; see VENDORED.txt
  Sources/CDSD            DSD playback's inner loops (DoP packing, the PCM filter), optimized in Debug too
  Sources/MiniAmpKit/
    Audio/                Core Audio: devices, the hardware output (and its tap for the visualizer), format selection, DSD files
    Playback/             Player, queue, gapless scheduling, crossfade, the spectrum analyser, DSP mode and EQ, sleep timer, play history
    Database/             Database setup, migrations, records and backup
    Library/              Browsing, queries, folder management and cloud files
    Scanning/             Library scanner and folder watcher
    Metadata/             Tag reading and writing, artist credits and legacy text
    Analysis/             Fingerprints, duplicates, loudness and ReplayGain
    Artwork/              Artwork cache and tint extraction
    Playlists/            Playlists, smart rules, M3U8 and autoplay
    History/              Play records and listening statistics
    Lyrics/               Lyrics lookup, parsing and editing
    Support/              Small shared extensions
  Sources/miniampctl      Developer CLI for devices, playback and library operations
  Tests/MiniAmpKitTests/  Tests grouped by domain, shared helpers in Support/ and resources in Fixtures/
project.yml               XcodeGen spec for the app and widget
project-discord.yml       Extends project.yml with the Discord service and DISCORD flag
scripts/                  benchmarks/, fixtures/, checks/ and development/
```

## Known limitations

<details>
<summary>Signing, compatibility, playback, lyrics, and library backups</summary>

- Builds are signed ad hoc, with no team. Hardened runtime is on in `project.yml`, but Xcode only applies it when signing with a real identity, so set a team (and a Developer ID to distribute) to get a hardened, notarizable app.
- The minimum is macOS 15. Only macOS 27 has been run; on earlier systems the engine uses the older `AVAudioEngine` calls (`play()`, `connect`, `outputNode.audioUnit`) in place of their macOS 27 replacements.
- Tracks only join gaplessly when they share a format (sample rate and channel count). Otherwise, if the device stays at the same rate (a fixed-rate device such as a Bluetooth speaker, or a file it resamples), the next track starts on the running output after a few milliseconds of silence. If the device has to change rate, the switch takes about half a second.
- `AVAudioPlayerNode.playAudio()` waits on the main thread for the device's first I/O cycle. Normally that's milliseconds, but a device that never starts can block for up to about 5 seconds.
- Switching between bit-perfect and DSP mode while playing restarts the track where it was, which takes about half a second.
- In ReplayGain track mode, a gapless change to a track with a different gain switches the gain when the player sees the boundary, a few milliseconds into the new track.
- A sidecar `.lrc` is only found for songs inside a library folder: the sandbox doesn't let the app read files beside one opened with Open….
- Synced lyrics follow the audio as it's rendered, not as it's heard, so on a device with a lot of latency (Bluetooth) they come a little early. They don't measure it: set a delay in Settings › Lyrics (all songs), or nudge one song in Lyrics.
- Looking up lyrics online is off by default. With it on, or when you search for a song from the Lyrics pane, the song's title, artist, album, and duration go to each provider that's on (Settings › Lyrics), in order, until one has them: lrclib.net, music.163.com (NetEase Cloud Music, through the unofficial API its web player uses, so it may change without notice), and api.lyrics.ovh (plain lyrics only). Only LRCLIB is on until you turn the others on.
- A backup restores fully on the Mac it was made on. On another Mac the music folders need adding again: the sandbox's folder permissions are tied to the Mac that granted them. Cover thumbnails aren't in a backup; the next scan makes any that are missing.
- Romanized lyrics use the system's readings for Japanese and Chinese, and transliteration for other scripts, so Korean comes out letter by letter ("salanghae") rather than in Revised Romanization ("saranghae"). Translation uses Apple's on-device Translation; the first time, macOS asks to download the languages.
- The widget gets what's playing through an app group shared with the app, named after the signing team (`<Team ID>.dev.miniamp`). The project signs ad-hoc unless told otherwise, and macOS doesn't let an ad-hoc app write to the group, so the widget stays on "Not Playing". To sign with your team, put `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY = Apple Development` in a `Local.xcconfig` (git-ignored; see `Signing.xcconfig`). A free Personal Team will do. Your keychain needs Apple's "WWDR G3" intermediate certificate (apple.com/certificateauthority) for the signing certificate to be valid.
- Duplicates by sound compare fingerprints of each song's first two minutes, so a song that differs only later on (an extended version) still matches. Finding matches in a 10,000-song library takes a few seconds, each time the By Sound list loads. Songs shorter than a few seconds can't be fingerprinted.
- Crossfade works in DSP mode, between songs with the same sample rate and channel count; other pairs join as they would without it. It doesn't stretch tempos, so beats a few BPM apart drift a little over a long fade. A change to it applies from the next song scheduled, and a song you seek within its last seven seconds plays to its end without one.
- DSD as DoP is a setting, off by default, because a DAC can't be asked whether it takes DoP: one that doesn't plays it as noise. DoP is only used in bit-perfect mode on a device that runs at the DoP rate (176.4 kHz for DSD64) with 24-bit samples, and miniamp's volume doesn't apply. Everywhere else DSD is converted to 88.2 kHz PCM at DSD's own scale, so it plays about 6 dB quieter than a PCM master of the same recording. DST-compressed DFF files aren't supported.
- There are two volumes. The slider in the player bar is miniamp's own, as in Apple Music: below 100% it scales the samples, so playback isn't bit-perfect (the quality icon says so). The device's volume, under the output menu, changes the hardware level and keeps the samples intact.

</details>

## License

MiniAmp’s own code is available under the [MIT License](LICENSE). Dependencies retain their own licenses. See the [third-party notices](THIRD_PARTY_NOTICES.md).
