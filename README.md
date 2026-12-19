# openplayx_ffmpeg

OpenPlayX's in-process FFmpeg media processing package (Flutter FFI plugin).

Public repository: [openplayx/package-ffmpeg](https://github.com/openplayx/package-ffmpeg).
The Dart package name remains `openplayx_ffmpeg`. Clone into `ffmpeg-package`
next to the app to preserve its existing pubspec path and CI checkout name:

```sh
git clone https://github.com/openplayx/package-ffmpeg.git ffmpeg-package
```

```
Dart (MediaProcessor) → dart:ffi → opx_media_* C ABI (src/opx_media.c)
                      → libavformat / libavcodec / libswscale / libswresample
```

It never runs the `ffmpeg`/`ffprobe` programs, a child process, a shell or a command string. Probing and planning use the library APIs directly.

## App-facing API

```dart
final processor = MediaProcessor();            // one per process; jobs run one at a time
final caps = await processor.capabilities();   // encoders that really open on this device
final probe = await processor.probe(input);    // bounded, runs on a worker isolate
final plan = MediaPlanner.plan(MediaPreset.mobile720p, probe, caps, const PlanRequest());
final job = processor.submit(plan, input: input, output: '/app/artifacts/x.mp4');
job.progress.listen(...);                      // queued → preparing → running → finalizing → …
job.cancel();                                  // cooperative; reports `cancelling` until it stops
final result = await job.done;                 // validated output, or a MediaErrorCode
```

- **Inputs:** an absolute local path, or a loopback `http://127.0.0.1:<port>/…` URL owned by the host (for example the app's stream gateway). Any other URL, relative path or protocol is refused natively. Every secondary open (playlists, references, nested protocols) is blocked by a guarded `io_open`.
- **Outputs:** written to `<output>.part`, re-probed, then renamed. An existing file is never overwritten. Failed or cancelled jobs delete the partial file.
- **Presets** (`lib/src/presets.dart`): `video.mobile.720p`, `video.remux.mp4`, `audio.extract.original`, `audio.speech.wav`, `image.preview`. These are host-defined plans; no free FFmpeg options are accepted. Incompatible inputs fail with a short reason (`hdr_not_supported`, `audio_not_mp4_compatible:pcm_s16le`, …). They are never re-encoded or dropped silently.
- **Hardware:** H.264 uses `h264_videotoolbox` (Apple) or `h264_mediacodec` (Android) when it actually opens on the device. Software encoding prefers `libx264`, with MPEG-4 Part 2 retained as a fallback for older builds.

### Extended processing presets

`subtitle.extract` preserves SRT/ASS/WebVTT and exports PGS as SUP. mov_text
is decoded to UTF-8 SRT. DVD bitmap subtitles are copied into a ZIP containing
the matching `subtitles.sub` and `subtitles.idx` (palette, timestamps and pack
offsets); extract both together. ASS with font attachments and DVB subtitles
use a Matroska subtitle bundle, preserving the original attachment bytes.
The probe exposes language, title, default and forced dispositions.

PQ/HLG screenshots and `video.mobile.720p` use a fixed
zscale → linear float RGB → Hable tonemap → BT.709 graph. DV Profile 5 remains
incompatible. `capabilities().hdrToneMapping` reflects the installed filters.

`video.remux.dv-compatible` accepts HEVC DV Profile 7 only and copies its HDR10
base layer into an hvc1 MP4 using dovi_split. The enhancement layer and DV RPU
are discarded; the plan reports a warning because FEL information is lost.
This output is HDR10, without a claim of conversion to compliant DV 8.1.

`image.preview.webp` writes a static WebP. `image.animated-preview` samples three
two-second excerpts near 20/50/80% of the source, at 2 fps, fitting a 320-pixel
long edge and 180-pixel short edge. It honors quarter-turn rotation, tone-maps
HDR, is cancellable and refuses output above 2 MiB. `time` is ignored for this
fixed sampling preset; the source must have a known positive duration.

`audio.fingerprint` decodes only the selected audio, limits each request to ten
minutes and emits raw Chromaprint TEST2 little-endian words. The Dart matcher
uses the exact 1365/11025-second hop, rejects low-entropy/silent matches and
returns approximate intervals and similarity scores, not calibrated probabilities.
The app compares explicit season batches locally, caches versioned fingerprints,
retains manual corrections and displays a user-operated skip button.

Cross-platform release and physical-device acceptance are recorded in
`docs/ffmpeg-extensions-verification.md`. Preset availability is based on actual
build capabilities; existing SDK locks must be regenerated before app packaging
can ship new native features.

## Building FFmpeg

`bash tool/build_ffmpeg.sh <target>` builds the pinned FFmpeg **9.1** (sha256 checked) as **GPL** shared libraries into `third_party/ffmpeg/<target>` (git-ignored). It is the app's **one FFmpeg**: the processing bridge here and playback through libmpv ([package-media](https://github.com/openplayx/package-media)) link the same libraries, so the build enables every demuxer, decoder, parser, bitstream filter, protocol and filter, plus the encoders and muxers of the processing presets. It first cross-builds the external dependencies for the same target with `tool/build_codec_deps.sh`. Install CMake, pkg-config and the platform compiler/SDK before building. Downloaded source archives and their SHA-256 checksums are pinned in `tool/codec-deps.tsv`; host-installed codec libraries are not used.

The expanded build covers the explicitly enabled codec formats in [allenzhang61/build](https://github.com/allenzhang61/build/blob/master/ffmpeg/build.sh):

| Format | Decode | Encode |
|---|---|---|
| H.264 | FFmpeg native | x264; Apple/Android hardware where available |
| HEVC / H.265 | FFmpeg native | x265 |
| AV1 | dav1d | libaom |
| VP8 / VP9 | FFmpeg native | libvpx |
| AAC | FFmpeg native | FFmpeg native (no nonfree FDK dependency) |
| MP3 | FFmpeg native | LAME |
| Opus | FFmpeg native | libopus |

For playback, libopenmpt decodes tracker modules (MOD, XM, IT, S3M, DMF, GDM, ...) and libgme decodes game console music (NSF, GYM, SPC, VGM, GBS, HES, KSS, SAP, AY; no zlib, so no compressed VGZ); both are demuxers, used by libmpv, not by the processing presets.

Existing MPEG-4, MPEG-2, VC-1, WMV, JPEG/PNG, AC3/EAC3, DTS, FLAC, Vorbis, TrueHD, ALAC and PCM support is retained. Added containers include WebM, Ogg/Opus, IVF and DASH. DASH XML parsing is compiled with libxml2; the current bridge still refuses secondary opens, so segmented DASH manifests are **not exposed as a supported input or output operation**. A separate gateway/plan implementation is needed to use them. HTTPS/GnuTLS and ZeroMQ in the desktop Build script are transport/control features, not imported codec formats; the bridge continues to accept only local files and host-owned loopback HTTP. That script's optional VVC libraries are not part of its guaranteed build and are not bundled here.

New encoders are reported by `capabilities()` and usable by host-owned `MediaPlan`s; the existing user-facing presets are unchanged except for the H.264 software fallback. Compiled codecs do not automatically add new UI presets.

`BUILDINFO` records the configure line. `BUILD_FINGERPRINT` hashes the target, build recipes and pinned dependency manifest; every build entry point checks it so changing codec support rebuilds stale libraries automatically. Set `OPX_FFMPEG_FORCE_REBUILD=1` to force the FFmpeg build; remove `third_party/deps/<target>/BUILD_FINGERPRINT` to force dependency rebuilding.

Windows builds explicitly enable D3D11VA decoding for libmpv and fail configuration if H.264 D3D11VA is unavailable. Regenerate the Windows native SDK and update the app's SDK lock to ship the rebuilt libraries.

| Platform | How it links |
|---|---|
| macOS / iOS / tvOS | `tool/ensure_ffmpeg_apple.sh <platform>` (run by the podspec at `pod install`) builds every slice and `tool/make_apple_frameworks.sh` wraps the shared libraries as xcframeworks (`<platform>/Frameworks/Av*.xcframework`, `@rpath` install names) that the podspec vendors. Only `opx_media_*` is exported from the bridge; package-libvlc builds VLCKit against these same frameworks. |
| Android | Shared libraries with unversioned sonames, staged into `third_party/ffmpeg/jniLibs/<abi>` and packaged by `android/build.gradle`; `src/CMakeLists.txt` links them. Needs `ANDROID_NDK_HOME`. |
| Linux | Shared libraries (`$ORIGIN` runpath); real files named by soname are staged in `<prefix>/bundle` and bundled into the app's `lib/` with the bridge. Without a build, `opx_media_stub.c` is compiled and capabilities report `available: false`. |
| Windows | Links MinGW-built FFmpeg DLLs via import libraries; dependency archives are statically linked into those DLLs. Requires MSYS2 make, CMake, pkg-config and MinGW-w64. |

Verified with the shared builds: macOS (host tests; the app's `ffmpeg_bridge_test` and libVLC `playback_test`), Android emulator arm64 (`ffmpeg_bridge_test`), and package-media's libmpv on macOS, iOS simulator, Apple TV simulator, Android emulator and Linux (Ubuntu 24.04 container). Windows keeps its previous DLL build and is not yet verified with the unified configuration (it now also needs meson for dav1d).

## Tests

```sh
tool/build_host_lib.sh   # build/host/libopenplayx_ffmpeg.{dylib,so}
flutter test             # real native probe/snapshot/remux/transcode/cancel tests
```

## License

The expanded FFmpeg combination enables `--enable-gpl` because it links x264/x265. It does **not** enable `--enable-nonfree`; AAC uses FFmpeg's native codec instead of libfdk-aac. The Apple pod metadata identifies the GPL combination. Keep the pinned dependency sources, their license notices, FFmpeg source, `BUILDINFO` and applicable GPL/LGPL texts with your distribution compliance materials. See <https://ffmpeg.org/legal.html> and the individual dependencies' licenses.

## Sources and acknowledgements

See [SOURCES.md](SOURCES.md) for upstream sources, build references, pinned
dependencies and the preserved license texts in [LICENSES/](LICENSES/).

Apple TV: `tvos-arm64` builds for hardware and `tvos-sim-arm64` for the Apple Silicon simulator. The dedicated `tvos/` podspec links the real engine through the FlutterTV embedder; iOS binaries are never reused for tvOS.
