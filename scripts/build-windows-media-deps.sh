#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Reproducible cross-compilation script for Dustan's Windows x64 media stack:
#   - libmpv-2.dll + headers (mpv v0.42.0, GPL-3.0-or-later)
#   - ffmpeg.exe + ffprobe.exe (FFmpeg n9.1, GPL-3.0-or-later)
#
# Every direct and statically linked library is built from an exact release/commit
# source tarball verified against a pinned SHA-256 digest before extraction.
# Supports --offline when all 22 tarballs are pre-populated in --source-dir.
#
# Host environment: Ubuntu 24.04 LTS (or WSL2 Ubuntu 24.04) with:
#   gcc-mingw-w64-x86-64-posix g++-mingw-w64-x86-64-posix binutils-mingw-w64-x86-64
#   meson ninja-build cmake nasm pkg-config python3-jinja2 python3-packaging gperf bison flex

set -euo pipefail

SOURCE_DIR=""
WORK_DIR="${HOME:-/var/tmp}/dustan-win64-media-build"
MPV_OUT=""
FFMPEG_OUT=""
OFFLINE=0
MEM_MB="$(awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 8192)"
MAX_MEM_JOBS=$(( MEM_MB / 750 ))
if (( MAX_MEM_JOBS < 2 )); then MAX_MEM_JOBS=2; fi
CPU_JOBS="$(nproc)"
JOBS=$(( CPU_JOBS < MAX_MEM_JOBS ? CPU_JOBS : MAX_MEM_JOBS ))

while [[ $# -gt 0 ]]; do
    case "$1" in
        --source-dir) SOURCE_DIR="$2"; shift 2 ;;
        --work-dir)   WORK_DIR="$2"; shift 2 ;;
        --mpv-out)    MPV_OUT="$2"; shift 2 ;;
        --ffmpeg-out) FFMPEG_OUT="$2"; shift 2 ;;
        --jobs)       JOBS="$2"; shift 2 ;;
        --offline)    OFFLINE=1; shift ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
done

if [[ -z "$SOURCE_DIR" || -z "$MPV_OUT" || -z "$FFMPEG_OUT" ]]; then
    echo "Usage: $0 --source-dir <dir> --mpv-out <dir> --ffmpeg-out <dir> [--work-dir <dir>] [--offline]" >&2
    exit 1
fi

export SOURCE_DATE_EPOCH=1735689600
export LC_ALL=C.UTF-8
export TZ=UTC

mkdir -p "$SOURCE_DIR" "$WORK_DIR/src" "$WORK_DIR/build" "$WORK_DIR/prefix" "$WORK_DIR/stamps" "$MPV_OUT" "$FFMPEG_OUT"
SOURCE_DIR="$(cd "$SOURCE_DIR" && pwd)"
MPV_OUT="$(cd "$MPV_OUT" && pwd)"
FFMPEG_OUT="$(cd "$FFMPEG_OUT" && pwd)"
PREFIX="$WORK_DIR/prefix"

TARGET="x86_64-w64-mingw32"
CC_BIN="${TARGET}-gcc-posix"
CXX_BIN="${TARGET}-g++-posix"
if ! command -v "$CC_BIN" >/dev/null 2>&1; then
    CC_BIN="${TARGET}-gcc"
    CXX_BIN="${TARGET}-g++"
fi

export PKG_CONFIG="pkg-config"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig"
export PKG_CONFIG_PATH="$PKG_CONFIG_LIBDIR"
COMMON_CFLAGS="-O2 -pipe -D_WIN32_WINNT=0x0A00 -ffunction-sections -fdata-sections"
COMMON_LDFLAGS="-static -Wl,--gc-sections -static-libgcc -static-libstdc++"

