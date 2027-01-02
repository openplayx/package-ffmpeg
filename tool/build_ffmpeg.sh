#!/usr/bin/env bash
# Builds the pinned, feature-trimmed GPL FFmpeg static libraries used by the
# in-process media bridge. Never downloads executables at app runtime and
# never builds ffmpeg/ffprobe programs.
#
#   tool/build_ffmpeg.sh <target>
#
# targets: macos-arm64 macos-x86_64 ios-arm64 ios-sim-arm64
#          android-arm64-v8a android-armeabi-v7a android-x86_64
#          linux-x86_64 linux-arm64
#          windows-x86_64  (MSYS2 bash/make + MinGW-w64 gcc; shared DLLs whose import
#                           libraries the MSVC-built plugin links, so C runtimes
#                           are never mixed inside one module)
#
# Output: third_party/ffmpeg/<target>/{include,lib}  (git-ignored)
set -euo pipefail

FFMPEG_VERSION=9.1
FFMPEG_GIT_URL="${OPX_FFMPEG_GIT_URL:-https://github.com/openplayx/mirror-ffmpeg.git}"
FFMPEG_REVISION=482b953135cb394a4e824930ba814d729145109f

target="${1:?usage: build_ffmpeg.sh <target>}"
# opx:android-only-begin (not part of other targets' SDK recipe, see build's sdk.py)
# Dolby Vision profile 7 and P010 in MediaCodec. It changes only MediaCodec
# files, so the other targets keep their FFmpeg until the next common revision.
case "$target" in android-*) FFMPEG_REVISION=2701c3f88120975ff752bd957c8c8a35d87e18a9 ;; esac
# opx:android-only-end
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/third_party/ffmpeg"
src="$work/src/ffmpeg-git"
prefix="$work/$target"
source "$root/tool/native_sdk_guard.sh"
opx_sdk_only "$prefix/BUILDINFO" "$prefix/BUILD_FINGERPRINT" "$prefix/lib"
mkdir -p "$work/src"
# Plugin hooks and explicit SDK builds can reach this target concurrently.
# Serialize before checking/removing build directories or installed prefixes.
lock="$work/.lock-target-$target"
until mkdir "$lock" 2>/dev/null; do
  holder="$(cat "$lock/pid" 2>/dev/null || true)"
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
    rm -rf "$lock"
    continue
  fi
  sleep 2
done
echo $$ > "$lock/pid"
trap 'rm -rf "$lock"' EXIT
fingerprint="$(bash "$root/tool/build_fingerprint.sh" "$target")"
if [ -f "$prefix/lib/libavformat.a" ] || [ -f "$prefix/lib/libavformat.dylib" ] || [ -f "$prefix/lib/libavformat.so" ] || [ -d "$prefix/bin" ]; then
  if [ -f "$prefix/BUILD_FINGERPRINT" ] && [ "$(cat "$prefix/BUILD_FINGERPRINT")" = "$fingerprint" ] && [ "${OPX_FFMPEG_FORCE_REBUILD:-0}" != 1 ]; then
    echo "FFmpeg $target is current"
    exit 0
  fi
fi
# All external codecs are pinned and built for this target, never discovered
# from the host's Homebrew installation. x264/x265 make this a GPL build;
# libopenmpt (BSD) and libgme (LGPL 2.1+) add tracker and game console music.
bash "$root/tool/build_codec_deps.sh" "$target"
deps="$root/third_party/deps/$target"
export PKG_CONFIG_LIBDIR="$deps/lib/pkgconfig"
export PKG_CONFIG_PATH="$PKG_CONFIG_LIBDIR"

