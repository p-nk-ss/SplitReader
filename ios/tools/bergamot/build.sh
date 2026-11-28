#!/usr/bin/env bash
#
# Builds BergamotKit.xcframework (static bergamot-translator + the C API in bergamot_c.cpp) for
# iOS devices (arm64) and the iOS simulator (arm64) into ios/Packages/BergamotKit/.
#
# One-shot developer script, the iOS twin of tools/bergamot/build.sh: re-run it only when bumping
# BERGAMOT_COMMIT, a patch, or bergamot_c.cpp. Re-runnable: patches already applied are skipped and
# CMake configures incrementally. See ios/tools/bergamot/README.md.
#
# Requires: Xcode (iphoneos + iphonesimulator SDKs) and the Android SDK's CMake 4.1.2 (ships ninja).
# Override with SDK_CMAKE_BIN=..., WORK=..., JOBS=... in the environment.
# `build.sh --checkout-only` stops after clone + patches (used to author new patches).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
SDK_CMAKE_BIN="${SDK_CMAKE_BIN:-$HOME/Library/Android/sdk/cmake/4.1.2/bin}"
WORK="${WORK:-$HERE/work}"
BERGAMOT_REPO="https://github.com/browsermt/bergamot-translator.git"
BERGAMOT_COMMIT="${BERGAMOT_COMMIT:-9271618ebbdc5d21ac4dc4df9e72beb7ce644774}"   # v0.4.5+9271618, 2024-05-12 (same as Android)
DEPLOYMENT_TARGET=26.0
JOBS="${JOBS:-$(sysctl -n hw.logicalcpu 2>/dev/null || echo 8)}"
PACKAGE="$ROOT/ios/Packages/BergamotKit"
XCFRAMEWORK="$PACKAGE/BergamotKit.xcframework"

# CMake 4 dropped compatibility with `cmake_minimum_required(<3.5)`, which ruy's clog and pcre2
# still declare. It has to be in the environment too: pcre2 is an ExternalProject.
export CMAKE_POLICY_VERSION_MINIMUM=3.5
export PATH="$SDK_CMAKE_BIN:$PATH"

CMAKE="$SDK_CMAKE_BIN/cmake"
NINJA="$SDK_CMAKE_BIN/ninja"
for f in "$CMAKE" "$NINJA"; do
  [ -x "$f" ] || { echo "missing required tool: $f" >&2; exit 1; }
done
xcrun --sdk iphoneos --show-sdk-path >/dev/null
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null

SRC="$WORK/src"
MARIAN="$SRC/3rd_party/marian-dev"
SENTENCEPIECE="$MARIAN/src/3rd_party/sentencepiece"
SSPLIT="$SRC/3rd_party/ssplit-cpp"
ANDROID_PATCHES="$ROOT/tools/bergamot/patches"
IOS_PATCHES="$HERE/patches"

mkdir -p "$WORK"

# Network steps are retried: a flaky connection must not fail a 30-minute build at its first minute.
retry() {
  local n
  for n in 1 2 3 4 5; do
    "$@" && return 0
    echo "    attempt $n failed: $*; retrying in 20 s" >&2
    sleep 20
  done
  return 1
}

echo "==> checkout $BERGAMOT_COMMIT"
[ -d "$SRC/.git" ] || retry git clone "$BERGAMOT_REPO" "$SRC"
git -C "$SRC" checkout --quiet "$BERGAMOT_COMMIT"
# Only the submodules this build compiles. Unlike the Android script's --recursive clone, this skips
# onnxjs (and its large eigen mirror), fbgemm, nccl, pybind11, websocket server and test suites,
# all of which the CMake flags below switch off.
# marian's CMake runs `git submodule update --init --recursive` unconditionally at configure time;
# update=none keeps it from cloning the skipped ones (the onnxjs eigen mirror alone is hundreds of MB).
for sm in bergamot-translator-tests 3rd_party/pybind11; do
  git -C "$SRC" config "submodule.$sm.update" none
