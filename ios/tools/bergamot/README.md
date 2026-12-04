# bergamot-translator for iOS (BergamotKit)

The iOS twin of `tools/bergamot/` (Android). It builds the same pinned bergamot-translator for
iOS devices and the iOS simulator as a static-library xcframework,
`ios/Packages/BergamotKit/BergamotKit.xcframework`, behind a 5-function C API
(`ios/Packages/BergamotKit/include/bergamot_c.h`). Swift code does `import BergamotKit`.

## Pins

| What | Value |
|------|-------|
| bergamot-translator | `9271618ebbdc5d21ac4dc4df9e72beb7ce644774` (v0.4.5+9271618, 2024-05-12): the same commit Android uses |
| marian-dev (submodule at that pin) | `2781d735d4a10dca876d61be587afdab2726293c` |
| ssplit-cpp (submodule) | `a311f9865ade34db1e8e080e6cc146f55dafb067` |
| pcre2 (downloaded by ssplit's CMake) | 10.39 |
| Slices | `ios-arm64` (devices), `ios-arm64-simulator` (Apple-silicon simulator only, no x86_64) |
| Deployment target | iOS 26.0, no bitcode |
| Toolchain used | Xcode 26.6 (iOS 26.5 SDKs), Android SDK CMake 4.1.2 + its Ninja |
| GEMM path | ruy SGEMM + simd_utils NEON (`-DARM -DSSE -DFMA -DUSE_RUY_SGEMM=1`), the same as Android arm64. Marian's Apple Accelerate path is switched off. |

## Commands (from the repository root)

| Purpose | Command |
|---------|---------|
| Build the xcframework (clone, patch, both slices) | `ios/tools/bergamot/build.sh` |
| Only clone + patch (to write a new patch) | `ios/tools/bergamot/build.sh --checkout-only` |
| Download the en→de test pack | `ios/tools/bergamot/fetch-pack.sh en de` |
| Run the tests | `cd ios/Packages/BergamotKit && TEST_RUNNER_BERGAMOT_PACKS=$PWD/../../tools/bergamot/packs xcodebuild test -scheme BergamotKit -destination 'platform=iOS Simulator,name=iPhone 17'` |

- `build.sh` clones into `ios/tools/bergamot/work` (gitignored) and can be re-run: patches already
  applied are skipped and CMake configures incrementally. If you change a CMake cache flag that
  CMake fixes at first configure (such as `CMAKE_SYSTEM_PROCESSOR`), delete `work/build-*` first.
  It fetches only the submodules the build compiles. The onnxjs/eigen, fbgemm, nccl, pybind11,
  websocket and test-suite submodules are set to `update=none`, because marian's CMake runs
  `git submodule update --init --recursive` at configure time. Network steps are retried.
- `fetch-pack.sh <src> <tgt>` reads the app's pinned `app/src/main/assets/bergamot/manifest.json`,
  downloads that pair into `ios/tools/bergamot/packs/<src><tgt>/` (gitignored), gunzips it and
  names the files as Android does (`model.bin`, `vocab.spm`, `vocab.trg.spm` for en→zh/ja/ko,
  `lex.s2t.bin`). It checks the model's sha256 and size from the manifest (the manifest has no
  checksums for vocab or shortlist files). Downloads resume, and verified files are skipped.
- The tests read `BERGAMOT_PACKS`, which xcodebuild passes from `TEST_RUNNER_BERGAMOT_PACKS`.
  The simulator reads host paths. Without it, the ten pack-dependent tests (of 15) are skipped
  with a message.
  The en→de test prints `BERGAMOT_TIMING:` for a 602-character paragraph.

## Patches

`build.sh` applies these in order. Android's `0001`/`0002` (bionic iconv/glob) and `0003` (x86
faiss) are not applied.