opx_fetch_sha256() {
  local filename="$1" expected="$2" upstream_url="$3" dest="$4"
  if [ ! -f "$dest" ]; then
    local downloaded=0
    if [ -n "${OPX_SOURCE_MIRROR:-}" ]; then
      if curl -fsSL --retry 3 -o "$dest.part" "${OPX_SOURCE_MIRROR%/}/sha256/$expected/$filename"; then
        downloaded=1
      elif [ "${OPX_SOURCE_MIRROR_ONLY:-0}" = 1 ]; then
        rm -f "$dest.part"
        echo "Source mirror miss (OPX_SOURCE_MIRROR_ONLY=1): $filename ($expected)" >&2
        exit 1
      fi
    fi
    if [ "$downloaded" -eq 0 ]; then
      if [ "${OPX_SOURCE_MIRROR_ONLY:-0}" = 1 ]; then
        echo "OPX_SOURCE_MIRROR is required when OPX_SOURCE_MIRROR_ONLY=1" >&2
        exit 1
      fi
      curl -fL --retry 3 -o "$dest.part" "$upstream_url"
    fi
    mv "$dest.part" "$dest"
  fi
  local actual
  actual="$(shasum -a 256 "$dest" 2>/dev/null || sha256sum "$dest")"
  if [ "${actual%% *}" != "$expected" ]; then
    echo "Checksum mismatch for $filename" >&2
    exit 1
  fi
}

if [ ! -d "$src/.git" ]; then
  rm -rf "$src"
  git init -q "$src"
  git -C "$src" remote add origin "$FFMPEG_GIT_URL"
else
  git -C "$src" remote set-url origin "$FFMPEG_GIT_URL"
fi
if ! git -C "$src" cat-file -e "$FFMPEG_REVISION^{commit}" 2>/dev/null; then
  git -C "$src" fetch -q --depth 1 origin "$FFMPEG_REVISION"
fi
if [ "$(git -C "$src" rev-parse HEAD 2>/dev/null || true)" != "$FFMPEG_REVISION" ]; then
  git -C "$src" checkout -q --force --detach "$FFMPEG_REVISION"
  git -C "$src" clean -fdx -q
fi

# One FFmpeg for both users in the app: the media processing bridge
# (src/opx_media.c, presets in lib/src/presets.dart) and playback through
# libmpv (package-media). Playback needs every demuxer, decoder, parser,
# bitstream filter, protocol and filter; processing adds the encoders and
# muxers its presets use. x264/x265 make this a GPL build. AV1 is decoded by
# dav1d; libaom stays for encoding only.
encoders=png,mjpeg,aac,pcm_s16le,mpeg4,libx264,libx265,libaom_av1,libvpx_vp8,libvpx_vp9,libmp3lame,libopus,subrip,ass,ssa,webvtt,mov_text,libwebp,libwebp_anim
muxers=mp4,ipod,matroska,webm,wav,mp3,flac,ogg,opus,ivf,dash,srt,ass,webvtt,sup,mpeg2vob,webp,chromaprint

