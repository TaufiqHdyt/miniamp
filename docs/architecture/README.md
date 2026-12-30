# Where to put a change

Use the [repository layout](../../README.md#layout) to find the existing owner. Directories inside a Swift target organize its files. They do not enforce access boundaries.

## App and widget

- Put window navigation and app-wide coordination in `App/Sources/Application/`.
- Keep views and interaction code beside their feature in `App/Sources/Features/`. For example, a track table column belongs in `Library/Tracks/`.
- Put reusable app controls in `DesignSystem/`. Use `Shared/` for code compiled by both the app and widget, including theme tokens and the now-playing snapshot.
- Keep system publishing in `Integrations/`. The app writes the snapshot through `WidgetPublisher` and the widget renders it.

Run `make check-artwork` after changing Now Playing artwork. For the optional Discord build, keep playback updates and cover lookup in `App/Sources/Integrations/Discord/`. The XPC entry point in `DiscordService/main.swift` uses `DiscordIPC.swift` to reach Discord Desktop. Run `make check-discord` for the socket protocol and `make discord-app` to verify the embedded service builds and signs.

## MiniAmpKit

Put reusable behavior under `Packages/MiniAmpKit/Sources/MiniAmpKit/`. For example, a new tag can involve reading and writing in `Metadata/`, persistence in `Database/`, queries in `Library/` and presentation in the app. Keep SwiftUI out of these package changes.

Add tests under the corresponding domain in `Tests/MiniAmpKitTests/`. Shared test helpers live in `Support/`. Keep bundled test data under `Fixtures/`, which SwiftPM copies as a resource.

### Library and playback

- `Library.swift` owns folder access, observation and scan requests. Put async reads in `Library+Queries.swift` and playlist commands in `Library+Playlists.swift`. The underlying database queries live in `LibraryQueries` and its extensions.
- `LibraryScanner.swift` matches files to existing tracks and coordinates batches. Its `+Files`, `+Reading` and `+Writing` extensions handle enumeration, parallel metadata and artwork reads, and database changes respectively. Keep the artwork memo scoped to one scan.
- `Player.swift` owns transport, queue state and the playback clock. Use `Player+Engine` for engine setup, `Player+DSP` for gain and equalization, `Player+Crossfade` for preparing and scheduling fades, and `Player+Transitions` for preloading and advancing tracks. Both the clock and completion callbacks can report a track boundary.

For scanner changes, compare cold and unchanged scans with `make library-bench`. For playback changes, run `make bench` and `WAVEFORM=1 make app-bench` separately. Record the output device, sample rates, build configuration and sample duration with the results. Silent runs measure resource use. Verify transitions separately with the gapless and crossfade tests.

## Moving files

Use `git mv` and check references in scripts, the Makefile and documentation. Keep file moves separate from behavior changes. Run `make test` and `make build` from the repository root. The build regenerates the Xcode project from `project.yml`.
