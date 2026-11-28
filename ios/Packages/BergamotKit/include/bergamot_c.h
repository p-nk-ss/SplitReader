// C surface of bergamot-translator for Mirrolit's "Offline HQ" engine on iOS.
// Implemented in ios/tools/bergamot/bergamot_c.cpp and shipped inside BergamotKit.xcframework
// (built by ios/tools/bergamot/build.sh; see ios/tools/bergamot/README.md).
//
// Contract: no C++ exception crosses this boundary. These failures come back as 0 / NULL with a
// message in bergamot_last_error(): malformed YAML; a missing, unreadable or corrupt vocab or
// shortlist (at load); a missing, truncated or wrong-version model.bin (at the first translate,
// because the model is read lazily, so a load can succeed on a bad model); unknown handles; NULL
// arguments; any engine exception. Marian's ABORTs are turned into exceptions for this.
// Not covered: an ABORT or throw inside a destructor or `noexcept` code still terminates the
// process, and a model.bin that is the right length but has corrupt contents can still read
// out of bounds (lengths are checked against the file size, not against each other). Verify
// packs by checksum before loading.
// Calls are serialised inside the library, so any thread may call any function. Strings are
// UTF-8; malformed input bytes are passed to the engine as they are.
#ifndef BERGAMOT_C_H
#define BERGAMOT_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads a model from a Marian YAML config (paths to model, vocabs, shortlist).
/// Returns a handle > 0, or 0 on failure. Vocabs and shortlist are read here; model.bin on first use.
int64_t bergamot_load(const char *config_yaml);

/// Translates plain text with the model behind `handle`. Returns a malloc'd UTF-8 string that the
/// caller frees with bergamot_free_string, or NULL on failure (unknown handle, NULL text, engine error).
char *bergamot_translate(int64_t handle, const char *text);

/// Frees a string returned by bergamot_translate. NULL is a no-op.
void bergamot_free_string(char *s);

/// Releases a model. An unknown, zero or already unloaded handle is a no-op.
void bergamot_unload(int64_t handle);

/// Why the calling thread's most recent call failed, or "" if it succeeded (load, translate and unload reset it).
/// Valid until the thread's next call.
const char *bergamot_last_error(void);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // BERGAMOT_C_H
