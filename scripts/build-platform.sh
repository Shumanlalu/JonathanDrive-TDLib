#!/bin/bash
# Build official TDLib (tdjson static) + OpenSSL for one Apple platform.
#
# Usage: scripts/build-platform.sh <iOS|iOS-simulator>
#
# Everything is pinned:
#   TDLIB_TAG=v1.8.71
#   Python-Apple-support commit used by TDLib's own example/ios/build-openssl.sh
#   OpenSSL version comes from TDLib's pinned Python-Apple-support.patch
#
# The output is:
#   output/<platform>/lib/libtdjson.a   (TDLib + OpenSSL, single static archive)
#   output/<platform>/include/...       (public TDLib JSON headers)
#   output/<platform>/BUILD_INFO.txt

set -euo pipefail

PLATFORM="${1:?usage: build-platform.sh <iOS|iOS-simulator>}"
TDLIB_TAG="v1.8.71"
BEEWARE_COMMIT="6f43aba0ddd5a9f52f39775d0141bd4363614020"
IOS_DEPLOYMENT_TARGET="16.0"

case "$PLATFORM" in
  iOS)
    IOS_PLATFORM="OS"
    ;;
  iOS-simulator)
    IOS_PLATFORM="SIMULATOR"
    ;;
  *)
    echo "Unsupported platform: $PLATFORM" >&2
    exit 1
    ;;
esac

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$REPO_ROOT/work"
mkdir -p "$WORK"

echo "==> Building $PLATFORM (IOS_PLATFORM=$IOS_PLATFORM), TDLib $TDLIB_TAG"

# ---------------------------------------------------------------- TDLib source
if [ ! -d "$WORK/td/.git" ]; then
  rm -rf "$WORK/td"
  git clone --depth 1 --branch "$TDLIB_TAG" https://github.com/tdlib/td.git "$WORK/td"
fi
TDLIB_COMMIT="$(git -C "$WORK/td" rev-parse HEAD)"
echo "TDLib commit: $TDLIB_COMMIT"

# ------------------------------------------------------------- OpenSSL (official pinned path)
if [ ! -d "$WORK/Python-Apple-support/.git" ]; then
  rm -rf "$WORK/Python-Apple-support"
  git clone https://github.com/beeware/Python-Apple-support "$WORK/Python-Apple-support"
fi

PATCH_FILE="$WORK/Python-Apple-support.patch"
curl -fsSL "https://raw.githubusercontent.com/tdlib/td/$TDLIB_TAG/example/ios/Python-Apple-support.patch" -o "$PATCH_FILE"

(
  cd "$WORK/Python-Apple-support"
  git fetch --all --tags
  git checkout --force "$BEEWARE_COMMIT"
  git reset --hard "$BEEWARE_COMMIT"
  git clean -fdx
  git apply "$PATCH_FILE"
  # -j deliberately not used: the upstream Makefile says parallel make fails.
  make "OpenSSL-$PLATFORM"
)

OPENSSL_DIR="$WORK/td/example/ios/third_party/openssl/$PLATFORM"
rm -rf "$OPENSSL_DIR"
mkdir -p "$OPENSSL_DIR/lib"
cp "$WORK/Python-Apple-support/merge/$PLATFORM/openssl/lib/libcrypto.a" "$OPENSSL_DIR/lib/"
cp "$WORK/Python-Apple-support/merge/$PLATFORM/openssl/lib/libssl.a" "$OPENSSL_DIR/lib/"
cp -R "$WORK/Python-Apple-support/merge/$PLATFORM/openssl/include" "$OPENSSL_DIR/include"
OPENSSL_VERSION="$(sed -n 's/^OPENSSL_VERSION=//p' "$WORK/Python-Apple-support/Makefile" | head -1)"
echo "OpenSSL version: $OPENSSL_VERSION"

# ------------------------------------------- Pregenerate TDLib TL source files
# Required when not building TDLib for the host macOS first (see example/ios/README.md).
mkdir -p "$WORK/native-build"
cmake -S "$WORK/td" -B "$WORK/native-build" -DTD_GENERATE_SOURCE_FILES=ON
cmake --build "$WORK/native-build" -j"$(sysctl -n hw.ncpu)"

# --------------------------------------------------------------- TDLib build
BUILD_DIR="$WORK/build-$PLATFORM"
INSTALL_DIR="$WORK/install-$PLATFORM"
rm -rf "$BUILD_DIR" "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR"

