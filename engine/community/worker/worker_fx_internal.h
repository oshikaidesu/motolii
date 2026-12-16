#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_FX_INTERNAL_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_FX_INTERNAL_H_

// Internal helpers shared between worker_fx.cpp (lifecycle/IPC) and
// worker_fx_draw.cpp (GPU slots, feedback cache, and draw step).

#include <cstdint>
#include <string>

#include "base/json.h"
#include "community/worker/worker_fx.h"

namespace motolii {

using WorkerJsonWriter = rapidjson::Writer<rapidjson::StringBuffer>;

bool worker_fx_env_nonneg_long(const char* name, long& out);
int worker_fx_render_timeout_ms(bool exporting,
                                const std::string& spec_id = "");
bool worker_fx_parse_json_obj(const std::string& s, rapidjson::Document& d);
bool worker_fx_json_bool(const rapidjson::Value& v, const char* k,
                         bool def = false);
std::string worker_fx_json_str(const rapidjson::Value& v, const char* k,
                               const char* def = "");
uint64_t worker_fx_json_u64(const rapidjson::Value& v, const char* k,
                            uint64_t def = 0);
std::string worker_fx_json_error(const rapidjson::Value& v,
                                 const std::string& fallback);

bool worker_fx_find_spec(const std::string& file, WorkerSpec& out);
bool worker_fx_ensure_ready(WorkerFxRun& r, std::string& error);
bool worker_fx_rpc(WorkerFxRun& r, const std::string& req, std::string& resp,
                   int timeout_ms);
void worker_fx_discard(WorkerFxRun& r);
void worker_fx_destroy_shared_slot(WorkerFxRun::SharedSlot& slot);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_FX_INTERNAL_H_
