# FFmpeg processing extensions: implementation and acceptance

Updated 2026-12-04 (Australia/Sydney). The implementation is ready for review;
remaining release/device gates are listed explicitly below.

The user confirmed on 2026-12-04 that real P7 MEL/FEL samples, the three
real-series datasets and an Android TV box are not available. Those missing
acceptance inputs are recorded on the existing feature cards; synthetic tests
are not substituted for the missing real-content/device acceptance.

## Implemented

| Issue | Behavior |
|---|---|
| ALL-37 | Controlled subtitle extraction; UTF-8 mov_text→SRT; SRT/ASS/WebVTT copy; PGS→SUP; DVD .sub/.idx ZIP; ASS font attachments retained in MKS; forced/default/language/title; artifact text access for translation/comparison |
| ALL-38 | P7-only, stream-copy HDR10 base-layer MP4; dovi_split removes EL/RPU; hvc1 tag; DV configuration removed; loss warning in plan, task card and MP4 comment; P5/P8 refused |
| ALL-40 | Fixed PQ/HLG→linear float→Hable→BT.709 graph for screenshots and mobile720p; explicit RGB conversion matrix; P5 refused; filter availability probed |
| ALL-41 | Chromaprint/KissFFT; audio-only bounded extraction; versioned local cache; explicit 2–24 episode season batches; shifted-repeat matching with low-entropy rejection; progress/cancel; persisted/manual-correction precedence; user-operated player skip button |
| ALL-42 | Static and six-second/2-fps animated WebP; bounded size/dimensions; rotation; new JPEG artwork converted only when WebP is smaller; old JPEG cache and transparent PNG retained |
| ALL-43 | Evaluation completed; defer shipping SVT-AV1 because no AV1 product preset exists; retain libaom encoding and dav1d decoding. See svt-av1-evaluation.md |

Dependencies are pinned by URL/SHA-256 in tool/codec-deps.tsv. Original license
texts and source inventories are included. New BUILDINFO output includes the
pinned dependency manifest. Dependency cache keys now include complete nested
case recipes, so platform link fixes cannot silently reuse stale archives.

## Executed checks

- Package: all 37 tests passed in an isolated review checkout containing only
  this task’s changes. Package static analysis: no issues.
- App: all 28 related tests passed in an isolated review checkout (media tasks,
  artwork cache/pipeline, subtitle text access, three synthetic seasons, concurrent
  correction/storage, player interaction and tool labels). Cover timing is checked
  against the supported preferred format, retaining JPEG fallback. Static analysis
  of affected application paths: no issues.
- macOS arm64: real FFmpeg 9.1/dependency/bridge build and native Flutter tests.
- Pixel 9 arm64: separate native runner, without installing an app: 9/9 passed.
- iPhone 17 Pro simulator, iOS 26.5 arm64: separate native runner: 9/9 passed.
- Linux arm64: isolated Ubuntu-based container build and native runner: 9/9 passed.

The native runner covers static/animated WebP, PQ/HLG screenshots, PQ H.264
transcoding, mov_text extraction, PGS, VobSub and fingerprint extraction.
It is development tooling; the application does not launch FFmpeg executables.

Single-trial wall times below include a 10 ms job polling interval and are
small-fixture smoke timings, not production performance/power claims:

| Case | Pixel 9 | iPhone simulator | Linux arm64 container |
|---|---:|---:|---:|
| static WebP | 0.092 s | 0.035 s | 0.021 s |
| animated WebP | 0.260 s | 0.060 s | 0.030 s |
| PQ screenshot | 0.176 s | 0.041 s | 0.021 s |
| HLG screenshot | 0.164 s | 0.040 s | 0.026 s |
| 0.5 s software H.264 transcode | 1.048 s | 0.194 s | 0.081 s |
| 24 s audio fingerprint | 0.122 s | 0.039 s | 0.029 s |

Additional evidence:

- VobSub: all 29 exported packet SHA-256 hashes and timestamps matched the
  original subtitle-only fixture; every IDX offset pointed to an MPEG pack header.
- ASS: styles, final cue and cue timestamps retained; font attachment stream retained.
- PQ/HLG transcodes re-probed as H.264/BT.709 SDR and screenshots decoded successfully.
- Synthetic P7 transport: EL marker removed, DV configuration removed, and decoded
  base-layer screenshot bytes identical to the original HDR10 source. This is
  not a compliant MEL/FEL test clip and is clearly labeled as such.
- Three original synthetic seasons: differing cold-open offsets, repeated intro/
  outro detection, low-entropy/unrelated rejection, cache, cancellation and durable
  corrections tested. Concurrent detection cannot overwrite a manual correction.
- Same-frame image comparison: JPEG Q=3 versus WebP quality=75. WebP was
  338/3918/4170 bytes versus JPEG 925/11000/11738 bytes for the three synthetic
  inputs. SSIM against the same mapped PNG output is recorded in
  static-image-comparison.json. The quality settings are different; these data
  do not establish equal perceptual quality for arbitrary posters or films.

## Remaining acceptance/release gates

- Real P7 MEL and FEL samples, each on libVLC, iOS system playback and an Android
  TV box. No compliant P8.1 claim is made; the current preset emits HDR10 only.
- Three real TV series including cold openings and intro-length changes: measured
  accuracy/false positives, boundary quality, background power/time.
- Physical SDR/HDR reference judgment and scrolling performance with realistic
  artwork/preview collections; full app/package size deltas.
- Jenkins coverage for all Apple slices, all three Android ABIs, Linux x86_64 and
  Windows; new immutable native SDK cohort and App native-sdk.lock.json update.
- The Windows worker was confirmed online. Existing native-sdk CI producers
  include a `Publish immutable SDK` stage; they are not a build-only verification
  entry point. They have not been triggered for these unreviewed local edits.

The shared workspace contains another native-format task. Native verification
used /tmp/opx-ffmpeg-extension-build to avoid concurrent cache deletion. That
copy retained its libmikmod integration with a local missing-header include;
this is not claimed as an unmodified-tree release/CI build. An isolated review
change excludes that separate work.

ALL-36 and ALL-39 were already Done and have not been reimplemented. ALL-43 is
Done as an evaluation/deferral decision. Other feature cards remain pending
acceptance until their outstanding gates have evidence.
