#!/usr/bin/env bash
# Builds the prebuilt third-party libraries that the Android build needs for
# a given ABI (default: armeabi-v7a, i.e. 32-bit ARM) and drops them in
# lib/<name>/android/<abi>/ exactly where Android.mk expects them.
#
# Requires: Android NDK (ANDROID_NDK_HOME), cmake, git, make, curl/tar.
# Usage:    ANDROID_NDK_HOME=/path/to/ndk tools/android32/build_libs.sh [abi]
set -euo pipefail

ABI="${1:-armeabi-v7a}"
API=24                                   # same as minSdkVersion in platform/app/build.gradle
LUA_TAG="v5.3.5"
SDL_REPO="https://github.com/robertkirkman/SDL.git"   # SDL 2.28.1 + coop patches (SDL_AndroidCopyAssetFilesToDir, etc.)
SDL_TAG="changes-coop-2.28.1"
CURL_TAG="curl-7_79_0"                   # existing libcurl.so is 7.79.0
JUICE_TAG="v1.6.2"                       # matches lib/coopnet/include
COOPNET_REF="${COOPNET_REF:-}"   # empty = default branch

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="${WORK_DIR:-$ROOT/build/android_libs_$ABI}"
NDK="${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME}"
TOOLCHAIN="$NDK/build/cmake/android.toolchain.cmake"
BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
JOBS="$(nproc)"

case "$ABI" in
  armeabi-v7a) TRIPLE="armv7a-linux-androideabi$API" ;;
  arm64-v8a)   TRIPLE="aarch64-linux-android$API" ;;
  x86)         TRIPLE="i686-linux-android$API" ;;
  x86_64)      TRIPLE="x86_64-linux-android$API" ;;
  *) echo "unsupported ABI $ABI"; exit 1 ;;
esac
CC="$BIN/clang --target=$TRIPLE"
CXX="$BIN/clang++ --target=$TRIPLE"
AR="$BIN/llvm-ar"
RANLIB="$BIN/llvm-ranlib"

mkdir -p "$WORK"
clone() { # clone <url> <tag> <dir>
  [ -d "$3/.git" ] || git clone --depth 1 --branch "$2" "$1" "$3"
}
cmake_common=(-DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" -DANDROID_ABI="$ABI"
  -DANDROID_PLATFORM="android-$API" -DANDROID_STL=c++_shared
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON)

# ---------------------------------------------------------------- Lua 5.3.5
echo "=== Lua $LUA_TAG ($ABI)"
clone https://github.com/lua/lua.git "$LUA_TAG" "$WORK/lua"
(
  cd "$WORK/lua"
  rm -f ./*.o liblua.a
  for f in lapi lcode lctype ldebug ldo ldump lfunc lgc llex lmem lobject lopcodes \
           lparser lstate lstring ltable ltm lundump lvm lzio lauxlib lbaselib lbitlib \
           lcorolib ldblib liolib lmathlib loslib lstrlib ltablib lutf8lib loadlib linit; do
    $CC -O2 -fPIC -DLUA_USE_POSIX -DLUA_USE_DLOPEN -c "$f.c" -o "$f.o"
  done
  "$AR" rcs liblua.a ./*.o
  "$RANLIB" liblua.a
)
mkdir -p "$ROOT/lib/lua/android/$ABI"
cp "$WORK/lua/liblua.a" "$ROOT/lib/lua/android/$ABI/liblua.a"

# ---------------------------------------------------------------- SDL2
echo "=== SDL2 $SDL_TAG ($ABI)"
clone "$SDL_REPO" "$SDL_TAG" "$WORK/SDL"
cmake -S "$WORK/SDL" -B "$WORK/SDL/build" "${cmake_common[@]}" \
  -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TEST=OFF -DSDL_TESTS=OFF
cmake --build "$WORK/SDL/build" -j"$JOBS"
mkdir -p "$ROOT/lib/sdl2/android/$ABI"
cp "$WORK/SDL/build/libSDL2.so" "$ROOT/lib/sdl2/android/$ABI/libSDL2.so"

# ---------------------------------------------------------------- curl (no TLS, like the 64-bit libs)
echo "=== curl $CURL_TAG ($ABI)"
clone https://github.com/curl/curl.git "$CURL_TAG" "$WORK/curl"
cmake -S "$WORK/curl" -B "$WORK/curl/build" "${cmake_common[@]}" \
  -DBUILD_SHARED_LIBS=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF \
  -DCURL_ENABLE_SSL=OFF -DCMAKE_USE_OPENSSL=OFF -DCMAKE_USE_LIBSSH2=OFF \
  -DHTTP_ONLY=ON -DCURL_ZLIB=ON -DCURL_DISABLE_LDAP=ON -DENABLE_IPV6=ON
cmake --build "$WORK/curl/build" -j"$JOBS"
mkdir -p "$ROOT/lib/curl/android/$ABI"
cp "$WORK/curl/build/lib/libcurl.so" "$ROOT/lib/curl/android/$ABI/libcurl.so"

# ---------------------------------------------------------------- libjuice
echo "=== libjuice $JUICE_TAG ($ABI)"
clone https://github.com/paullouisageneau/libjuice.git "$JUICE_TAG" "$WORK/libjuice"
cmake -S "$WORK/libjuice" -B "$WORK/libjuice/build" "${cmake_common[@]}" \
  -DNO_SERVER=ON -DNO_TESTS=ON -DBUILD_SHARED_LIBS=OFF
cmake --build "$WORK/libjuice/build" -j"$JOBS"
JUICE_A="$(find "$WORK/libjuice/build" -name 'libjuice*.a' | head -n1)"
mkdir -p "$ROOT/lib/coopnet/android/$ABI"
cp "$JUICE_A" "$ROOT/lib/coopnet/android/$ABI/libjuice.a"

# ---------------------------------------------------------------- coopnet client lib
echo "=== coopnet ${COOPNET_REF:-default branch} ($ABI)"
if [ ! -d "$WORK/coopnet/.git" ]; then
  git clone https://github.com/coop-deluxe/coopnet.git "$WORK/coopnet"
fi
[ -z "$COOPNET_REF" ] || git -C "$WORK/coopnet" checkout -q "$COOPNET_REF"
# The header the game compiles against must match the library we build.
if ! diff -q "$WORK/coopnet/common/libcoopnet.h" "$ROOT/lib/coopnet/include/libcoopnet.h" >/dev/null; then
  echo "WARNING: coopnet/common/libcoopnet.h differs from lib/coopnet/include/libcoopnet.h."
  echo "         Set COOPNET_REF to the commit the 64-bit libs were built from if the game fails to link."
fi
(
  cd "$WORK/coopnet"
  mkdir -p obj
  rm -f obj/*.o
  for f in common/*.cpp; do
    $CXX -std=c++11 -fPIC -O2 -w -DJUICE_STATIC -Icommon -I"$WORK/libjuice/include" -Ilib/include \
      -c "$f" -o "obj/$(basename "${f%.cpp}").o"
  done
  "$AR" rcs libcoopnet.a obj/*.o
)
cp "$WORK/coopnet/libcoopnet.a" "$ROOT/lib/coopnet/android/$ABI/libcoopnet.a"

echo "=== done: libraries for $ABI written under lib/*/android/$ABI/"
file "$ROOT"/lib/*/android/"$ABI"/* 2>/dev/null || true