# ---- 1. Pinned source tarball manifest (22 exact archives) -------------------
declare -a SPECS=(
    "zlib-1.3.1.tar.xz|38ef96b8dfe510d42707d9c781877914792541133e1870841463bfa73f883e32|https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.xz"
    "libiconv-1.18.tar.gz|3b08f5f4f9b4eb82f151a7040bfd6fe6c6fb922efe4b1659c66ea933276965e8|https://ftpmirror.gnu.org/gnu/libiconv/libiconv-1.18.tar.gz"
    "fribidi-1.0.16.tar.xz|1b1cde5b235d40479e91be2f0e88a309e3214c8ab470ec8a2744d82a5a9ea05c|https://github.com/fribidi/fribidi/releases/download/v1.0.16/fribidi-1.0.16.tar.xz"
    "freetype-2.13.3.tar.xz|0550350666d427c74daeb85d5ac7bb353acba5f76956395995311a9c6f063289|https://download.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz"
    "harfbuzz-10.4.0.tar.xz|480b6d25014169300669aa1fc39fb356c142d5028324ea52b3a27648b9beaad8|https://github.com/harfbuzz/harfbuzz/releases/download/10.4.0/harfbuzz-10.4.0.tar.xz"
    "libass-0.17.4.tar.xz|78f1179b838d025e9c26e8fef33f8092f65611444ffa1bfc0cfac6a33511a05a|https://github.com/libass/libass/releases/download/0.17.4/libass-0.17.4.tar.xz"
    "lcms2-2.17.tar.gz|d11af569e42a1baa1650d20ad61d12e41af4fead4aa7964a01f93b08b53ab074|https://github.com/mm2/Little-CMS/releases/download/lcms2.17/lcms2-2.17.tar.gz"
    "xxHash-v0.8.4.tar.gz|5738270935e7c3d38a79b3adf7c9692566ce7895a25f67de43ad52ab504acd32|https://github.com/Cyan4973/xxHash/archive/refs/tags/v0.8.4.tar.gz"
    "glad-73db193f853e2ee079bf3ca8a64aa2eaf6459043.tar.gz|33dbeae44d8315ece57e14eba4b1b4a02ac5406d1c4f49cd20048c91522a6b9a|https://github.com/Dav1dde/glad/archive/73db193f853e2ee079bf3ca8a64aa2eaf6459043.tar.gz"
    "fast_float-97b54ca9e75f5303507699d27c6b4f4efe4641a1.tar.gz|2b132274539286e41f37857cac22aa8441d21bd86d55de825a3342b149f66801|https://github.com/fastfloat/fast_float/archive/97b54ca9e75f5303507699d27c6b4f4efe4641a1.tar.gz"
    "Vulkan-Headers-74d8a6cb930c68ef617b202c3ff3c59d919e086b.tar.gz|75967a8288ff16044a86d1af462b96d2e75c435937efb75f2bb4102ab0382f29|https://github.com/KhronosGroup/Vulkan-Headers/archive/74d8a6cb930c68ef617b202c3ff3c59d919e086b.tar.gz"
    "libplacebo-v7.387.0.tar.gz|f9e62d3774a9c4cfd198ec3abaa88294aaade2e31c04d5ab02bcf4abc98b1df5|https://github.com/haasn/libplacebo/archive/refs/tags/v7.387.0.tar.gz"
    "dav1d-1.5.1.tar.gz|fa635e2bdb25147b1384007c83e15de44c589582bb3b9a53fc1579cb9d74b695|https://code.videolan.org/videolan/dav1d/-/archive/1.5.1/dav1d-1.5.1.tar.gz"
    "libogg-1.3.5.tar.xz|c4d91be36fc8e54deae7575241e03f4211eb102afb3fc0775fbbc1b740016705|https://downloads.xiph.org/releases/ogg/libogg-1.3.5.tar.xz"
    "libvorbis-1.3.7.tar.xz|b33cc4934322bcbf6efcbacf49e3ca01aadbea4114ec9589d1b1e9d20f72954b|https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.xz"
    "opus-1.5.2.tar.gz|65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1|https://downloads.xiph.org/releases/opus/opus-1.5.2.tar.gz"
    "lame-3.100.tar.gz|ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e|http://archive.ubuntu.com/ubuntu/pool/main/l/lame/lame_3.100.orig.tar.gz"
    "x264-0.164.r3108.tar.gz|41606cb8e788a7f8c4514290646d4ba5c7bc68d9e1ccd1a73f446a90546913eb|http://archive.ubuntu.com/ubuntu/pool/universe/x/x264/x264_0.164.3108+git31e19f9.orig.tar.gz"
    "uchardet-0.0.8.tar.xz|e97a60cfc00a1c147a674b097bb1422abd9fa78a2d9ce3f3fdcc2e78a34ac5f0|http://archive.ubuntu.com/ubuntu/pool/main/u/uchardet/uchardet_0.0.8.orig.tar.xz"
    "nv-codec-headers-n13.1.15.0.tar.gz|2255bc74d038b95aa4be30f5f66322c2176acbdb90ada1851db6993536fbeaf7|https://github.com/FFmpeg/nv-codec-headers/archive/refs/tags/n13.1.15.0.tar.gz"
    "FFmpeg-n9.1.tar.gz|0ac7c9b9806b58eda00a528dcba316a2f33d291d949438900efa811d04b051bd|https://github.com/FFmpeg/FFmpeg/archive/refs/tags/n9.1.tar.gz"
    "mpv-v0.42.0.tar.gz|bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd|https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz"
)

