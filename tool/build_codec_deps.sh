#!/usr/bin/env bash
# Cross-build static PIC codec libraries for the same target as FFmpeg.
# No host Homebrew codec libraries can leak into mobile builds.
set -euo pipefail
target="${1:?target required}"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/third_party/deps"
prefix="$work/$target"
fingerprint="$(bash "$root/tool/build_fingerprint.sh" "$target")"
if [ -f "$prefix/BUILD_FINGERPRINT" ] && [ "$(cat "$prefix/BUILD_FINGERPRINT")" = "$fingerprint" ]; then
  exit 0
fi
command -v cmake >/dev/null || { echo 'cmake is required' >&2; exit 1; }
command -v meson >/dev/null || { echo 'meson is required (dav1d)' >&2; exit 1; }
command -v pkg-config >/dev/null || { echo 'pkg-config is required' >&2; exit 1; }
jobs="${OPX_BUILD_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || getconf _NPROCESSORS_ONLN)}"
mkdir -p "$work/downloads" "$prefix/lib/pkgconfig"
cmake_args=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5
  -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF)
cc=cc; cxx=c++; ar=ar; ranlib=ranlib; cflags=-fPIC; ldflags=''
host=''; vpx_target=generic-gnu; x264_extra=()
# Meson (dav1d) cross description: system, CPU family and CPU.
meson_system=''; meson_family=''; meson_cpu=''; strip_tool=strip
case "$target" in
  macos-*|ios-*|tvos-*)
    arch="${target##*-}"
    case "$target" in
      macos-*) sdk=macosx; system=Darwin; min=12.0; deployment=-mmacosx-version-min=$min ;;
      tvos-sim-*) sdk=appletvsimulator; system=tvOS; min=15.0; deployment="-target $arch-apple-tvos$min-simulator" ;;
      tvos-*) sdk=appletvos; system=tvOS; min=15.0; deployment="-target $arch-apple-tvos$min" ;;
      ios-sim-*) sdk=iphonesimulator; system=iOS; min=15.0; deployment=-mios-simulator-version-min=$min ;;
      ios-*) sdk=iphoneos; system=iOS; min=15.0; deployment=-miphoneos-version-min=$min ;;
    esac
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    cc="$(xcrun --sdk "$sdk" -f clang)"; cxx="$(xcrun --sdk "$sdk" -f clang++)"
    ar="$(xcrun --sdk "$sdk" -f ar)"; ranlib="$(xcrun --sdk "$sdk" -f ranlib)"
    cflags="-fPIC -arch $arch -isysroot $sysroot $deployment"
    ldflags="$cflags"
    cmake_args+=(-DCMAKE_SYSTEM_NAME="$system" -DCMAKE_OSX_SYSROOT="$sysroot"
      -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET="$min"
      -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx")
    host="$arch-apple-darwin"
    [ "$arch" != arm64 ] || host=aarch64-apple-darwin
    strip_tool="$(xcrun --sdk "$sdk" -f strip)"
    meson_system=darwin; meson_cpu="$arch"
    if [ "$arch" = arm64 ]; then meson_family=aarch64; else meson_family=x86_64; fi
    # generic-gnu uses portable C; mobile builds must not invoke host assemblers.
    ;;
  android-*)
    abi="${target#android-}"
    ndk="${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
    tc="$ndk/toolchains/llvm/prebuilt/$(uname -s | tr A-Z a-z)-x86_64/bin"
    case "$abi" in
      arm64-v8a) triple=aarch64-linux-android; host=aarch64-linux-android ;;
      armeabi-v7a) triple=armv7a-linux-androideabi; host=arm-linux-androideabi ;;
      x86_64) triple=x86_64-linux-android; host=x86_64-linux-android ;;
      *) exit 1 ;;
    esac
    cc="$tc/${triple}24-clang"; cxx="$tc/${triple}24-clang++"
    ar="$tc/llvm-ar"; ranlib="$tc/llvm-ranlib"; strip_tool="$tc/llvm-strip"
    meson_system=android
    case "$abi" in
      arm64-v8a) meson_family=aarch64; meson_cpu=aarch64 ;;
      armeabi-v7a) meson_family=arm; meson_cpu=armv7 ;;
      x86_64) meson_family=x86_64; meson_cpu=x86_64 ;;
    esac
    ldflags='-Wl,-z,max-page-size=16384'
    cmake_args+=(-DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake"
      -DANDROID_ABI="$abi" -DANDROID_PLATFORM=android-24 -DANDROID_STL=c++_static)
    ;;
  linux-*)
    # A matching native builder is required, as for the existing FFmpeg build.
    case "$target/$(uname -m)" in linux-arm64/aarch64|linux-arm64/arm64|linux-x86_64/x86_64) ;; *) echo "Use a native $target builder" >&2; exit 1 ;; esac
    ;;
  windows-x86_64)
    host=x86_64-w64-mingw32
    if [ "$(uname -s)" = Linux ]; then
      cc=x86_64-w64-mingw32-gcc; cxx=x86_64-w64-mingw32-g++
      ar=x86_64-w64-mingw32-ar; ranlib=x86_64-w64-mingw32-ranlib; strip_tool=x86_64-w64-mingw32-strip
      meson_system=windows; meson_family=x86_64; meson_cpu=x86_64
      x264_extra=(--cross-prefix=x86_64-w64-mingw32-)
      cmake_args+=(-G 'Unix Makefiles' -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64
        -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx"
        -DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres)
    else
      cc=gcc; cxx=g++
      cmake_args+=(-G 'MSYS Makefiles' -DCMAKE_SYSTEM_NAME=Windows)
    fi
    ;;
  *) echo "unsupported target $target" >&2; exit 1 ;;