common=(
  --prefix="$prefix"
  --enable-static --disable-shared --enable-pic
  --disable-programs --disable-doc --disable-debug
  --disable-autodetect --enable-zlib
  --disable-avdevice --disable-indevs --disable-outdevs
  --enable-avfilter
  --enable-gpl --enable-libaom --enable-libdav1d --enable-libx264 --enable-libx265
  --enable-libvpx --enable-libmp3lame --enable-libopus --enable-libxml2
  --enable-libopenmpt --enable-libgme --enable-libmikmod
  --enable-libzimg --enable-libwebp --enable-chromaprint
  --pkg-config-flags=--static
  --enable-network
  --disable-decoder=libaom_av1
  --disable-encoders --enable-encoder="$encoders"
  --disable-muxers --enable-muxer="$muxers"
)
extra=()
case "$target" in
  macos-*|ios-*|tvos-*)
    arch="${target##*-}"
    case "$target" in
      macos-*) sdk=macosx; min="-mmacosx-version-min=12.0" ;;
      tvos-sim-*) sdk=appletvsimulator; min="-target $arch-apple-tvos15.0-simulator" ;;
      tvos-*) sdk=appletvos; min="-target $arch-apple-tvos15.0" ;;
      ios-sim-*) sdk=iphonesimulator; min="-mios-simulator-version-min=15.0" ;;
      ios-*) sdk=iphoneos; min="-miphoneos-version-min=15.0" ;;
    esac
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    cc="$(xcrun --sdk "$sdk" -f clang)"
    flags="-arch $arch -isysroot $sysroot $min"
    extra+=(--enable-cross-compile --target-os=darwin --arch="$arch" --cc="$cc"
      --extra-cflags="$flags -I$deps/include" --extra-ldflags="$flags -L$deps/lib"
      --enable-videotoolbox --enable-audiotoolbox --enable-securetransport
      --enable-encoder=h264_videotoolbox)
    case "$target" in
      macos-*|ios-*|tvos-*)
        # Shared libraries, one copy in the app for opx_media and libmpv;
        # tool/make_apple_frameworks.sh wraps them as frameworks.
        common=("${common[@]/--enable-static/--disable-static}")
        common=("${common[@]/--disable-shared/--enable-shared}")
        # Room for make_apple_frameworks.sh to rewrite the install names.
        extra+=(--install-name-dir=@rpath --extra-ldflags=-Wl,-headerpad_max_install_names) ;;
    esac
    [ "$arch" = x86_64 ] && ! command -v nasm >/dev/null && extra+=(--disable-x86asm)
    ;;
  android-*)
    abi="${target#android-}"
    ndk="${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
    tc="$ndk/toolchains/llvm/prebuilt/$(uname -s | tr A-Z a-z)-x86_64/bin"
    api=24
    case "$abi" in
      arm64-v8a) arch=aarch64; triple=aarch64-linux-android ;;
      armeabi-v7a) arch=arm; triple=armv7a-linux-androideabi ;;
      x86_64) arch=x86_64; triple=x86_64-linux-android ;;
      *) echo "unknown ABI $abi" >&2; exit 1 ;;
    esac
    # 16 KB page compatibility for Android 15+ devices.
    extra+=(--enable-cross-compile --target-os=android --arch="$arch"
      --cc="$tc/${triple}${api}-clang" --cxx="$tc/${triple}${api}-clang++"
      --ar="$tc/llvm-ar" --nm="$tc/llvm-nm" --ranlib="$tc/llvm-ranlib"
      --strip="$tc/llvm-strip"
      --extra-cflags="-I$deps/include" --extra-ldflags="-L$deps/lib -Wl,-z,max-page-size=16384" --extra-libs=-lc++_static
      --enable-jni --enable-mediacodec --enable-encoder=h264_mediacodec)
    [ "$arch" = x86_64 ] && extra+=(--disable-x86asm)
    # Shared libraries (unversioned sonames on Android), one copy in the APK
    # for opx_media and libmpv; staged into <prefix>/jniLibs/<abi>.
    common=("${common[@]/--enable-static/--disable-static}")
    common=("${common[@]/--disable-shared/--enable-shared}")
    ;;
  linux-*)
    extra+=(--extra-cflags="-I$deps/include" --extra-ldflags="-L$deps/lib" --extra-libs=-lstdc++)
    command -v nasm >/dev/null || extra+=(--disable-x86asm)
    # Shared libraries bundled next to the app (lib/), one copy for opx_media
    # and libmpv; they find each other through $ORIGIN (set with patchelf
    # below: configure would expand a $ORIGIN passed in LDFLAGS).
    command -v patchelf >/dev/null || { echo 'patchelf is required for Linux' >&2; exit 1; }
    common=("${common[@]/--enable-static/--disable-static}")
    common=("${common[@]/--disable-shared/--enable-shared}")
    ;;
  windows-x86_64)
    # zlib (PNG codecs) is not part of MinGW-w64: build a pinned static copy.
    ZLIB_VERSION=1.4
    ZLIB_SHA256=02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584
    zlib_tar="$work/src/zlib-$ZLIB_VERSION.tar.gz"
    zlib_prefix="$work/build/zlib-$target"
    if [ ! -f "$zlib_prefix/lib/libz.a" ]; then
      opx_fetch_sha256 "zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256" \
        "https://github.com/madler/zlib/releases/download/v$ZLIB_VERSION/zlib-$ZLIB_VERSION.tar.gz" \
        "$zlib_tar"
      rm -rf "$work/build/zlib-src" && mkdir -p "$work/build/zlib-src"
      tar -xzf "$zlib_tar" -C "$work/build/zlib-src" --strip-components=1
      if [ "$(uname -s)" = Linux ]; then
        (cd "$work/build/zlib-src" && make -f win32/Makefile.gcc PREFIX=x86_64-w64-mingw32- libz.a >/dev/null &&
          mkdir -p "$zlib_prefix/lib" "$zlib_prefix/include" &&
          cp libz.a "$zlib_prefix/lib/" && cp zlib.h zconf.h "$zlib_prefix/include/")
      else
        (cd "$work/build/zlib-src" && mingw32-make -f win32/Makefile.gcc libz.a >/dev/null &&
          mkdir -p "$zlib_prefix/lib" "$zlib_prefix/include" &&
          cp libz.a "$zlib_prefix/lib/" && cp zlib.h zconf.h "$zlib_prefix/include/")
      fi
    fi
    # Shared instead of static (see header). libgcc, libstdc++ and winpthread
    # are linked in statically, by name: a global -static would also make the
    # linker take static archives for FFmpeg's own libraries (-lavutil) and
    # find another FFmpeg's in MinGW's lib directory (MSYS2's ffmpeg package).
    # FFmpeg uses Win32 threads (its usual MinGW setup). The codec
    # dependencies still ask for -lpthread (x265's pkg-config, libstdc++),
    # which MinGW resolves to winpthread's DLL import library. A static copy
    # named libpthread.a in the first -L directory is found before it.
    mingw_cc=gcc
    [ "$(uname -s)" = Linux ] && mingw_cc=x86_64-w64-mingw32-gcc
    cp "$("$mingw_cc" -print-file-name=libwinpthread.a)" "$zlib_prefix/lib/libpthread.a"
    common=("${common[@]/--enable-static/--disable-static}")
    common=("${common[@]/--disable-shared/--enable-shared}")
    # Crash reports match a module by the debug ID --build-id records in the PE
    # file. Build with DWARF; it is split from the shipped DLLs after install.
    common=("${common[@]/--disable-debug/--enable-debug=2}")
    extra+=(--disable-stripping)
    # --disable-autodetect also disables D3D11VA unless we opt in. The
    # Windows libmpv player needs it in these shared FFmpeg libraries.
    extra+=(--enable-d3d11va)
    # The native compiler needs C:/... paths; Git Bash tools keep /c/... paths.
    zlib_native="$zlib_prefix"
    command -v cygpath >/dev/null 2>&1 && zlib_native="$(cygpath -m "$zlib_prefix")"
    if [ "$(uname -s)" = Linux ]; then
      extra+=(--enable-cross-compile --cross-prefix=x86_64-w64-mingw32- --pkg-config=pkg-config
        --target-os=mingw32 --arch=x86_64 --disable-pthreads --enable-w32threads
        --extra-cflags="-I$zlib_native/include -I$deps/include"
        --extra-ldflags="-L$zlib_native/lib -L$deps/lib -static-libgcc -Wl,--build-id"
        --extra-libs="-Wl,-Bstatic -lstdc++ -Wl,-Bdynamic -lpthread")
    else
      extra+=(--target-os=mingw32 --arch=x86_64 --cc=gcc --disable-pthreads --enable-w32threads
        --extra-cflags="-I$zlib_native/include -I$deps/include"
        --extra-ldflags="-L$zlib_native/lib -L$deps/lib -static-libgcc -Wl,--build-id"
        --extra-libs="-Wl,-Bstatic -lstdc++ -Wl,-Bdynamic -lpthread")
    fi
    command -v nasm >/dev/null || extra+=(--disable-x86asm)
    # Preferred: MSYS2 bash + make (FFmpeg's documented Windows setup). Without a
    # Unix make, mingw32-make is native and needs C:/... paths in the generated
    # Makefiles (configure derives its source path with pwd: rewritten afterwards).
    if ! command -v make >/dev/null 2>&1; then
      common=("${common[@]/--prefix=$prefix/--prefix=$(cygpath -m "$prefix")}")
      native_src="$(cygpath -m "$src")"
    fi
    ;;
  *) echo "unknown target $target" >&2; exit 1 ;;