cmake -S "$WORK/td" -B "$BUILD_DIR" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$INSTALL_DIR" \
  -DCMAKE_TOOLCHAIN_FILE="$WORK/td/CMake/iOS.cmake" \
  -DIOS_PLATFORM="$IOS_PLATFORM" \
  -DIOS_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET" \
  -DOPENSSL_FOUND=1 \
  -DOPENSSL_CRYPTO_LIBRARY="$OPENSSL_DIR/lib/libcrypto.a" \
  -DOPENSSL_SSL_LIBRARY="$OPENSSL_DIR/lib/libssl.a" \
  -DOPENSSL_INCLUDE_DIR="$OPENSSL_DIR/include" \
  -DOPENSSL_LIBRARIES="$OPENSSL_DIR/lib/libcrypto.a;$OPENSSL_DIR/lib/libssl.a" \
  -DTD_INSTALL_SHARED_LIBRARIES=OFF \
  -DTD_INSTALL_STATIC_LIBRARIES=ON \
  -DTD_ENABLE_LTO=OFF \
  -DBUILD_TESTING=OFF

cmake --build "$BUILD_DIR" --target install -j"$(sysctl -n hw.ncpu)"

# ------------------------------------------------------ Merge into one archive
OUT_DIR="$REPO_ROOT/output/$PLATFORM"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/lib" "$OUT_DIR/include"
cp -R "$INSTALL_DIR/include/." "$OUT_DIR/include/"

TDLIB_LIBS=()
while IFS= read -r library; do
  TDLIB_LIBS+=("$library")
done < <(find "$INSTALL_DIR/lib" -maxdepth 1 -name '*.a' -print | sort)
if [ "${#TDLIB_LIBS[@]}" -eq 0 ]; then
  echo "No TDLib static libraries were installed" >&2
  exit 1
fi

# Put tdjson_static first so its C entry points can never be shadowed by a
# duplicate member name coming from another archive.
JSON_STATIC_LIB=""
for library in "${TDLIB_LIBS[@]}"; do
  if [ "$(basename "$library")" = "libtdjson_static.a" ]; then
    JSON_STATIC_LIB="$library"
  fi
done

MERGED_LIBS=()
if [ -n "$JSON_STATIC_LIB" ]; then
  MERGED_LIBS+=("$JSON_STATIC_LIB")
fi
for library in "${TDLIB_LIBS[@]}"; do
  if [ "$library" != "$JSON_STATIC_LIB" ]; then
    MERGED_LIBS+=("$library")
  fi
done

if [ "${#MERGED_LIBS[@]}" -ne "${#TDLIB_LIBS[@]}" ]; then
  echo "libtdjson_static.a was not found in the installed libraries" >&2
  exit 1
fi

libtool -static -o "$OUT_DIR/lib/libtdjson.a" \
  "${MERGED_LIBS[@]}" \
  "$OPENSSL_DIR/lib/libcrypto.a" \
  "$OPENSSL_DIR/lib/libssl.a"

# Sanity checks: the C JSON entry points and the Telegram core must be present.
#
# IMPORTANT: do not pipe `nm` into `grep -q`. Under `set -o pipefail`, grep -q
# exits as soon as it matches, which closes the pipe; on a multi-hundred-MB
# archive `nm` is still streaming and dies with SIGPIPE, making the pipeline
# report failure even when the symbol exists. Capture the symbol table first.
SYMBOL_DUMP="$WORK/symbols-$PLATFORM.txt"
SYMBOL_ERR="$WORK/symbols-$PLATFORM.err"
if ! nm -gU "$OUT_DIR/lib/libtdjson.a" > "$SYMBOL_DUMP" 2> "$SYMBOL_ERR"; then
  echo "nm failed while reading libtdjson.a" >&2
  cat "$SYMBOL_ERR" >&2
  exit 1
fi

for symbol in td_json_client_create td_json_client_send td_create_client_id td_send td_receive; do
  if ! grep -q "_${symbol}\$" "$SYMBOL_DUMP"; then
    echo "libtdjson.a is missing ${symbol}" >&2
    echo "--- nm stderr ---" >&2
    cat "$SYMBOL_ERR" >&2 || true
    exit 1
  fi
done

echo "Architectures: $(lipo -archs "$OUT_DIR/lib/libtdjson.a")"
echo "Merged archive: $(ls -lh "$OUT_DIR/lib/libtdjson.a" | awk '{print $5}')"
echo "Global defined symbols: $(wc -l < "$SYMBOL_DUMP" | tr -d ' ') lines"

{
  echo "platform=$PLATFORM"
  echo "tdlib_tag=$TDLIB_TAG"
  echo "tdlib_commit=$TDLIB_COMMIT"
  echo "openssl_version=$OPENSSL_VERSION"
  echo "beeware_commit=$BEEWARE_COMMIT"
  echo "ios_deployment_target=$IOS_DEPLOYMENT_TARGET"
  echo "built_at_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "xcode=$(xcodebuild -version | tr '\n' ' ')"
} > "$OUT_DIR/BUILD_INFO.txt"

echo "==> Done: $OUT_DIR"
find "$OUT_DIR" -maxdepth 3 -type f | sort