esac
export CC="$cc" CXX="$cxx" AR="$ar" RANLIB="$ranlib" CFLAGS="$cflags" CXXFLAGS="$cflags" LDFLAGS="$ldflags"
# Autoconf's preprocessing checks do not use CFLAGS. Apple SDK headers (and
# Android target headers) must also be visible to CPP, or LAME misdetects libc.
export CPP="$cc -E $cflags"
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
export PKG_CONFIG_PATH="$PKG_CONFIG_LIBDIR"
make_cmd=make
command -v make >/dev/null || make_cmd=mingw32-make
build_cmake() {
  cmake -S "$source_dir${1:-}" -B "$build_dir" "${cmake_args[@]}" "${@:2}"
  cmake --build "$build_dir" --parallel "$jobs"
  cmake --install "$build_dir"
}
common_recipe="$(sed '/^while read -r name checksum url; do/,$d' "$0")"
while read -r name checksum url; do
  [[ "$name" = \#* || -z "$name" ]] && continue
  archive="$work/downloads/$checksum.tar"
  if [ ! -f "$archive" ]; then
    downloaded=0
    if [ -n "${OPX_SOURCE_MIRROR:-}" ]; then
      if curl -fsSL --retry 3 "${OPX_SOURCE_MIRROR%/}/sha256/$checksum/$name.tar" -o "$archive.part"; then
        downloaded=1
      elif [ "${OPX_SOURCE_MIRROR_ONLY:-0}" = 1 ]; then
        rm -f "$archive.part"
        echo "Source mirror miss (OPX_SOURCE_MIRROR_ONLY=1): $name ($checksum)" >&2
        exit 1
      fi
    fi
    if [ "$downloaded" -eq 0 ]; then
      if [ "${OPX_SOURCE_MIRROR_ONLY:-0}" = 1 ]; then
        echo "OPX_SOURCE_MIRROR is required when OPX_SOURCE_MIRROR_ONLY=1" >&2
        exit 1
      fi
      curl -fL --retry 3 "$url" -o "$archive.part"
    fi
    mv "$archive.part" "$archive"
  fi
  actual="$(sha256sum "$archive" 2>/dev/null || shasum -a 256 "$archive")"
  [ "${actual%% *}" = "$checksum" ] || { echo "$name checksum mismatch" >&2; exit 1; }
  source_dir="$work/src/$target/$name"
  build_dir="$work/build/$target/$name"
  # Checkpoint each dependency separately. A recipe fix for one codec need
  # not recompile every other codec after a partial build failure.
  recipe="$(awk -v package="$name" '
    $0 ~ "^      " package "\\)" {copy=1; print; next}
    copy && ($0 ~ /^      [[:alnum:]_]+\)/ || $0 ~ /^    esac$/) {exit}
    copy {print}
  ' "$0")"
  key="$(printf '%s\n' "$target" "$checksum" "$common_recipe" "$recipe" | { if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi; } | cut -d ' ' -f 1)"
  if [ -f "$prefix/lib/lib$name.a" ] && [ -f "$build_dir/SUCCESS" ] && [ "$(cat "$build_dir/SUCCESS")" = "$key" ]; then continue; fi
  mkdir -p "$source_dir" "$build_dir"
  # A failed build is restarted from clean source, with logs kept per dependency.
  rm -rf "$source_dir" "$build_dir"
  mkdir -p "$source_dir" "$build_dir"
  tar xf "$archive" -C "$source_dir" --strip-components=1
  echo "Building $name for $target (log: $build_dir/build.log)"
  # Do not put this subshell on the left of ||: Bash would disable errexit
  # inside every configure/build function, hiding intermediate failures.
  set +e
  (
    set -e
    case "$name" in
      mikmod)
        # UNI playback uses only the portable software mixer, never a host
        # audio driver. Remove documentation targets (makeinfo is optional).
        sed '/ADD_SUBDIRECTORY ("docs")/d' "$source_dir/libmikmod/CMakeLists.txt" > "$build_dir/CMakeLists.txt.patched"
        mv "$build_dir/CMakeLists.txt.patched" "$source_dir/libmikmod/CMakeLists.txt"
        build_cmake /libmikmod -DENABLE_SHARED=OFF -DENABLE_STATIC=ON \
          -DENABLE_COREAUDIO=OFF -DENABLE_WINMM=OFF -DENABLE_DSOUND=OFF \
          -DENABLE_WASAPI=OFF -DENABLE_XAUDIO2=OFF -DENABLE_ALSA=OFF -DENABLE_OSS=OFF \
          -DENABLE_PULSE=OFF -DENABLE_OPENAL=OFF -DENABLE_SDL=OFF -DENABLE_ESD=OFF \
          -DENABLE_NAS=OFF -DENABLE_SNDIO=OFF -DENABLE_PIPE=OFF -DENABLE_DL=OFF
        # Windows headers default to __declspec(dllimport) unless MIKMOD_STATIC is defined.
        sed 's/^Cflags:.*/& -DMIKMOD_STATIC/' "$prefix/lib/pkgconfig/libmikmod.pc" > "$build_dir/libmikmod.pc"
        cp "$build_dir/libmikmod.pc" "$prefix/lib/pkgconfig/libmikmod.pc"
        ;;
      aom)
        # libaom 3.x moved aomenc/aomdec behind ENABLE_APPS; Apple targets
        # cannot install them as app bundles.
        build_cmake '' -DENABLE_DOCS=OFF -DENABLE_APPS=OFF -DENABLE_EXAMPLES=OFF -DENABLE_TESTS=OFF -DENABLE_TOOLS=OFF \
          -DCONFIG_PIC=1 -DAOM_TARGET_CPU=generic ;;
      opus)
        build_cmake '' -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF -DOPUS_INSTALL_PKG_CONFIG_MODULE=ON ;;
      xml2)
        build_cmake '' -DLIBXML2_WITH_PROGRAMS=OFF -DLIBXML2_WITH_TESTS=OFF \
          -DLIBXML2_WITH_PYTHON=OFF -DLIBXML2_WITH_ICONV=OFF -DLIBXML2_WITH_ICU=OFF \
          -DLIBXML2_WITH_LZMA=OFF -DLIBXML2_WITH_ZLIB=OFF -DLIBXML2_WITH_HTTP=OFF \
          -DLIBXML2_WITH_FTP=OFF ;;
      x265)
        # Upstream's explicit OLD policies were removed by CMake 4. Keep
        # this source adjustment reproducible with the pinned archive.
        sed -e 's/SET CMP0025 OLD/SET CMP0025 NEW/' -e 's/SET CMP0054 OLD/SET CMP0054 NEW/' \
          "$source_dir/source/CMakeLists.txt" > "$source_dir/source/CMakeLists.txt.patched"
        mv "$source_dir/source/CMakeLists.txt.patched" "$source_dir/source/CMakeLists.txt"
        build_cmake /source -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DENABLE_ASSEMBLY=OFF \
          -DENABLE_LIBNUMA=OFF -DENABLE_HDR10_PLUS=OFF
        case "$target" in
          android-*)
            # x265's old pkg-config generator prefixes NDK's -l:libunwind.a
            # twice and names a host libc++; use the actual static NDK runtime.
            sed 's/^Libs.private:.*/Libs.private: -lc++_static -lc++abi -lm -ldl/' \
              "$prefix/lib/pkgconfig/x265.pc" > "$build_dir/x265.pc"
            cp "$build_dir/x265.pc" "$prefix/lib/pkgconfig/x265.pc" ;;
        esac
        ;;
      vpx)
        cd "$build_dir"
        "$source_dir/configure" --prefix="$prefix" --target="$vpx_target" \
          --enable-pic --disable-shared --enable-static --disable-examples \
          --disable-tools --disable-docs --disable-unit-tests --enable-vp9-highbitdepth
        "$make_cmd" -j"$jobs"
        "$make_cmd" install
        "$ranlib" "$prefix/lib/libvpx.a" ;;
      x264)
        cd "$source_dir"
        args=(--prefix="$prefix" --enable-static --enable-pic --disable-cli --disable-opencl --disable-asm)
        [ -z "$host" ] || args+=(--host="$host")
        [ "${#x264_extra[@]}" -eq 0 ] || args+=("${x264_extra[@]}")
        ./configure "${args[@]}"
        "$make_cmd" -j"$jobs"
        "$make_cmd" install ;;
      dav1d)
        # AV1 decoding for playback (faster than libaom's decoder).
        args=(--prefix="$prefix" --libdir=lib --buildtype=release --default-library=static
          -Db_staticpic=true -Denable_tools=false -Denable_tests=false -Denable_examples=false)
        if [ -n "$meson_system" ]; then
          # Cross description instead of CFLAGS: meson ignores them for the host.
          quote() { local out='' w; for w in $1; do out="$out'$w', "; done; printf '[%s]' "${out%, }"; }
          {
            echo "[binaries]"
            echo "c = '$cc'"; echo "ar = '$ar'"; echo "strip = '$strip_tool'"; echo "pkg-config = 'pkg-config'"
            if command -v nasm >/dev/null; then echo "nasm = '$(command -v nasm)'"; fi
            echo "[built-in options]"
            echo "c_args = $(quote "$cflags")"; echo "c_link_args = $(quote "$cflags $ldflags")"
            echo "[host_machine]"
            echo "system = '$meson_system'"; echo "cpu_family = '$meson_family'"
            echo "cpu = '$meson_cpu'"; echo "endian = 'little'"
          } > "$build_dir/cross.txt"
          args+=(--cross-file "$build_dir/cross.txt")
          unset CC CXX CFLAGS CXXFLAGS LDFLAGS CPP
        fi
        # x86 assembly needs nasm; without it dav1d uses its C code.
        case "$target" in *x86_64*) command -v nasm >/dev/null || args+=(-Denable_asm=false) ;; esac
        meson setup "$build_dir/meson" "$source_dir" "${args[@]}"
        meson compile -C "$build_dir/meson" -j "$jobs"
        meson install -C "$build_dir/meson" ;;
      openmpt)
        # Tracker modules (MOD, XM, IT, S3M, DMF, GDM, IMF, SFX ...) for
        # FFmpeg's libopenmpt demuxer. Only the library: no player, no
        # optional decoders for samples inside modules (zlib, mpg123, Ogg).
        cd "$build_dir"
        args=(--prefix="$prefix" --disable-shared --enable-static --with-pic --disable-dependency-tracking
          --disable-openmpt123 --disable-examples --disable-tests --disable-doxygen-doc
          --without-zlib --without-mpg123 --without-ogg --without-vorbis --without-vorbisfile
          --without-portaudio --without-portaudiocpp --without-pulseaudio --without-sndfile --without-flac)
        [ -z "$host" ] || args+=(--host="$host")
        "$source_dir/configure" "${args[@]}"
        "$make_cmd" -j"$jobs"
        "$make_cmd" install
        # Its pkg-config file leaves Libs.private empty: static links need
        # libm, and on Android NDK's static C++ runtime (as for x265).
        private=-lm
        case "$target" in android-*) private='-lc++_static -lc++abi -lm -ldl' ;; esac
        sed "s/^Libs.private:.*/Libs.private: $private/" "$prefix/lib/pkgconfig/libopenmpt.pc" > "$build_dir/libopenmpt.pc"
        cp "$build_dir/libopenmpt.pc" "$prefix/lib/pkgconfig/libopenmpt.pc" ;;
      gme)
        # Game console music (NSF, GYM, SPC, VGM, GBS, HES, KSS, SAP, AY) for
        # FFmpeg's libgme demuxer. Without zlib: no compressed VGZ.
        build_cmake '' -DGME_BUILD_SHARED=OFF -DGME_BUILD_STATIC=ON -DGME_BUILD_TESTING=OFF \
          -DGME_BUILD_EXAMPLES=OFF -DGME_ZLIB=OFF -DGME_ENABLE_UBSAN=OFF
        case "$target" in
          android-*)
            # Its pkg-config file names the shared C++ runtime (-lc++); use
            # NDK's static one, as for x265.
            sed 's/^Libs.private:.*/Libs.private: -lc++_static -lc++abi -lm -ldl/' "$prefix/lib/pkgconfig/libgme.pc" > "$build_dir/libgme.pc"
            cp "$build_dir/libgme.pc" "$prefix/lib/pkgconfig/libgme.pc" ;;
        esac
        ;;
      zimg)
        # The tag archive does not ship configure. Build its portable C++
        # implementation directly; no host autoconf or architecture-specific
        # assembly is required on mobile/Windows builders.
        cat > "$source_dir/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.10)
