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
// touches them (and the handle table) runs under this one lock, as in the JNI wrapper. Built on
// first use and never destroyed, like the service and the tables: no exit-time destructor, so a
// thread still inside an engine call at exit never meets a destroyed mutex.
std::mutex &engineMutex() {
  static std::mutex *const m = new std::mutex();  // a function-local static: initialised once, thread-safe
  return *m;
}
// A raw pointer on purpose: the service is replaced at run time (resetService) but never destroyed
// at exit. As a static unique_ptr it was destroyed after spdlog's registry, and ~Logger's
// spdlog::drop then threw from a destructor -> std::terminate on every process exit.
BlockingService *gService = nullptr;
// The handle tables. Handles are table keys, never pointers: an unknown or stale handle is just a
// missing key.
struct Tables {
  std::map<int64_t, std::shared_ptr<TranslationModel>> models;
  // Handles whose translate threw, with the reason. They stay failed until unloaded.
  std::map<int64_t, std::string> retired;
};

// Built on first use and never destroyed, like the service. As a static std::map the model table
// was destroyed at process exit, and with it every model still loaded, after marian's and spdlog's
// own statics may already be gone (the same hazard class as the service-at-exit crash). A leaked
// heap object has no destructor path at exit; the OS reclaims its memory.
Tables &tables() {
  static Tables *const t = new Tables();  // a function-local static: initialised once, thread-safe
  return *t;
}

int64_t gNextHandle = 1;

thread_local std::string tLastError;

BlockingService &service() {
  if (gService == nullptr) {
    BlockingService::Config cfg;
    cfg.cacheSize = 0;  // the app caches translations itself; no native cache
    gService = new BlockingService(cfg);
  }
  return *gService;
}

// After a throw out of translateMultiple the service's queue still holds the failed model (and
// any of its sentences not yet batched); the next translate on another handle would run them,
// throw again, and leave that handle's request queued with a callback into a returned stack
// frame. So the service is discarded and a fresh one made. Its loggers go with it (~Logger drops
// them from spdlog), so the new service can register them again. Models keep no reference to the
// service; the only model with queued sentences is the failed one, which the caller retires.
void resetService() noexcept {
  try {
    delete gService;
  } catch (...) {
  }
  gService = nullptr;
  try {
    service();  // re-create now, before anything can ABORT and register a logger of its own
  } catch (...) {
    gService = nullptr;  // the next call tries again
  }
}

// Retires a model whose translate threw (its own batching pool may still hold sentences) and
// discards the service's queued state. Caller holds engineMutex().
void retire(std::map<int64_t, std::shared_ptr<TranslationModel>>::iterator it, const char *why) noexcept {
  const int64_t handle = it->first;
  try {
    tables().retired[handle] = why;
  } catch (...) {
  }
  tables().models.erase(it);  // the model dies when the old service's queue lets go of it below
  resetService();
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
    std::lock_guard<std::mutex> lock(engineMutex());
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
    tables().models.emplace(handle, std::move(model));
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
    std::lock_guard<std::mutex> lock(engineMutex());
    Tables &t = tables();
    auto retired = t.retired.find(handle);
    if (retired != t.retired.end()) {
      setError(("this model failed earlier and must be loaded again: " + retired->second).c_str());
      return nullptr;
    }
    auto it = t.models.find(handle);
    if (it == t.models.end()) {
      setError("translate on an unknown handle");
      return nullptr;
    }
    std::vector<std::string> inputs{std::string(text)};
    ResponseOptions opts;
    opts.HTML = false;
    // translateMultiple takes one ResponseOptions per input string.
    std::vector<ResponseOptions> perInput{opts};
    std::vector<Response> responses;
    BlockingService &svc = service();
    try {
      responses = svc.translateMultiple(it->second, std::move(inputs), perInput);
    } catch (const std::exception &e) {
      setError(e.what());
      retire(it, e.what());
      return nullptr;
    } catch (...) {
      setError("unknown native error in translate");
      retire(it, "unknown native error in translate");
      return nullptr;
    }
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
      std::lock_guard<std::mutex> lock(engineMutex());
      Tables &t = tables();
      t.retired.erase(handle);
      auto it = t.models.find(handle);
      if (it == t.models.end()) return;
      released = std::move(it->second);
      t.models.erase(it);
      // The service's queue is empty between calls (a call drains it, or the service is reset
      // when one throws), so this is the last reference: the model is destroyed here, still
      // under the lock, never mid-translation.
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