for entry in "${SPECS[@]}"; do
    IFS='|' read -r fname expected url <<< "$entry"
    fpath="$SOURCE_DIR/$fname"
    if [[ ! -f "$fpath" ]]; then
        if [[ "$OFFLINE" -eq 1 ]]; then
            echo "ERROR: Missing source archive in --offline mode: $fpath" >&2
            exit 1
        fi
        echo "Downloading $fname ..."
        curl -fsSL --retry 3 -o "$fpath" "$url"
    fi
    actual="$(sha256sum "$fpath" | awk '{print $1}')"
    if [[ "$actual" != "$expected" ]]; then
        echo "ERROR: SHA-256 mismatch for $fname (expected $expected, got $actual)" >&2
        exit 1
    fi
done
echo "All 22 source tarballs verified against pinned SHA-256 hashes."

# ---- 2. Cross-compilation definitions (Meson & CMake) ------------------------
MESON_CROSS="$WORK_DIR/meson-mingw64.ini"
cat > "$MESON_CROSS" <<EOF
[binaries]
c = '$CC_BIN'
cpp = '$CXX_BIN'
ar = '${TARGET}-gcc-ar-posix'
strip = '${TARGET}-strip'
windres = '${TARGET}-windres'
dlltool = '${TARGET}-dlltool'
pkg-config = 'pkg-config'
cmake = 'cmake'

[built-in options]
c_args = ['-O2', '-D_WIN32_WINNT=0x0A00', '-ffunction-sections', '-fdata-sections', '-I$PREFIX/include', '-B$PREFIX/lib/']
cpp_args = ['-O2', '-D_WIN32_WINNT=0x0A00', '-ffunction-sections', '-fdata-sections', '-I$PREFIX/include', '-B$PREFIX/lib/']
c_link_args = ['-static', '-L$PREFIX/lib', '-Wl,--gc-sections', '-static-libgcc', '-static-libstdc++']
cpp_link_args = ['-static', '-L$PREFIX/lib', '-Wl,--gc-sections', '-static-libgcc', '-static-libstdc++']

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF

CMAKE_TC="$WORK_DIR/mingw64.cmake"
cat > "$CMAKE_TC" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_C_COMPILER $CC_BIN)
set(CMAKE_CXX_COMPILER $CXX_BIN)
set(CMAKE_RC_COMPILER ${TARGET}-windres)
set(CMAKE_FIND_ROOT_PATH $PREFIX)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF

unpack_clean() {
    local name="$1" archive="$2"
    local dst="$WORK_DIR/src/$name"
    rm -rf "$dst"
    mkdir -p "$dst"
    tar -xf "$SOURCE_DIR/$archive" --strip-components=1 -C "$dst"
    echo "$dst"
}

run_step() {
    local step_name="$1"
    shift
    if [[ -f "$WORK_DIR/stamps/$step_name" ]]; then
        echo "[SKIP] $step_name (already built)"
        return 0
    fi
    echo "==== [BUILD] $step_name ===="
    "$@"
    touch "$WORK_DIR/stamps/$step_name"
}

build_zlib() {
    local s; s="$(unpack_clean zlib zlib-1.3.1.tar.xz)"
    make -C "$s" -f win32/Makefile.gcc -j"$JOBS" \
        PREFIX="${TARGET}-" CC="$CC_BIN" CFLAGS="$COMMON_CFLAGS" \
        BINARY_PATH="$PREFIX/bin" INCLUDE_PATH="$PREFIX/include" LIBRARY_PATH="$PREFIX/lib" SHARED_MODE=0 \
        install
}