project(zimg VERSION 3.0.6 LANGUAGES CXX)
file(GLOB_RECURSE sources CONFIGURE_DEPENDS src/zimg/*.cpp)
list(FILTER sources EXCLUDE REGEX "/(arm|x86)/")
add_library(zimg STATIC ${sources})
target_include_directories(zimg PRIVATE src/zimg)
target_compile_features(zimg PRIVATE cxx_std_14)
install(TARGETS zimg ARCHIVE DESTINATION lib)
install(FILES src/zimg/api/zimg.h DESTINATION include)
set(prefix "${CMAKE_INSTALL_PREFIX}")
set(exec_prefix "${prefix}")
set(libdir "${prefix}/lib")
set(includedir "${prefix}/include")
set(VERSION "${PROJECT_VERSION}")
set(STL_LIBS "${OPX_ZIMG_STL_LIBS}")
configure_file(zimg.pc.in zimg.pc @ONLY)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/zimg.pc" DESTINATION lib/pkgconfig)
CMAKE
        case "$target" in
          android-*) stl_libs='-lc++_static -lc++abi -lm -ldl' ;;
          macos-*|ios-*|tvos-*) stl_libs=-lc++ ;;
          *) stl_libs='-lstdc++ -lm' ;;
        esac
        build_cmake '' -DOPX_ZIMG_STL_LIBS="$stl_libs" ;;
      webp)
        # Android NDK r28 removed sources/android/cpufeatures/cpu-features.c.
        sed 's|^if(ANDROID)$|if(ANDROID AND EXISTS "${ANDROID_NDK}/sources/android/cpufeatures/cpu-features.c")|' \
          "$source_dir/CMakeLists.txt" > "$build_dir/CMakeLists.txt.patched"
        mv "$build_dir/CMakeLists.txt.patched" "$source_dir/CMakeLists.txt"
        build_cmake '' -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF \
          -DWEBP_BUILD_DWEBP=OFF -DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF \
          -DWEBP_BUILD_VWEBP=OFF -DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_WEBPMUX=OFF \
          -DWEBP_BUILD_LIBWEBPMUX=ON -DWEBP_BUILD_EXTRAS=OFF
        # CMake's cross checks may omit libm from static pkg-config metadata.
        for pc in libwebp libsharpyuv; do
          sed 's/^Libs.private:.*/& -lm/' "$prefix/lib/pkgconfig/$pc.pc" > "$build_dir/$pc.pc"
          cp "$build_dir/$pc.pc" "$prefix/lib/pkgconfig/$pc.pc"
        done
        ;;
      chromaprint)
        # Bundled BSD KissFFT avoids any circular dependency on FFmpeg.
        build_cmake '' -DBUILD_TOOLS=OFF -DBUILD_TESTS=OFF -DFFT_LIB=kissfft \
          -DKISSFFT_SOURCE_DIR="$source_dir/src/3rdparty/kissfft" \
          -DUSE_INTERNAL_AVRESAMPLE=ON
        case "$target" in
          android-*) stl_libs='-lc++_static -lc++abi -lm -ldl' ;;
          macos-*|ios-*|tvos-*) stl_libs=-lc++ ;;
          *) stl_libs='-lstdc++ -lm' ;;
        esac
        printf '\nLibs.private: %s\n' "$stl_libs" >> "$prefix/lib/pkgconfig/libchromaprint.pc"
        if [[ "$target" = windows-* ]]; then
          sed 's/^Cflags:.*/& -DCHROMAPRINT_NODLL/' "$prefix/lib/pkgconfig/libchromaprint.pc" > "$build_dir/libchromaprint.pc"
          cp "$build_dir/libchromaprint.pc" "$prefix/lib/pkgconfig/libchromaprint.pc"
        fi
        ;;
      mp3lame)
        cd "$build_dir"
        # LAME 4 requires libmpg123 for its optional decoder; FFmpeg only uses
        # LAME to encode and decodes MP3 natively.
        args=(--prefix="$prefix" --disable-shared --enable-static --disable-frontend --disable-decoder
          --disable-analyzer-hooks --disable-dependency-tracking --with-pic)
        [ -z "$host" ] || args+=(--host="$host")
        "$source_dir/configure" "${args[@]}"
        "$make_cmd" -j"$jobs"
        "$make_cmd" install ;;
    esac
  ) > "$build_dir/build.log" 2>&1
  status=$?
  set -e
  if [ "$status" != 0 ]; then tail -60 "$build_dir/build.log" >&2; exit "$status"; fi
  printf '%s\n' "$key" > "$build_dir/SUCCESS"
done < "$root/tool/codec-deps.tsv"
if [[ "$target" = android-* ]]; then
  # Bionic supplies pthread in libc; older upstream .pc generators still
  # advertise a separate libpthread which does not exist in the Android NDK.
  for pc in "$prefix"/lib/pkgconfig/*.pc; do
    sed 's/ -lpthread//g' "$pc" > "$pc.patched"
    mv "$pc.patched" "$pc"
  done
fi
if [[ "$target" = windows-* ]]; then
  # build_ffmpeg.sh links libstdc++ statically (-Wl,-Bstatic -lstdc++ -Wl,-Bdynamic).
  # Bare -lstdc++ in dependency .pc files pulls in libstdc++.dll.a and causes
  # duplicate C++ symbol definitions at link time.
  for pc in "$prefix"/lib/pkgconfig/*.pc; do
    sed 's/ -lstdc++//g' "$pc" > "$pc.patched"
    mv "$pc.patched" "$pc"
  done
fi
printf '%s\n' "$fingerprint" > "$prefix/BUILD_FINGERPRINT"
# OPX_NATIVE_BUILD_HELPER: invoked by build_ffmpeg.sh, not a standalone artifact.
