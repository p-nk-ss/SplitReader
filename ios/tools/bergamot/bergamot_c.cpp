// C surface of bergamot-translator for Mirrolit's "Offline HQ" engine on iOS (bergamot_c.h).
// Built into BergamotKit.xcframework by ios/tools/bergamot/build.sh; see ios/tools/bergamot/README.md.
// The logic is the Android JNI wrapper's (tools/bergamot/jni/bergamot_jni.cpp) with C strings in and out.
//
// Contract: every entry point catches everything. A native throw must never abort the process —
// failures come back as 0 / NULL with a message retrievable through bergamot_last_error().
#include "bergamot_c.h"

#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "common/logging.h"
#include "translator/parser.h"
#include "translator/response.h"
#include "translator/response_options.h"
#include "translator/service.h"
#include "translator/translation_model.h"

using namespace marian::bergamot;

namespace {

// BlockingService and TranslationModel are both documented not thread-safe, so every call that
// touches them (and the handle table) runs under this one lock, as in the JNI wrapper.
std::mutex gMutex;
std::unique_ptr<BlockingService> gService;
// Handles are table keys, never pointers: an unknown or stale handle is just a missing key.
std::map<int64_t, std::shared_ptr<TranslationModel>> gModels;
int64_t gNextHandle = 1;

thread_local std::string tLastError;

BlockingService &service() {
  if (!gService) {
    BlockingService::Config cfg;
    cfg.cacheSize = 0;  // the app caches translations itself; no native cache
    gService = std::make_unique<BlockingService>(cfg);
  }
  return *gService;
}

void setError(const char *what) {
  try {
    tLastError = (what != nullptr && *what != '\0') ? what : "unknown native error";
  } catch (...) {
    // Out of memory while recording the error: keep whatever was there.
  }
}

}  // namespace

extern "C" {

int64_t bergamot_load(const char *config_yaml) {
  try {
    tLastError.clear();
    if (config_yaml == nullptr) {
      setError("load with a NULL config");
      return 0;
    }
    std::lock_guard<std::mutex> lock(gMutex);
    // Marian reports a missing or corrupt model/vocab/shortlist through ABORT, which calls
    // std::abort() unless this is set; with it, ABORT throws MarianRuntimeException, caught below.
    // Every engine call follows a load, so setting it here covers translate too.
    marian::setThrowExceptionOnAbort(true);
    // Create the service (and with it marian's spdlog loggers) before anything can ABORT: an ABORT
    // with no "general" logger registers one, and the service's own logger setup then throws
    // "logger with name 'general' already exists" on every later translate.
    service();
    // validate=false: the config is a decoder config, not a full marian training config.
    auto options = parseOptionsFromString(std::string(config_yaml), /*validate=*/false);
    // Empty MemoryBundle => parameters, vocabs and shortlist are read from the paths in the config.
    auto model = std::make_shared<TranslationModel>(options, MemoryBundle{}, /*replicas=*/1);
    const int64_t handle = gNextHandle++;
    gModels.emplace(handle, std::move(model));
    return handle;
  } catch (const std::exception &e) {
    setError(e.what());
    return 0;
  } catch (...) {
    setError("unknown native error in load");
    return 0;
  }
}

char *bergamot_translate(int64_t handle, const char *text) {
  try {
    tLastError.clear();
    if (text == nullptr) {
      setError("translate with NULL text");
      return nullptr;
    }
    std::lock_guard<std::mutex> lock(gMutex);
    auto it = gModels.find(handle);
    if (it == gModels.end()) {
      setError("translate on an unknown handle");
      return nullptr;
    }
    std::vector<std::string> inputs{std::string(text)};
    ResponseOptions opts;
    opts.HTML = false;
    // translateMultiple takes one ResponseOptions per input string.
    std::vector<ResponseOptions> perInput{opts};
    auto responses = service().translateMultiple(it->second, std::move(inputs), perInput);
    if (responses.empty()) {
      setError("translate returned no response");
      return nullptr;
    }
    char *out = strdup(responses.front().target.text.c_str());
    if (out == nullptr) setError("out of memory copying the translation");
    return out;
  } catch (const std::exception &e) {
    setError(e.what());
    return nullptr;
  } catch (...) {
    setError("unknown native error in translate");
    return nullptr;
  }
}

void bergamot_free_string(char *s) { std::free(s); }

void bergamot_unload(int64_t handle) {
  try {
    tLastError.clear();
    std::shared_ptr<TranslationModel> released;
    {
      std::lock_guard<std::mutex> lock(gMutex);
      auto it = gModels.find(handle);
      if (it == gModels.end()) return;
      released = std::move(it->second);
      gModels.erase(it);
      // The model is destroyed here, still under the lock, so it never dies mid-translation.
      released.reset();
    }
  } catch (const std::exception &e) {
    setError(e.what());
  } catch (...) {
    setError("unknown native error in unload");
  }
}

const char *bergamot_last_error(void) { return tLastError.c_str(); }

}  // extern "C"