done
retry git -C "$SRC" submodule update --init --quiet 3rd_party/marian-dev 3rd_party/ssplit-cpp
for sm in examples regression-tests src/3rd_party/nccl src/3rd_party/fbgemm \
          src/3rd_party/simple-websocket-server src/3rd_party/onnxjs; do
  git -C "$MARIAN" config "submodule.$sm.update" none
done
retry git -C "$MARIAN" submodule update --init --quiet \
  src/3rd_party/intgemm src/3rd_party/sentencepiece src/3rd_party/simd_utils
retry git -C "$MARIAN" submodule update --init --recursive --quiet src/3rd_party/ruy

# Applies a patch unless it is already applied, so the script is re-runnable.
apply_patch() {
  local repo="$1" patch="$2"
  if git -C "$repo" apply -R --check "$patch" >/dev/null 2>&1; then
    echo "    already applied: $(basename "$patch")"
  else
    git -C "$repo" apply "$patch"
    echo "    applied: $(basename "$patch")"
  fi
}

echo "==> patches"
# Android's 0001/0002 are bionic-only and 0003 only matters on x86; 0004 is a clang fix.
apply_patch "$SENTENCEPIECE" "$ANDROID_PATCHES/0004-sentencepiece-trainer-kanytype-const.patch"
IOS_PATCH_LIST=(
  # "<repo dir relative to src>:<patch file in ios/tools/bergamot/patches>"
  "3rd_party/marian-dev:0101-marian-targetarch-accept-arm64.patch"
  "3rd_party/marian-dev:0102-zlib-no-fdopen-macro-on-apple.patch"
  "3rd_party/ssplit-cpp:0103-ssplit-pcre2-ios-cross-build-no-jit.patch"
  "3rd_party/marian-dev:0104-marian-callstack-constexpr-array-sizes.patch"
  "3rd_party/marian-dev:0105-marian-binary-model-bounds-check.patch"
)
for entry in ${IOS_PATCH_LIST[@]+"${IOS_PATCH_LIST[@]}"}; do
  [ -n "$entry" ] || continue
  repo="${entry%%:*}" patch="${entry#*:}"
  apply_patch "$SRC/$repo" "$IOS_PATCHES/$patch"
done

[ "${1:-}" = "--checkout-only" ] && { echo "==> checkout only: done"; exit 0; }

# The glue's flags mirror what marian compiles its sources with on arm (see tools/bergamot/build.sh):
# -DSSE/-DFMA select simd_utils' NEON emulation of the SSE intrinsics functional/operators.h uses.
GLUE_FLAGS=(
  -std=gnu++17 -O3 -DNDEBUG -fPIC -pthread
  -Wno-unused-result -Wno-unknown-warning-option -Wno-unused-value
  -Wno-enum-constexpr-conversion -fno-strict-aliasing -Wno-comment
  -Wno-deprecated-declarations -Wno-unknown-pragmas
  -DCOMPILE_CPU=1 -DUSE_SENTENCEPIECE -D_USE_INTERNAL_STRING_VIEW -DUSE_PTHREADS
  -DARM -DSSE -DFMA -DUSE_RUY_SGEMM=1 -DCPUINFO_SUPPORTED_PLATFORM=1
  -flax-vector-conversions
)

