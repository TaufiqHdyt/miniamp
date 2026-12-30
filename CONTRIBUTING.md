# Contributing to MiniAmp

Use [GitHub Issues](https://github.com/TaufiqHdyt/miniamp/issues) for bugs and feature requests. For a bug, include your macOS version, MiniAmp version or commit, steps to reproduce, and what you expected. For playback problems, include the file format, sample rate, output device, and playback mode if relevant. Review logs and screenshots for personal paths and music library data before attaching them. Use the [security policy](SECURITY.md) to report vulnerabilities privately.

## Making a change

1. Fork the repository and create a branch for your change.
2. Follow the [source setup](README.md#build-and-run-from-source), then run `make test` and `make build` before opening a pull request.
3. In the pull request, describe the behavior you changed and how you verified it. For visible changes, include a screenshot if it helps explain the result.

Edit `project.yml` when changing project settings. `make project` regenerates the Xcode project. Use `make fixtures` to create synthetic audio for local playback checks.

See [Where to put a change](docs/architecture/README.md) for source and test locations.