build_iconv() {
    local s; s="$(unpack_clean iconv libiconv-1.18.tar.gz)"
    mkdir -p "$WORK_DIR/build/iconv" && pushd "$WORK_DIR/build/iconv" >/dev/null
    "$s/configure" --host="$TARGET" --prefix="$PREFIX" --enable-static --disable-shared --disable-nls \
        CC="$CC_BIN" CXX="$CXX_BIN" CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_fribidi() {
    local s; s="$(unpack_clean fribidi fribidi-1.0.16.tar.xz)"
    rm -rf "$WORK_DIR/build/fribidi"
    meson setup "$WORK_DIR/build/fribidi" "$s" --cross-file="$MESON_CROSS" --prefix="$PREFIX" \
        --default-library=static -Ddocs=false -Dbin=false -Dtests=false
    ninja -C "$WORK_DIR/build/fribidi" -j"$JOBS" install
}

build_freetype() {
    local s; s="$(unpack_clean freetype freetype-2.13.3.tar.xz)"
    rm -rf "$WORK_DIR/build/freetype"
    meson setup "$WORK_DIR/build/freetype" "$s" --cross-file="$MESON_CROSS" --prefix="$PREFIX" \
        --default-library=static -Dzlib=enabled -Dpng=disabled -Dharfbuzz=disabled -Dbrotli=disabled -Dbzip2=disabled -Dtests=disabled
    ninja -C "$WORK_DIR/build/freetype" -j"$JOBS" install
}

build_harfbuzz() {
    local s; s="$(unpack_clean harfbuzz harfbuzz-10.4.0.tar.xz)"
    rm -rf "$WORK_DIR/build/harfbuzz"
    local hb_jobs=$(( JOBS > 3 ? 3 : JOBS ))
    cmake -S "$s" -B "$WORK_DIR/build/harfbuzz" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TC" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DBUILD_SHARED_LIBS=OFF -DHB_HAVE_FREETYPE=ON -DHB_HAVE_GDI=ON -DHB_HAVE_DIRECTWRITE=OFF \
        -DHB_HAVE_GLIB=OFF -DHB_HAVE_ICU=OFF -DHB_BUILD_SUBSET=OFF -DHB_BUILD_UTILS=OFF
    ninja -C "$WORK_DIR/build/harfbuzz" -j"$hb_jobs" install
    # Ensure harfbuzz.pc declares freetype2 in Requires.private for static pkg-config linking
    if [[ -f "$PREFIX/lib/pkgconfig/harfbuzz.pc" ]] && ! grep -q "freetype2" "$PREFIX/lib/pkgconfig/harfbuzz.pc"; then
        echo "Requires.private: freetype2" >> "$PREFIX/lib/pkgconfig/harfbuzz.pc"
    fi
}

build_libass() {
    local s; s="$(unpack_clean libass libass-0.17.4.tar.xz)"
    mkdir -p "$WORK_DIR/build/libass" && pushd "$WORK_DIR/build/libass" >/dev/null
    "$s/configure" --host="$TARGET" --prefix="$PREFIX" --enable-static --disable-shared \
        --disable-fontconfig --enable-directwrite --disable-require-system-font-provider \
        CC="$CC_BIN" CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_lcms2() {
    local s; s="$(unpack_clean lcms2 lcms2-2.17.tar.gz)"
    rm -rf "$WORK_DIR/build/lcms2"
    meson setup "$WORK_DIR/build/lcms2" "$s" --cross-file="$MESON_CROSS" --prefix="$PREFIX" \
        --default-library=static -Djpeg=disabled -Dtiff=disabled -Dutils=false
    ninja -C "$WORK_DIR/build/lcms2" -j"$JOBS" install
}

build_xxhash() {
    local s; s="$(unpack_clean xxhash xxHash-v0.8.4.tar.gz)"
    rm -rf "$WORK_DIR/build/xxhash"
    cmake -S "$s/build/cmake" -B "$WORK_DIR/build/xxhash" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TC" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DBUILD_SHARED_LIBS=OFF -DXXHASH_BUILD_XXHSUM=OFF
    ninja -C "$WORK_DIR/build/xxhash" -j"$JOBS" install
}

build_libplacebo() {
    local s; s="$(unpack_clean libplacebo libplacebo-v7.387.0.tar.gz)"
    rm -rf "$s/3rdparty/glad" "$s/3rdparty/fast_float" "$s/3rdparty/Vulkan-Headers"
    mkdir -p "$s/3rdparty/glad" "$s/3rdparty/fast_float" "$s/3rdparty/Vulkan-Headers"
    tar -xf "$SOURCE_DIR/glad-73db193f853e2ee079bf3ca8a64aa2eaf6459043.tar.gz" --strip-components=1 -C "$s/3rdparty/glad"
    tar -xf "$SOURCE_DIR/fast_float-97b54ca9e75f5303507699d27c6b4f4efe4641a1.tar.gz" --strip-components=1 -C "$s/3rdparty/fast_float"
    tar -xf "$SOURCE_DIR/Vulkan-Headers-74d8a6cb930c68ef617b202c3ff3c59d919e086b.tar.gz" --strip-components=1 -C "$s/3rdparty/Vulkan-Headers"
    cp -rf "$s/3rdparty/Vulkan-Headers/include/"* "$PREFIX/include/"
    rm -rf "$WORK_DIR/build/libplacebo"
    meson setup "$WORK_DIR/build/libplacebo" "$s" --cross-file="$MESON_CROSS" --prefix="$PREFIX" \
        --default-library=static -Dopengl=enabled -Dd3d11=disabled -Dvulkan=disabled -Dshaderc=disabled \
        -Dglslang=disabled -Ddovi=disabled -Dlibdovi=disabled -Dlcms=enabled -Dxxhash=enabled \
        -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false
    ninja -C "$WORK_DIR/build/libplacebo" -j"$JOBS" install
    if [[ -f "$PREFIX/lib/placebo.a" && ! -f "$PREFIX/lib/libplacebo.a" ]]; then
        cp -f "$PREFIX/lib/placebo.a" "$PREFIX/lib/libplacebo.a"
    fi
}

build_dav1d() {
    local s; s="$(unpack_clean dav1d dav1d-1.5.1.tar.gz)"
    rm -rf "$WORK_DIR/build/dav1d"
    meson setup "$WORK_DIR/build/dav1d" "$s" --cross-file="$MESON_CROSS" --prefix="$PREFIX" \
        --default-library=static -Denable_tools=false -Denable_tests=false -Denable_asm=true
    ninja -C "$WORK_DIR/build/dav1d" -j"$JOBS" install
}

build_ogg() {
    local s; s="$(unpack_clean ogg libogg-1.3.5.tar.xz)"
    mkdir -p "$WORK_DIR/build/ogg" && pushd "$WORK_DIR/build/ogg" >/dev/null
    "$s/configure" --host="$TARGET" --prefix="$PREFIX" --enable-static --disable-shared \
        CC="$CC_BIN" CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_vorbis() {
    local s; s="$(unpack_clean vorbis libvorbis-1.3.7.tar.xz)"
    mkdir -p "$WORK_DIR/build/vorbis" && pushd "$WORK_DIR/build/vorbis" >/dev/null
    "$s/configure" --host="$TARGET" --prefix="$PREFIX" --enable-static --disable-shared --disable-oggtest \
        CC="$CC_BIN" CFLAGS="$COMMON_CFLAGS -I$PREFIX/include" LDFLAGS="$COMMON_LDFLAGS -L$PREFIX/lib"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_opus() {
    local s; s="$(unpack_clean opus opus-1.5.2.tar.gz)"
    mkdir -p "$WORK_DIR/build/opus" && pushd "$WORK_DIR/build/opus" >/dev/null
    "$s/configure" --host="$TARGET" --prefix="$PREFIX" --enable-static --disable-shared \
        --disable-doc --disable-extra-programs \
        CC="$CC_BIN" CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_lame() {
    local s; s="$(unpack_clean lame lame-3.100.tar.gz)"
    mkdir -p "$WORK_DIR/build/lame" && pushd "$WORK_DIR/build/lame" >/dev/null
    "$s/configure" --host="$TARGET" --prefix="$PREFIX" --enable-static --disable-shared \
        --disable-frontend --enable-nasm --disable-gtktest \
        CC="$CC_BIN" CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_x264() {
    local s; s="$(unpack_clean x264 x264-0.164.r3108.tar.gz)"
    mkdir -p "$WORK_DIR/build/x264" && pushd "$WORK_DIR/build/x264" >/dev/null
    CC="$CC_BIN" "$s/configure" --host="$TARGET" --cross-prefix="${TARGET}-" --prefix="$PREFIX" \
        --enable-static --disable-cli --enable-pic --enable-strip \
        --extra-cflags="$COMMON_CFLAGS" --extra-ldflags="$COMMON_LDFLAGS"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_uchardet() {
    local s; s="$(unpack_clean uchardet uchardet-0.0.8.tar.xz)"
    rm -rf "$WORK_DIR/build/uchardet"
    cmake -S "$s" -B "$WORK_DIR/build/uchardet" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TC" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC=ON -DBUILD_BINARY=OFF
    ninja -C "$WORK_DIR/build/uchardet" -j"$JOBS" install
}

build_nvcodec() {
    local s; s="$(unpack_clean nvcodec nv-codec-headers-n13.1.15.0.tar.gz)"
    make -C "$s" PREFIX="$PREFIX" install
}

build_ffmpeg() {
    local s; s="$(unpack_clean ffmpeg FFmpeg-n9.1.tar.gz)"
    rm -rf "$WORK_DIR/build/ffmpeg"
    mkdir -p "$WORK_DIR/build/ffmpeg" && pushd "$WORK_DIR/build/ffmpeg" >/dev/null
    "$s/configure" \
        --prefix="$PREFIX" \
        --arch=x86_64 \
        --target-os=mingw32 \
        --cross-prefix="${TARGET}-" \
        --cc="$CC_BIN" \
        --cxx="$CXX_BIN" \
        --pkg-config=pkg-config \
        --pkg-config-flags=--static \
        --enable-cross-compile \
        --enable-gpl \
        --enable-version3 \
        --enable-static \
        --disable-shared \
        --enable-ffmpeg \
        --enable-ffprobe \
        --disable-ffplay \
        --disable-doc \
        --disable-debug \
        --enable-runtime-cpudetect \
        --disable-w32threads \
        --enable-pthreads \
        --enable-zlib \
        --enable-iconv \
        --enable-schannel \
        --enable-d3d11va \
        --enable-dxva2 \
        --enable-ffnvcodec \
        --enable-nvdec \
        --enable-cuvid \
        --enable-libdav1d \
        --enable-libx264 \
        --enable-libmp3lame \
        --enable-libopus \
        --enable-libvorbis \
        --enable-libass \
        --enable-libfreetype \
        --enable-libharfbuzz \
        --enable-libfribidi \
        --enable-lcms2 \
        --extra-cflags="$COMMON_CFLAGS -pthread -I$PREFIX/include" \
        --extra-ldflags="$COMMON_LDFLAGS -pthread -L$PREFIX/lib" \
        --extra-version="dustan-repro"
    make -j"$JOBS"
    make install
    popd >/dev/null
}

build_mpv() {
    local s; s="$(unpack_clean mpv mpv-v0.42.0.tar.gz)"
    # mpv v0.42.0 vf_d3d11vpp.c (d3d-hwaccel) references helpers in video/out/gpu/d3d11_helpers.c
    sed -i "s/if features\['d3d11'\] or features\['egl-angle-win32'\]/if win32 or features['d3d11'] or features['egl-angle-win32']/" "$s/meson.build"
    rm -rf "$WORK_DIR/build/mpv"
    meson setup "$WORK_DIR/build/mpv" "$s" --cross-file="$MESON_CROSS" --prefix="$PREFIX" \
        --buildtype=release \
        -Ddefault_library=shared \
        -Dprefer_static=true \
        -Dlibmpv=true \
        -Dcplayer=false \
        -Dtests=false \
        -Dgpl=true \
        -Duchardet=enabled \
        -Dlcms2=enabled \
        -Dgl=enabled \
        -Dplain-gl=enabled \
        -Dd3d-hwaccel=enabled \
        -Dd3d9-hwaccel=enabled \
        -Dd3d11=disabled \
        -Dwasapi=enabled \
        -Dvulkan=disabled \
        -Dshaderc=disabled \
        -Dspirv-cross=disabled \
        -Dlua=disabled \
        -Djavascript=disabled \
        -Ddvdnav=disabled \
        -Dlibbluray=disabled \
        -Dvapoursynth=disabled \
        -Drubberband=disabled \
        -Dsdl2-gamepad=disabled \
        -Dsdl2-audio=disabled \
        -Dsdl2-video=disabled \
        -Dopenal=disabled \
        -Dlibarchive=disabled \
        -Dlibcurl=disabled
    ninja -C "$WORK_DIR/build/mpv" -j"$JOBS" install
}

run_step 01-zlib       build_zlib
run_step 02-iconv      build_iconv
run_step 03-fribidi    build_fribidi
run_step 04-freetype   build_freetype
run_step 05-harfbuzz   build_harfbuzz
run_step 06-libass     build_libass
run_step 07-lcms2      build_lcms2
run_step 08-xxhash     build_xxhash
run_step 09-libplacebo build_libplacebo
run_step 10-dav1d      build_dav1d
run_step 11-ogg        build_ogg
run_step 12-vorbis     build_vorbis
run_step 13-opus       build_opus
run_step 14-lame       build_lame
run_step 15-x264       build_x264
run_step 16-uchardet   build_uchardet
run_step 17-nvcodec    build_nvcodec
run_step 18-ffmpeg     build_ffmpeg
run_step 19-mpv        build_mpv

# ---- 3. Stage stripped binaries & headers + emit build provenance manifest ---
mkdir -p "$MPV_OUT/include/mpv" "$FFMPEG_OUT"
cp -f "$PREFIX/bin/libmpv-2.dll" "$MPV_OUT/libmpv-2.dll"
cp -f "$PREFIX/lib/libmpv.dll.a" "$MPV_OUT/libmpv.dll.a"
cp -f "$PREFIX/include/mpv/"*.h "$MPV_OUT/include/mpv/"
cp -f "$PREFIX/bin/ffmpeg.exe" "$FFMPEG_OUT/ffmpeg.exe"
cp -f "$PREFIX/bin/ffprobe.exe" "$FFMPEG_OUT/ffprobe.exe"
cp -f "$WORK_DIR/src/ffmpeg/COPYING.GPLv3" "$FFMPEG_OUT/FFmpeg-LICENSE.txt"

"${TARGET}-strip" --strip-unneeded "$MPV_OUT/libmpv-2.dll" "$FFMPEG_OUT/ffmpeg.exe" "$FFMPEG_OUT/ffprobe.exe"

for bin in "$MPV_OUT/libmpv-2.dll" "$FFMPEG_OUT/ffmpeg.exe" "$FFMPEG_OUT/ffprobe.exe"; do
    bad_deps="$("${TARGET}-objdump" -p "$bin" | grep 'DLL Name:' | grep -iE 'libwinpthread|libgcc|libstdc\+\+|libatomic|libssp|vulkan-1' || true)"
    if [[ -n "$bad_deps" ]]; then
        echo "ERROR: Forbidden non-OS DLL dependency in $bin:" >&2
        echo "$bad_deps" >&2
        exit 1
    fi
done

GCC_VER="$("$CC_BIN" --version | head -n 1)"
MESON_VER="$(meson --version)"
CMAKE_VER="$(cmake --version | head -n 1)"
NASM_VER="$(nasm --version)"
MPV_SHA="$(sha256sum "$MPV_OUT/libmpv-2.dll" | awk '{print $1}')"
FFMPEG_SHA="$(sha256sum "$FFMPEG_OUT/ffmpeg.exe" | awk '{print $1}')"
FFPROBE_SHA="$(sha256sum "$FFMPEG_OUT/ffprobe.exe" | awk '{print $1}')"

cat > "$MPV_OUT/BUILD-PROVENANCE.json" <<EOF
{
  "builder": "scripts/build-windows-media-deps.sh",
  "sourceDateEpoch": $SOURCE_DATE_EPOCH,
  "toolchain": {
    "target": "$TARGET",
    "gcc": "$GCC_VER",
    "meson": "$MESON_VER",
    "cmake": "$CMAKE_VER",
    "nasm": "$NASM_VER"
  },
  "outputs": {
    "libmpv-2.dll": "$MPV_SHA",
    "ffmpeg.exe": "$FFMPEG_SHA",
    "ffprobe.exe": "$FFPROBE_SHA"
  }
}
EOF
cp -f "$MPV_OUT/BUILD-PROVENANCE.json" "$FFMPEG_OUT/BUILD-PROVENANCE.json"

echo "=== Reproducible Windows Media Build Complete ==="
ls -lh "$MPV_OUT/libmpv-2.dll" "$FFMPEG_OUT/ffmpeg.exe" "$FFMPEG_OUT/ffprobe.exe"
cat "$MPV_OUT/BUILD-PROVENANCE.json"
