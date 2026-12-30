# MiniAmp benchmarks

The [November 2026 baseline](baseline-2026-11-18.txt) includes playback, the UI redesign and follow-up measurements. Signing, fixtures and layouts varied across those runs.

## Refactor runs · 30 December 2026

Each report contains the playback and app measurements taken before committing the corresponding change.

| Report | Change | Source |
|---|---|---|
| [M12](m12.txt) | Repository organization | [#75](https://github.com/TaufiqHdyt/miniamp/pull/75) · `dca0000` |
| [M13](m13.txt) | UI maintainability | [#76](https://github.com/TaufiqHdyt/miniamp/pull/76) · `cf72cd5` |
| [M14](m14.txt) | Core maintainability | [#77](https://github.com/TaufiqHdyt/miniamp/pull/77) · `e7ab4ad` |

The tables compare average process CPU and peak sampled memory. The reports also include average energy impact, wakeups per second and, for playback, Core Audio daemon CPU. The playback idle row measures the benchmark shell. Each case ran once for 30 seconds. The scripts sampled macOS `top` once per second and discarded the first CPU sample.

Resampling 192 kHz FLAC to 96 kHz used the most playback CPU in all three runs. Synced lyrics used the most app CPU. DSD128 rose from 2.14% in M13 to 3.31% in M14. Single runs cannot establish whether a code change caused a difference.

### Playback · Release

| Case | M12 CPU | M13 CPU | M14 CPU | M12 MB | M13 MB | M14 MB |
|---|---:|---:|---:|---:|---:|---:|
| idle (no playback) | 0.00% | 0.00% | 0.00% | 1.4 | 1.4 | 1.4 |
| FLAC 44.1/16 | 0.96% | 0.54% | 0.79% | 6.6 | 6.8 | 6.8 |
| FLAC 44.1/16 mono | 0.93% | 0.52% | 0.99% | 6.6 | 6.6 | 6.6 |
| FLAC 96/24 | 0.85% | 0.72% | 0.98% | 6.7 | 7.3 | 6.7 |
| FLAC 192/24 (SRC→96) | 8.83% | 7.63% | 8.75% | 7.4 | 7.4 | 8.4 |
| ALAC 88.2/24 | 0.91% | 0.79% | 0.94% | 6.7 | 7.3 | 7.2 |
| AAC 48 | 1.00% | 0.66% | 1.05% | 6.7 | 6.7 | 6.6 |
| MP3 44.1 | 1.14% | 0.72% | 1.25% | 6.5 | 6.7 | 6.7 |
| FLAC 96/24 hog | 0.88% | 0.84% | 0.84% | 6.7 | 6.9 | 7.0 |
| FLAC 96/24 DSP | 0.87% | 0.78% | 0.94% | 6.8 | 7.2 | 6.8 |
| DSD64 → PCM 88.2 | 1.72% | 1.30% | 2.19% | 6.4 | 6.5 | 6.4 |
| DSD128 → PCM 88.2 | 2.66% | 2.14% | 3.31% | 6.5 | 6.6 | 6.5 |
| DSD64 → PCM, DSP | 1.69% | 1.49% | 1.66% | 6.4 | 7.0 | 6.9 |

### App · Debug

| Case | M12 CPU | M13 CPU | M14 CPU | M12 MB | M13 MB | M14 MB |
|---|---:|---:|---:|---:|---:|---:|
| idle, window open | 0.97% | 0.01% | 0.04% | 60.0 | 55.0 | 54.0 |
| playing 96/24, Up Next | 1.29% | 0.73% | 1.60% | 66.0 | 63.0 | 62.0 |
| playing 96/24, Up Next closed | 1.61% | 0.75% | 0.74% | 69.0 | 72.0 | 72.0 |
| playing 96/24, lyrics (synced) | 4.71% | 4.01% | 4.21% | 67.0 | 65.0 | 65.0 |
| playing 96/24, visualizer | 0.75% | 1.27% | 1.65% | 64.0 | 64.0 | 61.0 |
| playing 96/24, waveform | 1.03% | 0.73% | 0.72% | 63.0 | 66.0 | 54.0 |

### M14 library and hardware checks

The [library report](m14-library.txt) includes both scan passes, browse timings and a separate nine-track backup and restore. The 10,000-track cold scan took 3.73 s with a 26 ms maximum main-actor stall. The unchanged scan took 0.73 s with a 5 ms maximum stall and zero tag rereads. Listing all songs took 36.6–40.8 ms depending on sort order.

The [output report](m14-output.txt) records playback through External Headphones. With two 10-second stereo PCM files at 44.1 kHz and app volume at zero, the second track started at 10.20 s normally and 8.09 s with Rock EQ and a two-second crossfade. The M12 and M14 checks also confirmed 192 kHz FLAC playback at 96 kHz. These checks measured timing and format selection. They did not test audible quality or physical device disconnection.

## Reproduce the measurements

From the repository root on macOS, quit MiniAmp and run the benchmarks separately. Keep the app visible and the screen awake. The playback script includes an exclusive device access case. The app script launches a fresh scratch library for each case and uses silent 96 kHz/24-bit FLAC with synchronized lyrics.

```sh
scratch=$(mktemp -d)
BENCH_DIR="$scratch/music" SECS=30 make bench
WAVEFORM=1 CONFIG=Debug SECS=30 caffeinate -di make app-bench
```

Use the Release CLI built by the playback benchmark for the M14 library checks. Run both scans against the same scratch database. Browse timings are medians of five runs.

```sh
ctl=Packages/MiniAmpKit/.build/release/miniampctl
scripts/fixtures/make-library.py 10000 "$scratch/library"
"$ctl" library scan "$scratch/library" --db "$scratch/large.sqlite"
"$ctl" library scan "$scratch/library" --db "$scratch/large.sqlite"
"$ctl" library browse --db "$scratch/large.sqlite"

"$ctl" library scan "$scratch/music" --db "$scratch/small.sqlite"
"$ctl" library scan "$scratch/music" --db "$scratch/small.sqlite"
"$ctl" library search tone --db "$scratch/small.sqlite"
"$ctl" library browse --db "$scratch/small.sqlite"
"$ctl" library backup "$scratch/backup.sqlite" --db "$scratch/small.sqlite"
"$ctl" library restore "$scratch/backup.sqlite" --db "$scratch/restored.sqlite"
"$ctl" library stats --db "$scratch/restored.sqlite"
```

Generate two 10-second stereo 44.1 kHz/16-bit PCM tones in the scratch directory. Keep app volume at zero for both transition runs.

```sh
python3 - "$scratch" <<'PYTHON'
import math
import struct
import sys
import wave

for hz in (330, 440):
    with wave.open(f"{sys.argv[1]}/{hz}.wav", "wb") as output:
        output.setparams((2, 2, 44100, 0, "NONE", "not compressed"))
        samples = (int(2000 * math.sin(2 * math.pi * hz * i / 44100)) for i in range(44100))
        output.writeframes(b"".join(struct.pack("<hh", s, s) for s in samples) * 10)
PYTHON

"$ctl" devices
"$ctl" play --app-volume 0 --seconds 13 "$scratch/330.wav" "$scratch/440.wav"
"$ctl" play --app-volume 0 --seconds 13 --crossfade 2 --no-beats --eq Rock "$scratch/330.wav" "$scratch/440.wav"
"$ctl" play --seconds 3 "$scratch/music/tone-192k-24.flac"
```