esac
case "$target" in macos-*|ios-*|tvos-*) extra+=(--extra-libs=-lc++) ;; esac

build="$work/build/$target"
rm -rf "$build" "$prefix"
mkdir -p "$build"
cd "$build"
"$src/configure" "${common[@]}" "${extra[@]}" > configure.log
if [[ "$target" = windows-x86_64 ]] && ! grep -qx '#define CONFIG_H264_D3D11VA2_HWACCEL 1' config_components.h; then
  echo 'Windows FFmpeg configured without H.264 D3D11VA; check the MinGW-w64 Direct3D 11 headers (ffbuild/config.log).' >&2
  exit 1
fi
if [ -n "${native_src:-}" ]; then
  sed -i "s#$src#$native_src#g" Makefile ffbuild/config.mak
fi
make_cmd=make
command -v make >/dev/null 2>&1 || make_cmd=mingw32-make
"$make_cmd" -j"$(sysctl -n hw.ncpu 2>/dev/null || nproc)" > make.log
"$make_cmd" install > install.log
# Link entry points use one prefix on every platform. Preserve dependency
# sources/builds separately, but publish their static archives beside libav.
cp "$deps"/lib/*.a "$prefix/lib/"
{
  echo "version=$FFMPEG_VERSION"
  echo "revision=$FFMPEG_REVISION"
  echo "target=$target"
  echo "configure=${common[*]} ${extra[*]}"
  echo "codec_dependencies:"
  cat "$root/tool/codec-deps.tsv"
} > "$prefix/BUILDINFO"
if [[ "$target" = linux-* ]]; then
  # Real files named by soname (not symlinks), bundled into the app's lib/
  # by linux/CMakeLists.txt.
  rm -rf "$prefix/bundle" && mkdir -p "$prefix/bundle"
  for lib in avutil swresample swscale avcodec avformat avfilter; do
    soname="$(cd "$prefix/lib" && ls "lib$lib.so".[0-9]* | awk -F. 'NF==3' | head -1)"
    cp -L "$prefix/lib/$soname" "$prefix/bundle/$soname"
    patchelf --set-rpath '$ORIGIN' "$prefix/bundle/$soname"
  done
fi
if [ "$target" = windows-x86_64 ]; then
  # Both files keep the debug ID, so the DWARF need not ship with the app.
  cross=''; [ "$(uname -s)" = Linux ] && cross=x86_64-w64-mingw32-
  mkdir -p "$prefix/debug"
  for dll in "$prefix"/bin/*.dll; do
    "${cross}objcopy" --only-keep-debug "$dll" "$prefix/debug/$(basename "$dll").debug"
    "${cross}strip" "$dll"
    "${cross}objdump" -h "$dll" | grep '\.buildid' >/dev/null || { echo "$dll has no debug ID" >&2; exit 1; }
  done
fi
if [[ "$target" = android-* ]]; then
  # Packaged by android/build.gradle (jniLibs). Inside the prefix, so CI caches
  # of third_party/ffmpeg/<target> restore them too.
  jni="$prefix/jniLibs/${target#android-}"
  rm -rf "$jni" && mkdir -p "$jni"
  for lib in avutil swresample swscale avcodec avformat avfilter; do
    cp "$prefix/lib/lib$lib.so" "$jni/"
  done
fi
printf '%s\n' "$fingerprint" > "$prefix/BUILD_FINGERPRINT"
echo "FFmpeg $FFMPEG_VERSION installed to $prefix"