# build_slice <sdk> <clang target triple> <slice name>
build_slice() {
  local sdk="$1" triple="$2" slice="$3"
  local out="$WORK/build-$slice"
  local sysroot
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"

  echo "==> cmake configure $slice"
  # USE_APPLE_ACCELERATE=OFF + USE_RUY_SGEMM=ON: the same GEMM path as Android (marian's Accelerate
  # branch hard-codes the macOS command-line-tools SDK headers). GIT_SUBMODULE=OFF stops bergamot's
  # CMake from running `git submodule update --init --recursive` and fetching what checkout skipped.
  # CMAKE_MACOSX_BUNDLE=OFF: on iOS CMake makes every executable (sentencepiece's spm_* tools, never
  # built here) an app bundle, and their install() rules then fail to configure.
  # CMAKE_SYSTEM_PROCESSOR=arm64: CMake leaves it empty for a toolchain-less iOS build, and cpuinfo
  # (ruy's CPU detection) then compiles without its arm/mach sources (undefined cpuinfo_isa).
  "$CMAKE" -S "$SRC" -B "$out" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$NINJA" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sysroot" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_SYSTEM_PROCESSOR=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_BUILD_TYPE=Release \
    -DGIT_SUBMODULE=OFF \
    -DCMAKE_MACOSX_BUNDLE=OFF \
    -DBUILD_ARCH=armv8-a \
    -DCOMPILE_CUDA=OFF -DCOMPILE_TESTS=OFF -DCOMPILE_WASM=OFF \
    -DUSE_SENTENCEPIECE=ON -DUSE_MKL=OFF -DUSE_FBGEMM=OFF -DUSE_NCCL=OFF -DUSE_DOXYGEN=OFF \
    -DUSE_STATIC_LIBS=ON -DSSPLIT_USE_INTERNAL_PCRE2=ON \
    -DUSE_APPLE_ACCELERATE=OFF -DUSE_RUY_SGEMM=ON

  echo "==> build $slice"
  "$CMAKE" --build "$out" --target bergamot-translator -j "$JOBS"

  echo "==> compile bergamot_c.cpp ($slice)"
  xcrun --sdk "$sdk" clang++ -target "$triple" -isysroot "$sysroot" \
    "${GLUE_FLAGS[@]}" \
    -I"$PACKAGE/include" \
    -I"$SRC" -I"$SRC/src" \
    -I"$MARIAN/src" -I"$MARIAN/src/3rd_party" \
    -I"$MARIAN/src/3rd_party/SQLiteCpp/include" \
    -I"$MARIAN/src/3rd_party/sentencepiece" \
    -I"$MARIAN/src/3rd_party/sentencepiece/third_party/protobuf-lite" \
    -I"$MARIAN/src/3rd_party/intgemm" \
    -I"$MARIAN/src/3rd_party/ruy" \
    -I"$MARIAN/src/3rd_party/ruy/third_party/cpuinfo/include" \
    -I"$SSPLIT/src/ssplit" \
    -I"$SSPLIT/src/3rd-party/CLI11" \
    -I"$out/3rd_party/marian-dev/src/3rd_party/intgemm" \
    -I"$out/3rd_party/marian-dev/src/3rd_party" \
    -I"$out/local/include" -I"$out/include" \
    -c "$HERE/bergamot_c.cpp" -o "$out/bergamot_c.o"

  echo "==> merge libbergamot.a ($slice)"
  local archives=(
    "$out/src/translator/libbergamot-translator.a"
    "$out/libmarian.a"
    "$out/libssplit.a"
    "$out/lib/libpcre2-8.a"
  )
  # sentencepiece, protobuf-lite, ruy, cpuinfo, clog
  while IFS= read -r a; do archives+=("$a"); done < <(find "$out/3rd_party" -name '*.a' | sort)
  local a
  for a in "${archives[@]}"; do [ -f "$a" ] || { echo "missing archive: $a" >&2; exit 1; }; done
  mkdir -p "$out/merged"
  xcrun libtool -static -no_warning_for_no_symbols -o "$out/merged/libbergamot.a" "$out/bergamot_c.o" "${archives[@]}"
  xcrun strip -S "$out/merged/libbergamot.a"
  ls -l "$out/merged/libbergamot.a"
}

build_slice iphoneos arm64-apple-ios$DEPLOYMENT_TARGET ios-arm64
build_slice iphonesimulator arm64-apple-ios$DEPLOYMENT_TARGET-simulator ios-arm64-simulator

echo "==> xcframework"
rm -rf "$XCFRAMEWORK"
xcodebuild -create-xcframework \
  -library "$WORK/build-ios-arm64/merged/libbergamot.a" -headers "$PACKAGE/include" \
  -library "$WORK/build-ios-arm64-simulator/merged/libbergamot.a" -headers "$PACKAGE/include" \
  -output "$XCFRAMEWORK"
plutil -p "$XCFRAMEWORK/Info.plist" | grep -E 'LibraryIdentifier|SupportedPlatformVariant'
du -sh "$XCFRAMEWORK"

echo "==> done"
