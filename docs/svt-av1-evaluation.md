# SVT-AV1 evaluation (ALL-43)

Decision, 2026-12-03: defer shipping SVT-AV1. No app-facing AV1 output
preset exists. Keep the existing libaom encoder for callers using host-owned
plans; retain dav1d for decoding. Revisit when an archival/export requirement
defines quality, speed and device constraints.

A macOS arm64 pilot used the original 160x90 package fixture, first four
seconds, a requested 300,000 bit/s, software encoders and four worker threads.
The bridge used pinned FFmpeg 9.1/libaom 3.15.3 with its current defaults;
the host FFmpeg 9.1 used SVT-AV1 preset 6 with lp=4. VMAF was measured by
the host FFmpeg libvmaf filter against the same decoded source.

| Encoder | Elapsed seconds | File bytes | VMAF |
|---|---:|---:|---:|
| libaom-av1 | 8.519 | 97,440 | 98.284239 |
| libsvtav1 | 0.058 | 58,384 | 94.813694 |

These are different encoder presets on a tiny synthetic clip. Equal requested
bitrate does **not** give equal actual bitrate on this short one-pass input.
The numbers show a speed/quality tradeoff worth investigating if AV1 output is
needed; they do not establish a production compression ranking. No mobile
power, HDR encoding or bundled-library size claims follow from this pilot.
No SVT library was added to shipped dependencies, so its shipped size increment
is zero. No existing AV1 encoder or preset was removed.

Reproduce with `tool/benchmark_av1.py --bridge /absolute/path/to/bridge
--input test/fixtures/test_video.mp4 --output-dir /tmp/new-output-dir`.
Raw measurement metadata is in `svt-av1-pilot.json`. The FFmpeg executable
is used by this development benchmark only; app processing remains in process.