| Patch | Repository | Why |
|-------|------------|-----|
| `tools/bergamot/patches/0004-sentencepiece-trainer-kanytype-const.patch` (Android's) | sentencepiece | Recent clang rejects the `constexpr` enum cast in the trainer. |
| `0101-marian-targetarch-accept-arm64.patch` | marian-dev | `TargetArch.cmake` fails with `Invalid OS X arch name: arm64` on Apple and never selects the ARM path (ruy, simd_utils, `-DARM`). It now maps `arm64` to `armv8`. |
| `0102-zlib-no-fdopen-macro-on-apple.patch` | marian-dev (bundled zlib) | `zutil.h` defines `fdopen(fd,mode)` as `NULL` when `TARGET_OS_MAC` is set, which breaks the SDK's `<stdio.h>` declaration. Only classic `MACOS` gets that macro now, as in newer zlib. Other iOS builds of this code reported the problem. It was applied before the first build, so the failure was not reproduced here. |
| `0103-ssplit-pcre2-ios-cross-build-no-jit.patch` | ssplit-cpp | Without this, pcre2's ExternalProject sub-build is built for the macOS host. The patch passes the iOS sysroot, arch and deployment target to it, turns off JIT (iOS does not allow W+X pages) and skips pcre2grep and the tests. |
| `0104-marian-callstack-constexpr-array-sizes.patch` | marian-dev | `ExceptionWithCallStack.cpp` declares stack arrays with non-const sizes, and Xcode 26 clang makes that an error under marian's `-Werror` (`-Wvla-cxx-extension`). The sizes are now `constexpr`. |
| `0105-marian-binary-model-bounds-check.patch` | marian-dev | `io::binary::loadItems` parsed `model.bin` with no bounds checks, so a truncated or empty file (an interrupted download, or a file cut short by a full disk) crashed with SIGSEGV on the first translate. Every read is now counted against the bytes left in the file, before each length is used to allocate, and an overrun ABORTs, which the wrapper turns into an error. In-memory loads stay unbounded, as before. |

These CMake flags are needed on top of the Android flag set. They are not patches:

- `-DCMAKE_SYSTEM_PROCESSOR=arm64`: CMake leaves this empty for an iOS build without a toolchain
  file, and cpuinfo then leaves out its arm/mach sources (link error: undefined `_cpuinfo_isa`).
- `-DCMAKE_MACOSX_BUNDLE=OFF`: otherwise sentencepiece's `spm_*` tools fail to configure as app bundles.
- `-DGIT_SUBMODULE=OFF`: stops bergamot's CMake from fetching every submodule recursively.
- `-DUSE_APPLE_ACCELERATE=OFF -DUSE_RUY_SGEMM=ON`: marian's Accelerate branch hard-codes the
  macOS Command Line Tools SDK headers.

## Module map

The xcframework's `Headers` holds `bergamot_c.h` and `module.modulemap` (copied from
`ios/Packages/BergamotKit/include`). The module map declares `module BergamotKit` and autolinks
`c++` and `iconv` (pathie-cpp uses iconv, which iOS provides). There is no wrapper target:
`Package.swift` has a binary target and a test target. Accelerate is not needed.

## Sizes and speed (measured 2026-11-28)

| Item | Size |
|------|------|
| `ios-arm64/libbergamot.a` (debug symbols stripped with `strip -S`) | 36.3 MB |
| `ios-arm64-simulator/libbergamot.a` (`strip -S`) | 36.3 MB |
| `BergamotKit.xcframework` | ≈ 70 MB on disk (one slice gzips to 10.5 MB) |
| Linked into the test bundle (simulator, Debug, dead-stripped) | 9.4 MB executable |

`strip -S -x` saves only 1 MB more, because marian's template code (30 MB of `libmarian.a`)
dominates. **The xcframework is over the 60 MB commit limit, so it is gitignored and not
committed**, unlike Android's `.so`. Run `build.sh` once after cloning.

Build time: about 2 minutes for both slices from a clean `work/build-*` on an Apple-silicon Mac,
plus the first clone.

Translation speed in the iPhone 17 simulator (iOS 26.5), en→de base-memory pack: the
602-character paragraph took **0.13–0.20 s** over several runs. The first sentence-level call
after load is included in the test's 0.5 s total.

