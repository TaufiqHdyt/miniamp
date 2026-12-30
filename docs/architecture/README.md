# Where to put a change

Use the [repository layout](../../README.md#layout) to find the existing owner. Directories inside a Swift target organize its files. They do not enforce access boundaries.

## App and widget

- Put window navigation and app-wide coordination in `App/Sources/Application/`.
- Keep views and interaction code beside their feature in `App/Sources/Features/`. For example, a track table column belongs in `Library/Tracks/`.
- Put reusable app controls in `DesignSystem/`. Use `Shared/` for code compiled by both the app and widget, including theme tokens and the now-playing snapshot.
- Keep system publishing in `Integrations/`. The app writes the snapshot through `WidgetPublisher` and the widget renders it.

## MiniAmpKit

Put reusable behavior under `Packages/MiniAmpKit/Sources/MiniAmpKit/`. For example, a new tag can involve reading and writing in `Metadata/`, persistence in `Database/`, queries in `Library/` and presentation in the app. Keep SwiftUI out of these package changes.

Add tests under the corresponding domain in `Tests/MiniAmpKitTests/`. Shared test helpers live in `Support/`. Keep bundled test data under `Fixtures/`, which SwiftPM copies as a resource.

## Moving files

Use `git mv` and check references in scripts, the Makefile and documentation. Keep file moves separate from behavior changes. Run `make test` and `make build` from the repository root. The build regenerates the Xcode project from `project.yml`.