Device result: pending (to be recorded after the user's run).

## C API contract

See `bergamot_c.h`. Handles are keys in a table, not pointers, so an unknown, zero or unloaded
handle fails (`translate`) or does nothing (`unload`). One global mutex serialises every call into
the engine, as in the JNI wrapper. Every entry point catches all exceptions.

Marian reports missing or corrupt files through `ABORT`, which by default calls `std::abort()`.
The wrapper calls `marian::setThrowExceptionOnAbort(true)` so they become exceptions. It also
creates the translation service, and with it marian's loggers, before the first load. Otherwise
a failed load registers spdlog's `general` logger and every later translate fails with "logger
with name 'general' already exists".

If a translate throws, the wrapper retires that handle. Later translates on it fail with "this
model failed earlier and must be loaded again", until it is unloaded. The wrapper also replaces
the service. Otherwise the service's queue keeps the failed model and its unbatched sentences, and
the next translate on another handle (the normal case when pivoting through English) runs them,
fails with the wrong error, and leaves its own request queued with a callback into a returned
stack frame. Models keep no reference to the service, so other live handles keep working. The
old service's loggers are dropped with it, so the new service registers them again without the
"already exists" error. The service is also never destroyed at exit: as a static `unique_ptr` it
outlived spdlog's registry, and its destructor called `std::terminate` on every process exit.
The handle tables (loaded models and retired handles) and the global mutex are likewise heap
objects built on first use and never destroyed, so no model still loaded at exit is torn down after
marian's and spdlog's statics, and a thread still inside a call at exit never meets a destroyed
mutex (until Phase 2 they were statics with exit-time destructors).

What comes back as 0 / NULL plus an error, each pinned by a test:
- malformed YAML;
- missing files (vocab first);
- garbage vocab;
- a truncated shortlist (at `bergamot_load`);
- a missing, empty, truncated or wrong-version `model.bin`. These fail at the first
  `bergamot_translate`, because marian reads the model lazily and `bergamot_load` succeeds on a
  bad model;
- a failed multi-batch translate while another handle is loaded (the other handle stays correct);
- unknown and zero handles.

What is not caught:
- A shortlist whose magic number is damaged is silently read as a *text* shortlist, and
  translations come out as garbage.
- The shortlist checksum is off, because the config passes `shortlist: [path, false]`, as
  Android does.
- A `model.bin` of plausible length whose item headers contradict the tensor shapes can still
  read out of bounds.
- An `ABORT` or throw inside a destructor or `noexcept` code still terminates the process.

So verify packs by checksum before loading, as Android does for the model. Phase 2 should also
store and verify vocab and shortlist hashes. *Handled (Plan 2A):* the pack store writes the sha256
of every pack file to `hashes.v1` at install, and the engine verifies a pack against it before its
first load in a process (`BergamotModelStore.verify`).

### Notes for Phase 2 (the Swift engine)

- `bergamot_last_error()` is **thread-local** and reset by the next `load`/`translate`/`unload`
  on that thread. Read it synchronously, right after the failing call, on the same thread: no
  `await` or other suspension point in between, because a Swift task may resume on another thread.
- The first time marian constructs a service (the first `bergamot_load`), it installs a
  process-wide `std::set_terminate` handler (`marian-dev/src/common/logging.cpp`,
  `setErrorHandlers`). A crash reporter added later that also hooks `std::terminate` must be
  installed with that in mind. Marian's SIGSEGV handler is compiled only under `__unix__`, so it
  is not installed on Apple platforms.
- A successful `bergamot_load` does not prove the model file is readable. Treat the first
  translate's failure like a load failure: unload and load again, and delete and re-download the
  pack only if the fresh load and its first translate fail again (see "Open items for Phase 2").
- Marian's loggers are off (bergamot sets level `off`), so ABORT messages reach only
  `bergamot_last_error()`, not stderr.

## Open items for Phase 2

Known hazards of this build and wrapper that the Swift engine (or a later rebuild) must deal with.
None of them breaks the Phase 0 tests. Items marked *Handled (Plan 2A)* are dealt with by the
translation core (`MirrolitData/Bergamot`); the rest are still open.

- **The static library exports marian, protobuf-lite, pcre2, zlib and yaml-cpp symbols.** A later
  SDK or dependency that links its own copy may give duplicate symbols. Hiding them needs a
  prelinked object (`ld -r`) with an exported-symbols list of the five `bergamot_*` functions.
- **`module.modulemap` sits at the root of the xcframework's `Headers`.** A second static
  xcframework laid out the same way would collide with it; move it into a `BergamotKit/`
  subdirectory if that happens.
- **Any engine exception retires the handle**, even a transient one (for example out of memory).
  The engine must unload and load the pack again, and delete the pack only if a fresh load (and
  its first translate) fails again. *Handled (Plan 2A):* `BergamotEngine` retires the model on a
  failed translate; when the first translate after a fresh load fails twice in a row, the pack is
  hash-checked again and condemned only if the check fails (the provider then downloads it again);
  a hash-intact pack is never deleted (it would download byte-identical).
- **`bergamot_load` holds the global mutex while it reads vocab and shortlist files**, so a load
  blocks every translate on other handles for that time.
- **Size:** `libsentencepiece_train.a` and ruy's avx stub archives are merged into
  `libbergamot.a` although nothing calls them. Leaving them out would shrink the archive (the linked
  app is dead-stripped, so the gain is in download and build size).
- **Vocab and shortlist have no hash in the manifest.** A damaged shortlist gives garbage output
  silently (see "What is not caught"). The engine should hash-check every pack file, not only
  `model.bin`, which needs the hashes added to the manifest. *Handled (Plan 2A), without changing
  the manifest:* every file is hashed at install into `hashes.v1` and verified before the first load;
  a file damaged before or during the download (with a valid gzip stream) is still recorded as it
  arrived — only the model is checked against the manifest.
- **Call the bridge from one dedicated serial executor**, not the cooperative thread pool: every
  call blocks for the whole load or translate, and `bergamot_last_error()` is per thread.
  *Handled (Plan 2A):* `BergamotEngine` is an actor whose executor is one thread of its own
  (`BergamotThread`), and it calls only `loadOrThrow` / `translateOrThrow`.
- **A pin bump needs `work/` deleted** (`ios/tools/bergamot/work`): `build.sh` skips patches it
  already applied and configures incrementally.
- **A fresh clone must run `build.sh` before any package resolves**: the xcframework is
  gitignored, and `MirrolitData` and the app depend on it.

## Licences

The repo-root `THIRD_PARTY_LICENSES.md` is the authoritative list (name, licence, copyright holder,
source URL). The iOS build links the same pinned components as the Android arm64-v8a build, from the same
commits; the only differences are the patches (`ios/tools/bergamot/patches/0101`–`0105`, plus
Android's `0004`) and the wrapper (`bergamot_c.cpp` here, the JNI wrapper on Android). In summary:

- **bergamot-translator** — MPL-2.0, © the Bergamot project contributors.
- **marian-nmt** (vendored), with its vendored **spdlog** — MIT.
- **ssplit-cpp** — Apache-2.0, © University of Edinburgh. Its `nonbreaking_prefixes` data files are
  LGPL-2.1 (read at runtime, not compiled in).
- **sentencepiece**, **ruy**, **abseil** — Apache-2.0, © Google.
- **pcre2** — BSD-3-Clause; **protobuf-lite**, **cpuinfo**, **darts-clone** — BSD-style.
- **Translation models** — Mozilla's [translations](https://github.com/mozilla/translations)
  models, MPL-2.0, downloaded at run time, not bundled.

MPL-2.0 obliges us to offer the source of the covered files. It is the pinned upstream commit —
`browsermt/bergamot-translator@9271618ebbdc5d21ac4dc4df9e72beb7ce644774` — recorded in the Pins
table above and in `THIRD_PARTY_LICENSES.md`.
